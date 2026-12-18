#!/bin/bash
# supervisor-restart-watchdog.sh (ga-b0gltl) — detection-only durable restart
# counter for com.gascity.supervisor.
#
# The supervisor dies periodically (OS_REASON_CODESIGNING historically
# suspected, but exit-code evidence at write time did not confirm it as the
# live cause) and launchd's KeepAlive silently respawns it — so the crash
# never surfaces as a visible failure, only as a dispatch gap nobody can see.
# Today there is no durable answer to "how many times did it die, and why."
#
# This script takes ONE sample per invocation (`launchctl print`), diffs the
# `runs` counter against the previous sample, and appends one JSONL record to
# .gc/logs/supervisor-restart-watchdog.jsonl. The COUNTER half never restarts,
# reconfigures, or otherwise touches the supervisor — see ga-b0gltl for why
# that was out of scope until the counter told us the real frequency.
#
# The ONE exception is the fd guard (ga-xuo89c): the engine's config watcher
# leaks its whole watch set on every reload (ga-0ox5tq, fsnotify v1.9.0), the
# supervisor hit the 61,440 per-process ceiling on 13/10 ~8.5h after boot and
# the city went ~1h30 without viable sessions. Until the engine window ships
# the real fix, every sample also counts the supervisor's open fds:
#   fds <= 30,000 .......... nothing (the number is only recorded)
#   30,000 < fds <= 40,000 . recorded + a log line, NO action
#   fds > 40,000 ........... `launchctl kickstart -k` on the supervisor, a
#                            `notify -p 4`, and no second restart within 30 min
# A count that could not be read (no pid, lsof failed/timed out/unparsable) is
# `fds:null` with the reason in `fds_state` and NEVER restarts anything — an
# unread number is not a big number. The 30-min cooldown lives in its own file
# (supervisor-fds-guard.json) because the sample state below is rewritten
# wholesale every cycle. Thresholds/timeouts are env-overridable (SRW_*) for
# the selftest only; launchd runs the defaults.
#
# What the kickstart did is three-state too, and the ledger only credits the
# guard with a restart it KNOWS happened: `launchctl kickstart` answering 0 is
# "done", answering non-zero is "nothing was killed" (guard_action=restart_failed),
# and not answering at all (timeout, or killed by a signal) is "launchd may have
# killed the job anyway" (restart_unknown unless the pid changes). The cooldown is
# stamped BEFORE the kick (with runs_at_restart=null); runs_at_restart is only
# filled in AFTER the kick is known to have landed, and `guard_stamp` says which
# way it went:
#   none ........ no kickstart was attempted this cycle
#   attributed .. the kick landed and the state file credits it to the guard
#                 (the next window's delta_guard_restart will be 1)
#   unattributed  a kickstart was attempted and is NOT credited to the guard:
#                 it failed (nothing to credit), its outcome is unknown, or the
#                 credit could not be written. In the last two cases a restart
#                 that really happened is counted as a death in the next window —
#                 the guard_action in the same record says which case it was.
#
# The SECOND exception is the liveness guard (ga-o7l5t36, P0). On 17/12 the
# supervisor took a SIGTERM at 03:53:25 and exited 0; its plist says
# KeepAlive={SuccessfulExit:false,Crashed:true}, so launchd treated the clean exit
# as "wanted" and never relaunched it. This watchdog sampled it every 15 min for
# 4h40 and wrote `pid:null, fds_state:no_pid, guard_action:unreadable` — "could
# not count fds, no action" — while every crew pane was dead and nothing was
# dispatched, until a human noticed on the phone. A job that is LOADED but has NO
# pid is not "unreadable", it is DOWN, and that is a third state apart from alive
# and from "launchctl told me nothing" (print empty/timed out: loaded-or-not is
# unknown and nothing is done):
#   alive (pid) ........ a leftover down-state is cleared (event: recovered)
#   down < 45 s ........ only stamped (launchd may be spawning it right now)
#   down >= 45 s ....... `launchctl kickstart gui/<uid>/com.gascity.supervisor`
#                        (no -k: there is no process to kill), wait up to 60 s
#                        for a pid, `notify -p 4` (relaunched) or `-p 5` (did not
#                        take). Next attempt only after a 120 s cooldown.
#   .gc/supervisor-hold  a deliberate stop: no relaunch while the file is < 2 h
#                        old (`touch .gc/supervisor-hold` before stopping it on
#                        purpose; a hold older than that expires, because a
#                        forgotten hold would repeat this incident). A hold whose
#                        mtime is AHEAD of the clock has no readable age: no
#                        relaunch and a p5 page, like any hold that cannot be
#                        read (ga-6i3poju).
# The plist asks launchd for a run every 60 s (StartInterval) so a SIGTERM is
# relaunched in about 2 min, inside the 3 min the bead asks for — once THAT plist
# is the loaded one: a job still loaded from the old copy keeps ticking every 900 s
# (relaunch 15-30 min after the exit) until it is bootout/bootstrapped
# (docs/runbooks/supervisor-restart-watchdog.md, Deploy). The expensive half (lsof, the
# runs counter, the ledger below) is gated to one sample per 14 min
# (SRW_SAMPLE_EVERY), so the ledger and the lsof cost stay as they were. The gate
# claims its slot in the state file BEFORE that half runs: when the state cannot be
# written there is NO sample (a WARN and a p4 page instead), not one per 60 s tick
# (ga-6i3poju). Liveness
# events go to their own ledger, .gc/logs/supervisor-liveness.jsonl, because the
# death-count query below assumes every line of the sample ledger has a
# delta_since_last. The sample also audits the KEEPALIVE of the LOADED job
# (`launchctl print` shows `successful exit => 0` while the conditional policy
# is in force) and of the plist file, and nags once a day while the loaded one
# is still conditional: with it, launchd itself never relaunches a clean exit.
# Every notification goes through ONE function (_srw_deliver), and a page, nag or alarm
# that did not go out (notify missing from PATH, failed, timed out) is never recorded as
# told: the next run that has it to say tries again (the KeepAlive nag: the next sample,
# 14 min later). The "relaunched" and "is back" notices are the exception by design: the
# outage record is gone by then, so a failed one is not retried (the WARN and the ledger
# line say so).
#
# Answering "how many times did it DIE in the last 24h and why" is then a jq
# query against the ledger (delta_guard_restart = restarts the fd guard itself
# caused, so they are not counted as deaths):
#   jq -s --arg since "$(date -u -v-1d +%Y-%m-%dT%H:%M:%SZ)" \
#     '[.[] | select(.ts >= $since)] | {deaths: (map(.delta_since_last - (.delta_guard_restart // 0)) | add), samples: length}' \
#     .gc/logs/supervisor-restart-watchdog.jsonl
set -uo pipefail

CITY="${GC_CITY_PATH:-/Users/athos/gt/.gascity-gastown-hq}"
STATE_DIR="$CITY/.gc/state"
STATE_FILE="$STATE_DIR/supervisor-restart-watchdog.json"
LEDGER_DIR="$CITY/.gc/logs"
LEDGER_FILE="$LEDGER_DIR/supervisor-restart-watchdog.jsonl"
SUPERVISOR_LOG="${GC_SUPERVISOR_LOG:-/Users/athos/.gc/supervisor.log}"
SUPERVISOR_LABEL="com.gascity.supervisor"
UID_NUM="$(id -u)"

mkdir -p "$STATE_DIR" "$LEDGER_DIR"

log() { printf '[supervisor-restart-watchdog] %s\n' "$*"; }

# ---- fd guard configuration (ga-xuo89c) ----
# A non-numeric override falls back to the default instead of becoming a
# threshold the arithmetic below would choke on (or, worse, read as 0).
_srw_num() { case "$1" in ''|*[!0-9]*) printf '%s' "$2" ;; *) printf '%s' "$1" ;; esac; }
# Same for a duration given to `sleep`, which also takes a fraction (0.5): digits
# with at most one dot, and at least one digit. Anything else is the default —
# a `sleep` that fails would turn the restart wait below into a busy loop.
_srw_dec() { case "$1" in ''|*[!0-9.]*|*.*.*|.) printf '%s' "$2" ;; *) printf '%s' "$1" ;; esac; }
FDS_WARN="$(_srw_num "${SRW_FDS_WARN:-}" 30000)"
FDS_RESTART="$(_srw_num "${SRW_FDS_RESTART:-}" 40000)"
FDS_COOLDOWN_SEC="$(_srw_num "${SRW_FDS_COOLDOWN_SEC:-}" 1800)"
# lsof on a leaking supervisor has to walk tens of thousands of fds, so the
# bound is generous; launchd never overlaps two runs of the same job and the
# instance lock below covers the manual case.
SRW_LSOF_TIMEOUT="$(_srw_num "${SRW_LSOF_TIMEOUT:-}" 120)"
SRW_RESTART_WAIT="$(_srw_num "${SRW_RESTART_WAIT:-}" 60)"
SRW_RESTART_POLL="$(_srw_dec "${SRW_RESTART_POLL:-}" 2)"
SRW_TMUX_SOCKET="${SRW_TMUX_SOCKET:-gascity}"
GUARD_STATE_FILE="$STATE_DIR/supervisor-fds-guard.json"

# ---- liveness guard configuration (ga-o7l5t36) ----
# All overridable for the selftest only; launchd runs the defaults.
LV_DOWN_AFTER="$(_srw_num "${SRW_DOWN_AFTER:-}" 45)"          # s a job may stay pid-less before it is relaunched
LV_KICK_COOLDOWN="$(_srw_num "${SRW_KICK_COOLDOWN:-}" 120)"   # s between two relaunch attempts
LV_HOLD_MAX="$(_srw_num "${SRW_HOLD_MAX:-}" 7200)"            # s a deliberate-stop hold stays valid
LV_NOTIFY_EVERY="$(_srw_num "${SRW_NOTIFY_EVERY:-}" 1800)"    # s between notifications once 3 attempts were made
SAMPLE_EVERY="$(_srw_num "${SRW_SAMPLE_EVERY:-}" 840)"        # s between full samples (lsof + counter + ledger); 0 = every run
KA_ALARM_EVERY="$(_srw_num "${SRW_KA_ALARM_EVERY:-}" 86400)"  # s between KeepAlive nags
HOLD_FILE="${SRW_HOLD_FILE:-$CITY/.gc/supervisor-hold}"
SUPERVISOR_PLIST="${SRW_SUPERVISOR_PLIST:-$HOME/Library/LaunchAgents/${SUPERVISOR_LABEL}.plist}"
LV_STATE_FILE="$STATE_DIR/supervisor-liveness.json"
LV_LEDGER_FILE="$LEDGER_DIR/supervisor-liveness.jsonl"
KA_STATE_FILE="$STATE_DIR/supervisor-keepalive-alarm.json"

# ---- single-instance lock ----
# Ported (liveness-only reclaim logic kept verbatim in spirit) from
# pilot-missing-route-watchdog.sh's _acquire_pmrw_lock, written for ga-y0g5x:
# 4 simultaneous instances of an earlier watchdog (StartInterval shorter than
# its own run duration, no lock) stacked concurrent Dolt queries and threw
# `bd` i/o-timeouts city-wide. The fix there — and the rule copied here — is
# that a live holder is NEVER reclaimed regardless of heartbeat age (an
# age-OR-dead check previously let a live-but-slow holder's lock get stolen);
# only a holder whose PID is provably dead is reclaimed, via a single-winner
# atomic sentinel so no two backed-off runs can both "win" the reclaim.
SRW_LOCK_ENABLED="${SRW_LOCK_ENABLED:-1}"
SRW_LOCK_DIR="${TMPDIR:-/tmp}/supervisor-restart-watchdog.lock.d"
SRW_LOCK_HB="$SRW_LOCK_DIR/heartbeat"
SRW_LOCK_REAP_TTL="${SRW_LOCK_REAP_TTL:-10}"
SRW_LOCK_TOKEN="${SRW_LOCK_TOKEN:-$$:${RANDOM}${RANDOM}}"

_srw_lock_path_age() {
  local _p="$1" _mt _now
  _now=$(date +%s)
  _mt=$(stat -f %m "$_p" 2>/dev/null || stat -c %Y "$_p" 2>/dev/null || echo "")
  [ -z "$_mt" ] && { echo 999999999; return; }
  echo $(( _now - _mt ))
}

# Empty/non-numeric token → treat as ALIVE (never fast-reclaim); PID reuse
# only falls back to the (still-bounded) mtime/reaping path below, never a
# wrong reclaim of a genuinely live holder.
_srw_lock_holder_dead() {
  local _pid
  _pid=$(head -n1 "$SRW_LOCK_HB" 2>/dev/null | cut -d: -f1 || true)
  case "$_pid" in
    ''|*[!0-9]*) return 1 ;;
  esac
  kill -0 "$_pid" 2>/dev/null && return 1
  return 0
}

_srw_lock_write_hb() { printf '%s\n' "$SRW_LOCK_TOKEN" > "$SRW_LOCK_HB" 2>/dev/null || true; }

# Remove the lock dir only if WE still own it (token match) — never clobber a
# peer that recovered our lock after we were (wrongly) judged stale.
_release_srw_lock() {
  local _own
  _own=$(head -n1 "$SRW_LOCK_HB" 2>/dev/null || true)
  [ "$_own" = "$SRW_LOCK_TOKEN" ] && rm -rf "$SRW_LOCK_DIR" 2>/dev/null
  return 0
}

# Returns 0 if we own the lock, 1 if a LIVE run holds it (caller backs off).
_acquire_srw_lock() {
  if mkdir "$SRW_LOCK_DIR" 2>/dev/null; then
    _srw_lock_write_hb
    if [ ! -s "$SRW_LOCK_HB" ]; then
      rm -rf "$SRW_LOCK_DIR" 2>/dev/null || true
      return 1
    fi
    return 0
  fi
  # Liveness ALONE gates reclaim — age is never a gating input (ga-y0g5x
  # GATE-FEEDBACK correction: age-OR-dead let an old-but-alive holder get its
  # lock stolen).
  if ! _srw_lock_holder_dead; then
    return 1
  fi
  # An absent/empty heartbeat on an existing dir is a holder caught in the µs
  # window between its mkdir and its hb write — treat as LIVE and back off.
  if [ ! -s "$SRW_LOCK_HB" ]; then
    return 1
  fi
  # Single-winner stale reclaim: gate the recovery on ONE atomic sentinel at a
  # FIXED path, and take the stale dir over IN PLACE (heartbeat overwritten,
  # dir never removed) so no entry-mkdir gap is ever exposed to a racing
  # acquirer.
  local _reaping="${SRW_LOCK_DIR}.reaping"
  if ! mkdir "$_reaping" 2>/dev/null; then
    if [ "$(_srw_lock_path_age "$_reaping")" -ge "$SRW_LOCK_REAP_TTL" ]; then
      local _dead="${_reaping}.dead.${SRW_LOCK_TOKEN}"
      if mv "$_reaping" "$_dead" 2>/dev/null; then
        rm -rf "$_dead" 2>/dev/null || true
      fi
    fi
    if ! mkdir "$_reaping" 2>/dev/null; then
      return 1
    fi
  fi
  if ! _srw_lock_holder_dead; then
    rmdir "$_reaping" 2>/dev/null || true
    return 1
  fi
  _srw_lock_write_hb
  if [ ! -s "$SRW_LOCK_HB" ]; then
    rmdir "$_reaping" 2>/dev/null || true
    return 1
  fi
  rmdir "$_reaping" 2>/dev/null || true
  log "Recovered STALE/DEAD lock — taking over (ga-y0g5x pattern)."
  return 0
}

if [ "$SRW_LOCK_ENABLED" = "1" ]; then
  if _acquire_srw_lock; then
    trap '_release_srw_lock' EXIT
  else
    log "Another instance holds the lock — backing off (single-instance guard, ga-y0g5x)."
    exit 0
  fi
fi

# ---- sample ----
SAMPLE_TS="$(date -u +%Y-%m-%dT%H:%M:%SZ)"
PRINT_OUT="$(timeout 10 launchctl print "gui/${UID_NUM}/${SUPERVISOR_LABEL}" 2>/dev/null)"
if [ -z "$PRINT_OUT" ]; then
  log "launchctl print returned nothing for ${SUPERVISOR_LABEL} (not loaded, or timed out) — skipping sample."
  exit 0
fi

RUNS="$(printf '%s\n' "$PRINT_OUT" | grep -E '^[[:space:]]*runs = ' | head -1 | grep -oE '[0-9]+')"
EXIT_CODE="$(printf '%s\n' "$PRINT_OUT" | grep -E '^[[:space:]]*last exit code = ' | head -1 | grep -oE -- '-?[0-9]+')"

if [ -z "$RUNS" ]; then
  log "could not parse 'runs =' from launchctl print output — skipping sample."
  exit 0
fi
EXIT_CODE_JSON="${EXIT_CODE:-null}"

# The job's pid is the first top-level `pid = N` line. Absent while the job is
# between runs (just died, launchd has not respawned it yet) — the fd guard
# below reads that as "no pid", not as "0 fds".
SUP_PID="$(printf '%s\n' "$PRINT_OUT" | grep -E '^[[:space:]]*pid = [0-9]+[[:space:]]*$' | head -1 | grep -oE '[0-9]+')"
# SRW_NOW_EPOCH: the selftest's clock (it walks minute by minute without sleeping); launchd never sets it.
NOW_EPOCH="$(_srw_num "${SRW_NOW_EPOCH:-}" "$(date +%s)")"

# ---- liveness guard (ga-o7l5t36) ----
# Three states, never two: ALIVE (a pid), DOWN (the job is loaded and has no pid),
# and UNKNOWN (print came back empty — handled above: nothing is done). Only DOWN
# relaunches. See the header for why a clean exit 0 leaves the job in DOWN.

# Prints the file's mtime as an integer epoch, or nothing when it cannot be read
# (BSD `stat -f %m`, then GNU `stat -c %Y`; each answer must be all digits).
_srw_mtime() {
  local _m
  _m="$(stat -f %m "$1" 2>/dev/null)"
  case "$_m" in ''|*[!0-9]*) _m="$(stat -c %Y "$1" 2>/dev/null)" ;; esac
  case "$_m" in ''|*[!0-9]*) return 1 ;; esac
  printf '%s' "$_m"
}

# none | active | expired | unreadable.  A hold that exists but whose age cannot
# be read — its mtime does not read, or reads AHEAD of the clock — counts as
# "unreadable" and does NOT relaunch: someone asked for a stop on purpose, and
# guessing wrong would bring a supervisor back over their head. The caller pages
# for it (hold_unreadable), which is what a future-dated hold used to lack: read as
# "active", it held in silence and never expired until the clock caught up
# (ga-6i3poju: the clock stepped back after the touch, or a `touch -d` into the future).
_srw_hold_state() {
  local _mt
  # vazio → no file = no hold; falhou/ilegível → the file exists but its mtime does not read, or reads ahead of the clock = "unreadable" (inert: no relaunch, alarm)
  [ -e "$HOLD_FILE" ] || { printf 'none'; return 0; }
  _mt="$(_srw_mtime "$HOLD_FILE")" || { printf 'unreadable'; return 0; }
  # same rule as every other stamp in this file (the liveness record, the sample gate, the alarm stamps): one ahead of the clock is not an age
  [ "$_mt" -le "$NOW_EPOCH" ] || { printf 'unreadable'; return 0; }
  if [ $(( NOW_EPOCH - _mt )) -lt "$LV_HOLD_MAX" ]; then printf 'active'; else printf 'expired'; fi
}

# The liveness state file: {down_since_epoch, last_kick_epoch, kicks, last_notify_epoch}.
LV_KIND="absent"; LV_SINCE=""; LV_LAST_KICK=""; LV_KICKS=0; LV_LAST_NOTIFY=""
_srw_lv_state_read() {
  local _s _k _n _c
  LV_SINCE=""; LV_LAST_KICK=""; LV_KICKS=0; LV_LAST_NOTIFY=""
  # vazio → no file = this outage was not seen before: stamp it and wait the grace; falhou/ilegível → "unreadable": kept aside, re-stamped as seen NOW (one more grace), never a relaunch on a guess
  [ -e "$LV_STATE_FILE" ] || { LV_KIND="absent"; return 0; }
  _s="$(jq -r '.down_since_epoch // empty' "$LV_STATE_FILE" 2>/dev/null)"
  case "$_s" in ''|*[!0-9]*) LV_KIND="unreadable"; return 0 ;; esac
  # a stamp in the future cannot be a past one (the clock stepped back, or a garbage value). That holds for the last kick and the
  # last page too: read as a negative age they would look "recent" and keep the relaunch cooldown and the page throttle shut until the clock caught up
  [ "$_s" -le "$NOW_EPOCH" ] || { LV_KIND="unreadable"; return 0; }
  _k="$(jq -r '.last_kick_epoch // empty' "$LV_STATE_FILE" 2>/dev/null)"
  case "$_k" in *[!0-9]*) LV_KIND="unreadable"; return 0 ;; esac
  [ -z "$_k" ] || [ "$_k" -le "$NOW_EPOCH" ] || { LV_KIND="unreadable"; return 0; }
  _c="$(jq -r '.kicks // 0' "$LV_STATE_FILE" 2>/dev/null)"
  case "$_c" in ''|*[!0-9]*) LV_KIND="unreadable"; return 0 ;; esac
  _n="$(jq -r '.last_notify_epoch // empty' "$LV_STATE_FILE" 2>/dev/null)"
  case "$_n" in *[!0-9]*) LV_KIND="unreadable"; return 0 ;; esac
  [ -z "$_n" ] || [ "$_n" -le "$NOW_EPOCH" ] || { LV_KIND="unreadable"; return 0; }
  LV_SINCE="$_s"; LV_LAST_KICK="$_k"; LV_KICKS="$_c"; LV_LAST_NOTIFY="$_n"; LV_KIND="ok"
}

# _srw_lv_state_write <since> <last_kick|""> <kicks> <last_notify|"">  (temp+mv; rc != 0 = it did NOT land)
_srw_lv_state_write() {
  local _tmp
  _tmp="$(mktemp "${LV_STATE_FILE}.XXXXXX" 2>/dev/null)" || return 1
  if jq -n --argjson s "$1" --arg k "$2" --argjson c "$3" --arg n "$4" \
       '{down_since_epoch:$s, last_kick_epoch:(if $k == "" then null else ($k|tonumber) end), kicks:$c, last_notify_epoch:(if $n == "" then null else ($n|tonumber) end)}' > "$_tmp" 2>/dev/null \
     && [ -s "$_tmp" ] && mv "$_tmp" "$LV_STATE_FILE" 2>/dev/null; then
    return 0
  fi
  rm -f "$_tmp" 2>/dev/null
  return 1
}

# One line per liveness event (never per healthy sample). Every field is an integer,
# null, or a word from the fixed vocabulary — nothing needs JSON escaping.
_srw_lv_event() {  # <action> <down_secs|null> <kicks> <kick_rc|null> <new_pid|null> <hold>
  printf '{"ts":"%s","epoch":%s,"action":"%s","down_secs":%s,"kicks":%s,"kick_rc":%s,"new_pid":%s,"hold":"%s","last_exit_code":%s}\n' \
    "$SAMPLE_TS" "$NOW_EPOCH" "$1" "$2" "$3" "$4" "$5" "$6" "$EXIT_CODE_JSON" >> "$LV_LEDGER_FILE" 2>/dev/null || log "WARN: could not append to ${LV_LEDGER_FILE}"
}

# Polls for a pid until SRW_RESTART_WAIT is spent. Prints the pid, or nothing.
_srw_wait_pid() {
  local _deadline _p
  _deadline=$(( SECONDS + SRW_RESTART_WAIT ))
  while :; do
    # vazio → no pid line yet = not up, keep waiting; falhou/ilegível → same, bounded by the deadline
    _p="$(timeout 10 launchctl print "gui/${UID_NUM}/${SUPERVISOR_LABEL}" 2>/dev/null \
          | grep -E '^[[:space:]]*pid = [0-9]+[[:space:]]*$' | head -1 | grep -oE '[0-9]+')"
    if [ -n "$_p" ]; then printf '%s' "$_p"; return 0; fi
    [ "$SECONDS" -lt "$_deadline" ] || return 0
    sleep "$SRW_RESTART_POLL"
  done
}

# The ONE definition of "the page went out" (gate round 2: the KeepAlive nag had a copy of its own, and stamped
# regardless). rc 0 <=> `notify` is on PATH AND exited 0 within 20 s. rc 1 = it did not go out (not on PATH, failed,
# or timed out) and a WARN says which. Whoever keeps a record of "told" (a stamp file, last_notify_epoch) writes it
# only on rc 0: a record for a message nobody got silences the next, working attempt for the whole throttle window.
# Nothing else in this file may call notify: E10 of supervisor-liveness-edges.selftest.sh fails when something does.
_srw_deliver() {  # <title> <priority> <message>
  # vazio → n/a (a notify that prints nothing is still a notify: only its exit status counts); falhou/ausente → rc 1 and a WARN, never counted as sent
  if ! command -v notify >/dev/null 2>&1; then
    log "WARN: notify is not on PATH — not sent, and not counted as sent"
    return 1
  fi
  if ! timeout 20 notify -t "$1" -p "$2" "$3" >/dev/null 2>&1; then
    log "WARN: notify failed or timed out — not counted as sent"
    return 1
  fi
  return 0
}

# Notification policy. Default: the first 3 attempts of an outage always speak, then one reminder per
# LV_NOTIFY_EVERY (LV_LAST_NOTIFY lives in the liveness state file). "force": always speaks (the outage
# ended, whatever was said before). Any other 3rd word is a "cannot act" alarm keyed by that name — it has
# no state file to remember itself in (that file may be the very thing that is broken), so it is
# throttled by the mtime of a stamp file in a PRIVATE directory under TMPDIR (_srw_stamp_dir): one alarm per
# LV_NOTIFY_EVERY instead of one a minute. Without a directory we can trust it speaks every time (ga-tbrbnax).
# Sets LV_LAST_NOTIFY (and the alarm's stamp) only when _srw_deliver says the page really went out: a notify that
# is missing, failed or timed out did not speak, and counting it as sent would silence the next, working attempt
# for LV_NOTIFY_EVERY. The optional 4th word is the notification's title: the default fits the outage alarms, and the
# sample-state alarm (ga-6i3poju) is about a supervisor that may be alive, so it says "Supervisor watchdog".

# The private directory for the "cannot act" stamps. ga-tbrbnax: the stamp used to be a file at a predictable path
# in TMPDIR (/tmp when TMPDIR is unset) written with ': >', which follows a symlink someone planted there and
# truncates whatever it points to. Prints the directory and returns 0 only when it is a real directory (not a
# symlink) that WE own, forced to mode 700; any other case prints nothing and returns 1, and the caller then speaks
# without a stamp (a repeated alarm beats a silent one). mkdir does not follow a symlink at the last component, so
# a link planted between the check and the mkdir makes the mkdir fail instead of redirecting it.
# ga-l33khzq: the name carries the uid, so two accounts sharing /tmp (TMPDIR unset) do not collide on one directory.
# It is still a predictable name: whoever creates it first as someone else makes it untrusted (alarm without stamp).
# Known and left as is: chmod follows a symlink swapped in after the -O check; in a sticky TMPDIR only this user or
# root can swap our directory out, and both can already chmod the target themselves.
_srw_stamp_dir() {
  local _d="${TMPDIR:-/tmp}/supervisor-liveness.stamps.${UID_NUM}.d"
  # vazio → no directory yet: make it, mode 700; falhou/ilegível → a symlink, someone else's, or unmakeable: no trusted directory, print nothing and return 1
  [ -L "$_d" ] && return 1
  [ -e "$_d" ] || mkdir -m 700 "$_d" 2>/dev/null || return 1
  [ -d "$_d" ] && [ ! -L "$_d" ] && [ -O "$_d" ] || return 1
  chmod 700 "$_d" 2>/dev/null || return 1
  printf '%s' "$_d"
}

_srw_lv_notify() {  # <priority> <message> [force | alarm-key] [title]
  local _mode="${3:-}" _title="${4:-Supervisor down}" _stamp="" _dir="" _m
  case "$_mode" in
    force) ;;
    '')
      if [ "$LV_KICKS" -gt 3 ] && [ -n "$LV_LAST_NOTIFY" ] && [ $(( NOW_EPOCH - LV_LAST_NOTIFY )) -lt "$LV_NOTIFY_EVERY" ]; then return 0; fi ;;
    *)
      # vazio → no trusted directory: _stamp stays empty, no throttle, speak; falhou/ilegível → same (a directory that is a symlink or not ours is not trusted)
      _dir="$(_srw_stamp_dir)" || _dir=""
      [ -z "$_dir" ] || _stamp="$_dir/${_mode}.stamp"
      if [ -n "$_stamp" ]; then
        # vazio → no stamp = never spoke, speak; falhou/ilegível → a stamp that is a symlink, an mtime that does not read, or one ahead of the clock, speaks too (a repeated alarm beats a silent one)
        if [ ! -L "$_stamp" ] && _m="$(_srw_mtime "$_stamp")" && [ "$_m" -le "$NOW_EPOCH" ] && [ $(( NOW_EPOCH - _m )) -lt "$LV_NOTIFY_EVERY" ]; then return 0; fi
      fi ;;
  esac
  # vazio → n/a (only _srw_deliver's exit status counts); falhou → nothing is stamped and LV_LAST_NOTIFY stays, so a later run that has this page to send tries again
  _srw_deliver "$_title" "$1" "$2" || return 0
  if [ -n "$_stamp" ]; then
    # Re-stamp: remove the name (the link itself, never its target) and create it again with noclobber, which opens
    # O_EXCL and so never follows a symlink. vazio → n/a; falhou → no stamp: only the throttle is lost, the alarm repeats.
    rm -f "$_stamp" 2>/dev/null
    ( set -C; : > "$_stamp" ) 2>/dev/null
  fi
  LV_LAST_NOTIFY="$NOW_EPOCH"
  return 0
}

LV_ACTION="none"
_srw_liveness() {
  local _hold _age _rc _sess_before _sess_after _newpid _landed _what _prio

  if [ -n "$SUP_PID" ]; then
    # ALIVE. A leftover outage record means it came back (launchd's KeepAlive, a human, or our kick landing late).
    if [ -e "$LV_STATE_FILE" ]; then
      _srw_lv_state_read
      # The record goes FIRST. The "is back" page below is never throttled (it ends the outage), so it may only go out
      # once the record that would make the next tick say it again is really gone; a record that cannot be removed
      # (state dir not writable) gets one alarm per LV_NOTIFY_EVERY, not a page a minute.
      # vazio → n/a; falhou/ilegível → the file is still there after rm: LV_ACTION=recovered_state_stuck, one keyed alarm, no event, no "is back"
      rm -f "$LV_STATE_FILE" 2>/dev/null
      if [ -e "$LV_STATE_FILE" ]; then
        LV_ACTION="recovered_state_stuck"
        log "supervisor is alive (pid ${SUP_PID}) but its outage record ${LV_STATE_FILE} cannot be removed"
        _srw_lv_notify 5 "supervisor is alive again (pid ${SUP_PID}) but its outage record (${LV_STATE_FILE}) cannot be removed — fix that directory, or this notice repeats." state-unremovable
        return 0
      fi
      if [ "$LV_KIND" = "ok" ]; then
        _age=$(( NOW_EPOCH - LV_SINCE ))
        LV_ACTION="recovered"
        _srw_lv_event recovered "$_age" "$LV_KICKS" null "$SUP_PID" none
        if [ "$LV_KICKS" -gt 0 ]; then
          _srw_lv_notify 3 "supervisor is back (pid ${SUP_PID}) after at least ${_age}s down; ${LV_KICKS} relaunch attempt(s)." force
        fi
      else
        LV_ACTION="recovered_state_unreadable"
        _srw_lv_event recovered_state_unreadable null 0 null "$SUP_PID" none
      fi
    fi
    return 0
  fi

  # DOWN: loaded, no pid.
  _srw_lv_state_read
  case "$LV_KIND" in
    absent|unreadable)
      [ "$LV_KIND" = "unreadable" ] && cp "$LV_STATE_FILE" "${LV_STATE_FILE}.unreadable.${NOW_EPOCH}" 2>/dev/null
      LV_SINCE="$NOW_EPOCH"; LV_LAST_KICK=""; LV_KICKS=0; LV_LAST_NOTIFY=""
      if _srw_lv_state_write "$LV_SINCE" "" 0 ""; then
        LV_ACTION="down_seen"; [ "$LV_KIND" = "unreadable" ] && LV_ACTION="down_state_unreadable"
        _srw_lv_event "$LV_ACTION" 0 0 null null none
        log "supervisor has no pid (last exit code ${EXIT_CODE_JSON}) — ${LV_ACTION}; relaunch after ${LV_DOWN_AFTER}s"
      else
        # Nothing to stamp the sighting in, so nothing will ever count the grace: it is NOT relaunched (below, an attempt that
        # cannot be rate-limited could loop every minute). A dead supervisor must not stay down in silence for that reason, so
        # this pages like the kick branch does for the same condition (same alarm key: one page per LV_NOTIFY_EVERY for both).
        LV_ACTION="state_unwritable"
        _srw_lv_event state_unwritable 0 0 null null none
        log "supervisor has no pid (last exit code ${EXIT_CODE_JSON}) and ${LV_STATE_FILE} cannot be written — NOT relaunching"
        _srw_lv_notify 5 "supervisor has no pid (last exit code ${EXIT_CODE_JSON}) and the liveness state (${LV_STATE_FILE}) cannot be written — NOT relaunching." state-unwritable
      fi
      return 0 ;;
  esac

  _age=$(( NOW_EPOCH - LV_SINCE ))
  if [ "$_age" -lt "$LV_DOWN_AFTER" ]; then
    LV_ACTION="down_wait"; _srw_lv_event down_wait "$_age" "$LV_KICKS" null null none
    return 0
  fi

  _hold="$(_srw_hold_state)"
  case "$_hold" in
    active)
      LV_ACTION="hold"; _srw_lv_event hold "$_age" "$LV_KICKS" null null active
      log "supervisor down ${_age}s but ${HOLD_FILE} is a live hold (< ${LV_HOLD_MAX}s old) — not relaunching"
      return 0 ;;
    unreadable)
      LV_ACTION="hold_unreadable"; _srw_lv_event hold_unreadable "$_age" "$LV_KICKS" null null unreadable
      _srw_lv_notify 5 "supervisor down at least ${_age}s and ${HOLD_FILE} exists but its age cannot be read (its mtime is unreadable or ahead of the clock) — NOT relaunching. Remove the file, or touch it again for a fresh hold." hold-unreadable
      return 0 ;;
  esac

  if [ -n "$LV_LAST_KICK" ] && [ $(( NOW_EPOCH - LV_LAST_KICK )) -lt "$LV_KICK_COOLDOWN" ]; then
    LV_ACTION="cooldown"; _srw_lv_event cooldown "$_age" "$LV_KICKS" null null "$_hold"
    return 0
  fi

  # Stamp BEFORE the kick: a run that dies or hangs after kickstart must already leave its cooldown.
  # No stamp, no relaunch — an attempt that cannot be rate-limited could loop every minute.
  LV_KICKS=$(( LV_KICKS + 1 ))
  if ! _srw_lv_state_write "$LV_SINCE" "$NOW_EPOCH" "$LV_KICKS" "$LV_LAST_NOTIFY"; then
    LV_ACTION="state_unwritable"; _srw_lv_event state_unwritable "$_age" "$LV_KICKS" null null "$_hold"
    _srw_lv_notify 5 "supervisor down at least ${_age}s but the liveness state (${LV_STATE_FILE}) cannot be written — NOT relaunching." state-unwritable
    return 0
  fi
  LV_LAST_KICK="$NOW_EPOCH"
  _sess_before="$(_srw_count_sessions)"
  log "supervisor down ${_age}s (last exit code ${EXIT_CODE_JSON}) — kickstart ${SUPERVISOR_LABEL}, attempt ${LV_KICKS}"
  # No -k: there is no process to kill, and -k would kill one launchd has just started.
  timeout 30 launchctl kickstart "gui/${UID_NUM}/${SUPERVISOR_LABEL}" >/dev/null 2>&1
  _rc=$?
  # Three answers (same rule as the fd guard): 0 = launchd took it; 1..128 except 124 = launchctl said no, nothing happened;
  # 124 or >128 = launchctl never answered, launchd may have acted anyway.
  if [ "$_rc" -eq 0 ]; then _landed=yes
  elif [ "$_rc" -eq 124 ] || [ "$_rc" -gt 128 ]; then _landed=unknown
  else _landed=no; fi
  if [ "$_landed" = "no" ]; then
    LV_ACTION="relaunch_failed"
    _srw_lv_event relaunch_failed "$_age" "$LV_KICKS" "$_rc" null "$_hold"
    _srw_lv_notify 5 "supervisor down at least ${_age}s and kickstart FAILED (exit ${_rc}, attempt ${LV_KICKS}). Next try in ${LV_KICK_COOLDOWN}s. Check launchd: launchctl print gui/${UID_NUM}/${SUPERVISOR_LABEL}"
    _srw_lv_state_write "$LV_SINCE" "$LV_LAST_KICK" "$LV_KICKS" "$LV_LAST_NOTIFY" >/dev/null 2>&1
    return 0
  fi
  _newpid="$(_srw_wait_pid)"
  _sess_after="$(_srw_count_sessions)"
  if [ -n "$_newpid" ]; then
    LV_ACTION="relaunched"; _prio=4
    _what="relaunched (kickstart, attempt ${LV_KICKS}): pid ${_newpid}"
  elif [ "$_landed" = "yes" ]; then
    LV_ACTION="relaunch_unconfirmed"; _prio=5
    _what="kickstart sent (attempt ${LV_KICKS}) but no pid within ${SRW_RESTART_WAIT}s"
  else
    LV_ACTION="relaunch_unknown"; _prio=5
    _what="kickstart never answered (exit ${_rc}, attempt ${LV_KICKS}) and no pid within ${SRW_RESTART_WAIT}s"
  fi
  [ "$_hold" = "expired" ] && _what="${_what} (a ${HOLD_FILE} hold had expired)"
  _srw_lv_event "$LV_ACTION" "$_age" "$LV_KICKS" "$_rc" "${_newpid:-null}" "$_hold"
  _srw_lv_notify "$_prio" "supervisor was DOWN at least ${_age}s (no pid, last exit code ${EXIT_CODE_JSON}; launchd KeepAlive did not relaunch it): ${_what}. tmux sessions ${_sess_before} -> ${_sess_after}." "$([ "$LV_ACTION" = "relaunched" ] && echo force)"
  if [ "$LV_ACTION" = "relaunched" ]; then
    # Back up: the outage is over, and the relaunched notice goes out unthrottled (force). If that notify did not go out (missing, failed or
    # timed out), only the WARN from _srw_deliver and the ledger line say so: it is not retried (the supervisor is up; the alarms that matter —
    # "did not take" — are retried by the cooldown). A leftover record would make the next run announce "recovered" again.
    rm -f "$LV_STATE_FILE" 2>/dev/null
  else
    _srw_lv_state_write "$LV_SINCE" "$LV_LAST_KICK" "$LV_KICKS" "$LV_LAST_NOTIFY" >/dev/null 2>&1
  fi
  return 0
}

# ---- previous state ----
# HAVE_PREV_LOG_OFFSET is tracked separately from PREV_LOG_OFFSET's value —
# "no state file yet" and "prior offset was legitimately 0 (log started
# empty)" must not collapse onto the same "0", the same way PREV_RUNS above
# uses an empty-string sentinel rather than defaulting to "0" for a fresh
# counter. Collapsing them would silently skip reason-matching on the second
# sample of the watchdog's life whenever the log happened to start empty.
PREV_RUNS=""
PREV_LOG_OFFSET=0
HAVE_PREV_LOG_OFFSET=false
if [ -f "$STATE_FILE" ]; then
  PREV_RUNS="$(jq -r '.runs // empty' "$STATE_FILE" 2>/dev/null)"
  _raw_prev_offset="$(jq -r '.log_offset // empty' "$STATE_FILE" 2>/dev/null)"
  case "$_raw_prev_offset" in
    ''|*[!0-9]*) ;;
    *) PREV_LOG_OFFSET="$_raw_prev_offset"; HAVE_PREV_LOG_OFFSET=true ;;
  esac
fi

DELTA=0
COUNTER_RESET=false
if [ -n "$PREV_RUNS" ]; then
  if [ "$RUNS" -ge "$PREV_RUNS" ]; then
    DELTA=$(( RUNS - PREV_RUNS ))
  else
    # `runs` went backwards: the job was unloaded/reloaded (or the machine
    # rebooted) since the last sample, resetting launchd's own counter. Not a
    # restart count we can attribute — record it, don't fabricate a delta.
    COUNTER_RESET=true
  fi
fi

# ---- reason detection (only meaningful when DELTA>0) ----
# Exit code is read straight off this sample. For a textual reason, grep only
# the supervisor.log bytes appended SINCE the previous sample's byte offset —
# bounded, not a rescan of a 100MB+ file — for the OS_REASON_*/codesign
# signature this bug was originally filed against. Store a match COUNT, not
# the raw matched lines: keeps the ledger schema simple and avoids needing to
# JSON-escape arbitrary log content.
REASON_EXIT_NONZERO=false
if [ "$EXIT_CODE_JSON" != "null" ] && [ "$EXIT_CODE_JSON" != "0" ]; then
  REASON_EXIT_NONZERO=true
fi

# LOG_CHECKED distinguishes "grepped the log window, found 0 matches" from
# "never attempted the grep this sample" (log file missing/rotated, no valid
# prior offset yet, or no restart to explain) — both would otherwise report
# reason_log_matches=0, making "confirmed never codesign" indistinguishable
# from "we have no idea, the check never ran" over the 7-day observation
# window this bead's acceptance criteria depends on.
LOG_SIZE=0
CODESIGN_MATCHES=0
LOG_CHECKED=false
if [ -f "$SUPERVISOR_LOG" ]; then
  LOG_SIZE="$(stat -f %z "$SUPERVISOR_LOG" 2>/dev/null || stat -c %s "$SUPERVISOR_LOG" 2>/dev/null || echo 0)"
  if [ "$DELTA" -gt 0 ] && [ "$HAVE_PREV_LOG_OFFSET" = "true" ] && [ "$LOG_SIZE" -ge "$PREV_LOG_OFFSET" ]; then
    CODESIGN_MATCHES="$(tail -c "+$((PREV_LOG_OFFSET + 1))" "$SUPERVISOR_LOG" 2>/dev/null | grep -Eic 'OS_REASON|codesign' || true)"
    case "$CODESIGN_MATCHES" in ''|*[!0-9]*) CODESIGN_MATCHES=0 ;; esac
    LOG_CHECKED=true
  fi
fi

# ---- fd guard (ga-xuo89c) ----
# Three states for the fd count, never two: a number (ok), "could not read it"
# (no_pid / lsof_timeout / lsof_failed / lsof_unparsable — FDS stays empty), and
# nothing in between. Only a number above the threshold can restart anything.

# Counts the supervisor's open FILE DESCRIPTORS (lsof rows whose FD column is
# a number plus an optional access-mode/lock suffix: 12r, 7u, 7uW, 255 — not
# cwd/txt/mem, which never touch the descriptor table the 61,440 ceiling is
# about). Sets M_FDS (integer or "") and M_STATE.
_srw_measure_fds() {
  local _pid="$1" _tmp _rc _n
  M_FDS=""
  # vazio → no pid means "no_pid", fds stays empty; falhou/ilegível → same (never a 0)
  case "$_pid" in ''|*[!0-9]*) M_STATE="no_pid"; return 0 ;; esac
  _tmp="$(mktemp "${TMPDIR:-/tmp}/srw-lsof.XXXXXX" 2>/dev/null)" || { M_STATE="lsof_failed"; return 0; }
  # -n -P: no DNS / service-name lookups — with tens of thousands of sockets they are what makes lsof slow.
  # The output goes to a file and lsof's status is read on its own: a run that
  # timed out (124) leaves a PARTIAL table, and a partial table must never be counted.
  # vazio → no header / no numeric rows = "lsof_unparsable"; falhou/ilegível → timeout = "lsof_timeout", other rc = "lsof_failed"
  timeout "$SRW_LSOF_TIMEOUT" lsof -n -P -p "$_pid" > "$_tmp" 2>/dev/null
  _rc=$?
  case "$_rc" in
    124|137) M_STATE="lsof_timeout" ;;
    0|1)
      # rc 1 is lsof's "some warning"; the rows are still usable if the header and at least one fd are there.
      _n="$(awk 'NR == 1 { hdr = ($1 == "COMMAND"); next } $4 ~ /^[0-9]+[a-zA-Z]*$/ { n++ } END { if (hdr && n > 0) print n; else print "bad" }' "$_tmp" 2>/dev/null)"
      case "$_n" in
        ''|*[!0-9]*) M_STATE="lsof_unparsable" ;;
        *) M_FDS="$_n"; M_STATE="ok" ;;
      esac ;;
    *) M_STATE="lsof_failed" ;;
  esac
  rm -f "$_tmp" 2>/dev/null
  return 0
}

# Prints the number of tmux sessions on the city's socket, or "null" when tmux
# did not answer. Evidence only — no decision depends on it.
_srw_count_sessions() {
  local _out
  # vazio → rc 0 with no lines is 0 sessions; falhou/ilegível → non-zero rc (no server, timeout) is "null" (unknown, not 0)
  _out="$(timeout 10 tmux -L "$SRW_TMUX_SOCKET" list-sessions -F x 2>/dev/null)" || { printf 'null'; return 0; }
  printf '%s' "$(printf '%s\n' "$_out" | grep -c .)"
}

# Best effort: a notify that is missing, fails or hangs must not change what the guard did. Nothing here is
# recorded as "told" (the guard's own cooldown is stamped before the kick, whatever the page does), so the only
# trace of a page that did not go out is the WARN that _srw_deliver logs.
_srw_notify() {
  _srw_deliver "Supervisor fd guard" 4 "$1" || true
  return 0
}

# ---- cooldown state: its own file, not the sample state ----
# The sample state is rewritten wholesale (4 fields) at the end of every run;
# a cooldown kept there would be wiped one cycle after the restart.
GS_STATE_KIND="absent"      # absent | ok | unreadable
GS_LAST_EPOCH=""
GS_RUNS_AT_RESTART=""

_srw_guard_state_read() {
  local _e _r
  GS_LAST_EPOCH=""; GS_RUNS_AT_RESTART=""
  # vazio → no file = never restarted, the guard may act; falhou/ilegível → "unreadable", the guard does NOT act on it
  [ -e "$GUARD_STATE_FILE" ] || { GS_STATE_KIND="absent"; return 0; }
  _e="$(jq -r '.last_restart_epoch // empty' "$GUARD_STATE_FILE" 2>/dev/null)"
  case "$_e" in ''|*[!0-9]*) GS_STATE_KIND="unreadable"; return 0 ;; esac
  # A stamp further ahead than one cooldown window cannot be a real past restart
  # (clock stepped back, or a garbage value) — unreadable, so it is quarantined
  # and re-stamped instead of blocking the guard for the rest of that future.
  if [ "$_e" -gt $(( NOW_EPOCH + FDS_COOLDOWN_SEC )) ]; then GS_STATE_KIND="unreadable"; return 0; fi
  _r="$(jq -r '.runs_at_restart // empty' "$GUARD_STATE_FILE" 2>/dev/null)"
  case "$_r" in *[!0-9]*) _r="" ;; esac
  GS_LAST_EPOCH="$_e"; GS_RUNS_AT_RESTART="$_r"; GS_STATE_KIND="ok"
}

# _srw_guard_state_write <runs_at_restart|null> <pid|null> <fds|null> <inferred:true|false>
# Stamps NOW as the last restart. temp+mv: a reader sees the old file or the
# new one, never half of one. rc != 0 means the stamp did NOT land.
_srw_guard_state_write() {
  local _tmp
  _tmp="$(mktemp "${GUARD_STATE_FILE}.XXXXXX" 2>/dev/null)" || return 1
  if jq -n --argjson e "$NOW_EPOCH" --arg ts "$SAMPLE_TS" --argjson r "$1" --argjson p "$2" --argjson f "$3" --argjson i "$4" \
       '{last_restart_epoch:$e, last_restart_ts:$ts, runs_at_restart:$r, pid_before:$p, fds_before:$f, inferred:$i}' > "$_tmp" 2>/dev/null \
     && [ -s "$_tmp" ] && mv "$_tmp" "$GUARD_STATE_FILE" 2>/dev/null; then
    return 0
  fi
  rm -f "$_tmp" 2>/dev/null
  return 1
}

# Everything the ledger/notify say about the guard. Strings are from a fixed
# vocabulary and numbers are integers or the literal null — nothing needs
# JSON-escaping (same invariant as the record below).
FDS="";            FDS_STATE="no_pid"
GUARD_ACTION="none"; GUARD_STAMP="none"; KICK_RC=""
RESTART_NEW_PID="null"; FDS_AFTER="null"
SESSIONS_BEFORE="null"; SESSIONS_AFTER="null"
COOLDOWN_REMAINING="null"

_srw_guard_state_read

# Restarts the guard itself caused are in `runs` too (kickstart -k = +1), so
# they would be counted as deaths. The window (PREV_RUNS, RUNS] holds the
# guard's restart iff the runs value it stamped for that kick (the value BEFORE
# the +1) lies in [PREV_RUNS, RUNS). Stateless: nothing to clear afterwards —
# which is why the stamp must only ever hold a kick that LANDED: a stamp for a
# kick that did not happen would sit there, and the first real death after it
# would be credited to the guard and vanish from the death count. The stamp is
# therefore written after the kick is known (see _srw_fds_guard_restart), and
# stays null — "no restart to credit" — until then.
DELTA_GUARD=0
if [ "$GS_STATE_KIND" = "ok" ] && [ -n "$GS_RUNS_AT_RESTART" ] && [ -n "$PREV_RUNS" ] \
   && [ "$COUNTER_RESET" = "false" ] && [ "$DELTA" -gt 0 ] \
   && [ "$GS_RUNS_AT_RESTART" -ge "$PREV_RUNS" ] && [ "$GS_RUNS_AT_RESTART" -lt "$RUNS" ]; then
  DELTA_GUARD=1
fi

# Sets GUARD_ACTION (+ the evidence variables) for a count above FDS_RESTART.
_srw_fds_guard_restart() {
  local _age _landed _deadline _p
  case "$GS_STATE_KIND" in
    unreadable)
      # Keep the bad file for whoever looks, then re-stamp "restarted just now"
      # (inferred): the inert direction — no restart for one window — and it
      # heals itself instead of staying unreadable forever.
      cp "$GUARD_STATE_FILE" "${GUARD_STATE_FILE}.unreadable.${NOW_EPOCH}" 2>/dev/null
      if _srw_guard_state_write null null null true; then
        GUARD_ACTION="cooldown_state_unreadable"
      else
        GUARD_ACTION="state_unwritable"
      fi
      return 0 ;;
    ok)
      _age=$(( NOW_EPOCH - GS_LAST_EPOCH ))
      if [ "$_age" -lt "$FDS_COOLDOWN_SEC" ]; then
        GUARD_ACTION="cooldown"
        COOLDOWN_REMAINING=$(( FDS_COOLDOWN_SEC - _age ))
        return 0
      fi ;;
  esac
  # Stamp the cooldown BEFORE the kick: if this run dies or hangs after
  # kickstart, the next cycle must already see the restart. And if the stamp
  # cannot be written, no restart — a restart that can't be rate-limited
  # could loop every 15 min.
  # runs_at_restart is null here on purpose: this stamp says "the guard is
  # about to try", not "the guard restarted the supervisor". The restart is
  # credited below, once it is known to have happened (a run that dies in
  # between leaves a null — an uncredited restart is counted as a death, which
  # is visible; a credited restart that never happened would swallow one).
  if ! _srw_guard_state_write null "${SUP_PID:-null}" "$FDS" false; then
    GUARD_ACTION="state_unwritable"
    return 0
  fi
  SESSIONS_BEFORE="$(_srw_count_sessions)"
  GUARD_STAMP="unattributed"
  log "fds=${FDS} > ${FDS_RESTART} on pid ${SUP_PID} — kickstart -k ${SUPERVISOR_LABEL} (cooldown ${FDS_COOLDOWN_SEC}s stamped)"
  timeout 30 launchctl kickstart -k "gui/${UID_NUM}/${SUPERVISOR_LABEL}" >/dev/null 2>&1
  KICK_RC=$?
  # Three answers, not two. 0: launchd took the request. Another exit status
  # below 128 (and not 124): launchctl answered "no" and nothing was killed.
  # 124 (timeout) or above 128 (killed by a signal): launchctl never answered,
  # and launchd may have killed the job anyway — unknown, not failed.
  if [ "$KICK_RC" -eq 0 ]; then
    _landed=yes;     GUARD_ACTION="restart_unconfirmed"
  elif [ "$KICK_RC" -eq 124 ] || [ "$KICK_RC" -gt 128 ]; then
    _landed=unknown; GUARD_ACTION="restart_unknown"
  else
    GUARD_ACTION="restart_failed"
    return 0
  fi
  _deadline=$(( SECONDS + SRW_RESTART_WAIT ))
  while [ "$SECONDS" -lt "$_deadline" ]; do
    # vazio → no pid line yet = not respawned, keep waiting; falhou/ilegível → same, bounded by the deadline
    _p="$(timeout 10 launchctl print "gui/${UID_NUM}/${SUPERVISOR_LABEL}" 2>/dev/null \
          | grep -E '^[[:space:]]*pid = [0-9]+[[:space:]]*$' | head -1 | grep -oE '[0-9]+')"
    if [ -n "$_p" ] && [ "$_p" != "$SUP_PID" ]; then
      RESTART_NEW_PID="$_p"
      GUARD_ACTION="restart_ok"
      _landed=yes     # a different pid is proof, whatever the kickstart call said
      break
    fi
    sleep "$SRW_RESTART_POLL"
  done
  # Credit the restart to the guard only now that it is known to have happened.
  # If the credit cannot be written the record says so (guard_stamp stays
  # unattributed): the next window will count this restart as a death.
  if [ "$_landed" = "yes" ]; then
    if _srw_guard_state_write "$RUNS" "${SUP_PID:-null}" "$FDS" false; then
      GUARD_STAMP="attributed"
    else
      log "WARN: the restart happened but its credit could not be written to ${GUARD_STATE_FILE} — the next death count will include it"
    fi
  fi
  # The city's tmux server is not in the supervisor's process group (observed
  # 2026-10-13: ppid 1, own pgid), so launchd's group kill should not reach it;
  # the before/after counts are the evidence that the sessions really survived (AC 3 of ga-xuo89c).
  SESSIONS_AFTER="$(_srw_count_sessions)"
  if [ "$GUARD_ACTION" = "restart_ok" ]; then
    _srw_measure_fds "$RESTART_NEW_PID"
    [ "$M_STATE" = "ok" ] && FDS_AFTER="$M_FDS"
  fi
  return 0
}

# ---- KeepAlive audit (ga-o7l5t36) ----
# Which relaunch policy does launchd really have for this job? Two sources, kept apart because they can
# disagree (the plist edited on disk is not what the loaded job runs until it is bootout/bootstrapped):
#   KA_LOADED  conditional      `launchctl print` shows `semaphores = { successful exit => 0 }`: the job is
#                               relaunched only after a NON-zero exit, so a SIGTERM that exits 0 stays down
#              not_conditional  a service print with no such semaphore (KeepAlive=true, or none at all). "A service
#                               print" = it carries a `state =` line: every real `launchctl print` of a job does
#                               (read off live jobs on 17/12: running and not running, with and without KeepAlive)
#              unknown          neither: a print this code does not recognise (a changed launchctl format, or one
#                               that failed to read). No conclusion — never "not_conditional": that would read as
#                               "all fine" and silence the nag below for good
#   KA_FILE    always | conditional | never | absent | unreadable   (plist KeepAlive key)
KA_LOADED="unknown"; KA_FILE="unreadable"
_srw_keepalive_audit() {
  local _j
  # vazio → PRINT_OUT cannot be empty here (the script left above when it was); falhou/ilegível → a print with no `state =` line, or a grep that could not run, is "unknown" (the plist file below says what it can)
  # Here-strings, not `printf | grep -q`: with pipefail a grep that stops at its first match can hand the writer a SIGPIPE on a big print and turn a MATCH into "not found" (ga-h2gdd2)
  if grep -qE 'successful exit => 0' <<<"$PRINT_OUT"; then KA_LOADED="conditional"
  elif grep -qE '^[[:space:]]*state = ' <<<"$PRINT_OUT"; then KA_LOADED="not_conditional"
  else KA_LOADED="unknown"; fi
  # vazio → no plutil / no readable plist = "unreadable" (never "always"); falhou/ilegível → key missing = "absent" only when the plist itself lints
  if command -v plutil >/dev/null 2>&1 && [ -r "$SUPERVISOR_PLIST" ]; then
    # `raw` prints a bare true/false; JSON output refuses a non-container top value, so a bool needs `raw` and a dict needs `json`
    _j="$(plutil -extract KeepAlive raw -o - "$SUPERVISOR_PLIST" 2>/dev/null)"
    case "$_j" in true|false) ;; *) _j="$(plutil -extract KeepAlive json -o - "$SUPERVISOR_PLIST" 2>/dev/null)" ;; esac
    case "$_j" in
      true)  KA_FILE="always" ;;
      false) KA_FILE="never" ;;
      '{'*)  KA_FILE="conditional" ;;
      '')    if plutil -lint "$SUPERVISOR_PLIST" >/dev/null 2>&1; then KA_FILE="absent"; else KA_FILE="unreadable"; fi ;;
      *)     KA_FILE="unreadable" ;;
    esac
  fi
}

# While the LOADED job is conditional, say so once per KA_ALARM_EVERY (p3, a nag, not a page: the liveness
# guard above already covers the hole). The nag counts as told only when _srw_deliver says it went out: a notify
# that is missing, failed or timed out leaves NO stamp, so the next sample nags again (gate round 2: it stamped
# regardless, and one transient ntfy failure silenced the only signal that the plist reload is still pending for
# a whole KA_ALARM_EVERY). A stamp that is missing, unreadable or ahead of the clock nags too: a repeated nag
# beats a silent one.
_srw_keepalive_alarm() {
  local _last _msg _tmp
  [ "$KA_LOADED" = "conditional" ] || return 0
  # vazio → no stamp (or no last_alarm_epoch) = never told: nag; falhou/ilegível → a stamp that does not parse, or one ahead of the clock, nags too
  _last="$(jq -r '.last_alarm_epoch // empty' "$KA_STATE_FILE" 2>/dev/null)"
  case "$_last" in ''|*[!0-9]*) _last="" ;; esac
  if [ -n "$_last" ] && [ "$_last" -le "$NOW_EPOCH" ] && [ $(( NOW_EPOCH - _last )) -lt "$KA_ALARM_EVERY" ]; then return 0; fi
  if [ "$KA_FILE" = "always" ]; then
    _msg="${SUPERVISOR_LABEL}: the plist says KeepAlive=true but the LOADED job still has the conditional policy (relaunched only after a non-zero exit; a SIGTERM that exits 0 stays down, 17/12). Reload it in a quiet window (bootout + bootstrap of ${SUPERVISOR_PLIST} in gui/${UID_NUM}; commands in docs/runbooks/supervisor-restart-watchdog.md). Until then the liveness guard relaunches it in ~2 min."
  else
    _msg="${SUPERVISOR_LABEL}: KeepAlive is conditional (plist: ${KA_FILE}) — launchd will not relaunch a clean exit (SIGTERM -> exit 0 stayed down 4h40 on 17/12). Fix: plutil -replace KeepAlive -bool true ${SUPERVISOR_PLIST}, then bootout + bootstrap it in a quiet window (docs/runbooks/supervisor-restart-watchdog.md). Until then the liveness guard relaunches it in ~2 min."
  fi
  # vazio → n/a (only _srw_deliver's exit status counts); falhou → NO stamp is written, so the next sample nags again
  _srw_deliver "Supervisor KeepAlive" 3 "$_msg" || return 0
  _tmp="$(mktemp "${KA_STATE_FILE}.XXXXXX" 2>/dev/null)" || { log "WARN: cannot stamp the KeepAlive alarm (${KA_STATE_FILE}) — it will repeat"; return 0; }
  if jq -n --argjson e "$NOW_EPOCH" '{last_alarm_epoch:$e}' > "$_tmp" 2>/dev/null && [ -s "$_tmp" ] && mv "$_tmp" "$KA_STATE_FILE" 2>/dev/null; then :; else rm -f "$_tmp" 2>/dev/null; log "WARN: cannot stamp the KeepAlive alarm (${KA_STATE_FILE}) — it will repeat"; fi
  return 0
}

# ---- the sample gate's memory (ga-6i3poju) ----
# `sample_epoch` in $STATE_FILE says when the last full sample was taken. Only the LAST block of a run used to write it,
# so a write that failed there (disk full, .gc/state not writable) left the gate open: every 60 s tick then took the full
# sample (lsof walk + ledger line) instead of one per SAMPLE_EVERY. That block also moved its temp file over the state
# even when jq had failed, and a jq that hits a full disk leaves an EMPTY file: runs, log_offset and sample_epoch were all lost.
# Now the slot is CLAIMED before the expensive half, and only sample_epoch moves: the rest of the record is the baseline the
# next delta is computed against, so it stays as it was until the run has a whole new record to replace it with. A claim
# that cannot be written means NO sample this run (nothing would remember that it was taken, so it would repeat on every
# tick); the caller says so with a WARN and a keyed page instead of skipping in silence.
# rc 0 = the claim landed. rc 1 = it did NOT: the state file is exactly as it was and the temp file is gone.
_srw_sample_claim() {
  local _tmp
  # vazio → mktemp printed nothing: there is no file to claim with; falhou/ilegível → the same, rc 1 and nothing was touched
  _tmp="$(mktemp "${STATE_FILE}.XXXXXX" 2>/dev/null)" || return 1
  # vazio → no state file yet (first run), or one that does not parse as an object (its runs/log_offset were never readable: PREV_RUNS is empty): a fresh {sample_epoch};
  # falhou/ilegível → neither jq left a non-empty record in the temp file (full disk, no permission): rc 1, the state file is not touched
  if { [ -f "$STATE_FILE" ] && jq --argjson e "$NOW_EPOCH" 'if type == "object" then .sample_epoch = $e else error("not an object") end' "$STATE_FILE" > "$_tmp" 2>/dev/null && [ -s "$_tmp" ]; } \
     || { jq -n --argjson e "$NOW_EPOCH" '{sample_epoch:$e}' > "$_tmp" 2>/dev/null && [ -s "$_tmp" ]; }; then
    if mv "$_tmp" "$STATE_FILE" 2>/dev/null; then return 0; fi
  fi
  rm -f "$_tmp" 2>/dev/null
  return 1
}

# ---- liveness first, then the sample gate (ga-o7l5t36) ----
_srw_liveness

# The expensive half (lsof, the runs counter, the ledger) runs once per SAMPLE_EVERY, not once per
# 60 s tick. vazio → no sample_epoch yet (older state file, or none) = a sample is due; falhou/ilegível → the same: a stamp that does not read, or reads ahead of the clock, never holds the gate shut
if [ "$SAMPLE_EVERY" -gt 0 ]; then
  if [ -f "$STATE_FILE" ]; then
    _last_sample="$(jq -r '.sample_epoch // empty' "$STATE_FILE" 2>/dev/null)"
    case "$_last_sample" in
      ''|*[!0-9]*) ;;
      *) if [ "$_last_sample" -le "$NOW_EPOCH" ] && [ $(( NOW_EPOCH - _last_sample )) -lt "$SAMPLE_EVERY" ]; then exit 0; fi ;;
    esac
  fi
  # A sample is due: claim the slot BEFORE the expensive half. vazio → n/a (only the exit status counts); falhou → no sample this run (inert: no lsof, no ledger line, no fd guard), plus a WARN and a keyed page
  if ! _srw_sample_claim; then
    log "WARN: ${STATE_FILE} did not take the write — NOT taking the sample this run (nothing would remember it, so it would repeat on every tick)"
    _srw_lv_notify 4 "supervisor watchdog: its sample state (${STATE_FILE}) does not take writes (disk full? permissions?), so the fd count and the restart counter are NOT being sampled. Fix that directory: the next run takes the sample once it writes again." sample-state-unwritable "Supervisor watchdog"
    exit 0
  fi
fi

_srw_measure_fds "$SUP_PID"
FDS="$M_FDS"; FDS_STATE="$M_STATE"
if [ "$FDS_STATE" != "ok" ]; then
  GUARD_ACTION="unreadable"
  log "fds not readable (${FDS_STATE}) — no action taken"
elif [ "$FDS" -gt "$FDS_RESTART" ]; then
  _srw_fds_guard_restart
elif [ "$FDS" -gt "$FDS_WARN" ]; then
  GUARD_ACTION="warn"
  log "fds=${FDS} > ${FDS_WARN} (restart above ${FDS_RESTART}) — recorded only"
fi

_srw_keepalive_audit
_srw_keepalive_alarm

case "$GUARD_ACTION" in
  restart_ok)
    _srw_notify "supervisor had ${FDS} fds (> ${FDS_RESTART}): restarted. pid ${SUP_PID} -> ${RESTART_NEW_PID}; fds after: ${FDS_AFTER}; tmux sessions ${SESSIONS_BEFORE} -> ${SESSIONS_AFTER}." ;;
  restart_unconfirmed)
    _srw_notify "supervisor had ${FDS} fds (> ${FDS_RESTART}): kickstart sent but no new pid within ${SRW_RESTART_WAIT}s. tmux sessions ${SESSIONS_BEFORE} -> ${SESSIONS_AFTER}. Check the supervisor." ;;
  restart_unknown)
    _srw_notify "supervisor had ${FDS} fds (> ${FDS_RESTART}): the kickstart call never answered (exit ${KICK_RC}) and no new pid appeared within ${SRW_RESTART_WAIT}s — it may or may not have restarted. tmux sessions ${SESSIONS_BEFORE} -> ${SESSIONS_AFTER}. Check the supervisor. Next try after the ${FDS_COOLDOWN_SEC}s cooldown." ;;
  restart_failed)
    _srw_notify "supervisor has ${FDS} fds (> ${FDS_RESTART}) and kickstart FAILED (exit ${KICK_RC}, nothing was killed). Next try after the ${FDS_COOLDOWN_SEC}s cooldown." ;;
  cooldown)
    _srw_notify "supervisor has ${FDS} fds (> ${FDS_RESTART}) again inside the ${FDS_COOLDOWN_SEC}s cooldown — NOT restarting (${COOLDOWN_REMAINING}s left). A fresh process should not leak this fast." ;;
  cooldown_state_unreadable|state_unwritable)
    _srw_notify "supervisor has ${FDS} fds (> ${FDS_RESTART}) but the guard state (${GUARD_STATE_FILE}) is ${GUARD_ACTION} — NOT restarting." ;;
esac

# ---- append ledger record ----
# Pure-bash printf, not a piped jq: a single printf-to-an-append-fd is one
# write() syscall, atomic for payloads under PIPE_BUF (64KiB) per POSIX — the
# same guarantee gc_ledger.py's O_APPEND writer relies on. Every field here is
# either an integer, the literal null, a bash-literal true/false, a string from
# the fixed vocabulary above, or a timestamp WE generated — none can contain a
# quote/backslash/newline, so no escaping is needed and no external process
# sits on the write's atomicity.
RECORD=$(printf '{"ts":"%s","runs":%s,"last_exit_code":%s,"delta_since_last":%s,"counter_reset":%s,"reason_exit_nonzero":%s,"reason_log_matches":%s,"log_checked":%s,"log_offset":%s,"pid":%s,"fds":%s,"fds_state":"%s","guard_action":"%s","guard_stamp":"%s","delta_guard_restart":%s,"restart_new_pid":%s,"fds_after":%s,"sessions_before":%s,"sessions_after":%s,"cooldown_remaining_s":%s,"keepalive_loaded":"%s","keepalive_file":"%s"}' \
  "$SAMPLE_TS" "$RUNS" "$EXIT_CODE_JSON" "$DELTA" "$COUNTER_RESET" "$REASON_EXIT_NONZERO" "$CODESIGN_MATCHES" "$LOG_CHECKED" "$LOG_SIZE" \
  "${SUP_PID:-null}" "${FDS:-null}" "$FDS_STATE" "$GUARD_ACTION" "$GUARD_STAMP" "$DELTA_GUARD" "$RESTART_NEW_PID" "$FDS_AFTER" "$SESSIONS_BEFORE" "$SESSIONS_AFTER" "$COOLDOWN_REMAINING" "$KA_LOADED" "$KA_FILE")
printf '%s\n' "$RECORD" >> "$LEDGER_FILE"

# ---- persist state (atomic replace via temp+mv; jq is fine here since the
# atomicity comes from mv, not from jq's own write) ----
# The temp file replaces the state ONLY when jq left a non-empty record in it (ga-6i3poju). Moved over it regardless, as this
# used to do, a jq that hit a full disk left an empty file and took runs, log_offset and the sample_epoch claimed above with it.
# vazio → mktemp printed nothing, or jq left an empty record: nothing replaces the state; falhou/ilegível → the same: the old
# record stays as it is (its baseline and, with the gate on, the sample_epoch claimed above, which keeps the gate shut), and a
# WARN plus a keyed page say so. When this write fails the ledger line above was already appended, so the next sample counts
# from the old baseline again: restarts seen in this sample are counted twice in the ledger (docs/runbooks/supervisor-restart-watchdog.md,
# "O que NÃO está resolvido").
TMP_STATE="$(mktemp "${STATE_FILE}.XXXXXX" 2>/dev/null)" || TMP_STATE=""
if [ -n "$TMP_STATE" ] \
   && jq -n --argjson runs "$RUNS" --argjson last_exit_code "$EXIT_CODE_JSON" \
        --argjson log_offset "$LOG_SIZE" --arg sample_ts "$SAMPLE_TS" --argjson sample_epoch "$NOW_EPOCH" \
        '{runs:$runs, last_exit_code:$last_exit_code, log_offset:$log_offset, sample_ts:$sample_ts, sample_epoch:$sample_epoch}' \
        > "$TMP_STATE" 2>/dev/null \
   && [ -s "$TMP_STATE" ] \
   && mv "$TMP_STATE" "$STATE_FILE" 2>/dev/null; then
  :
else
  [ -z "$TMP_STATE" ] || rm -f "$TMP_STATE" 2>/dev/null
  log "WARN: could not replace ${STATE_FILE} — the old record stays"
  _srw_lv_notify 4 "supervisor watchdog: a sample was taken but its state record (${STATE_FILE}) did not take the write (disk full? permissions?). The old record was kept; fix that directory." sample-state-unwritable "Supervisor watchdog"
fi

if [ "$DELTA" -gt 0 ]; then
  log "runs=${RUNS} (+${DELTA} since last sample) last_exit_code=${EXIT_CODE_JSON} log_matches=${CODESIGN_MATCHES}"
elif [ "$COUNTER_RESET" = "true" ]; then
  log "runs=${RUNS} — counter went backwards vs prev=${PREV_RUNS} (job reload/reboot), not counted as restarts"
fi
exit 0
