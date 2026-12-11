#!/bin/bash
# claude-quota-check.sh — programmatic Claude quota status (ga-wjlv9)
#
# WHY THIS EXISTS
# ----------------
# On 2026-06-10 the Mayor spent a whole night diagnosing a gate stall as
# "Claude quota exhausted" WITHOUT being able to verify it — and was wrong
# (Athos confirmed only 22% of the window used). The pre-existing
# ~/.claude/scripts/check-credit-usage.sh was useless: it estimated the
# "window used %" purely from WALL-CLOCK time since a `current-session-start`
# file, with zero connection to real token consumption. A stale start file
# produced nonsense like "percent_remaining: -11300%". That fiction is exactly
# what made quota un-verifiable.
#
# THIS CHECK READS GROUND TRUTH INSTEAD.
# Claude Code records an ACTUAL quota-exhaustion event in the session
# transcript as an assistant message with `isApiErrorMessage: true` whose text
# is literally:
#     "You've hit your session limit · resets 6:50pm (America/Sao_Paulo)"
#     "You've hit your weekly limit · resets Jun 10 at 8pm (America/Sao_Paulo)"
# When Anthropic limits you, IT TELLS YOU, and Claude Code writes it to disk.
#
# Two signals:
#   A) GROUND TRUTH (high confidence): scan recent transcripts for an
#      exhaustion event whose reset time is still in the FUTURE. Present =>
#      genuinely limited (session or weekly). ABSENT => genuinely NOT limited.
#      This is the reliable binary the Mayor was missing.
#   B) TOKEN WINDOW (context): sum the REAL token usage recorded in transcripts
#      over the rolling 5h window (input + output + cache_creation; cache_read
#      excluded — it is the cheap/discounted part). This is real measured data,
#      not a time fiction. Reported as absolute numbers + an optional % against
#      a tunable budget.
#
# GUIDING STAR: next time, instead of "acho que é cota", the system says
# "no active exhaustion event + only N output tokens in last 5h → NOT quota,
# investigate the infra" — eliminating the false trail.
#
# ─────────────────────────────────────────────────────────────────────────────
# ga-ot735: WEEKLY vs SESSION scope — STOP THE FALSE PAUSE
# ─────────────────────────────────────────────────────────────────────────────
# PROBLEM observed (false-pause, twice in one day): when the Max plan's WEEKLY
# limit fires, Anthropic writes ONE "You've hit your weekly limit · resets Jun
# 18 at 1pm" event. That event stays in the FUTURE for up to ~7 days, so EVERY
# subsequent run read limited=true for DAYS — exit 2 → the gate/pilot fully
# self-paused → the Mayor had to keep hand-adding GATE_QUOTA_OVERRIDE /
# PILOT_QUOTA_OVERRIDE (a recurring band-aid flip-flop).
#
# WHY THE OLD BEHAVIOR WAS WRONG: the two scopes are NOT equivalent.
#   • SESSION (5h rolling window): short, self-clearing in ≤5h, RELIABLE. When
#     it fires, a NEW reviewer/builder session WILL immediately re-hit it and
#     burn for nothing → pausing is correct.
#   • WEEKLY: a multi-DAY ceiling. It is the LEAST reliable thing to pause on,
#     because (a) it lingers for days, (b) on Max20 the 5h window almost always
#     still has headroom underneath it, and (c) the weekly cap is the one Athos
#     explicitly wants to keep working through (hence the manual overrides).
#
# RESEARCH FINDING (honest): there is NO reliable, documented, stable
# programmatic source for a claude.ai SUBSCRIPTION account's REAL remaining
# rolling-window quota. `claude` has no `usage`/`limits` subcommand; `claude
# auth status` shows only login state; the Admin Usage/Cost/Rate-Limit APIs are
# API-KEY-org only and do NOT cover subscription rolling windows; the real
# five_hour/seven_day utilization numbers exist ONLY in-process and are handed
# to a statusLine command's stdin during an INTERACTIVE session — they are not
# persisted to any file an external daemon can poll, and are not written into
# transcripts. So the ground-truth exhaustion EVENT remains the only reliable
# signal we have. The fix is therefore NOT "read the real account" (impossible)
# but "stop over-reacting to the unreliable WEEKLY event".
#
# THE FIX: the exit-2 / limited binary is now SCOPED.
#   • An active SESSION (5h) exhaustion event  → limited=true, exit 2 (pause).
#   • An active WEEKLY exhaustion event, with NO active session event, is
#     ADVISORY by default: reported (weekly.active=true) but exit 0 — the gate
#     keeps running on the still-available 5h window. Set
#     CLAUDE_QUOTA_WEEKLY_HARD=1 to restore the old "weekly also pauses" behavior.
#   • If BOTH are active, session wins (still exit 2).
# This removes the days-long false pause and the manual-override flip-flop while
# keeping the reliable, short, self-clearing 5h pause fully intact.
# ─────────────────────────────────────────────────────────────────────────────
#
# USAGE
#   claude-quota-check.sh            # human-readable report; exit 2 if limited
#   claude-quota-check.sh --json     # machine-readable JSON
#   claude-quota-check.sh --line     # one compact line (for embedding in alerts)
#   claude-quota-check.sh --quiet    # no output; exit code only
# EXIT CODES
#   0 = NOT limited (incl. weekly-only, advisory)   2 = hard-limited (active 5h
#       session exhaustion, or weekly when CLAUDE_QUOTA_WEEKLY_HARD=1)   1 = error
#
# ENV OVERRIDES (also used by the selftest for determinism)
#   CLAUDE_PROJECTS_DIR        transcript root (default ~/.claude/projects)
#   CLAUDE_QUOTA_NOW           epoch seconds to treat as "now" (default: real now)
#   CLAUDE_QUOTA_TZ            tz for parsing reset clock times (default America/Sao_Paulo)
#   CLAUDE_QUOTA_SCAN_ALL      1 = scan every transcript (no mtime prefilter; tests)
#   CLAUDE_QUOTA_WEEKLY_HARD   1 = a weekly-only limit ALSO trips exit 2 (legacy
#                              behavior). Default 0 = weekly is advisory, only the
#                              5h session limit hard-pauses (ga-ot735).
#   CLAUDE_QUOTA_BUDGET_BILLABLE  if set (>0), report billable-token % of this budget
#                                 Calibrate once: note the billable number printed at
#                                 the moment a real exhaustion event fires; set that.
#   CLAUDE_QUOTA_FRESHNESS_SECS  ga-z0n9f: freshness guard threshold in seconds.
#                                 If the most-recent session-limit event is older than
#                                 this AND the stated reset is still in the future, the
#                                 latch is cleared (defer-without-spawn starves re-log).
#                                 Default 1200 (20 min). Set to 0 to disable.
#   CLAUDE_QUOTA_BURST_MIN_COUNT  ga-burst: minimum number of session-limit 429 events
#                                 required within CLAUDE_QUOTA_BURST_WINDOW_SECS to declare
#                                 SESSION LIMITED. A single/sporadic 429 does NOT pause.
#                                 Default 2. Set to 1 to restore the old single-event latch.
#   CLAUDE_QUOTA_BURST_WINDOW_SECS  ga-burst: the recent window (in seconds) in which
#                                 BURST_MIN_COUNT events must appear to declare LIMITED.
#                                 Default 300 (5 min).
#   CLAUDE_QUOTA_WEEKLY_FRESHNESS_SECS  ga-sdkqs: same freshness-guard idea as
#                                 CLAUDE_QUOTA_FRESHNESS_SECS above (ga-z0n9f), applied to
#                                 the WEEKLY track. An active weekly exhaustion is
#                                 continuously re-logged as long as the gate/pilot
#                                 dispatchers keep trying to spawn sessions (~every 2min)
#                                 and keep re-hitting the same cap. If the STATED reset
#                                 (days out) hasn't arrived yet but no fresh weekly-
#                                 exhaustion line has appeared in this many seconds, that
#                                 silence — despite continued spawn attempts — is strong
#                                 evidence capacity came back early (e.g. a manual /login
#                                 before the natural reset), not that the limit is still
#                                 blocking. Without this guard, weekly.active would stay
#                                 true for up to the 6h transcript-scan window after real
#                                 recovery — a consumer that suppresses on weekly.active
#                                 (e.g. gate-throughput-stall-watchdog.sh) would go blind
#                                 to real stalls for that whole window. Default 1800 (30
#                                 min) — longer than the SESSION default (20 min) because
#                                 wrongly clearing WEEKLY early is the worse failure here:
#                                 a consumer that kickstarts on a false "not limited" burns
#                                 the very quota that is scarce, whereas staying suppressed
#                                 a little longer just delays a real-stall alert. Set to 0
#                                 to disable (legacy: weekly.active never self-clears).
#   CLAUDE_QUOTA_SCAN_MINUTES  ga-u8mwppv: only open transcripts modified within this many
#                                 minutes (the exhaustion scan; the token window keeps its
#                                 own 320 min). Default: the freshness horizon — the larger of
#                                 CLAUDE_QUOTA_FRESHNESS_SECS / CLAUDE_QUOTA_WEEKLY_FRESHNESS_SECS
#                                 / CLAUDE_QUOTA_BURST_WINDOW_SECS plus 30 min of slack (60 min
#                                 with the defaults). Why that is enough: a limit that is still
#                                 in force is re-logged by every session the dispatchers spawn
#                                 (~every 2 min), so its transcript is always fresh; an event
#                                 older than the freshness guard is cleared as stale anyway.
#                                 The default falls back to the old 360 min whenever a guard is
#                                 disabled (=0) or CLAUDE_QUOTA_WEEKLY_HARD=1 (then there is no
#                                 horizon to lean on). Measured 10/12 at load 110+: the 360 min
#                                 scan read ~410 files / 826 MB in ~140 s, over the gate's 15 s
#                                 `timeout` on 482 of 482 reads.
#   CLAUDE_QUOTA_TAIL_BYTES    ga-u8mwppv: read only the last N bytes of each transcript
#                                 (default 131072 = 128 KB). An exhaustion event is the line a
#                                 session writes when it stops, so normally it is the last
#                                 thing in its file; an event that is followed, in the SAME
#                                 file, by more than N bytes is NOT seen. ga-bumj85c: the scan
#                                 COUNTS the files it cut (larger than N bytes: a file of exactly
#                                 N is read whole) and says so in --json (scan.files / .tail_bytes
#                                 / .cut_files; cut_files is null, never 0, when the count could
#                                 not be made; files and cut_files are BOTH null when the listing
#                                 of the transcripts itself failed, even if part of it came back:
#                                 ga-3e3riqc, a listing that failed is not an empty horizon) and
#                                 in the human report. It does NOT warn on
#                                 stderr for them: at the default cap nearly every transcript of
#                                 the horizon is cut (10/12: 6.6 MB read over 51 files; 11/12 on
#                                 the Hetzner node: 8 of 8 files of the last hour), so a routine
#                                 WARN would drown the real ones, and a clean scan is silent. --deep and
#                                 CLAUDE_QUOTA_SCAN_ALL=1 (forensics / tests) read whole files
#                                 unless this is set. Measured 10/12 at load ~100 over the 51
#                                 files of the 60 min horizon: 512 KB = 25 MB / 9 s, 128 KB =
#                                 6.6 MB / 2 s. 0 = read whole files (slow). A value that is
#                                 not a plain number of at most 9 digits is ignored (default).
#   CLAUDE_QUOTA_XARGS_FILES   ga-u8mwppv: max files per tail/grep invocation (default 1000;
#                                 a test hook — the selftest sets 1 to force the batch seam).
#   CLAUDE_QUOTA_SKIP_WINDOW   1 = skip the token-window scan (window_5h.*) even in
#                                 --json/--human mode, forcing WANT_WINDOW=0. The window
#                                 scan is the slow part (reads every transcript touched in
#                                 the last 5h); callers that only need the fast ground-
#                                 truth exhaustion verdict (.limited, .weekly.*) — e.g. an
#                                 alerting daemon's sweep — can request --json without
#                                 paying that cost. Default 0 (unchanged existing behavior).
#
# Dependencies: bash, jq, find, grep, date (BSD/macOS date semantics).

set -uo pipefail

PROJ="${CLAUDE_PROJECTS_DIR:-$HOME/.claude/projects}"
TZ_RESET="${CLAUDE_QUOTA_TZ:-America/Sao_Paulo}"
NOW="${CLAUDE_QUOTA_NOW:-$(date +%s)}"
BUDGET="${CLAUDE_QUOTA_BUDGET_BILLABLE:-0}"
WEEKLY_HARD="${CLAUDE_QUOTA_WEEKLY_HARD:-0}"   # ga-ot735: 1 = weekly also hard-pauses
FRESHNESS_MAX_SECS="${CLAUDE_QUOTA_FRESHNESS_SECS:-1200}"  # ga-z0n9f: 20 min default; 0=disable
WEEKLY_FRESHNESS_MAX_SECS="${CLAUDE_QUOTA_WEEKLY_FRESHNESS_SECS:-1800}"  # ga-sdkqs: 30 min default; 0=disable
BURST_MIN_COUNT="${CLAUDE_QUOTA_BURST_MIN_COUNT:-2}"       # ga-burst: min events in window to be LIMITED
BURST_WINDOW_SECS="${CLAUDE_QUOTA_BURST_WINDOW_SECS:-300}" # ga-burst: 5 min recent window for burst test
WINDOW_SEC=18000   # 5h rolling session window

# ga-u8mwppv: bound the exhaustion scan (files opened + bytes read per file).
# Lido/ilegível: a value that is not a plain number ("abc", "-5", "") falls back
# to the default of that setting — for the horizon that is the widest one (360
# min) — never to a narrower reading: a typo in an env var must cost time, not
# hide a limit. "Plain number" means at most 9 digits: a 20-digit value would pass
# a digits-only test, then make `[ -lt ]` error out and `find -mmin -<huge>` fail
# (stderr discarded → empty list → "not limited"), the very silent hide this guards.
_is_uint() { case "$1" in ''|*[!0-9]*) return 1 ;; esac; [ "${#1}" -le 9 ]; }
# empty = no valid override: the default depends on --deep/SCAN_ALL (parsed below),
# so exhaust_lines decides it when it reads.
TAIL_BYTES="${CLAUDE_QUOTA_TAIL_BYTES:-}"
_is_uint "$TAIL_BYTES" || TAIL_BYTES=""
XARGS_N="${CLAUDE_QUOTA_XARGS_FILES:-1000}"
{ _is_uint "$XARGS_N" && [ "$XARGS_N" -ge 1 ]; } || XARGS_N=1000
SCAN_MINUTES="${CLAUDE_QUOTA_SCAN_MINUTES:-}"
if ! _is_uint "$SCAN_MINUTES" || [ "$SCAN_MINUTES" -lt 1 ]; then
  SCAN_MINUTES=360
  if _is_uint "$FRESHNESS_MAX_SECS" && _is_uint "$WEEKLY_FRESHNESS_MAX_SECS" && _is_uint "$BURST_WINDOW_SECS" \
     && [ "$FRESHNESS_MAX_SECS" -gt 0 ] && [ "$WEEKLY_FRESHNESS_MAX_SECS" -gt 0 ] \
     && [ "$WEEKLY_HARD" != "1" ]; then
    _horizon_secs=$FRESHNESS_MAX_SECS
    [ "$WEEKLY_FRESHNESS_MAX_SECS" -gt "$_horizon_secs" ] && _horizon_secs=$WEEKLY_FRESHNESS_MAX_SECS
    [ "$BURST_WINDOW_SECS" -gt "$_horizon_secs" ] && _horizon_secs=$BURST_WINDOW_SECS
    SCAN_MINUTES=$(( (_horizon_secs + 1800 + 59) / 60 ))
    [ "$SCAN_MINUTES" -gt 360 ] && SCAN_MINUTES=360
  fi
fi

MODE="human"
for arg in "$@"; do
  case "$arg" in
    --json)  MODE="json" ;;
    --line)  MODE="line" ;;
    --quiet) MODE="quiet" ;;
    --human) MODE="human" ;;
    --deep)  export CLAUDE_QUOTA_DEEP=1 ;;
    -h|--help) sed -n '2,60p' "$0"; exit 0 ;;
    "") : ;;
    *) echo "unknown arg: $arg" >&2; exit 1 ;;
  esac
done

command -v jq >/dev/null 2>&1 || { echo "claude-quota-check: jq not found" >&2; exit 1; }

# epoch -> "next occurrence at/after a reference epoch" for a clock time today,
# respecting the reset timezone. Args: ref_epoch, clocktext (e.g. "6:50pm" / "8pm").
clock_to_epoch() {
  local ref="$1" clock="$2" day e
  day=$(TZ="$TZ_RESET" date -r "$ref" +%Y-%m-%d 2>/dev/null) || return 1
  # Normalize an hour-only clock ("3pm" -> "3:00pm"). CRITICAL: BSD `date -j -f`
  # fills any field absent from the format from the CURRENT wall clock — so
  # parsing "3pm" with "%I%p" yields 3:<current-minute>:<current-second>, not
  # 3:00:00. That caused a false-pause: "resets 3pm" read at 3:32pm became
  # 15:32 (≈now → "resets in 0 min"), and once the clock passed that inherited
  # minute the next-day rollforward below fired → the limit looked active until
  # tomorrow 3pm even though the real 5h window had already reset at 3:00pm.
  case "$clock" in
    *:*) : ;;                                                   # already has minutes
    *[0-9]am|*[0-9]pm) clock=$(printf '%s' "$clock" | sed -E 's/^([0-9]+)(am|pm)$/\1:00\2/') ;;
  esac
  e=$(TZ="$TZ_RESET" date -j -f "%Y-%m-%d %I:%M%p" "$day $clock" +%s 2>/dev/null) \
    || e=$(TZ="$TZ_RESET" date -j -f "%Y-%m-%d %I%p" "$day $clock" +%s 2>/dev/null) \
    || return 1
  # floor to the minute: drop any seconds still inherited from the current clock
  # (the %M format above pins minutes, but seconds remain wall-clock-derived).
  e=$(( e - (e % 60) ))
  # if that clock time already passed at the reference instant, it's the next day
  if [ "$e" -lt "$ref" ]; then e=$((e + 86400)); fi
  printf '%s' "$e"
}

# "Jun 10 at 8pm" (weekly) -> epoch in the current year, rolling forward if the
# parsed date landed before the event (year boundary). Args: ref_epoch, datetext.
date_to_epoch() {
  local ref="$1" dt="$2" year mon day clock e
  year=$(TZ="$TZ_RESET" date -r "$ref" +%Y 2>/dev/null) || return 1
  mon=$(printf '%s' "$dt" | awk '{print $1}')
  day=$(printf '%s' "$dt" | awk '{print $2}')
  clock=$(printf '%s' "$dt" | sed -E 's/.* at +//')
  e=$(TZ="$TZ_RESET" date -j -f "%Y %b %d %I:%M%p" "$year $mon $day $clock" +%s 2>/dev/null) \
    || e=$(TZ="$TZ_RESET" date -j -f "%Y %b %d %I%p" "$year $mon $day $clock" +%s 2>/dev/null) \
    || return 1
  # year-boundary guard: a Dec event referencing a Jan reset
  if [ "$e" -lt "$((ref - 86400))" ]; then
    e=$(TZ="$TZ_RESET" date -j -f "%Y %b %d %I:%M%p" "$((year + 1)) $mon $day $clock" +%s 2>/dev/null) \
      || e=$(TZ="$TZ_RESET" date -j -f "%Y %b %d %I%p" "$((year + 1)) $mon $day $clock" +%s 2>/dev/null) \
      || true
  fi
  printf '%s' "$e"
}

# ----- collect candidate transcript files -----
# Exhaustion-event scan: by default look back only 6h. This is sufficient to
# detect any CURRENTLY-ACTIVE limit because an active limit is continuously
# re-logged: the gate/pilot dispatchers spawn fresh sessions every ~2min and
# each one immediately re-hits the limit and writes a new "hit your … limit"
# line into its own fresh transcript. So an active session OR weekly limit
# always has a sub-6h event. The 8-day deep scan (--deep / CLAUDE_QUOTA_DEEP=1)
# is only for forensic "did we hit weekly earlier today" questions and is much
# slower (≈1GB of transcripts). --line/--quiet daemons use the fast default.
exhaust_files() {
  if [ "${CLAUDE_QUOTA_SCAN_ALL:-0}" = "1" ]; then
    find "$PROJ" -type f -name '*.jsonl' 2>/dev/null
  elif [ "${CLAUDE_QUOTA_DEEP:-0}" = "1" ]; then
    find "$PROJ" -type f -name '*.jsonl' -mtime -8 2>/dev/null
  else
    find "$PROJ" -type f -name '*.jsonl' -mmin -"$SCAN_MINUTES" 2>/dev/null
  fi
}

# sets SCAN_TAIL_BYTES, the effective cap of the tail read in bytes (0 = whole files): the valid CLAUDE_QUOTA_TAIL_BYTES,
# else 128 KB for the default scan and 0 for --deep / CLAUDE_QUOTA_SCAN_ALL=1 (forensics read whole files unless a cap is
# given). A plain assignment, not a $(...): the --quiet probe runs under a 15 s timeout at load 100+ and gets no extra fork.
# vazio → o padrão do modo; ilegível (não é número de até 9 dígitos) → já virou vazio lá em cima (padrão), nunca um corte
# menor. Zeros à esquerda ("004096") passam como vieram: test, tail e o --argjson do jq leem decimal (medido, jq 1.7).
set_scan_tail_bytes() {
  if [ -n "$TAIL_BYTES" ]; then
    SCAN_TAIL_BYTES="$TAIL_BYTES"
  elif [ "${CLAUDE_QUOTA_SCAN_ALL:-0}" = "1" ] || [ "${CLAUDE_QUOTA_DEEP:-0}" = "1" ]; then
    SCAN_TAIL_BYTES=0
  else
    SCAN_TAIL_BYTES=131072
  fi
}

# stdout: how many non-empty lines $1 has (pure bash: no external command).
count_lines() {
  local n=0 l
  while IFS= read -r l; do
    if [ -n "$l" ]; then n=$((n + 1)); fi
  done <<< "$1"
  printf '%s' "$n"
}

# stdout: how many of the files listed in $1 (newline-separated) are larger than $2 bytes, i.e. cut by the tail cap
# (`tail -c N` reads a file of exactly N bytes whole). One xargs over the list, like the tail pass itself: no fork per file.
# vazio → 0 (nenhum arquivo passa do corte); falhou/ilegível (find ou xargs com rc != 0, p.ex. arquivo que sumiu entre a
# listagem e a conta) → rc 1 e nenhum número: quem chama grava "" (desconhecido: o JSON diz null) e avisa no stderr;
# o veredito não muda e a falta de contagem nunca vira 0.
count_cut_files() {
  local listed
  listed=$(printf '%s\n' "$1" | tr '\n' '\0' \
    | xargs -0 -n "$XARGS_N" sh -c 'tb=$1; shift; exec find "$@" -size +"${tb}c" -print' sh "$2" 2>/dev/null) || return 1
  count_lines "$listed"
}

# stdout: the transcript lines that can carry an exhaustion event, from the files
# listed in $1 (newline-separated). One tail|grep pipeline over the whole list — a
# fork per file cost ~0.25 s each at load 110+ (ga-u8mwppv). With a tail cap > 0
# (SCAN_TAIL_BYTES, set by scan_exhaustion) only the last N bytes of each file are read
# (0 = whole file). Two seams could glue the last
# (unterminated) line of one transcript to the first (cut) line of the next:
#   (a) inside one tail call: `tail` prints a "==> file <==" header, preceded by a
#       newline, between files — but BSD tail does NOT put that newline before the
#       FIRST header of a call, so
#   (b) between two calls (xargs splits the list past ARG_MAX): each call starts
#       with `echo`, a newline of its own.
# The order the files come in is whatever `find` walked, so either seam can sit between
# any two files; the selftest builds a pair that hits it whichever order they are in.
# The first line of each tail is usually a fragment: the caller parses with
# `fromjson?`, which drops it instead of aborting the stream.
# Every grep here reads with -a (ga-bumj85c). A raw NUL byte in ANY transcript makes grep treat its input as
# binary, so the event lines of the OTHER files in the same stream vanish: measured with GNU grep 3.11 (both clean
# events lost, in either file order); the gate reviewer reproduced it with BSD grep ("Binary file (standard input)
# matches"). xargs still exits 0 and nothing is printed. With -a a corrupt line is only a line: jq's `fromjson?`
# drops it and the clean ones pass. All three greps need it: a corrupt line that still mentions "hit your" gets
# past the first and flips the next; the whole-file branch greps each batch the same way.
# vazio → sem linhas, ou seja, "sem evento"; falhou/ilegível (tail/grep com erro,
# arquivo que sumiu ou sem permissão) → continua "sem evento" para o veredito
# (fail-open, como antes: find/grep/jq já usavam 2>/dev/null), mas agora o script
# AVISA no stderr que a leitura foi parcial; stdout e exit code não mudam.
exhaust_lines() {
  local tb="$SCAN_TAIL_BYTES" rc
  if [ "$tb" -gt 0 ]; then
    printf '%s\n' "$1" | tr '\n' '\0' \
      | xargs -0 -n "$XARGS_N" sh -c 'echo; exec tail -c "$@"' sh "$tb" 2>/dev/null
  else
    # grep exits 1 for "no match in this batch" — normal; only rc>=2 is a read error
    printf '%s\n' "$1" | tr '\n' '\0' \
      | xargs -0 -n "$XARGS_N" sh -c 'grep -a -h -F "hit your" "$@"; r=$?; [ "$r" -le 1 ]' sh 2>/dev/null
  fi | grep -a -F "hit your" 2>/dev/null | grep -a -F "isApiErrorMessage" 2>/dev/null
  rc=${PIPESTATUS[0]}
  [ "$rc" -eq 0 ] || echo "claude-quota-check: WARN: reading some transcripts failed (xargs rc=$rc); the verdict covers only what could be read (fail-open)" >&2
  return 0
}
window_files() {
  if [ "${CLAUDE_QUOTA_SCAN_ALL:-0}" = "1" ]; then
    find "$PROJ" -type f -name '*.jsonl' 2>/dev/null
  else
    # mmin in minutes; window is 5h = 300min, +20min slack for clock skew
    find "$PROJ" -type f -name '*.jsonl' -mmin -320 2>/dev/null
  fi
}

# ----- Signal A: ground-truth exhaustion events -----
# Emit "scope<TAB>reset_text<TAB>event_iso" for each quota-hit line.
# ga-ot735: track the two scopes INDEPENDENTLY. The final hard verdict
# (LIMITED / LIMIT_SCOPE / headline) is derived AFTER the scan in
# resolve_verdict(), so a days-out weekly event can no longer mask or override
# the short, reliable 5h session signal.
LIMITED=0
LIMIT_SCOPE="none"
LIMIT_RESET_TEXT=""
LIMIT_RESET_EPOCH=0
SESSION_ACTIVE=0
SESSION_RESET_TEXT=""
SESSION_RESET_EPOCH=0
SESSION_LAST_EVENT_EPOCH=0   # ga-z0n9f: most-recent session exhaustion event time
SESSION_STALE=0              # ga-z0n9f: 1 = freshness guard cleared the latch
SESSION_BURST_COUNT=0        # ga-burst: # of session-limit events within BURST_WINDOW_SECS
WEEKLY_ACTIVE=0
WEEKLY_RESET_TEXT=""
WEEKLY_RESET_EPOCH=0
WEEKLY_LAST_EVENT_EPOCH=0   # ga-z0n9f: most-recent weekly exhaustion event time
WEEKLY_STALE=0              # ga-sdkqs: 1 = freshness guard cleared the weekly latch
SCAN_TAIL_BYTES=0           # ga-bumj85c: tail cap in force for the exhaustion scan (0 = whole files); set by scan_exhaustion
SCAN_FILES=0                # ga-bumj85c: transcripts the scan listed (counted only where it is printed: --json, human); "" = the listing failed
SCAN_CUT_FILES=0            # ga-bumj85c: of those, the ones larger than the cap; "" = the count could not be made, or the listing failed

scan_exhaustion() {
  local scope text reset ev_iso ev_epoch reset_epoch files find_rc
  set_scan_tail_bytes
  # vazio → nenhum transcrito no horizonte: nada a varrer, sem evento (return 0), e a contagem do relatório fica 0;
  # falhou (pasta de transcritos ausente/ilegível, find com erro, mesmo que parte da lista tenha voltado) → o veredito
  # cobre só o que deu para listar (fail-open histórico: com a lista vazia, "sem evento"; o stderr do find é descartado) e
  # agora avisa no stderr; o veredito e o exit code não mudam, mas a contagem do relatório vira DESCONHECIDA ("" = null no
  # JSON, ga-3e3riqc): lista que falhou não é horizonte vazio, e uma lista parcial não diz quantos transcritos há nem
  # quantos o corte do tail deixou sem ler.
  files=$(exhaust_files)
  find_rc=$?
  if [ "$find_rc" -ne 0 ]; then
    echo "claude-quota-check: WARN: listing transcripts under $PROJ failed (find rc=$find_rc); the verdict covers only what could be listed (fail-open)" >&2
    SCAN_FILES=""; SCAN_CUT_FILES=""
  fi
  # guard: empty list would make `xargs` read stdin and hang interactively
  [ -n "$files" ] || return 0
  # ga-bumj85c: how much the tail cap leaves unread. Only where it is printed (--json, human): the dispatchers'
  # 15 s --quiet probe does not pay for it, and a listing that failed has nothing to count (the counts stay "").
  # falhou → "" (o JSON diz null, nunca 0) + WARN; o veredito não muda.
  if [ "$WANT_COVERAGE" = "1" ] && [ "$find_rc" -eq 0 ]; then
    SCAN_FILES=$(count_lines "$files")
    if [ "$SCAN_TAIL_BYTES" -gt 0 ]; then
      SCAN_CUT_FILES=$(count_cut_files "$files" "$SCAN_TAIL_BYTES") || {
        SCAN_CUT_FILES=""
        echo "claude-quota-check: WARN: could not count the transcripts larger than the ${SCAN_TAIL_BYTES}-byte tail cap (find/xargs failed); scan.cut_files is null and the verdict is unchanged" >&2
      }
    else
      SCAN_CUT_FILES=0   # whole files are read: nothing is cut
    fi
  fi
  # ga-u8mwppv: ONE tail|grep|jq pipeline over all files (see exhaust_lines)
  # instead of grep -l over every transcript plus a grep|jq per matching file.
  while IFS=$'\t' read -r scope text ev_iso; do
    [ -n "$scope" ] || continue
    # event epoch from ISO timestamp (UTC). Strip fractional + Z.
    ev_epoch=$(iso_to_epoch "$ev_iso")
    [ -n "$ev_epoch" ] || ev_epoch="$NOW"
    # ga-z0n9f: track most-recent event epoch per scope for the freshness guard.
    # Updated for ALL events (not just active) so the guard can detect when the
    # re-log signal has gone quiet (no sessions hitting the limit = limit cleared).
    if [ "$scope" = "session" ]; then
      [ "$ev_epoch" -gt "$SESSION_LAST_EVENT_EPOCH" ] 2>/dev/null \
        && SESSION_LAST_EVENT_EPOCH="$ev_epoch"
      # ga-burst: count events within the burst window for the burst-rate test.
      if [ "$((NOW - ev_epoch))" -le "$BURST_WINDOW_SECS" ] 2>/dev/null; then
        SESSION_BURST_COUNT=$((SESSION_BURST_COUNT + 1))
      fi
    else
      [ "$ev_epoch" -gt "$WEEKLY_LAST_EVENT_EPOCH" ] 2>/dev/null \
        && WEEKLY_LAST_EVENT_EPOCH="$ev_epoch"
    fi
    reset=$(printf '%s' "$text" | sed -E 's/.*resets +//; s/ *\(.*\)$//')
    if [ "$scope" = "session" ]; then
      reset_epoch=$(clock_to_epoch "$ev_epoch" "$reset" 2>/dev/null) || reset_epoch=""
    else
      reset_epoch=$(date_to_epoch "$ev_epoch" "$reset" 2>/dev/null) || reset_epoch=""
    fi
    [ -n "$reset_epoch" ] || continue
    # active iff reset is still in the future relative to NOW. Record the
    # latest-resetting active event PER SCOPE (independent tracks).
    if [ "$reset_epoch" -gt "$NOW" ]; then
      if [ "$scope" = "weekly" ]; then
        WEEKLY_ACTIVE=1
        if [ "$reset_epoch" -gt "$WEEKLY_RESET_EPOCH" ]; then
          WEEKLY_RESET_TEXT="$reset"
          WEEKLY_RESET_EPOCH="$reset_epoch"
        fi
      else
        SESSION_ACTIVE=1
        if [ "$reset_epoch" -gt "$SESSION_RESET_EPOCH" ]; then
          SESSION_RESET_TEXT="$reset"
          SESSION_RESET_EPOCH="$reset_epoch"
        fi
      fi
    fi
  done < <(exhaust_lines "$files" \
    | jq -R -r 'fromjson?
               | select(.isApiErrorMessage == true)
               | (.message.content[0].text // .message.content // "") as $t
               | select($t | type == "string")
               | select($t | test("hit your (session|weekly) limit"))
               | ((if ($t | test("weekly")) then "weekly" else "session" end))
                 + "\t" + $t + "\t" + (.timestamp // "")' 2>/dev/null)
}

iso_to_epoch() {
  local iso="$1" clean
  [ -n "$iso" ] || { printf ''; return; }
  clean=$(printf '%s' "$iso" | sed -E 's/\.[0-9]+Z?$//; s/Z$//')
  # transcript timestamps are UTC
  TZ=UTC date -j -f "%Y-%m-%dT%H:%M:%S" "$clean" +%s 2>/dev/null || printf ''
}

# ----- ga-ot735: scope-aware hard verdict -----
# resolve_verdict — collapse the two independent scope tracks (SESSION_*,
# WEEKLY_*) into the single hard LIMITED binary the gate/pilot consume via exit
# code. PURE: reads only the module-level scan results + WEEKLY_HARD; no IO.
#
# Precedence (the whole point of the fix):
#   1. SESSION (5h) active AND burst ≥ BURST_MIN_COUNT in BURST_WINDOW_SECS →
#      LIMITED=1, scope=session. Requires a SUSTAINED BURST, not a single 429.
#      Sporadic/borderline 429s (every ~10min) do NOT cross the burst threshold
#      and therefore do NOT pause (ga-burst).
#   2. else WEEKLY active + WEEKLY_HARD=1 → LIMITED=1, scope=weekly (legacy opt-in).
#   3. else WEEKLY active (default)   → LIMITED=0 (ADVISORY). weekly.active is
#      still reported, but we do NOT pause the gate for days on the multi-day
#      ceiling while the 5h window underneath it still has headroom. This is the
#      single change that ends the recurring GATE_QUOTA_OVERRIDE flip-flop.
#   4. else                          → LIMITED=0, scope=none.
# When session wins it ALSO wins the headline reset fields, so the ETA the gate
# logs is the relevant (sooner) 5h reset, not the days-out weekly one.
resolve_verdict() {
  SESSION_STALE=0
  SESSION_BURST_LIMITED=0   # 1 = burst threshold met; 0 = sporadic (not a hard limit)

  # ga-sdkqs: WEEKLY freshness guard, mirroring the SESSION one below (ga-z0n9f).
  # Evaluated BEFORE the session/weekly branch so a stale WEEKLY_ACTIVE never reaches
  # it — see CLAUDE_QUOTA_WEEKLY_FRESHNESS_SECS above for the full rationale.
  WEEKLY_STALE=0
  if [ "$WEEKLY_ACTIVE" = "1" ] \
     && [ "$WEEKLY_FRESHNESS_MAX_SECS" -gt 0 ] \
     && [ "$WEEKLY_LAST_EVENT_EPOCH" -gt 0 ] \
     && [ $(( NOW - WEEKLY_LAST_EVENT_EPOCH )) -gt "$WEEKLY_FRESHNESS_MAX_SECS" ]; then
    WEEKLY_STALE=1
    WEEKLY_ACTIVE=0
  fi

  if [ "$SESSION_ACTIVE" = "1" ]; then
    # ga-burst: require ≥ BURST_MIN_COUNT session-limit events within BURST_WINDOW_SECS.
    # A single or sporadic 429 (e.g. one every ~10 min on a borderline account)
    # must NOT hold LIMITED. Only a sustained burst (near-every request failing)
    # signals a real hard exhaustion and warrants pausing the gate.
    # BURST_MIN_COUNT=1 restores the old single-event latch (escape hatch).
    if [ "$SESSION_BURST_COUNT" -ge "$BURST_MIN_COUNT" ] 2>/dev/null; then
      SESSION_BURST_LIMITED=1
    fi
    # ga-z0n9f freshness guard: when the gate defers (quota=LIMITED) it stops
    # spawning sessions, so no fresh "hit your limit" events appear in transcripts.
    # The latch then holds until the STATED reset time even when the real server
    # limit cleared earlier. If no session-limit event in FRESHNESS_MAX_SECS (and
    # the guard is enabled via FRESHNESS_MAX_SECS > 0), clear the stale latch.
    if [ "$FRESHNESS_MAX_SECS" -gt 0 ] \
       && [ "$SESSION_LAST_EVENT_EPOCH" -gt 0 ] \
       && [ $(( NOW - SESSION_LAST_EVENT_EPOCH )) -gt "$FRESHNESS_MAX_SECS" ]; then
      SESSION_STALE=1
      SESSION_ACTIVE=0
      SESSION_BURST_LIMITED=0
      LIMITED=0; LIMIT_SCOPE="none"; LIMIT_RESET_TEXT=""; LIMIT_RESET_EPOCH=0
    elif [ "$SESSION_BURST_LIMITED" = "1" ]; then
      LIMITED=1
      LIMIT_SCOPE="session"
      LIMIT_RESET_TEXT="$SESSION_RESET_TEXT"
      LIMIT_RESET_EPOCH="$SESSION_RESET_EPOCH"
    else
      # Sporadic 429(s) but not a sustained burst — treat as not limited.
      LIMITED=0; LIMIT_SCOPE="none"; LIMIT_RESET_TEXT=""; LIMIT_RESET_EPOCH=0
    fi
  elif [ "$WEEKLY_ACTIVE" = "1" ] && [ "$WEEKLY_HARD" = "1" ]; then
    LIMITED=1
    LIMIT_SCOPE="weekly"
    LIMIT_RESET_TEXT="$WEEKLY_RESET_TEXT"
    LIMIT_RESET_EPOCH="$WEEKLY_RESET_EPOCH"
  else
    LIMITED=0
    LIMIT_SCOPE="none"
    LIMIT_RESET_TEXT=""
    LIMIT_RESET_EPOCH=0
  fi
}

# ----- Signal B: real token usage over the rolling 5h window -----
TOK_INPUT=0; TOK_OUTPUT=0; TOK_CACHE_CREATE=0; TOK_CACHE_READ=0; TOK_MSGS=0; TOK_BILLABLE=0
scan_window() {
  local cutoff_iso json wfiles wfind_rc dropped window_out read_rc
  cutoff_iso=$(date -u -r "$((NOW - WINDOW_SEC))" +%Y-%m-%dT%H:%M:%S.000Z 2>/dev/null)
  # vazio → nenhum transcrito na janela: tokens 0, sem aviso; falhou (find com erro: pasta ausente/ilegível, ou só parte da
  # lista voltou) → a janela soma o que deu para listar (zeros se nada) e agora AVISA no stderr (ga-3e3riqc): lista que
  # falhou não é janela vazia. Só no stderr: window_5h.* seguem números (o sinal B é informativo, não é o veredito, e o
  # JSON não muda de forma).
  wfiles=$(window_files)
  wfind_rc=$?
  [ "$wfind_rc" -eq 0 ] || echo "claude-quota-check: WARN: listing transcripts for the token window under $PROJ failed (find rc=$wfind_rc); window_5h covers only what could be listed" >&2
  [ -n "$wfiles" ] || { TOK_INPUT=0; TOK_OUTPUT=0; TOK_CACHE_CREATE=0; TOK_CACHE_READ=0; TOK_MSGS=0; TOK_BILLABLE=0; return 0; }
  # -a (ga-bumj85c): with a NUL byte in a transcript grep skips that file's usage lines (GNU grep 3.11, measured:
  # window_5h.messages 1 of 2) or prints "Binary file X matches" instead (BSD; not measured here), which jq cannot parse.
  # ga-3e3riqc: jq reads the lines ONE BY ONE (-n -R + inputs), not as a slurp. A slurp is all-or-nothing: ONE line it
  # cannot take (a half-written last line of a live transcript, a NUL byte, or valid JSON of the wrong shape: the 8 shapes
  # of claude-quota-check.raro-bumj85c.selftest.sh, measured with jq 1.7) made the whole parse fail, `2>/dev/null`
  # swallowed it and the window fell back to zeros. Now a line costs only itself. Counted in "dropped" (and named by the
  # WARN below): a line that is not JSON, or a .message.usage that is not an object, or a token that is not a number.
  # Skipped without a word, because it is no usage record and so no defect: a line that is not an object, whose .message
  # is not an object, or that has no .message.usage (the first two used to crash the slurp too).
  # ga-s8aw7lb: the reader is `sh -c 'grep ...; r=$?; [ "$r" -le 1 ]'` under xargs, and its exit code is carried out of the
  # substitution on a last line (xargs_rc=N, from PIPESTATUS: a pipeline inside $( ) cannot be asked from outside). grep exits
  # 1 for "no match in this batch" (an empty window: normal, and xargs would turn it into 123); only rc>=2 is a read error
  # (a transcript deleted or chmod'ed between the find and the grep). It used to be `xargs -0 grep` with `2>/dev/null`: grep
  # exit 2, xargs exit 123, both thrown away, and window_5h undercounted without a word. The pattern is the first argument
  # of the wrapper ("$1"), not a quoted string inside the script, because the script itself sits in single quotes.
  # vazio → nenhuma linha de uso: o jq devolve tudo 0 e dropped 0 (é janela vazia de verdade, sem aviso); falhou (jq com
  # erro, sem saída) → $json vazio, tratado logo abaixo; falhou (grep rc>=2 em algum transcrito) → o que deu para ler é
  # totalizado e o AVISO abaixo diz que a janela cobre só isso (stdout e exit code não mudam)
  window_out=$(printf '%s\n' "$wfiles" | tr '\n' '\0' \
    | xargs -0 sh -c 'p=$1; shift; grep -a -h "$p" "$@"; r=$?; [ "$r" -le 1 ]' sh '"usage"' 2>/dev/null \
    | jq -n -R --arg cutoff "$cutoff_iso" '
        def num: if type == "number" then . else error("not a number") end;
        [ inputs
          | try (fromjson
                 | objects
                 | select((.timestamp // "") >= $cutoff)
                 | .message | objects
                 | .usage | select(. != null)
                 | if type == "object"
                   then [ (.input_tokens // 0 | num), (.output_tokens // 0 | num),
                          (.cache_creation_input_tokens // 0 | num), (.cache_read_input_tokens // 0 | num) ]
                   else error("usage is not an object") end)
            catch "bad" ]
        | (map(select(. == "bad")) | length) as $bad
        | map(select(type == "array")) as $u
        | { input:          ($u | map(.[0]) | add // 0),
            output:         ($u | map(.[1]) | add // 0),
            cache_creation: ($u | map(.[2]) | add // 0),
            cache_read:     ($u | map(.[3]) | add // 0),
            messages:       ($u | length),
            dropped:        $bad }' 2>/dev/null; echo "xargs_rc=${PIPESTATUS[2]}")
  # the marker is the last line, whatever jq printed before it (it prints numbers only, never the marker)
  read_rc=${window_out##*xargs_rc=}
  json=${window_out%xargs_rc=*}
  # falhou (jq não totalizou) → zeros que NÃO são uma medição: o fallback é o de sempre, mas agora diz (ga-3e3riqc)
  if [ -z "$json" ]; then
    echo "claude-quota-check: WARN: could not total the token window (jq failed); window_5h.* are zeros, not a measurement" >&2
    json='{"input":0,"output":0,"cache_creation":0,"cache_read":0,"messages":0}'
  else
    # vazio → rc 0, janela lida inteira, sem aviso; falhou (rc de leitura diferente de 0: transcrito que sumiu ou ficou
    # sem permissão) → AVISO no stderr, a janela soma o que deu para ler (ga-s8aw7lb); rc que não dá para ler (marcador
    # ausente) → também avisa, dizendo que não sabe. Só quando o jq totalizou: se ele morreu antes de ler a entrada, o rc
    # do leitor é SIGPIPE de quem perdeu o consumidor, não transcrito ilegível, e o aviso do jq acima já cobre o caso.
    case "$read_rc" in
      0) : ;;
      ''|*[!0-9]*) echo "claude-quota-check: WARN: could not tell whether every transcript of the token window was read; window_5h may undercount" >&2 ;;
      *) echo "claude-quota-check: WARN: reading some transcripts for the token window failed (xargs rc=$read_rc); window_5h covers only what could be read" >&2 ;;
    esac
  fi
  # vazio/ausente → sem aviso: o literal do fallback não traz dropped (lê null, que não é > 0, e o aviso do fallback já foi
  # dado); fora dele $json é o que o nosso próprio jq acabou de imprimir, com dropped sempre inteiro. Só dropped > 0 avisa.
  dropped=$(printf '%s' "$json" | jq -r '.dropped')
  if [ "$dropped" -gt 0 ] 2>/dev/null; then
    echo "claude-quota-check: WARN: ${dropped} line(s) that mention \"usage\" could not be read and were left out of the token window; window_5h undercounts by at most that many messages" >&2
  fi
  TOK_INPUT=$(printf '%s' "$json" | jq -r '.input')
  TOK_OUTPUT=$(printf '%s' "$json" | jq -r '.output')
  TOK_CACHE_CREATE=$(printf '%s' "$json" | jq -r '.cache_creation')
  TOK_CACHE_READ=$(printf '%s' "$json" | jq -r '.cache_read')
  TOK_MSGS=$(printf '%s' "$json" | jq -r '.messages')
  TOK_BILLABLE=$((TOK_INPUT + TOK_OUTPUT + TOK_CACHE_CREATE))
}

# Signal B (token window) is the slow part (scans every transcript touched in
# the last 5h). It is informational context, not the binary verdict, so only
# compute it for the verbose modes. --line/--quiet (used by alerting daemons on
# a tight timeout) rely on the fast ground-truth exhaustion scan alone.
WANT_WINDOW=0
case "$MODE" in human|json) WANT_WINDOW=1 ;; esac
[ "${CLAUDE_QUOTA_FORCE_WINDOW:-0}" = "1" ] && WANT_WINDOW=1
# ga-sdkqs: explicit opt-out for callers (e.g. an alerting daemon's --json probe)
# that want the fast ground-truth exhaustion verdict without paying for the
# slower token-window scan. Checked last so it wins over FORCE_WINDOW.
[ "${CLAUDE_QUOTA_SKIP_WINDOW:-0}" = "1" ] && WANT_WINDOW=0
# ga-bumj85c: the scan coverage (transcripts listed / cut by the tail cap) is printed by --json and the human report
# only, so --line / --quiet never pay for counting it.
WANT_COVERAGE=0
case "$MODE" in human|json) WANT_COVERAGE=1 ;; esac

scan_exhaustion
resolve_verdict          # ga-ot735: scope the hard verdict (session pauses, weekly advisory)
[ "$WANT_WINDOW" = "1" ] && scan_window

# budget %
PCT_STR="n/a"
PCT_NUM="null"
if [ "$BUDGET" -gt 0 ] 2>/dev/null; then
  PCT_NUM=$(awk -v b="$TOK_BILLABLE" -v d="$BUDGET" 'BEGIN{ printf "%.1f", (d>0)?(100*b/d):0 }')
  PCT_STR="${PCT_NUM}%"
fi

RESET_IN_MIN="null"
RESET_ISO=""
if [ "$LIMITED" = "1" ]; then
  RESET_IN_MIN=$(( (LIMIT_RESET_EPOCH - NOW) / 60 ))
  RESET_ISO=$(date -r "$LIMIT_RESET_EPOCH" +%Y-%m-%dT%H:%M:%S%z 2>/dev/null)
fi

# headline verdict string. ga-ot735: an advisory weekly limit (active weekly, no
# active session, default soft mode) is NOT a hard pause — say so explicitly so
# the log makes clear why the gate keeps running.
WEEKLY_ADVISORY=0
[ "$LIMITED" = "0" ] && [ "$WEEKLY_ACTIVE" = "1" ] && WEEKLY_ADVISORY=1
# ga-burst: sporadic = session_active but burst threshold NOT met (not hard limited)
SESSION_SPORADIC=0
[ "$SESSION_ACTIVE" = "1" ] && [ "$SESSION_BURST_LIMITED" = "0" ] && [ "$SESSION_STALE" = "0" ] && SESSION_SPORADIC=1
if [ "$LIMITED" = "1" ]; then
  VERDICT="LIMITED (${LIMIT_SCOPE}) — resets ${LIMIT_RESET_TEXT} (in ${RESET_IN_MIN}min). THIS IS QUOTA."
elif [ "$SESSION_STALE" = "1" ]; then
  _stale_age=$(( (NOW - SESSION_LAST_EVENT_EPOCH) / 60 ))
  VERDICT="not limited — session-limit stale (last event ${_stale_age}min ago > threshold ${FRESHNESS_MAX_SECS}s; freshness guard cleared latch, ga-z0n9f). NOT quota."
elif [ "$SESSION_SPORADIC" = "1" ]; then
  VERDICT="not limited — sporadic 429(s) (burst_count=${SESSION_BURST_COUNT} < threshold ${BURST_MIN_COUNT} in ${BURST_WINDOW_SECS}s window; not a sustained exhaustion, ga-burst). NOT quota."
elif [ "$WEEKLY_ADVISORY" = "1" ]; then
  VERDICT="not hard-limited — weekly limit active (advisory, resets ${WEEKLY_RESET_TEXT}) but 5h session window OK; gate keeps running. NOT a pause."
elif [ "$WANT_WINDOW" = "1" ]; then
  VERDICT="not limited — no active exhaustion event (last 5h: ${TOK_OUTPUT} output / ${TOK_BILLABLE} billable tokens). NOT quota."
else
  VERDICT="not limited — no active exhaustion event in transcripts. NOT quota."
fi

# one phrase for the human report: how much of each transcript the exhaustion scan read (ga-bumj85c)
scan_coverage_text() {
  if [ "$SCAN_TAIL_BYTES" -eq 0 ]; then
    printf 'whole files read (no tail cap)'
  elif [ -z "$SCAN_CUT_FILES" ]; then
    printf 'tail cap %s bytes; the files larger than the cap could not be counted' "$SCAN_TAIL_BYTES"
  else
    printf 'tail cap %s bytes; %s larger than the cap (only their last %s bytes were read)' "$SCAN_TAIL_BYTES" "$SCAN_CUT_FILES" "$SCAN_TAIL_BYTES"
  fi
}

emit_json() {
  jq -n \
    --argjson limited "$([ "$LIMITED" = 1 ] && echo true || echo false)" \
    --arg scope "$LIMIT_SCOPE" \
    --arg reset_text "$LIMIT_RESET_TEXT" \
    --arg reset_iso "$RESET_ISO" \
    --argjson reset_in_min "${RESET_IN_MIN}" \
    --argjson session_stale "$([ "$SESSION_STALE" = 1 ] && echo true || echo false)" \
    --argjson session_last_event_secs_ago "$([ "$SESSION_LAST_EVENT_EPOCH" -gt 0 ] 2>/dev/null && echo $(( NOW - SESSION_LAST_EVENT_EPOCH )) || echo 0)" \
    --argjson freshness_threshold_secs "$FRESHNESS_MAX_SECS" \
    --argjson session_burst_count "$SESSION_BURST_COUNT" \
    --argjson session_burst_min "$BURST_MIN_COUNT" \
    --argjson session_burst_window_secs "$BURST_WINDOW_SECS" \
    --argjson session_sporadic "$([ "$SESSION_SPORADIC" = 1 ] && echo true || echo false)" \
    --argjson weekly_active "$([ "$WEEKLY_ACTIVE" = 1 ] && echo true || echo false)" \
    --arg weekly_reset "$WEEKLY_RESET_TEXT" \
    --argjson weekly_hard "$([ "$WEEKLY_HARD" = 1 ] && echo true || echo false)" \
    --argjson weekly_advisory "$([ "$WEEKLY_ADVISORY" = 1 ] && echo true || echo false)" \
    --argjson weekly_stale "$([ "$WEEKLY_STALE" = 1 ] && echo true || echo false)" \
    --argjson weekly_freshness_threshold_secs "$WEEKLY_FRESHNESS_MAX_SECS" \
    --argjson scan_files "${SCAN_FILES:-null}" --argjson scan_tail_bytes "$SCAN_TAIL_BYTES" \
    --argjson scan_cut_files "${SCAN_CUT_FILES:-null}" \
    --argjson input "$TOK_INPUT" --argjson output "$TOK_OUTPUT" \
    --argjson cache_creation "$TOK_CACHE_CREATE" --argjson cache_read "$TOK_CACHE_READ" \
    --argjson billable "$TOK_BILLABLE" --argjson messages "$TOK_MSGS" \
    --argjson budget "$BUDGET" --argjson pct "$PCT_NUM" \
    --arg verdict "$VERDICT" \
    --argjson checked_at "$NOW" \
    '{
       limited: $limited,
       scope: $scope,
       confidence: ($limited | if . then "high" else "high" end),
       signal: ($limited | if . then "exhaustion-event" else "none" end),
       reset_time_text: $reset_text,
       reset_time_iso: $reset_iso,
       reset_in_minutes: $reset_in_min,
       session_stale: $session_stale,
       session_last_event_secs_ago: $session_last_event_secs_ago,
       freshness_threshold_secs: $freshness_threshold_secs,
       session_burst: {
         count: $session_burst_count,
         min_required: $session_burst_min,
         window_secs: $session_burst_window_secs,
         sporadic: $session_sporadic
       },
       weekly: { active: $weekly_active, reset_time_text: $weekly_reset,
                 hard: $weekly_hard, advisory: $weekly_advisory,
                 stale: $weekly_stale, freshness_threshold_secs: $weekly_freshness_threshold_secs },
       scan: { files: $scan_files, tail_bytes: $scan_tail_bytes, cut_files: $scan_cut_files },
       window_5h: {
         input_tokens: $input, output_tokens: $output,
         cache_creation_tokens: $cache_creation, cache_read_tokens: $cache_read,
         billable_tokens: $billable, messages: $messages,
         budget_billable: $budget, pct_of_budget: $pct
       },
       checked_at_epoch: $checked_at,
       verdict: $verdict
     }'
}

case "$MODE" in
  json) emit_json ;;
  line) printf 'QUOTA: %s\n' "$VERDICT" ;;
  quiet) : ;;
  human)
    echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
    echo " CLAUDE QUOTA CHECK  ($(date -r "$NOW" +%Y-%m-%d\ %H:%M:%S 2>/dev/null))"
    echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
    if [ "$LIMITED" = "1" ]; then
      echo " 🔴 LIMITED — scope: ${LIMIT_SCOPE}"
      echo "    resets: ${LIMIT_RESET_TEXT}  (in ${RESET_IN_MIN} min)"
      echo "    → This IS quota. Wait for reset; do not chase infra."
      # weekly underneath an active session limit: note it, but it's not the headline.
      [ "$LIMIT_SCOPE" = "session" ] && [ "$WEEKLY_ACTIVE" = "1" ] \
        && echo "    ⚠ weekly limit ALSO active — resets ${WEEKLY_RESET_TEXT}"
    elif [ "$SESSION_STALE" = "1" ]; then
      echo " 🟢 NOT limited — session-limit STALE (freshness guard, ga-z0n9f)"
      echo "    Last session-limit event: $(( (NOW - SESSION_LAST_EVENT_EPOCH) / 60 )) min ago (threshold: ${FRESHNESS_MAX_SECS}s)"
      echo "    → Defer-without-spawn starved the re-log signal; latch cleared."
      echo "    → Set CLAUDE_QUOTA_FRESHNESS_SECS=0 to disable this guard."
    elif [ "$SESSION_SPORADIC" = "1" ]; then
      echo " 🟢 NOT limited — sporadic 429(s), NOT a sustained burst (ga-burst)"
      echo "    Burst count: ${SESSION_BURST_COUNT} in last ${BURST_WINDOW_SECS}s (threshold: ${BURST_MIN_COUNT} required)"
      echo "    → Borderline account: occasional 429s but not exhausted; gate keeps running."
      echo "    → Set CLAUDE_QUOTA_BURST_MIN_COUNT=1 to restore single-event latch."
    elif [ "$WEEKLY_ADVISORY" = "1" ]; then
      echo " 🟡 WEEKLY limit active (ADVISORY) — resets ${WEEKLY_RESET_TEXT}"
      echo "    No active 5h session limit → the gate/pilot KEEP RUNNING (ga-ot735)."
      echo "    → Not a hard pause. Set CLAUDE_QUOTA_WEEKLY_HARD=1 to pause on weekly too."
    else
      echo " 🟢 NOT limited — no active exhaustion event in transcripts."
      echo "    → If something is stalled, it is NOT quota. Investigate infra."
    fi
    # SCAN_FILES is empty only when the listing failed (scan_exhaustion): say so, never "0 transcript(s)"
    if [ -z "$SCAN_FILES" ]; then
      echo "    Exhaustion scan: the transcripts could not be counted (the listing failed; the verdict covers only what could be listed)"
    else
      echo "    Exhaustion scan: ${SCAN_FILES} transcript(s); $(scan_coverage_text)"
    fi
    echo
    echo " Rolling 5h token usage (real, measured):"
    echo "    output:          ${TOK_OUTPUT}"
    echo "    input:           ${TOK_INPUT}"
    echo "    cache_creation:  ${TOK_CACHE_CREATE}"
    echo "    cache_read:      ${TOK_CACHE_READ}  (discounted, excluded from billable)"
    echo "    billable:        ${TOK_BILLABLE}   (input+output+cache_creation)"
    echo "    messages:        ${TOK_MSGS}"
    echo "    budget %:        ${PCT_STR}$([ "$BUDGET" -le 0 ] 2>/dev/null && echo '  (set CLAUDE_QUOTA_BUDGET_BILLABLE to enable)')"
    echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
    ;;
esac

[ "$LIMITED" = "1" ] && exit 2
exit 0
