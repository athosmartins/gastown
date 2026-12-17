#!/usr/bin/env bash
# dolt-latency-alarm.sh (ga-7j5vf) — pre-collapse Dolt latency/concurrency alarm.
#
# WHY: dolt-hang-watchdog.sh already catches TRUE Dolt unresponsiveness (death or
# hang) via strikes+restart. It is blind to DEGRADATION — a probe that succeeds in
# 3-8s reads identical to one that succeeds in 150ms, and availability alone is the
# wrong signal for this: peter-wa + mayor measured (2026-08-07, ga-7j5vf) a real
# incident where 17/17 raw SELECT-1 probes were GREEN while `gc mail inbox` timed
# out on the SAME Dolt. Their curve found a knee between 9 and 15 concurrent bd
# processes: healthy (145-346ms) below it, degrading fast (265-3296ms, intermittent
# failures) above it, collapsed (30-74s, failures) further above that. This script
# is the alarm ga-7j5vf's own "O QUE FAZER COM ISTO" section asked for: notify
# (never restart — that's dolt-hang-watchdog.sh's job) when a MEDIAN of recent
# latency and/or connection-count readings crosses that knee, so a human or another
# daemon can act BEFORE the collapse, not 17 minutes after (the June-14 hang
# dolt-hang-watchdog.sh's own header cites).
#
# WHY MEDIAN, NOT SINGLE-SAMPLE: the mayor's own addendum on ga-7j5vf documents
# nearly publishing a false theory from 3 samples that happened to land in a valley
# ("quem amostra uma vez ve recuperacao que nao existe") — the signal genuinely
# oscillates. A median over the last LATENCY_ALARM_WINDOW ticks (default 5 = 5min
# at this script's 60s cadence) won't trip on one blip (needs a majority of the
# window elevated) but still catches a sustained excursion well inside the
# collapse's own multi-minute timescale. COLD-START CORNER CASE: a median of a
# 1-reading window is just that reading — no protection at all — so evaluation
# is additionally gated on LATENCY_ALARM_MIN_SAMPLES (default 3): right after
# the daemon (re)starts or a state file is cleared, the first couple of ticks
# only log, never alarm. Same failure class as ga-ouqtg/ga-br5sw in
# mol-dog-doctor.sh (threshold compared against a lone noisy sample), just at
# the window's edge instead of every tick — closed the same way: don't compare
# against a single sample, ever, not even implicitly via NR=1.
#
# WHY A NEW SCRIPT, NOT A dolt-hang-watchdog.sh EXTENSION: considered piggybacking
# on that script's existing 60s probe (zero extra Dolt query) but its strike
# counter is tuned for one binary outcome (confirmed-hang -> restart); bolting a
# second, independent degradation-only alarm with its own window/threshold onto
# the same file conflates two different failure classes in one mental model.
# Trade-off accepted: one more trivial `gc dolt health` call per minute (bounded,
# same call dolt-hang-watchdog.sh already makes) — negligible next to the
# 9-15-concurrent-HELD-connection knee this alarm exists to catch.
#
# THRESHOLDS ARE NOT PERMANENT — RECALIBRATED 2026-08-09 (ga-sfgh4) POST-ga-9ae7o:
# ga-7j5vf's original 500ms/12-conn knee was measured WHILE ga-9ae7o's
# native_store_unavailable bug was still open (extra bd-process-per-gc-call base
# load inflating everything). With that fixed, live remeasurement (17 SELECT-1
# samples, ~2min, current natural city load) found: median 3 concurrent bd
# processes, median 412ms latency (healthy, no failures) — but median 52 TCP
# ESTABLISHED connections on the Dolt port, RANGE 44-78, i.e. already 4-6x over
# the old CONN_ALARM_COUNT=12 under completely normal conditions. Cross-checked
# against `SHOW FULL PROCESSLIST`: 30 total connections, 27 Command='Sleep'
# (idle), only 3 actually working — matching bd-process count almost exactly.
#
# CONCLUSION: CONN_ALARM_COUNT was measuring the wrong thing even before
# ga-9ae7o — TCP-ESTABLISHED counts idle-but-open connections (kept alive up to
# 20s by SetConnMaxIdleTime, ga-aov9u) as if they were concurrent load. Real
# concurrency tracks ACTIVE queries (Command<>'Sleep'), not open connections —
# same root-cause class independently confirmed the same week on ga-yxuab's
# nudge-poll "load" metric (also a connection-count proxy that turned out to be
# ~85% idle connections). Bumped CONN_ALARM_COUNT to 100 as a CONSERVATIVE
# stopgap (comfortably above the 44-78 observed-healthy range, not a re-derived
# knee) so the alarm stops false-firing on normal traffic; did NOT touch
# LATENCY_ALARM_MS=500, which the same live data doesn't contradict (412ms
# median sits well under it). The durable fix is switching this alarm's
# connection signal from lsof/TCP-ESTABLISHED to an active-query count
# (`SELECT COUNT(*) FROM information_schema.processlist WHERE Command<>'Sleep'`)
# — NOT attempted here (behavior change to a launchd-scheduled prod monitor,
# deserves its own review) — tracked as a follow-up, not done in this pass.
# The upper knee itself (9-15 bd-concurrent, pre-fix) was NOT re-derived: doing
# so safely requires either passive longitudinal observation as natural load
# varies, or a deliberate/authorized load test — a dog does not manufacture
# load against shared production Dolt to find out where it breaks. Full
# methodology + raw data: ga-sfgh4 bead comments.
#
# SECOND SIGNAL, SAME TICK (ga-0k78d4): the Dolt server's SCHEDULING PRIORITY (nice).
# Detection only -- it never renices, restarts or kills anything.
#
#   WHY: ga-rj7b1a (scripts/claude-lowprio.sh) starts every pool/ephemeral session (dog,
#   wa/ps-worker, gate-reviewer, refiners, deacon, boot) at nice 15 so heavy test suites
#   cannot starve Dolt, and everything such a session spawns inherits that. NOT LIVE YET as
#   of 2026-09-19 (still in the gate; a pool session's shell measured nice 0) -- this
#   detector is placed BEFORE it lands, and is useful today too: any nice != 0 parent does
#   it (a zsh `cmd &` runs at nice +5). Dolt is NOT shielded from it:
#   .gc/system/packs/bd/assets/scripts/gc-beads-bd.sh (~line 2098) starts the server as a
#   plain background child of whoever ran `gc dolt start|restart`
#   (`nohup sh -c 'exec dolt sql-server ...' &`; no nice/renice/taskpolicy anywhere in
#   that file), so a hand-run start from a wrapped session leaves Dolt at nice 15 -- the
#   OPPOSITE of what ga-rj7b1a is for: Dolt loses CPU to every nice-0 process under
#   contention, slow by construction, and nothing in the latency/connection medians above
#   names that as the cause. The supervisor's own respawn is a launchd child at nice 0
#   and is unaffected; the live server measured nice 0 on 2026-09-19.
#
#   NOT FIXABLE BY renice: lowering a nice value needs root. Measured 2026-09-19 on this
#   host: `renice 0 -p <pid>` (and `renice -n -15 -p <pid>`) as the daemon user, on a
#   `nice -n 15` process, both fail with "setpriority: Permission denied". The cure is
#   restarting Dolt from a nice-0 parent -- a Mayor-coordinated, diagnostics-first action
#   (docs/runbooks/dolt-priority-nice.md) -- so this alarm only tells someone.
#
#   THREE STATES, never collapsed (an error must not read as "ok" -- same class as the
#   live_dolt_port() note below):
#     ok      nice == 0   silent; clears an active alarm.
#     alarm   nice != 0   one notify per episode. Any deviation from the default priority
#                         is worth a line; a negative value needs root, so it would be
#                         deliberate.
#     unknown no live Dolt PID, or ps failed / printed anything but exactly one integer.
#             NEVER counts as nice 0: it neither raises nor clears the alarm, it is
#             logged, and after DOLT_NICE_UNKNOWN_NOTIFY_AFTER consecutive ticks
#             (default 3) it notifies ONCE that the detector is blind.
#   The PID comes from dolt_server_pid() (basename + LISTEN verified), never from a bare
#   `pgrep | head -1`.
#
#   NO MEDIAN WINDOW: the signals above are noisy samples, hence MIN_SAMPLES; a process's
#   nice value is an attribute, not a sample, so one reading decides. It runs BEFORE the
#   latency probes on purpose: it is ~50 ms of local pid resolution + `ps` (measured
#   2026-09-19, against a ~12s tick), and a slow or failed probe (up to
#   SERVE_CONFIRM_TIMEOUT) must neither delay nor skip it. It rides this job's
#   existing 60s launchd tick and single-instance lock: no new job, no new poll.
#   State: STATE_DIR/dolt-latency-alarm.nice-active (episode marker) and .nice-unknown
#   (consecutive-unknown counter) -- deliberately NOT the latency alarm's own .active
#   marker, so neither alarm can ever clear the other.
#
# THIRD SIGNAL, SAME TICK (ga-ugq1lum): the Dolt server's macOS SCHEDULING PRIORITY (`ps -o pri=`).
# Detection only, same three states and the same one-notify-per-episode rule as the nice signal.
#
#   WHY A SECOND READ: `nice` and `pri` are different numbers. A launchd job with NO ProcessType
#   runs in the "daemon" class and every child it spawns gets pri 20; Interactive gives 31
#   (measured 17/12/2026 with throwaway jobs: default 20, Standard 20, Interactive 31, Adaptive 4,
#   Background 4 -- nice does not move it). After the supervisor religou at 17/12 03:53 Dolt came
#   back from a no-ProcessType launcher at pri 20 with ni 0, the whole city ran 3-5x slower, and
#   the nice detector above read "ni=0 = ok" the whole time. The PREVENTION is ProcessType
#   Interactive on every job that can start Dolt (linted by dolt-launcher-priority.selftest.sh);
#   this read is the net under it, for a launcher nobody listed.
#
#   BASELINE = this job's OWN priority (`ps -o pri= -p $$`), never the literal 31: the number is a
#   macOS detail, but "Dolt is below an ordinary process of the same job" is the claim. Dolt below
#   its baseline = alarm; at or above = ok. Consequence: this job's plist must itself be
#   Interactive (it is, since ga-ugq1lum; the lint covers it), and until that plist is reloaded a
#   no-ProcessType copy of this job would compare a pri-20 Dolt with a pri-20 baseline and say ok.
#   The reload is part of the Mayor's step (docs/runbooks/dolt-priority-nice.md).
#
#   THREE STATES, never collapsed: ok / alarm / unknown. unknown = no live Dolt PID, Dolt's pri
#   unreadable, or the baseline unreadable -- it neither raises nor clears the alarm and, after
#   DOLT_NICE_UNKNOWN_NOTIFY_AFTER consecutive ticks (shared knob, default 3), notifies ONCE that
#   the read is blind. State: STATE_DIR/dolt-latency-alarm.pri-active and .pri-unknown (separate
#   from the nice and latency markers: no alarm can clear another). The cure is NEVER automatic
#   here: a restart goes through the hang-watchdog or `gc dolt restart` from a pri-31 parent,
#   by the Mayor -- a guard that restarts Dolt on a guess is how a slow Dolt becomes a dead one.
#
# Kill switch: DOLT_LATENCY_ALARM_ENABLED=0 -> probe + log only, never notify (covers all
# three signals: latency, nice, pri).
set -uo pipefail

CITY="/Users/athos/gt/.gascity-gastown-hq"

# ga-0bjqix: canonical PID resolution (dolt.pid + basename+LISTEN verification,
# never a bare process-table sort). See dolt-pid-lib.sh.
# shellcheck source=dolt-pid-lib.sh
source "$(dirname "${BASH_SOURCE[0]:-$0}")/dolt-pid-lib.sh"
# ga-0k78d4: overridable (test-only seam, same shape as dolt-hang-watchdog.sh's
# DOLT_WATCHDOG_LOG) so the selftest can assert on log lines -- and stop writing its fake
# ALARM/CLEARED lines into the live log. Unset in production: the path is unchanged.
LOG="${DOLT_LATENCY_ALARM_LOG:-$CITY/.gc/logs/dolt-latency-alarm.log}"
# ga-3v2zt00: no default port is written here any more (it flips on every Dolt start; a stale 52756 made conn_count
# read 0 = "healthy" on a server that was alive on 52757). live_dolt_port derives it; unknown = no reading, never a number.

LATENCY_ALARM_MS="${DOLT_LATENCY_ALARM_MS:-500}"
CONN_ALARM_COUNT="${DOLT_CONN_ALARM_COUNT:-100}"
LATENCY_ALARM_WINDOW="${DOLT_LATENCY_ALARM_WINDOW:-5}"
# ga-7j5vf review: a bare median_of() on a fresh window is a NOOP protection at
# NR=1 (median of one reading is that reading) — the exact single-sample noise
# trap this whole design exists to avoid (mayor's own remeasurement saw
# 784-1013ms on 1 idle bd process). Only evaluate once the window has at least
# this many ticks; below that, log the raw reading but never alarm on it. Only
# matters right after the daemon (re)starts or a state file is cleared — it
# self-heals within MIN_SAMPLES ticks either way.
LATENCY_ALARM_MIN_SAMPLES="${DOLT_LATENCY_ALARM_MIN_SAMPLES:-3}"
LATENCY_ALARM_ENABLED="${DOLT_LATENCY_ALARM_ENABLED:-1}"
SERVE_CONFIRM_TIMEOUT="${DOLT_LATENCY_ALARM_SERVE_CONFIRM:-12}"

# Hardcoded default, NOT ${TMPDIR:-/tmp}: verified live (ga-7j5vf smoke test) that
# this session's $TMPDIR (/var/folders/.../T/) differs from a launchd LaunchAgent's
# — an ambient-env-dependent path would silently split the window state across
# whichever context happens to invoke this tick, breaking the median's persistence
# without any error. dolt-hang-watchdog.sh's STRIKES file hardcoded /tmp for the same
# reason until ga-fzt548 moved it (and its restart history) to .gc/runtime, because a
# counter that must survive a reboot cannot live in /tmp. This state is only a rolling
# window that is fine to lose, so /tmp stays right here. Still overridable via the
# script's OWN dedicated var (not ambient $TMPDIR) so a selftest can point state
# at an isolated scratch dir instead of colliding with a real deployed instance.
STATE_DIR="${DOLT_LATENCY_ALARM_STATE_DIR:-/tmp}"
LATENCY_WINDOW_FILE="$STATE_DIR/dolt-latency-alarm.latency-window"
CONN_WINDOW_FILE="$STATE_DIR/dolt-latency-alarm.conn-window"
ALARM_ACTIVE_FILE="$STATE_DIR/dolt-latency-alarm.active"
LOCK_DIR="$STATE_DIR/dolt-latency-alarm.lock.d"

# ga-0k78d4: nice-detector state (see the header). Separate files from ALARM_ACTIVE_FILE on
# purpose: the latency alarm clearing must never clear the nice alarm, or vice versa.
NICE_ACTIVE_FILE="$STATE_DIR/dolt-latency-alarm.nice-active"
NICE_UNKNOWN_FILE="$STATE_DIR/dolt-latency-alarm.nice-unknown"
NICE_UNKNOWN_NOTIFY_AFTER="${DOLT_NICE_UNKNOWN_NOTIFY_AFTER:-3}"
# A non-numeric or zero override would make the "detector is blind" comparison error out
# and never fire -- a silent failure of the one alert that exists to break silence. Fall
# back to the default instead.
case "$NICE_UNKNOWN_NOTIFY_AFTER" in ''|*[!0-9]*|0) NICE_UNKNOWN_NOTIFY_AFTER=3 ;; esac

# ga-ugq1lum: scheduling-priority (pri) detector state (see the header). Own files, own episode.
PRI_ACTIVE_FILE="$STATE_DIR/dolt-latency-alarm.pri-active"
PRI_UNKNOWN_FILE="$STATE_DIR/dolt-latency-alarm.pri-unknown"

ts()  { date '+%Y-%m-%d %H:%M:%S'; }
log() { echo "[$(ts)] $*" >> "$LOG" 2>/dev/null || true; }

# ── single-instance lock (mkdir is atomic; reclaim only a DEAD holder's lock —
# doctrine: liveness, not age, gates reclaim, so a slow-but-alive run is never
# preempted). Bounded work below (12s probe timeout + a couple lsof calls) stays
# well under the 60s StartInterval, so this is defense-in-depth, not the primary
# guard against stacking. Defined here (pure) but only INVOKED down in the
# SOURCE_ONLY-guarded execution block at the bottom, alongside everything else
# that touches real state/locks/Dolt/notify. ──
_lock_holder_dead() {
  local holder_pid
  holder_pid=$(cat "$LOCK_DIR/pid" 2>/dev/null) || return 1
  [ -n "$holder_pid" ] || return 1
  kill -0 "$holder_pid" 2>/dev/null && return 1   # still alive -> not reclaimable
  return 0                                         # dead -> reclaimable
}

# optional shared Dolt-health probe (reuse gc-dolt-probe.sh for the primary
# latency+reachability reading; fail open if missing — this script's own
# fallback probe below still works standalone)
_PROBE="$CITY/scripts/gc-dolt-probe.sh"
# shellcheck disable=SC1090
[ -f "$_PROBE" ] && . "$_PROBE" 2>/dev/null || true

# ── live Dolt port (never trust a config default alone — a stale port would make
# conn_count silently read 0, i.e. "empty" masquerading as "healthy", exactly the
# failure class this bead's own doctrine warns about). No live `dolt sql-server` process → the port
# file / legacy pin via dolt_server_port; nothing answers → UNKNOWN (empty, rc 1), never a default number. ──
live_dolt_port() {
  # port MUST be initialized, not just declared. This script runs under
  # `set -u` (line 75). When NO `dolt sql-server` process exists, $pid is empty,
  # the if-block never runs, and the line below reads a never-assigned variable,
  # aborting the whole tick with "port: unbound variable".
  #
  # MEASURED, not theorized (2026-08-13, kernel panic + Dolt restart): the live
  # launchd job logged this at line 144 in
  # .gc/logs/dolt-latency-alarm-launchd.err. Reproduced 3/3 by running the
  # pre-fix script with a `pgrep` stub returning nothing (i.e. Dolt absent);
  # the fixed script is clean 3/3 under the identical stub.
  #
  # Why that is the worst possible place to die: the ONLY condition that leaves
  # $pid empty is Dolt being ABSENT — precisely the total-outage case this alarm
  # exists to report. The alarm would go silent exactly when it matters most,
  # and silence here is indistinguishable from "Dolt is healthy". Same family as
  # a guard blind to its own trigger condition: error and empty must never
  # produce the same observable result.
  local pid port=""
  pid=$(dolt_server_pid)
  if [ -n "$pid" ]; then
    port=$(lsof -nP -p "$pid" 2>/dev/null | grep LISTEN | grep -oE ':[0-9]+ \(LISTEN\)' | head -1 | grep -oE '[0-9]+')
  fi
  # vazio (no live process / no LISTEN line) → dolt_server_port: port file the bd client reads, then the legacy pin;
  # falhou/ilegível (nothing answers) → prints NOTHING and returns 1 = port UNKNOWN. Callers treat that as "no reading" (inert), never as 0 and never as a default port.
  [ -n "$port" ] || port="$(dolt_server_port || true)"
  [ -n "$port" ] || return 1
  echo "$port"
}

# ── connection count: TCP ESTABLISHED on the live Dolt port via lsof. Zero Dolt
# query cost (same technique dolt-load-attributor.py already uses for its own
# connection-attribution sampling) — this signal works even when Dolt itself is
# too wedged to answer a query. ──
conn_count() {
  local port; port=$(live_dolt_port) || true
  [ -n "$port" ] || return 0     # port unknown → prints nothing = no reading (an empty -iTCP: filter would count EVERY connection on the box)
  lsof -nP -iTCP:"$port" -sTCP:ESTABLISHED 2>/dev/null | tail -n +2 | wc -l | tr -d ' '
}

# ── fallback timed probe: only used when gc_dolt_probe_json (or its absence)
# didn't yield a latency number — same raw-SELECT-1 discriminator dolt-hang-watchdog.sh
# and gc-dolt-probe.sh's _gc_dolt_serve_confirm both use, but this one self-times
# so a "succeeded, just slow" probe still feeds the median instead of being
# silently discarded (the exact gap ga-7j5vf is about: a probe that succeeds in
# 8s today reads as "healthy" to every existing check in this codebase). Prints
# elapsed ms to stdout on success; prints nothing and returns 1 on failure. ──
timed_serve_confirm() {
  local port; port=$(live_dolt_port) || true
  [ -n "$port" ] || return 1     # port unknown → no latency reading (the caller already handles "no reading"), not a probe at a guessed port
  timeout "$SERVE_CONFIRM_TIMEOUT" python3 - "$port" <<'PY' 2>/dev/null
import sys, time
t0 = time.time()
try:
    import pymysql
    c = pymysql.connect(host='127.0.0.1', port=int(sys.argv[1]), user='root', connect_timeout=8)
    cur = c.cursor(); cur.execute('SELECT 1'); cur.fetchone()
    c.close()
    print(int((time.time() - t0) * 1000))
    sys.exit(0)
except Exception:
    sys.exit(1)
PY
}

# ── median of N most-recent numeric readings in a file (one per line). Empty
# string (not 0, not skip) when the file has no readings yet — the third state,
# not collapsed into either "healthy" or "alarm". ──
median_of() {
  [ -s "$1" ] || { echo ""; return; }
  sort -n "$1" | awk '{a[NR]=$1} END{if(NR%2==1) print a[(NR+1)/2]; else print (a[NR/2]+a[NR/2+1])/2}'
}

# ── sample count in a window file — 0 for a missing/empty file. ──
sample_count() {
  [ -s "$1" ] || { echo 0; return; }
  wc -l < "$1" | tr -d ' '
}

record_reading() {
  echo "$2" >> "$1"
  tail -n "$LATENCY_ALARM_WINDOW" "$1" > "${1}.tmp" 2>/dev/null && mv "${1}.tmp" "$1"
}

gt_threshold() {  # exit 0 if $1 > $2 (awk handles the decimal medians an even-count window produces)
  awk -v m="$1" -v t="$2" 'BEGIN{exit !(m>t)}'
}

# ── get ONE latency reading for this tick, from whichever probe actually
# answers. Prefers gc_dolt_probe_json (already-built three-state parse); falls
# back to the self-timed raw SELECT 1 above ONLY when that didn't yield a
# healthy latency_ms — covers exactly the case existing infra drops today
# (health-wrapper times out, but Dolt still serves a raw query, just slowly). ──
get_latency_ms() {
  local lat=""
  if declare -f gc_dolt_probe_json >/dev/null 2>&1; then
    local j; j=$(gc_dolt_probe_json 2>/dev/null)
    lat=$(printf '%s' "$j" | jq -r 'if .reachable == true then .latency_ms else empty end' 2>/dev/null)
  fi
  if [ -z "$lat" ]; then
    lat=$(timed_serve_confirm)
  fi
  printf '%s' "$lat"
}

# ── ga-0k78d4: Dolt scheduling-priority (nice) detector — the why is in the header. ──

# proc_nice PID — print PID's numeric nice value and return 0. When it cannot be read (no
# PID, ps failed, process gone, anything but exactly one integer) print NOTHING and return
# 1: "could not read" must never look like "reads 0".
proc_nice() {
  local _pid="${1:-}" _raw _ni
  [ -n "$_pid" ] || return 1
  _raw="$(ps -o ni= -p "$_pid" 2>/dev/null)" || return 1
  # Exactly one non-empty line holding exactly one field (real ps pads the value with
  # spaces). Two lines, or a line with two fields, is not "a nice value" -- refuse it
  # rather than gluing the pieces into a number.
  _ni="$(printf '%s\n' "$_raw" | awk 'NF { n++; if (NF == 1) v = $1; else bad = 1 } END { if (n == 1 && !bad) print v }')"
  case "$_ni" in
    ''|-|*[!0-9-]*|?*-*) return 1 ;;   # empty, lone "-", non-numeric, or a "-" past the first char
  esac
  printf '%s' "$_ni"
}

# dolt_nice_state — one line on stdout, always exit 0: "<state> <detail>" with state in
# ok | alarm | unknown (see the header). The PID is resolved live by dolt_server_pid.
dolt_nice_state() {
  local _pid _ni
  _pid="$(dolt_server_pid)"
  if [ -z "$_pid" ]; then
    echo "unknown no-live-dolt-server"
    return 0
  fi
  if ! _ni="$(proc_nice "$_pid")"; then
    echo "unknown nice-unreadable pid=$_pid"
    return 0
  fi
  if [ "$_ni" -ne 0 ]; then
    echo "alarm ni=$_ni pid=$_pid"
  else
    echo "ok ni=0 pid=$_pid"
  fi
  return 0
}

# nice_notify PRIORITY TITLE MESSAGE — notify unless the kill switch is off; never fails the tick.
nice_notify() {
  [ "$LATENCY_ALARM_ENABLED" = "1" ] || return 0
  command -v notify >/dev/null 2>&1 || return 0
  notify -p "$1" -t "$2" "$3" >/dev/null 2>&1 || true
  return 0
}

# nice_tick — one detector pass: read the state, apply the transition rules, log/notify.
# Anything that is not exactly "ok" or "alarm" is treated as unknown (the fail-safe
# default) -- never as ok. Invoked once per tick from the execution block below.
nice_tick() {
  local _line _state _detail _n
  _line="$(dolt_nice_state)"
  _state="${_line%% *}"
  _detail="${_line#* }"

  # A readable answer ends any running unknown streak (audit line only).
  case "$_state" in
    ok|alarm)
      if [ -f "$NICE_UNKNOWN_FILE" ]; then
        _n="$(cat "$NICE_UNKNOWN_FILE" 2>/dev/null)"
        log "NICE readable again after ${_n:-?} unknown tick(s) — ${_detail}"
        rm -f "$NICE_UNKNOWN_FILE" 2>/dev/null || true
      fi
      ;;
  esac

  case "$_state" in
    alarm)
      # One notify per episode: the marker is what keeps a still-bad Dolt from re-paging
      # every 60s tick.
      if [ ! -f "$NICE_ACTIVE_FILE" ]; then
        log "NICE ALARM (ga-0k78d4): Dolt is not at nice 0 — ${_detail}. Detection only, nothing was changed. renice back down needs root; the cure is a restart from a nice-0 parent via the Mayor (docs/runbooks/dolt-priority-nice.md)"
        nice_notify 3 'Dolt em prioridade baixa' "Dolt (${_detail}) NAO esta em nice 0 — perde CPU pra qualquer processo (provavel: iniciado a mao por sessao de pool, ga-0k78d4). So aviso, nada foi alterado; renice pra baixo exige root. Cura: reiniciar o Dolt a partir de um shell nice 0 via Mayor — docs/runbooks/dolt-priority-nice.md"
        echo "$_detail" > "$NICE_ACTIVE_FILE" 2>/dev/null || true
      fi
      ;;
    ok)
      if [ -f "$NICE_ACTIVE_FILE" ]; then
        log "NICE alarm CLEARED — Dolt back at nice 0 (${_detail})"
        nice_notify 2 'Dolt voltou a nice 0' "prioridade do Dolt normalizada (${_detail})"
        rm -f "$NICE_ACTIVE_FILE" 2>/dev/null || true
      fi
      ;;
    *)
      # unknown -- and ANY unexpected token lands here too. It is not "ok": it neither
      # clears an active alarm nor raises one. Logged on the first tick of a streak, and
      # escalated once when the streak reaches NICE_UNKNOWN_NOTIFY_AFTER.
      _n=0
      [ -f "$NICE_UNKNOWN_FILE" ] && _n="$(cat "$NICE_UNKNOWN_FILE" 2>/dev/null)"
      case "$_n" in ''|*[!0-9]*) _n=0 ;; esac
      _n=$((10#$_n + 1))
      echo "$_n" > "$NICE_UNKNOWN_FILE" 2>/dev/null || true
      if [ "$_n" -eq 1 ]; then
        log "NICE UNKNOWN (ga-0k78d4): ${_detail:-no state} — NOT treated as nice 0; an active alarm (if any) is left as it is"
      fi
      if [ "$_n" -eq "$NICE_UNKNOWN_NOTIFY_AFTER" ]; then
        log "NICE UNKNOWN for ${_n} consecutive ticks — the nice detector is BLIND (${_detail:-no state})"
        nice_notify 2 'Dolt: nao consegui ler o nice' "${_n} ticks seguidos sem ler a prioridade do Dolt (${_detail:-sem estado}) — o detector de ga-0k78d4 esta cego; isso NAO quer dizer nice 0. Se o Dolt esta no ar: ps -o ni= -p <pid>"
      fi
      ;;
  esac
  return 0
}

# ── ga-ugq1lum: Dolt scheduling-PRIORITY (macOS pri) detector — the why is in the header. ──

# proc_pri PID — print PID's macOS scheduling priority (digits only) and return 0. When it cannot
# be read (no PID, ps failed, process gone, anything but exactly one non-negative integer) print
# NOTHING and return 1: "could not read" must never look like "reads low" nor like "reads fine".
proc_pri() {
  local _pid="${1:-}" _raw _pri
  [ -n "$_pid" ] || return 1
  # vazio → return 1 (unreadable, never "0"); falhou (ps rc != 0, processo morto) → return 1, mesma coisa.
  _raw="$(ps -o pri= -p "$_pid" 2>/dev/null)" || return 1
  # One non-empty line with exactly one field (real ps pads it); two lines or two fields is not a pri.
  _pri="$(printf '%s\n' "$_raw" | awk 'NF { n++; if (NF == 1) v = $1; else bad = 1 } END { if (n == 1 && !bad) print v }')"
  case "$_pri" in
    ''|*[!0-9]*) return 1 ;;   # empty, negative, non-numeric
  esac
  printf '%s' "$_pri"
}

# dolt_pri_state — one line on stdout, always exit 0: "<state> <detail>", state in ok | alarm | unknown.
# alarm = Dolt's pri is BELOW this job's own (the baseline). Every read that fails lands in unknown.
dolt_pri_state() {
  local _pid _p _ref _ni
  # vazio → unknown (nenhum Dolt vivo não é "Dolt normal"); falhou → dolt_server_pid imprime nada, mesmo caminho.
  _pid="$(dolt_server_pid)"
  if [ -z "$_pid" ]; then
    echo "unknown no-live-dolt-server"
    return 0
  fi
  # vazio/falhou/ilegível → unknown pri-unreadable: ler errado nunca vira "ok" nem "alarme".
  if ! _p="$(proc_pri "$_pid")"; then
    echo "unknown pri-unreadable pid=$_pid"
    return 0
  fi
  # vazio/falhou/ilegível → unknown baseline-unreadable: sem referência não dá pra dizer "baixo", e dizer "ok" seria mentir.
  if ! _ref="$(proc_pri "$$")"; then
    echo "unknown baseline-unreadable pid=$_pid pri=$_p"
    return 0
  fi
  if [ "$((10#$_p))" -lt "$((10#$_ref))" ]; then
    # vazio/falhou → só omite o ni= do texto (é contexto pro humano, não decide o estado).
    _ni="$(proc_nice "$_pid")" || _ni=""
    echo "alarm pri=$_p baseline=$_ref pid=$_pid${_ni:+ ni=$_ni}"
  else
    echo "ok pri=$_p baseline=$_ref pid=$_pid"
  fi
  return 0
}

# pri_tick — one detector pass for the pri signal: same transition rules as nice_tick. Anything that
# is not exactly "ok" or "alarm" is unknown (the fail-safe default), never ok.
pri_tick() {
  local _line _state _detail _n
  _line="$(dolt_pri_state)"
  _state="${_line%% *}"
  _detail="${_line#* }"

  case "$_state" in
    ok|alarm)
      if [ -f "$PRI_UNKNOWN_FILE" ]; then
        _n="$(cat "$PRI_UNKNOWN_FILE" 2>/dev/null)"
        log "PRI readable again after ${_n:-?} unknown tick(s) — ${_detail}"
        rm -f "$PRI_UNKNOWN_FILE" 2>/dev/null || true
      fi
      ;;
  esac

  case "$_state" in
    alarm)
      # One notify per episode: the marker keeps a still-low Dolt from re-paging every 60s tick.
      if [ ! -f "$PRI_ACTIVE_FILE" ]; then
        log "PRI ALARM (ga-ugq1lum): Dolt scheduling priority is below this job's own — ${_detail}. Detection only, nothing was changed. Cause to look for: a launchd job without ProcessType Interactive started it (daemon class = pri 20). Cure: restart Dolt from a pri-31 parent via the Mayor (docs/runbooks/dolt-priority-nice.md)"
        nice_notify 3 'Dolt: pri de agendamento baixo' "Dolt (${_detail}) roda abaixo da prioridade de um processo comum deste job — perde CPU sob carga (provavel: subiu de um job do launchd sem ProcessType Interactive, ga-ugq1lum). So aviso, nada foi alterado. Cura: reiniciar o Dolt de um pai pri 31 via Mayor — docs/runbooks/dolt-priority-nice.md"
        echo "$_detail" > "$PRI_ACTIVE_FILE" 2>/dev/null || true
      fi
      ;;
    ok)
      if [ -f "$PRI_ACTIVE_FILE" ]; then
        log "PRI alarm CLEARED — Dolt back at its baseline priority (${_detail})"
        nice_notify 2 'Dolt: pri normalizado' "prioridade de agendamento do Dolt normalizada (${_detail})"
        rm -f "$PRI_ACTIVE_FILE" 2>/dev/null || true
      fi
      ;;
    *)
      # unknown -- and ANY unexpected token lands here. It neither clears an active alarm nor raises one.
      _n=0
      [ -f "$PRI_UNKNOWN_FILE" ] && _n="$(cat "$PRI_UNKNOWN_FILE" 2>/dev/null)"
      case "$_n" in ''|*[!0-9]*) _n=0 ;; esac
      _n=$((10#$_n + 1))
      echo "$_n" > "$PRI_UNKNOWN_FILE" 2>/dev/null || true
      if [ "$_n" -eq 1 ]; then
        log "PRI UNKNOWN (ga-ugq1lum): ${_detail:-no state} — NOT treated as a normal priority; an active alarm (if any) is left as it is"
      fi
      if [ "$_n" -eq "$NICE_UNKNOWN_NOTIFY_AFTER" ]; then
        log "PRI UNKNOWN for ${_n} consecutive ticks — the pri detector is BLIND (${_detail:-no state})"
        nice_notify 2 'Dolt: nao consegui ler o pri' "${_n} ticks seguidos sem ler a prioridade de agendamento do Dolt (${_detail:-sem estado}) — o detector de ga-ugq1lum esta cego; isso NAO quer dizer pri normal. Se o Dolt esta no ar: ps -o pri= -p <pid>"
      fi
      ;;
  esac
  return 0
}

# ════════════════════════════════════════════════════════════════════════════
# Everything below actually TOUCHES the world (lock, live Dolt probes, state
# files, notify) — guarded so a selftest can
# `DOLT_LATENCY_ALARM_SOURCE_ONLY=1 source` this file to reach the pure
# functions above (median_of, sample_count, gt_threshold, live_dolt_port,
# get_latency_ms, ...) without acquiring the lock, probing live Dolt, or
# sending a real notification. Mirrors the DOLT_WATCHDOG_SOURCE_ONLY convention
# dolt-hang-watchdog.sh's own harness already uses for the same reason. Falling
# through this whole block (source case) must NOT reach `exit` — exit in a
# sourced file would kill the CALLER's shell, not just this file — so the lone
# `exit 0` at the very end lives inside the guard too.
if [ "${DOLT_LATENCY_ALARM_SOURCE_ONLY:-0}" != "1" ]; then

if ! mkdir "$LOCK_DIR" 2>/dev/null; then
  if _lock_holder_dead; then
    rm -rf "$LOCK_DIR" 2>/dev/null || true
    mkdir "$LOCK_DIR" 2>/dev/null || { log "Lock busy after reclaim attempt — skipping this tick."; exit 0; }
  else
    log "Lock held by live PID $(cat "$LOCK_DIR/pid" 2>/dev/null) — another run in flight, skipping this tick."
    exit 0
  fi
fi
echo "$$" > "$LOCK_DIR/pid" 2>/dev/null || true
trap 'rm -rf "$LOCK_DIR" 2>/dev/null || true' EXIT

# ga-0k78d4: Dolt scheduling-priority detector. FIRST on purpose (see the header): a few ms
# of local ps must neither wait behind, nor be skipped because of, a latency probe.
nice_tick
# ga-ugq1lum: the pri read rides the same cheap local pass, ahead of the probes for the same reason.
pri_tick

_lat="$(get_latency_ms)"
_conns="$(conn_count)"

# ga-3v2zt00 (gate round 3): conn_count prints nothing ONLY when the live Dolt port is unknown (the lsof pipeline itself always
# prints a number). A tick that samples nothing and logs nothing looks exactly like a healthy one, so say it, once per tick.
[ -n "$_conns" ] || log "NO READING: the live Dolt port is unknown (no server process, no port file, no pin) -- connection count NOT sampled this tick (latency reading: ${_lat:-none})"

[ -n "$_lat" ] && record_reading "$LATENCY_WINDOW_FILE" "$_lat"
# ga-3v2zt00: an unreadable connection count (port unknown) is NOT recorded -- a blank/0 in the window would pull the median toward "healthy".
[ -n "$_conns" ] && record_reading "$CONN_WINDOW_FILE" "$_conns"

_med_lat="$(median_of "$LATENCY_WINDOW_FILE")"
_med_conn="$(median_of "$CONN_WINDOW_FILE")"
_n_lat="$(sample_count "$LATENCY_WINDOW_FILE")"
_n_conn="$(sample_count "$CONN_WINDOW_FILE")"

_degraded=0
_reason=""
if [ -n "$_med_lat" ] && [ "$_n_lat" -ge "$LATENCY_ALARM_MIN_SAMPLES" ] \
    && gt_threshold "$_med_lat" "$LATENCY_ALARM_MS"; then
  _degraded=1
  _reason="median latency ${_med_lat}ms > ${LATENCY_ALARM_MS}ms (n=${_n_lat})"
fi
if [ -n "$_med_conn" ] && [ "$_n_conn" -ge "$LATENCY_ALARM_MIN_SAMPLES" ] \
    && gt_threshold "$_med_conn" "$CONN_ALARM_COUNT"; then
  _degraded=1
  _reason="${_reason:+$_reason; }median conns ${_med_conn} > ${CONN_ALARM_COUNT} (n=${_n_conn})"
fi

if [ "$_degraded" = "1" ]; then
  if [ ! -f "$ALARM_ACTIVE_FILE" ]; then
    log "ALARM (pre-collapse, ga-7j5vf knee=9-15 bd-concurrent): ${_reason} — this tick lat=${_lat:-?}ms conns=${_conns:-?}"
    if [ "$LATENCY_ALARM_ENABLED" = "1" ]; then
      command -v notify >/dev/null 2>&1 && \
        notify -p 3 -t 'Dolt degradando' "${_reason} (agora: lat=${_lat:-?}ms conns=${_conns:-?}) — pre-colapso, so aviso, dolt-hang-watchdog cuida de hang confirmado" >/dev/null 2>&1 || true
    fi
    touch "$ALARM_ACTIVE_FILE" 2>/dev/null || true
  fi
else
  if [ -f "$ALARM_ACTIVE_FILE" ]; then
    log "Alarm CLEARED — median lat=${_med_lat:-?}ms conns=${_med_conn:-?}"
    if [ "$LATENCY_ALARM_ENABLED" = "1" ]; then
      command -v notify >/dev/null 2>&1 && \
        notify -p 2 -t 'Dolt normalizou' "latencia/conexoes voltaram abaixo do limiar (lat=${_med_lat:-?}ms conns=${_med_conn:-?})" >/dev/null 2>&1 || true
    fi
    rm -f "$ALARM_ACTIVE_FILE" 2>/dev/null || true
  fi
fi

exit 0

fi  # DOLT_LATENCY_ALARM_SOURCE_ONLY guard
