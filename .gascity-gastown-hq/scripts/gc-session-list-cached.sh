#!/usr/bin/env bash
# gc-session-list-cached.sh — a short-TTL, fail-open cache shim for `gc session list --json`.
#
# WHY (2026-07-02 root fix): 6+ read-only pollers (watchdogs, janitors, telemetry) each
# issue an independent, IDENTICAL `gc session list` query against Dolt. When several fire
# within the same few seconds they form a connect-storm that spikes Dolt CPU; a hot Dolt
# then makes gate reviewers FREEZE mid-review on hung reads (the 9h gate stall). Staggering
# the launchd tiers (done) killed the synchronized bursts but not the steady-state overlap
# — that residual is query VOLUME, and the lever for volume is to STOP issuing the same
# query N times. This shim collapses N reads within a TTL window into ONE: the first caller
# refreshes the cache under a single-refresher lock; everyone else reads the cached bytes.
#
# Only read-only, staleness-tolerant consumers should use it (default TTL 8s — liveness
# does not meaningfully change in 8s). A correctness-sensitive call-site that must see a
# genuinely fresh SECOND read (e.g. a frozen-reviewer RESAMPLE confirming last_active moved
# between two samples) MUST pass --fresh to bypass the cache — otherwise both samples come
# from the same cached bytes and the resample is worthless.
#
# CONTRACT (drop-in for `gc session list --json`):
#   * stdout = the SAME JSON `gc session list --json` emits ({"sessions":[...]}).
#   * exit 0 when it served data (fresh or cached).
#   * FAIL-OPEN: if a live refresh fails but a prior good cache exists, serve the cache. A
#     slightly-stale-but-VALID session list is far safer than empty output — consumers
#     treat empty/None as "cannot verify" and several fail-safe SKIP their action, which
#     would silently DISABLE a watchdog. Stale-by-seconds never does that.
#   * If refresh fails AND no cache exists, pass gc's raw output + exit code straight
#     through (identical to calling gc directly — the shim is never worse than no shim).
#   * NEVER publishes a cache unless it validated as JSON containing a "sessions" list.
#   * Atomic publish (temp + mv) so a reader never sees a half-written file.
#   * Single-refresher (mkdir lock, portable on darwin where flock is absent). The lock records
#     the refresher's pid; a lock whose holder is STILL ALIVE is never stolen (ga-7vhjr3m: a
#     refresh takes 50-79 s on the mini, longer than LOCK_STALE_SEC, and the age-only steal made
#     2-3 refreshers run at once — the shim multiplied the load it exists to cut). A lock is
#     stolen when its holder is gone and it is older than LOCK_STALE_SEC, or when it is older
#     than LOCK_HARD_SEC whatever the pid says (pid reuse / a wedged refresher). The live read
#     itself is bounded (LIVE_TIMEOUT_SEC < LOCK_HARD_SEC), so a refresher cannot outlive its lock.
#
# Env knobs:
#   GC_SESSION_CACHE_TTL     seconds a cache entry stays fresh     (default 8)
#   GC_SESSION_CACHE_DIR     cache location                        (default $GC_CITY/.gc/cache)
#   GC_SESSION_CACHE_OFF=1   kill switch — always go live, never cache (instant rollback)
#   GC_SESSION_LOCK_WAIT_SEC brief wait for a peer's in-flight refresh before we
#                            fall back to our own live call — independent of TTL,
#                            see ga-abrm8                          (default 2)
#   GC_SESSION_STALE_OK_SEC  OPT-IN, per caller (ga-9m8pn3b.2; default 0 = off, behaviour
#                            unchanged). With N > 0, a caller that finds the cache older than
#                            TTL but at most N seconds old, and wins the refresher lock, gets
#                            the cached bytes AT ONCE and the refresh runs DETACHED (its own
#                            process, stdout/stderr to a log, so it outlives a caller that is
#                            killed by its own timeout). Cache absent, unreadable or older than
#                            N = the inline refresh of today. Only for callers with a short
#                            deadline that already judge the cache age themselves (the painel:
#                            timeout 10 s, gc session list ~25 s on the mini 64, and it reads
#                            the cache mtime against its own 90 s limit). A reaper or anything
#                            that acts on "not in the list" must NOT set it.
#
#   GC_SESSION_CACHE_MAX_AGE OPT-IN, per caller (ga-7vhjr3m; default 0 = off, behaviour unchanged:
#                            fail-open serves a cache of ANY age). With N > 0 the cache is a
#                            stand-in for the live list only while it is at most N seconds old:
#                            older = UNKNOWN — no stdout, exit non-zero, and NO uncoordinated live
#                            call (a lock loser waits LOCK_WAIT_SEC for the refresher's publish,
#                            then gives up). N > 0 is also "watcher mode": the process that wins the
#                            lock NEVER carries the 50-79 s refresh itself — it starts it DETACHED
#                            (its own process, so a caller killed by its own timeout cannot leave a
#                            half-run refresh behind) and answers at once: the cache if it is within
#                            N, else UNKNOWN. So the call returns in ~LOCK_WAIT_SEC at worst, whatever
#                            gc costs. For the periodic watchers, whose rule is "cannot tell → do
#                            nothing", never "empty list → every session is gone". A caller must test
#                            the exit code.
#   GC_SESSION_LIVE_TIMEOUT_SEC  bound on the live `gc session list` (default 120; 0 = none). Must
#                            stay below GC_SESSION_LOCK_HARD_SEC.
#   GC_SESSION_LOCK_HARD_SEC a lock older than this is stolen even if its pid is alive (default 180).
#   GC_SESSION_GC_BIN        the gc binary to ask (default `gc` on PATH).
#
# Usage:
#   gc-session-list-cached.sh            # cached `gc session list --json`
#   gc-session-list-cached.sh --fresh    # force a live read (bypass + refresh the cache)
#   gc-session-list-cached.sh --selftest # run the offline self-test
set -uo pipefail

TTL="${GC_SESSION_CACHE_TTL:-8}"
CITY="${GC_CITY:-$HOME/gt/.gascity-gastown-hq}"
CACHE_DIR="${GC_SESSION_CACHE_DIR:-$CITY/.gc/cache}"
CACHE="$CACHE_DIR/session-list.json"
LOCKDIR="$CACHE_DIR/session-list.refresh.lock.d"
LOCK_STALE_SEC="${GC_SESSION_LOCK_STALE_SEC:-30}"   # steal a lock older than this IF its holder is gone
LOCK_HARD_SEC="${GC_SESSION_LOCK_HARD_SEC:-180}"    # steal a lock older than this whatever the pid says (> LIVE_TIMEOUT_SEC)
LIVE_TIMEOUT_SEC="${GC_SESSION_LIVE_TIMEOUT_SEC:-120}"
GC_BIN="${GC_SESSION_GC_BIN:-gc}"   # the gc to ask; a caller that runs its own gc (LCJ_GC, a test shim) passes it here
# vazio → o padrão acima; falhou/ilegível (não é inteiro) → o padrão também (nunca "sem limite", nunca "limite 0")
case "$LOCK_STALE_SEC"    in ''|*[!0-9]*) LOCK_STALE_SEC=30 ;; esac
case "$LOCK_HARD_SEC"     in ''|*[!0-9]*) LOCK_HARD_SEC=180 ;; esac
case "$LIVE_TIMEOUT_SEC"  in ''|*[!0-9]*) LIVE_TIMEOUT_SEC=120 ;; esac
# Brief wait for an in-flight peer refresh to publish before we fall back to our
# own live call (see _wait_for_peer_publish). Deliberately INDEPENDENT of TTL:
# TTL is a cache-freshness window (how stale is acceptable to serve), not a safe
# "how long may a caller sit idle" budget — see ga-abrm8 in the function's own
# comment for why conflating the two was a bug.
LOCK_WAIT_SEC="${GC_SESSION_LOCK_WAIT_SEC:-2}"
# ga-9m8pn3b.2: serve-stale + detached refresh, opt-in. Not a whole number = off (the safe,
# old behaviour), never "serve anything".
STALE_OK_SEC="${GC_SESSION_STALE_OK_SEC:-0}"
case "$STALE_OK_SEC" in ''|*[!0-9]*) STALE_OK_SEC=0 ;; esac
# ga-7vhjr3m: the age ceiling. vazio → 0 (off, the old fail-open of any age); falhou/ilegível (não é inteiro) → 0 também: o
# desligado é o comportamento de sempre, nunca um teto inventado.
MAX_AGE="${GC_SESSION_CACHE_MAX_AGE:-0}"
case "$MAX_AGE" in ''|*[!0-9]*) MAX_AGE=0 ;; esac
BG_LOG="$CACHE_DIR/session-list.bg-refresh.log"

_mtime() { stat -f %m "$1" 2>/dev/null || stat -c %Y "$1" 2>/dev/null || echo 0; }
_now()   { date +%s; }

_cache_age() {
  [ -f "$CACHE" ] || { echo 999999; return; }
  echo $(( $(_now) - $(_mtime "$CACHE") ))
}

# stdin → exit 0 iff it is JSON with a "sessions" list (the only shape we cache).
_valid_json_sessions() {
  python3 -c 'import json,sys
try:
    d=json.load(sys.stdin)
    sys.exit(0 if isinstance(d,dict) and isinstance(d.get("sessions"),list) else 1)
except Exception:
    sys.exit(1)' 2>/dev/null
}

# ga-9m8pn3b.3: GC_NO_API=1 forces the direct read. With the API route (engine >= #8712/#8713, a city under a supervisor) the rows carry no
# command/session_key/resume_* (upstream docs/guides/using-json-from-gc.md), and this cache would hand those thin rows to every consumer.
# On today's gc the answer is the same with or without it (measured 05/12 on the live city: 34 rows, the same fields, 32 with session_key).
# ga-7vhjr3m: bounded, so a refresher cannot outlive the lock it holds (a live read of 50-79 s is normal today; > LIVE_TIMEOUT_SEC is a hang).
_live() {
  local t=""
  if [ "$LIVE_TIMEOUT_SEC" -gt 0 ]; then
    t="$(command -v timeout || command -v gtimeout || { [ -x /opt/homebrew/bin/timeout ] && echo /opt/homebrew/bin/timeout; } || true)"
  fi
  if [ -n "$t" ]; then GC_NO_API=1 "$t" -k 5 "$LIVE_TIMEOUT_SEC" "$GC_BIN" session list --json 2>/dev/null
  else GC_NO_API=1 "$GC_BIN" session list --json 2>/dev/null; fi
}

# Cheap structural sanity for the serving boundary — no python tax on the hot cache-hit
# path. `gc session list --json` emits `{"sessions":[...]}`, so a valid cache starts with
# '{' and contains "sessions" in its first bytes. Catches gross corruption (truncation,
# a non-JSON blob) that atomic writes shouldn't produce but defense-in-depth guards anyway.
_cache_looks_valid() {
  [ -f "$CACHE" ] || return 1
  [ "$(head -c 1 "$CACHE" 2>/dev/null)" = "{" ] || return 1
  head -c 64 "$CACHE" 2>/dev/null | grep '"sessions"' >/dev/null
}

# Serve the cache IFF it passes the sanity check; a corrupt cache is dropped and we
# return non-zero so the caller falls through to a live refresh (never serve garbage).
_serve_cache() {
  if _cache_looks_valid; then cat "$CACHE" 2>/dev/null && exit 0; fi
  rm -f "$CACHE" 2>/dev/null
  return 1
}

# ga-7vhjr3m: may this cache stand in for the live list? MAX_AGE off → any cache that exists (the old fail-open);
# MAX_AGE on → only one at most MAX_AGE seconds old. vazio (no file) → no; falhou/ilegível (mtime unreadable → age ≈ now) → no.
_cache_usable() {
  [ -f "$CACHE" ] || return 1
  [ "$MAX_AGE" -eq 0 ] && return 0
  [ "$(_cache_age)" -le "$MAX_AGE" ]
}

# MAX_AGE on and nothing usable: UNKNOWN. No stdout (an empty/old list must never be read as "no sessions"), non-zero exit.
_unknown() {
  echo "gc-session-list-cached: unknown — $1 (max-age ${MAX_AGE}s); no list served" >&2
  exit "${2:-1}"
}

# Publish $1 to the cache atomically iff it validates. Returns 0 if published.
_publish() {
  local out="$1" tmp
  printf '%s' "$out" | _valid_json_sessions || return 1
  tmp="$CACHE.tmp.$$"
  printf '%s' "$out" > "$tmp" 2>/dev/null || return 1
  mv -f "$tmp" "$CACHE" 2>/dev/null || { rm -f "$tmp" 2>/dev/null; return 1; }
  return 0
}

# Live-read → publish-on-success → print; fail-open to cache; else raw passthrough.
_refresh_and_emit() {
  local out rc
  out="$(_live)"; rc=$?
  if [ $rc -eq 0 ] && _publish "$out"; then
    printf '%s\n' "$out"; exit 0
  fi
  _cache_usable && _serve_cache              # fail-open: last-good beats empty (within MAX_AGE when the caller set one)
  if [ "$MAX_AGE" -gt 0 ]; then _unknown "live read failed (rc=$rc) and the cache is absent or too old" "$([ "$rc" -ne 0 ] && echo "$rc" || echo 1)"; fi
  printf '%s\n' "$out"; exit $rc             # no cache → behave exactly like gc
}

# ga-7vhjr3m: the holder's pid lives in $LOCKDIR/pid. Steal only when the holder is GONE (no pid file / pid dead) and the lock is older
# than LOCK_STALE_SEC, or when the lock is older than LOCK_HARD_SEC whatever the pid says. A live refresher keeps its lock.
_lock_take() { mkdir "$LOCKDIR" 2>/dev/null || return 1; printf '%s' "$$" > "$LOCKDIR/pid" 2>/dev/null; return 0; }
_lock_drop() { rm -f "$LOCKDIR/pid" 2>/dev/null; rmdir "$LOCKDIR" 2>/dev/null || true; }
_try_lock() {
  if _lock_take; then return 0; fi
  local age holder; age=$(( $(_now) - $(_mtime "$LOCKDIR") ))
  # vazio (no pid file: an old-format lock, or a holder that died between mkdir and the write) → holder gone;
  # falhou/ilegível (not a pid) → holder gone too, the age rules below still apply
  holder="$(cat "$LOCKDIR/pid" 2>/dev/null || true)"
  case "$holder" in ''|*[!0-9]*) holder="" ;; esac
  if [ "$age" -ge "$LOCK_HARD_SEC" ] || { [ "$age" -ge "$LOCK_STALE_SEC" ] && { [ -z "$holder" ] || ! kill -0 "$holder" 2>/dev/null; }; }; then
    _lock_drop
    _lock_take && return 0
  fi
  return 1
}
# release only a lock that is ours (a refresher whose lock was stolen at the hard ceiling must not drop its successor's)
_unlock() {
  local holder; holder="$(cat "$LOCKDIR/pid" 2>/dev/null || true)"
  if [ -z "$holder" ] || [ "$holder" = "$$" ]; then _lock_drop; fi
}

# Another process holds the refresh lock. Wait briefly for its publish (serving
# the moment a valid cache appears — exits via _serve_cache); if nothing shows up
# within the wait window, return 1 so the caller falls back to its own live read.
#
# ga-abrm8: the wait ceiling is LOCK_WAIT_SEC, not TTL. This loop used to bound
# itself on `TTL * 4` (reusing the cache-freshness knob as if it were also a safe
# wait budget). At the default TTL=8s, a caller that raced in here with NO
# fallback cache to serve — e.g. painel-prod's 120s poll cadence, which almost
# never has a fresh-enough cache to take the fast path above — spent up to the
# *entire* TTL doing nothing before even attempting the live call that follows,
# directly violating this shim's own documented "never worse than no shim"
# contract. Measured live: TTL-scaled wait + a live call totaled 12.75s against
# painel-prod's 10s subprocess timeout. LOCK_WAIT_SEC keeps the same intent
# (give an in-flight peer a moment to finish, since it's presumably close to
# done) without scaling with TTL — see the "lock-wait bounded by LOCK_WAIT_SEC"
# selftest case below for the regression proof.
_wait_for_peer_publish() {
  local i=0
  while [ "$i" -lt $(( LOCK_WAIT_SEC * 4 )) ]; do
    sleep 0.25; i=$(( i + 1 ))
    _cache_usable && _serve_cache
  done
  return 1
}

# ── self-test (offline: stubs `gc`, exercises TTL / validate / atomic / fail-open) ──
if [ "${1:-}" = "--selftest" ]; then
  pass=0; fail=0
  ok(){ pass=$((pass+1)); echo "  ✓ $1"; }
  bad(){ fail=$((fail+1)); echo "  ✗ $1"; }
  bash -n "$0" && ok "syntax valid" || bad "syntax error"
  TMP="$(mktemp -d)"; export GC_SESSION_CACHE_DIR="$TMP"
  CACHE="$TMP/session-list.json"; LOCKDIR="$TMP/session-list.refresh.lock.d"
  # validator accepts good shape, rejects junk / wrong shape / empty
  echo '{"sessions":[]}'        | _valid_json_sessions && ok "validator accepts {sessions:[]}" || bad "validator rejected good"
  echo '{"sessions":[{"id":1}]}'| _valid_json_sessions && ok "validator accepts populated" || bad "validator rejected populated"
  echo 'not json'               | _valid_json_sessions && bad "validator accepted junk" || ok "validator rejects junk"
  echo '{"other":1}'            | _valid_json_sessions && bad "validator accepted wrong-shape" || ok "validator rejects wrong-shape"
  echo -n ''                    | _valid_json_sessions && bad "validator accepted empty" || ok "validator rejects empty"
  # _publish writes atomically only on valid input
  _publish '{"sessions":[{"id":"a"}]}' && [ -f "$CACHE" ] && ok "_publish wrote valid cache" || bad "_publish failed on valid"
  grep -q '"a"' "$CACHE" && ok "cache content correct" || bad "cache content wrong"
  _publish 'garbage' && bad "_publish wrote junk" || ok "_publish refused junk"
  grep -q '"a"' "$CACHE" && ok "prior cache intact after refused junk" || bad "junk clobbered good cache"
  # no leftover temp files from either publish
  [ -z "$(ls "$TMP"/session-list.json.tmp.* 2>/dev/null)" ] && ok "no leftover temp files" || bad "temp file leaked"
  # lock: acquire, re-acquire blocked, steal-when-stale
  _try_lock && ok "lock acquired" || bad "lock not acquired"
  ( _try_lock ) && bad "second lock acquired (should block)" || ok "second lock blocked while held"
  # make the lock look stale → stealable
  touch -t 200001010000 "$LOCKDIR" 2>/dev/null
  _try_lock && ok "stale lock stolen" || bad "stale lock not stolen"
  _unlock; [ ! -d "$LOCKDIR" ] && ok "unlock removes lockdir" || bad "unlock left lockdir"
  # serving boundary: a corrupt cache is NOT served and is dropped (defense-in-depth)
  printf '%s' '{"sessions":[{"id":"x"}]}' > "$CACHE"
  _cache_looks_valid && ok "valid cache passes sanity check" || bad "valid cache failed sanity"
  printf '%s' 'CORRUPT{{{' > "$CACHE"
  _cache_looks_valid && bad "corrupt cache passed sanity check" || ok "corrupt cache fails sanity check"
  ( _serve_cache ) ; [ ! -f "$CACHE" ] && ok "_serve_cache dropped corrupt cache" || bad "corrupt cache not dropped"
  printf '%s' '{"other":1}' > "$CACHE"
  _cache_looks_valid && bad "wrong-shape cache passed sanity" || ok "wrong-shape cache fails sanity"

  # regression (ga-abrm8): the lock-wait ceiling in _wait_for_peer_publish must be
  # governed by LOCK_WAIT_SEC (a small, independent knob) — NOT by TTL (a cache-
  # freshness window). Before this fix the wait loop scaled with TTL, so a caller
  # with no fallback cache to serve could burn nearly the *entire* TTL doing
  # nothing before even ATTEMPTING a live call: at the default TTL=8s, measured
  # live (ga-abrm8) to total 12.75s against painel-prod's 10s caller budget —
  # the shim's own documented "never worse than no shim" contract broken.
  #
  # Proven without literally blocking the selftest for TTL seconds: run the wait
  # in the background with a deliberately huge TTL, and after a short probe
  # window assert it has ALREADY RETURNED (bound to LOCK_WAIT_SEC) rather than
  # still sleeping (bound to TTL, the pre-fix bug).
  rm -f "$CACHE"
  TTL=100
  ( _wait_for_peer_publish >/dev/null 2>&1 ) &
  _wfpp_pid=$!
  sleep 3
  if kill -0 "$_wfpp_pid" 2>/dev/null; then
    bad "lock-wait still running after 3s probe with TTL=100 (wait ceiling scales with TTL, not LOCK_WAIT_SEC)"
    kill "$_wfpp_pid" 2>/dev/null; wait "$_wfpp_pid" 2>/dev/null
  else
    wait "$_wfpp_pid" 2>/dev/null
    ok "lock-wait returns quickly (bounded by LOCK_WAIT_SEC) even with TTL=100"
  fi

  # a cache published mid-wait short-circuits immediately rather than riding out
  # the full wait window (this property must survive the fix unchanged)
  rm -f "$CACHE"
  TTL=100
  ( sleep 1; printf '%s' '{"sessions":[]}' > "$CACHE" ) &
  _pub_pid=$!
  t0=$(_now)
  out="$( _wait_for_peer_publish )"; rc=$?
  t1=$(_now)
  wait "$_pub_pid" 2>/dev/null
  elapsed=$(( t1 - t0 ))
  if [ "$rc" -eq 0 ] && [ "$elapsed" -le 3 ]; then
    ok "wait short-circuits the moment a peer publishes (${elapsed}s)"
  else
    bad "wait did not short-circuit on publish (rc=$rc, ${elapsed}s)"
  fi
  # ga-7vhjr3m: a lock whose holder is alive is not stolen by age alone; a dead holder's is; the hard ceiling beats a live pid
  _unlock; rm -f "$CACHE"
  LOCK_STALE_SEC=2; LOCK_HARD_SEC=100
  _try_lock || bad "lock not acquired for the pid cases"
  touch -t "$(date -v-10S +%Y%m%d%H%M.%S 2>/dev/null || date -d '-10 sec' +%Y%m%d%H%M.%S)" "$LOCKDIR" 2>/dev/null
  ( _try_lock ) && bad "lock of a LIVE holder stolen by age alone" || ok "lock of a live holder (older than LOCK_STALE_SEC) is kept"
  sleep 60 & _dead=$!; kill "$_dead" 2>/dev/null; wait "$_dead" 2>/dev/null
  printf '%s' "$_dead" > "$LOCKDIR/pid"
  ( _try_lock ) && ok "lock of a dead holder (older than LOCK_STALE_SEC) is stolen" || bad "dead holder's lock not stolen"
  _unlock
  _try_lock; printf '%s' "$$" > "$LOCKDIR/pid"; LOCK_HARD_SEC=5
  touch -t "$(date -v-10S +%Y%m%d%H%M.%S 2>/dev/null || date -d '-10 sec' +%Y%m%d%H%M.%S)" "$LOCKDIR" 2>/dev/null
  ( _try_lock ) && ok "lock older than LOCK_HARD_SEC is stolen even with a live pid" || bad "hard ceiling did not free the lock"
  _unlock; LOCK_STALE_SEC=30; LOCK_HARD_SEC=180
  # ga-7vhjr3m: MAX_AGE — old cache is not a stand-in; recent is; off = any age
  _publish '{"sessions":[{"id":"m"}]}'
  touch -t 202001010000 "$CACHE"
  MAX_AGE=60; _cache_usable && bad "cache from 2020 usable under MAX_AGE=60" || ok "MAX_AGE: an old cache is not usable"
  MAX_AGE=0;  _cache_usable && ok "MAX_AGE off: any cache is usable (as before)" || bad "MAX_AGE off refused a cache"
  MAX_AGE=60; touch "$CACHE"; _cache_usable && ok "MAX_AGE: a fresh cache is usable" || bad "fresh cache refused under MAX_AGE"
  MAX_AGE=0
  rm -f "$CACHE"
  rm -rf "$TMP"
  echo "gc-session-list-cached selftest: PASS=$pass FAIL=$fail"
  [ "$fail" -eq 0 ]; exit $?
fi

# ── main ───────────────────────────────────────────────────────────────────────
FRESH=0
[ "${1:-}" = "--fresh" ] && FRESH=1
mkdir -p "$CACHE_DIR" 2>/dev/null || true

# ga-9m8pn3b.2: the detached refresher (internal; started above by a caller that holds the
# lock). It publishes only a valid list (_publish) and says in its log whether it did: a failed
# refresh keeps the last-good cache, whose growing age is what the painel already judges.
if [ "${1:-}" = "--bg-refresh" ]; then
  trap '_unlock' EXIT
  printf '%s' "$$" > "$LOCKDIR/pid" 2>/dev/null   # the lock is ours now (the caller that started us has exited)
  _t0=$(_now); _bout="$(_live)"; _brc=$?
  if [ "$_brc" -eq 0 ] && _publish "$_bout"; then
    echo "$(date '+%F %T') bg-refresh ok ($(( $(_now) - _t0 )) s)"
  else
    echo "$(date '+%F %T') bg-refresh FALHOU rc=$_brc ($(( $(_now) - _t0 )) s): cache anterior mantido"
  fi
  exit 0
fi

# kill switch or explicit fresh → live read (still refreshes the cache for others)
if [ "${GC_SESSION_CACHE_OFF:-0}" = "1" ] || [ "$FRESH" = "1" ]; then
  _refresh_and_emit
fi

# fast path: a fresh-enough cache serves without touching Dolt (the common case)
if [ "$(_cache_age)" -lt "$TTL" ]; then
  _serve_cache
fi

# stale/absent → become the single refresher, or ride someone else's refresh
if _try_lock; then
  trap '_unlock' EXIT
  # re-check under lock: a refresher just ahead of us may have published
  _age="$(_cache_age)"
  if [ "$_age" -lt "$TTL" ]; then _serve_cache; fi
  # ga-7vhjr3m (MAX_AGE = watcher mode): the refresh is ALWAYS detached; the caller gets the cache if it is within MAX_AGE, else UNKNOWN.
  if [ "$MAX_AGE" -gt 0 ]; then
    trap - EXIT
    nohup bash "$0" --bg-refresh </dev/null >>"$BG_LOG" 2>&1 &
    printf '%s' "$!" > "$LOCKDIR/pid" 2>/dev/null
    _cache_usable && _serve_cache
    _unknown "no cache within the ceiling; a detached refresh is running"
  fi
  # ga-9m8pn3b.2 (opt-in): stale but within the caller's limit → serve now, refresh detached.
  # The detached child INHERITS the lock (we drop our EXIT trap) and releases it itself.
  if [ "$STALE_OK_SEC" -gt 0 ] && [ "$_age" -le "$STALE_OK_SEC" ] && _cache_looks_valid; then
    if _out="$(cat "$CACHE" 2>/dev/null)" && [ -n "$_out" ]; then
      trap - EXIT
      nohup bash "$0" --bg-refresh </dev/null >>"$BG_LOG" 2>&1 &
      printf '%s' "$!" > "$LOCKDIR/pid" 2>/dev/null   # hand the lock to the child's pid before this process exits
      printf '%s\n' "$_out"; exit 0
    fi
  fi
  _refresh_and_emit
else
  # another process is refreshing. Serve current cache if we have one (a hair stale is
  # fine + fail-open); else wait briefly for the publish, then serve or go live.
  _cache_usable && _serve_cache
  _wait_for_peer_publish
  # ga-7vhjr3m: a caller that set MAX_AGE never makes an uncoordinated live call (that is the storm): no usable cache and no publish = unknown.
  if [ "$MAX_AGE" -gt 0 ]; then _unknown "another process is refreshing and nothing usable was published within ${LOCK_WAIT_SEC}s"; fi
  _live                                       # last resort: refresher never produced
fi
