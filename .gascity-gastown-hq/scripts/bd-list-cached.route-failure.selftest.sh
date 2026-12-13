#!/usr/bin/env bash
# bd-list-cached.route-failure.selftest.sh — ga-vt8x2xu: the routes.jsonl read of bd-list-cached.sh FAILS → the call goes out
# exactly as it came (the inert state): never a guessed store. Companion of bd-list-cached.route.selftest.sh (locked by repro-lock,
# so the failure cases live here). Every case injects one failure of `_home_store_of`'s read and asserts the argv is untouched.
#
# Run: bash bd-list-cached.route-failure.selftest.sh     Exit 0 iff every assertion holds.
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SHIM="${BD_LIST_CACHED_PATH:-$HERE/bd-list-cached.sh}"
P=0; F=0
ok()  { echo "  ok: $*"; P=$((P+1)); }
bad() { echo "  BAD: $*"; F=$((F+1)); }
check() { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1 (expected '$2', got '$3')"; fi; }

T="$(mktemp -d "${TMPDIR:-/tmp}/bd-route-fail.XXXXXX")" || exit 2
trap 'chmod -R u+rwx "$T" 2>/dev/null; rm -rf "$T"' EXIT
T="$(cd -P "$T" && pwd -P)"
CITY="$T/city"; WA="$T/wa_rig"
mkdir -p "$CITY/.beads" "$WA" "$T/stubbin"
good_routes() { rm -rf "$CITY/.beads/routes.jsonl"; chmod u+rwx "$CITY/.beads" 2>/dev/null; printf '{"prefix":"ga","path":"."}\n{"prefix":"wa","path":"../wa_rig"}\n' > "$CITY/.beads/routes.jsonl"; }
CALLS="$T/calls.log"
printf '#!/usr/bin/env bash\necho "$*" >> "%s"\necho "[{\\"id\\":\\"stub\\"}]"\n' "$CALLS" > "$T/bd"; chmod +x "$T/bd"
run() { : > "$CALLS"; GC_CITY="$CITY" BD_BIN="$T/bd" BD_CACHE_DIR="$T/cache" BD_CACHE_OFF=1 bash "$SHIM" "$@" >/dev/null 2>&1; cat "$CALLS"; }
UNTOUCHED="-C $CITY show wa-x --json"

good_routes
check "F0  control: the same call IS routed when the read works"        "-C $WA show wa-x --json" "$(run -C "$CITY" show wa-x --json)"
good_routes; chmod 000 "$CITY/.beads/routes.jsonl"
check "F1  routes.jsonl unreadable (mode 000): untouched"                "$UNTOUCHED" "$(run -C "$CITY" show wa-x --json)"
chmod 644 "$CITY/.beads/routes.jsonl"
rm -f "$CITY/.beads/routes.jsonl"; mkdir "$CITY/.beads/routes.jsonl"
check "F2  routes.jsonl is a directory (read fails): untouched"          "$UNTOUCHED" "$(run -C "$CITY" show wa-x --json)"
rmdir "$CITY/.beads/routes.jsonl"
: > "$CITY/.beads/routes.jsonl"
check "F3  routes.jsonl empty: untouched"                                "$UNTOUCHED" "$(run -C "$CITY" show wa-x --json)"
printf '{"prefix":"wa"\n\x00\x01garbage\n{"path":"../wa_rig","prefix":"wa"}\n' > "$CITY/.beads/routes.jsonl"
check "F4  corrupt / reordered lines: untouched, never guessed"          "$UNTOUCHED" "$(run -C "$CITY" show wa-x --json)"
good_routes
printf '#!/bin/sh\nexit 1\n' > "$T/stubbin/sed"; chmod +x "$T/stubbin/sed"
check "F5  the sed that reads the file exits non-zero: untouched"        "$UNTOUCHED" "$(PATH="$T/stubbin:$PATH" run -C "$CITY" show wa-x --json)"
rm -f "$T/stubbin/sed"
good_routes; chmod 000 "$CITY/.beads"
check "F6  .beads directory unreadable: untouched"                       "$UNTOUCHED" "$(run -C "$CITY" show wa-x --json)"
chmod 755 "$CITY/.beads"
good_routes; rm -rf "$WA"
check "F7  listed store directory is gone: untouched"                    "$UNTOUCHED" "$(run -C "$CITY" show wa-x --json)"

echo "bd-list-cached route-failure selftest: PASS=$P FAIL=$F"
[ "$F" -eq 0 ]
