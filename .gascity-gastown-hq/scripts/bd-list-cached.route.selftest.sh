#!/usr/bin/env bash
# bd-list-cached.route.selftest.sh — ga-vt8x2xu (P0, dano ao vivo).
#
# THE BUG. bd-list-cached.sh is the read shim of 8 daemons (gate-recovery-watchdog, approved-state-reconciler,
# auto-rehome-janitor, gate-marker-rehome-janitor, gate_queue_backlog, sling-task-janitor, machine-utilization-sampler,
# throughput-stall-watchdog). They call it as `bd-list-cached.sh -C <hq> show <wa-/ps-/… id> --json`. `bd -C <hq> show`
# does NOT route by prefix: it misses in HQ, then runs bd's partial-id fallback (`LIKE '%<suffix>%'` over ALL ~62k HQ
# issues, 20-33 s, 3-6 at once) and still answers rc=1, because the bead lives in the rig store. The shim passed argv
# through untouched, so every wa-/ps- read of those daemons paid the scan AND read nothing.
#
# THE FIX. In the shim, a `show` of ONE id whose prefix routes.jsonl lists at a store other than HQ, asked of HQ (-C names
# $GC_CITY), is asked of that store instead. Every other call is untouched: list/query, ga- ids, an unlisted prefix, no
# routes file, a -C that is not HQ, several ids at once.
#
# Falsifiable: against the pre-fix shim S1/S1b/S8/S9/S10 fail (argv reaches bd unchanged):
#   BD_LIST_CACHED_PATH=<pre-fix bd-list-cached.sh> bash bd-list-cached.route.selftest.sh
#
# Conventions: PATH-free (the shim runs the stub through BD_BIN), bash 3.2-safe. Exit 0 iff every assertion holds.

set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SHIM="${BD_LIST_CACHED_PATH:-$HERE/bd-list-cached.sh}"

P=0; F=0
ok()  { echo "  ok: $*"; P=$((P+1)); }
bad() { echo "  BAD: $*"; F=$((F+1)); }
check() { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1 (expected '$2', got '$3')"; fi; }

T="$(mktemp -d "${TMPDIR:-/tmp}/bd-route.XXXXXX")" || exit 2
trap 'rm -rf "$T"' EXIT
T="$(cd -P "$T" && pwd -P)"
CITY="$T/city"; WA="$T/wa_rig"; LX="$T/elsewhere/lexbh"
mkdir -p "$CITY/.beads" "$WA" "$LX"
write_routes() {
  printf '{"prefix":"ga","path":"."}\n{"prefix":"wa","path":"../wa_rig"}\n{"prefix":"lx","path":"%s"}\n' "$LX" > "$CITY/.beads/routes.jsonl"
}
write_routes

CALLS="$T/calls.log"
cat > "$T/bd" <<STUB
#!/usr/bin/env bash
echo "\$*" >> "$CALLS"
echo '[{"id":"stub"}]'
STUB
chmod +x "$T/bd"

# run <args...> — runs the shim with the cache OFF (routing must precede it) and prints the argv bd received
run() {
  : > "$CALLS"
  GC_CITY="$CITY" BD_BIN="$T/bd" BD_CACHE_DIR="$T/cache" BD_CACHE_OFF=1 bash "$SHIM" "$@" >/dev/null 2>&1
  cat "$CALLS"
}

echo "S  bd-list-cached.sh routes a foreign-prefix show away from HQ"
check "S1  hq show wa-x → the wa store"                 "-C $WA show wa-x --json"        "$(run -C "$CITY" show wa-x --json)"
check "S1b flag before the id is still routed"          "-C $WA show --json wa-x"        "$(run -C "$CITY" show --json wa-x)"
check "S1c -C with a trailing slash is still HQ"        "-C $WA show wa-x --json"        "$(run -C "$CITY/" show wa-x --json)"
check "S2  ga- id stays on HQ"                          "-C $CITY show ga-x --json"      "$(run -C "$CITY" show ga-x --json)"
check "S3  prefix not in routes stays on HQ"            "-C $CITY show zz-x --json"      "$(run -C "$CITY" show zz-x --json)"
check "S4  -C already a rig store is kept"              "-C $WA show wa-x --json"        "$(run -C "$WA" show wa-x --json)"
check "S5  list is never touched"                       "-C $CITY list --json -l wa-x"   "$(run -C "$CITY" list --json -l wa-x)"
check "S6  two ids at once are never guessed at"        "-C $CITY show wa-a wa-b --json" "$(run -C "$CITY" show wa-a wa-b --json)"
check "S7  child id with dots routes by its prefix"     "-C $WA show wa-bmmeoz.3.3 --json" "$(run -C "$CITY" show wa-bmmeoz.3.3 --json)"
check "S8  absolute path in routes.jsonl"               "-C $LX show lx-q --json"        "$(run -C "$CITY" show lx-q --json)"
rm -f "$CITY/.beads/routes.jsonl"
check "S9  no routes file: untouched (fail-open)"       "-C $CITY show wa-x --json"      "$(run -C "$CITY" show wa-x --json)"
write_routes
printf 'not json at all\n' > "$CITY/.beads/routes.jsonl"
check "S9b unreadable routes file: untouched (fail-open)" "-C $CITY show wa-x --json"    "$(run -C "$CITY" show wa-x --json)"
write_routes
rmdir "$WA"
check "S9c listed store directory missing: untouched"   "-C $CITY show wa-x --json"      "$(run -C "$CITY" show wa-x --json)"
mkdir -p "$WA"

echo "C  the cache key follows the routed call"
: > "$CALLS"
for _ in 1 2 3; do GC_CITY="$CITY" BD_BIN="$T/bd" BD_CACHE_DIR="$T/cache2" BD_CACHE_TTL=60 bash "$SHIM" -C "$CITY" show wa-x --json >/dev/null 2>&1; done
check "S10 three cached calls → one live bd call, on the wa store" "-C $WA show wa-x --json" "$(cat "$CALLS")"

echo "bd-list-cached route selftest: PASS=$P FAIL=$F"
[ "$F" -eq 0 ]
