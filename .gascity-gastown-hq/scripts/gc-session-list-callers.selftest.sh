#!/usr/bin/env bash
# gc-session-list-callers.selftest.sh — repro of ga-7vhjr3m (Mayor 13/12: Dolt "connection went away" 1600/h,
# `gc session list` = 45-79 s, 5+ watchers running it at the same time with no cache).
#
# Three things were wrong, and each part below fails on the code that existed before the fix:
#   A. five periodic watchers called `gc session list --json` DIRECTLY instead of through
#      scripts/gc-session-list-cached.sh (approved-state-reconciler, pipeline-throughput-heartbeat,
#      gate-recovery-watchdog, lifecycle-coherence-janitor, quality-gate-dispatcher). In the dispatcher only the two
#      AUTHOR-LIVENESS reads (author_is_alive, the dead-handoff check) move to the shim. Its other eight reads stay live
#      on purpose and are the allow-list below: the two admission-cap counts (fail-closed, "deliberately a fresh
#      query") and the six reviewer-lifecycle reads (Phase C roster/closed check/redelivery, the post-timeout dead-slot
#      check, the orphan-reap/headroom count, the ack-retry state) — they decide on reviewers the gate itself spawned
#      seconds ago, so a roster up to ~2 min old would make it over-spawn or reap a booting reviewer.
#   B. the shim's single-flight lock went stale after 30 s by AGE alone, while one refresh takes 50-79 s: a second and
#      third refresher started while the first was still running — the shim multiplied the very load it exists to cut.
#      A refresher that is still alive must keep its lock.
#   C. when the live read fails the shim served ANY old cache (fail-open without a ceiling), so a watcher read a
#      day-old list as "who is alive now". With GC_SESSION_CACHE_MAX_AGE set, too old = unknown: no stdout, rc != 0.
#
# Usage: bash scripts/gc-session-list-callers.selftest.sh        (runs in ~12 s, offline: `gc` is a stub on PATH)
set -u
HQ="$(cd "$(dirname "$0")/.." && pwd)"
SHIM="$HQ/scripts/gc-session-list-cached.sh"
pass=0; fail=0
ok()  { pass=$((pass+1)); echo "  ✓ $1"; }
bad() { fail=$((fail+1)); echo "  ✗ $1"; }

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

# ── A. the five callers go through the shim ──────────────────────────────────────────────────────────────────
echo "A. callers read the session list through the cache shim"
CALLERS="scripts/approved-state-reconciler.py scripts/pipeline-throughput-heartbeat.py scripts/gate-recovery-watchdog.py scripts/lifecycle-coherence-janitor.sh packs/town-deltas/assets/quality-gate-dispatcher.sh"
# vazio → (no direct call found in a file) = the file is clean; falhou/ilegível → a file that cannot be read is reported
# as a failure of THIS check, never as "clean".
python3 -I - "$HQ" $CALLERS <<'PY' > "$TMP/static.out" 2>&1
import re, sys
hq, files = sys.argv[1], sys.argv[2:]
# argv list literal in python; `gc|$GC|$GC_BIN ... session list --json` in shell. Prose, comments and the stub's case
# pattern (`*"session list --json"*)`) do not run anything and do not match.
PY_RE = re.compile(r'''\[[^\]\n]*["']session["']\s*,\s*["']list["']\s*,\s*["']--json["']''')
SH_RE = re.compile(r'''(\bgc\b|\$\{?GC(_BIN)?\}?"?)[^#\n]*\bsession list --json\b''')
# the quality-gate dispatcher's reads that stay live on purpose, keyed by the variable each one assigns to (the command text is
# identical everywhere, so the target is the only thing that tells the reviewer-lifecycle reads from the author-liveness ones):
#   admission cap (ga-z4jhda, fail-closed count of the global cap) ...... timeout 10 gc / GATE_SESSION_LIST_TIMEOUT_SECS
#   reviewer lifecycle ................................................ _gpcr_new, _pcc_sess_json, _rd_roster,
#                                                                       PC_SESS_JSON, REVIEWER_SESSIONS_RAW, ACK_SESS_JSON
# `sessions_json=` (author_is_alive) and `_sj=` (dead hand-off) are NOT here: they must use the shim.
ALLOW = ('timeout 10 gc --city "$GC_CITY" session list --json',
         '"${GATE_SESSION_LIST_TIMEOUT_SECS:-30}" gc --city "$GC_CITY" session list --json',
         '_gpcr_new=$(', '_pcc_sess_json=$(', '_rd_roster=$(', 'PC_SESS_JSON=$(', 'REVIEWER_SESSIONS_RAW=$(', 'ACK_SESS_JSON=$(')
bad = 0
for rel in files:
    try:
        text = open(hq + "/" + rel, encoding="utf-8", errors="replace").read()
    except OSError as e:
        print("UNREADABLE %s (%s)" % (rel, e)); bad += 1; continue
    direct = []
    for n, line in enumerate(text.splitlines(), 1):
        if line.lstrip().startswith("#"):
            continue
        m = (PY_RE if rel.endswith(".py") else SH_RE).search(line)
        if not m:
            continue
        if rel.endswith(".sh") and "#" in line[:m.start()]:
            continue
        if any(a in line for a in ALLOW):
            continue
        direct.append(n)
    uses = "gc-session-list-cached.sh" in text
    if direct:
        print("DIRECT %s lines %s" % (rel, direct)); bad += 1
    if not uses:
        print("NOSHIM %s" % rel); bad += 1
sys.exit(1 if bad else 0)
PY
if [ $? -eq 0 ]; then ok "no direct 'gc session list --json' left, all five name the shim"
else bad "callers still read the list directly: $(tr '\n' ';' < "$TMP/static.out" | cut -c1-600)"; fi

# ── stub gc on PATH: counts calls, can sleep, can fail ───────────────────────────────────────────────────────
STUB="$TMP/bin"; mkdir -p "$STUB"
cat > "$STUB/gc" <<'EOF'
#!/bin/bash
echo x >> "$GC_STUB_COUNT"
[ -n "${GC_STUB_SLEEP:-}" ] && sleep "$GC_STUB_SLEEP"
[ "${GC_STUB_FAIL:-0}" = "1" ] && exit 1
echo '{"sessions":[{"id":"a","name":"a","state":"active"}]}'
EOF
chmod +x "$STUB/gc"
export PATH="$STUB:$PATH"
export GC_STUB_COUNT="$TMP/count"
export GC_CITY="$TMP/city"; mkdir -p "$GC_CITY"

# ── B. a refresher that is still alive keeps its lock ────────────────────────────────────────────────────────
echo "B. single-flight: a live refresher is not displaced by a second one"
export GC_SESSION_CACHE_DIR="$TMP/cacheB"; mkdir -p "$GC_SESSION_CACHE_DIR"; : > "$GC_STUB_COUNT"
( GC_STUB_SLEEP=5 bash "$SHIM" > "$TMP/a.out" 2>/dev/null ) & pa=$!
sleep 3
# 3 s in, the first refresher is still inside its 5 s call. Lock-stale 2 s stands for "the call outlived the age limit"
# (30 s in production against 45-79 s calls). The second caller must wait for the publish, not start a new call.
( GC_STUB_SLEEP=5 GC_SESSION_LOCK_STALE_SEC=2 GC_SESSION_LOCK_WAIT_SEC=4 bash "$SHIM" > "$TMP/b.out" 2>/dev/null ) & pb=$!
wait "$pa" "$pb" 2>/dev/null
calls=$(wc -l < "$GC_STUB_COUNT" | tr -d ' ')
[ "$calls" = "1" ] && ok "one live read for two callers (the live refresher kept its lock)" \
                   || bad "a second refresher started while the first was still running: $calls live reads"
grep -q '"a"' "$TMP/b.out" 2>/dev/null && ok "the second caller got the list the first one published" \
                                      || bad "the second caller got no list"

# ── C. too old is unknown, not an answer ────────────────────────────────────────────────────────────────────
echo "C. a cache older than GC_SESSION_CACHE_MAX_AGE is never served as the current list"
export GC_SESSION_CACHE_DIR="$TMP/cacheC"; mkdir -p "$GC_SESSION_CACHE_DIR"
CACHE="$GC_SESSION_CACHE_DIR/session-list.json"
# old cache + live read fails + ceiling set → unknown (no stdout, rc != 0)
printf '%s' '{"sessions":[{"id":"old","name":"old"}]}' > "$CACHE"; touch -t 202001010000 "$CACHE"
out="$(GC_STUB_FAIL=1 GC_SESSION_CACHE_MAX_AGE=60 bash "$SHIM" 2>/dev/null)"; rc=$?
if [ "$rc" -ne 0 ] && [ -z "$out" ]; then ok "ancient cache + failing gc + MAX_AGE → rc=$rc, no stdout (unknown)"
else bad "served an ancient cache as the current list (rc=$rc, stdout=$(printf '%s' "$out" | cut -c1-60))"; fi
# control: a young-enough cache still fails open (the ceiling must not turn into a new way to be blind)
rm -f "$GC_SESSION_CACHE_DIR"/session-list.refresh.lock.d/pid 2>/dev/null; rmdir "$GC_SESSION_CACHE_DIR/session-list.refresh.lock.d" 2>/dev/null
printf '%s' '{"sessions":[{"id":"recent","name":"recent"}]}' > "$CACHE"; touch -t "$(date -v-100S +%Y%m%d%H%M.%S 2>/dev/null || date -d '-100 sec' +%Y%m%d%H%M.%S)" "$CACHE"
out="$(GC_STUB_FAIL=1 GC_SESSION_CACHE_MAX_AGE=300 bash "$SHIM" 2>/dev/null)"; rc=$?
if [ "$rc" -eq 0 ] && printf '%s' "$out" | grep -q '"recent"'; then ok "100 s old cache + failing gc + MAX_AGE=300 → still served (fail-open inside the ceiling)"
else bad "a cache inside the ceiling was refused (rc=$rc)"; fi
# control: no ceiling = the old behaviour, unchanged
printf '%s' '{"sessions":[{"id":"old","name":"old"}]}' > "$CACHE"; touch -t 202001010000 "$CACHE"
rm -f "$GC_SESSION_CACHE_DIR"/session-list.refresh.lock.d/pid 2>/dev/null; rmdir "$GC_SESSION_CACHE_DIR/session-list.refresh.lock.d" 2>/dev/null
out="$(GC_STUB_FAIL=1 bash "$SHIM" 2>/dev/null)"; rc=$?
if [ "$rc" -eq 0 ] && printf '%s' "$out" | grep -q '"old"'; then ok "no MAX_AGE → fail-open as before (callers that did not opt in see no change)"
else bad "default behaviour changed without the opt-in (rc=$rc)"; fi

echo "gc-session-list-callers selftest: PASS=$pass FAIL=$fail"
[ "$fail" -eq 0 ]
