#!/usr/bin/env bash
# gc-session-list-callers.behavior.selftest.sh (ga-7vhjr3m) — what the cached session list does to its readers when it does NOT know.
#
# ## Contents
#   Why · Parts · Run
#
# WHY. gc-session-list-callers.selftest.sh (locked) proves the five periodic callers go through the shim. This file proves the other half of the
# contract: the shim answers UNKNOWN (rc≠0, no stdout) when it has nothing within its age ceiling, and every reader treats that as "não sei" —
# never as "nobody is up".
#
# PARTS
#   1. shim, real script + stub gc: cold start = unknown + ONE detached refresh that publishes; the next call serves the cache; N callers = 1 live read.
#   2. heartbeat (python): session_list() three-state; unknown tick = no spawn, tracked repair dogs kept, session-rot not judged.
#   3. watchdog (python): _session_roster()/mayor_session() on unknown = (None, why)/None, a read empty roster = ([], None).
#   4. janitor (bash): _sessions_json on unknown = "{}" (provably-dead cannot fire on it), on a roster = the roster.
#
# RUN: bash scripts/gc-session-list-callers.behavior.selftest.sh   (≈20 s; on a loaded box give it 60)
set -u
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SHIM="$HERE/gc-session-list-cached.sh"
T="$(mktemp -d "${TMPDIR:-/tmp}/gslc-behavior.XXXXXX")"
trap 'rm -rf "$T"' EXIT
P=0; F=0
ok()  { P=$((P+1)); echo "  ✓ $1"; }
bad() { F=$((F+1)); echo "  ✗ $1"; }
chk() { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1 (got [$2], want [$3])"; fi; }

# ── 1. shim ──────────────────────────────────────────────────────────────────
echo "1. shim: cold start with a ceiling is unknown + one detached refresh"
cat > "$T/gc" <<EOF
#!/bin/bash
echo x >> "$T/live.calls"
sleep 2
printf '{"sessions":[{"id":"s1","session_name":"a-s1","state":"active"}]}'
EOF
chmod +x "$T/gc"
export GC_SESSION_CACHE_DIR="$T/cache" GC_SESSION_GC_BIN="$T/gc" GC_SESSION_CACHE_TTL=60 GC_SESSION_CACHE_MAX_AGE=120
out=$(bash "$SHIM" 2>/dev/null); rc=$?
chk "cold start: rc≠0" "$([ "$rc" != 0 ] && echo y || echo n)" "y"
chk "cold start: nothing on stdout (not '[]', not '{}')" "$out" ""
# 3 more callers while the detached refresh is still running: none may start a second live read
for _ in 1 2 3; do bash "$SHIM" >/dev/null 2>&1 & done; wait $(jobs -p | tr '\n' ' ') 2>/dev/null
for _ in $(seq 1 40); do ls "$T"/cache/* >/dev/null 2>&1 && grep -q s1 "$T"/cache/* 2>/dev/null && break; sleep 0.5; done
out=$(bash "$SHIM" 2>/dev/null); rc=$?
chk "after the detached refresh published: served, rc=0" "$rc" "0"
chk "after the refresh: the roster is the stub's" "$(printf '%s' "$out" | grep -c s1)" "1"
chk "4 callers around one cold start = ONE live read" "$(wc -l < "$T/live.calls" | tr -d ' ')" "1"

echo "1b. shim: a failing gc with an ancient cache is unknown, not the old roster"
mkdir -p "$T/cache2"; printf '{"sessions":[{"id":"old"}]}' > "$T/cache2/session-list.json" 2>/dev/null
# make every file in the cache dir ancient, whatever name the shim gave its file
for f in "$T"/cache2/*; do touch -t 202001010000 "$f"; done
printf '#!/bin/bash\nexit 1\n' > "$T/gc-fail"; chmod +x "$T/gc-fail"
out=$(GC_SESSION_CACHE_DIR="$T/cache2" GC_SESSION_GC_BIN="$T/gc-fail" GC_SESSION_CACHE_MAX_AGE=120 bash "$SHIM" --fresh 2>/dev/null); rc=$?
chk "ancient cache + gc down: rc≠0" "$([ "$rc" != 0 ] && echo y || echo n)" "y"
chk "ancient cache + gc down: no stdout" "$out" ""
unset GC_SESSION_CACHE_DIR GC_SESSION_GC_BIN GC_SESSION_CACHE_TTL GC_SESSION_CACHE_MAX_AGE

# ── 2/3. python readers ──────────────────────────────────────────────────────
echo "2-3. heartbeat + watchdog readers"
GC_CITY_PATH="$T/city" python3 -I - "$HERE" <<'PY' > "$T/py.out" 2>&1
import importlib.util, subprocess, sys
here = sys.argv[1]
def load(name, fn):
    sp = importlib.util.spec_from_file_location(name, here + "/" + fn)
    m = importlib.util.module_from_spec(sp); sys.modules[name] = m; sp.loader.exec_module(m); return m
hb = load("hb", "pipeline-throughput-heartbeat.py")
wd = load("wd", "gate-recovery-watchdog.py")
res = []
def t(label, cond): res.append(("PASS " if cond else "FAIL ") + label)
def cp(rc, out): return subprocess.CompletedProcess([], rc, out, "")

# heartbeat.session_list: three answers
for label, r, want in (
    ("hb unknown: rc≠0 → None", cp(1, ""), None),
    ("hb unknown: sh() None → None", None, None),
    ("hb unreadable: not JSON → None", cp(0, "boom"), None),
    ("hb unreadable: JSON without a sessions list → None", cp(0, '{"ok":false}'), None),
    ("hb empty body → None", cp(0, ""), None),
    ("hb read, nobody up: [] stays []", cp(0, '{"sessions":[]}'), []),
    ("hb read, bare array", cp(0, '[{"id":"a"}]'), [{"id": "a"}]),
):
    hb.sh = (lambda a, timeout=20, stdin=None, _r=r: _r)
    got = hb.session_list()
    t(label, got == want and (want is None) == (got is None))

# heartbeat.run_tick with an UNKNOWN list: confirmed finding → no spawn, tracked kept, session-rot untouched
spawned = []
hb.session_list = lambda: None
hb.detect = lambda now, sessions=None: [("pilot", "stall (test)")]
hb.snapshot = lambda k, r: "/dev/null"
hb.notify = lambda m, p: None
hb.spawn_repair_agent = lambda k, r, d: (spawned.append(k) or "dog-new")
hb._tsw_flow_authority_active = lambda now: False
state = hb.new_state(); state["pilot"]["pending"] = hb.CONFIRM_TICKS      # already confirmed on earlier ticks
state["session-rot"]["cycles"] = 2
tracked = {"dog-live"}
hb.run_tick(1e9, state, 0.0, tracked)
t("hb unknown tick: NO repair dog spawned", spawned == [])
t("hb unknown tick: tracked repair dogs kept (not pruned to zero)", tracked == {"dog-live"})
t("hb unknown tick: session-rot counters not reset as if recovered", state["session-rot"]["cycles"] == 2)
# control: the same finding with a KNOWN empty list does spawn (the test would be vacuous otherwise)
hb.session_list = lambda: []
state = hb.new_state(); state["pilot"]["pending"] = hb.CONFIRM_TICKS
hb.run_tick(1e9, state, 0.0, set())
t("hb control: a KNOWN empty list + confirmed finding does spawn", spawned == ["pilot"])

# watchdog roster
for label, r, want_none in (
    ("wd unknown: rc≠0 → roster None", cp(1, ""), True),
    ("wd unknown: sh() None → roster None", None, True),
    ("wd unreadable: not JSON → roster None", cp(0, "boom"), True),
    ("wd error envelope → roster None", cp(0, '{"ok":false,"sessions":[]}'), True),
):
    wd.sh = (lambda a, timeout=20, stdin=None, _r=r: _r)
    roster, why = wd._session_roster()
    t(label, (roster is None) == want_none and bool(why))
    t(label.split(":")[0] + ": mayor_session() on it is None (wakes nobody)", wd.mayor_session() is None)
wd.sh = lambda a, timeout=20, stdin=None: cp(0, '{"sessions":[]}')
roster, why = wd._session_roster()
t("wd read, nobody up: ([], None) — a measurement, not unknown", roster == [] and why is None)
wd.sh = lambda a, timeout=20, stdin=None: cp(0, '{"sessions":[{"id":"m1","template":"gastown.mayor"}]}')
t("wd mayor_session() finds the Mayor in a read roster", wd.mayor_session() == "m1")
print("\n".join(res))
PY
while IFS= read -r l; do
  case "$l" in PASS*) ok "${l#PASS }" ;; FAIL*) bad "${l#FAIL }" ;; *) echo "    $l" ;; esac
done < "$T/py.out"
grep -q "^PASS\|^FAIL" "$T/py.out" || bad "python part produced no verdicts"

# ── 4. janitor ───────────────────────────────────────────────────────────────
echo "4. janitor: _sessions_json on unknown / on a roster"
JAN="$HERE/lifecycle-coherence-janitor.sh"
printf '#!/bin/bash\nexit 1\n' > "$T/shim-unknown"
printf '#!/bin/bash\nprintf %%s '"'"'{"sessions":[{"id":"j1"}]}'"'"'\n' > "$T/shim-roster"
for v in unknown roster; do
  r=$( _SESSIONS_JSON=""; GC=true; LCJ_SESSION_LIST_SHIM="$T/shim-$v"
       eval "$(sed -n '/^_sessions_json() {/,/^}/p' "$JAN")"; _sessions_json )
  case "$v" in
    unknown) chk "janitor unknown → '{}' (no sessions in it: provably-dead stays false)" "$r" "{}" ;;
    roster)  chk "janitor roster → the roster, unchanged" "$r" '{"sessions":[{"id":"j1"}]}' ;;
  esac
done

echo
echo "gc-session-list-callers.behavior.selftest: PASS=$P FAIL=$F"
[ "$F" = 0 ]
