#!/usr/bin/env bash
# pilot-dispatcher.routes-unreadable.selftest.sh — ga-vucnwf3 (RARO do gate em ga-vt8x2xu, run ga-3iuczau).
#
# TWO LATENT DEFECTS the gate approved ga-vt8x2xu with (neither triggers in normal operation today):
#
#  1. INVISIBLE FAIL-OPEN. `_pilot_bead_home_store` reads $GC_CITY/.beads/routes.jsonl. When that file is hand-edited, corrupt or
#     unreadable the read FAILS and the helper prints nothing — the same thing it prints for "prefix not listed". Every caller then
#     falls back to the pre-routing walk (HQ asked first: the 20-33 s, 62k-bead scan that answers empty) with NO log line. Fail-open is
#     right; invisible is not: the city runs on the slow path and nobody can tell why. FIX: a failed read leaves ONE line on stderr
#     ("routes unreadable ..."); "no file" and "prefix not listed" stay quiet (those are answers, not failures), and the callers must
#     not swallow the line (2>/dev/null on the call sites hid it).
#
#  2. FOREIGN PREFIXES THAT LIVE IN HQ. ~9 open agent beads live in HQ with another rig's prefix (ps-property_scrapers-crew-*, lx-lexbh-*).
#     routes.jsonl says `ps` -> the ps rig, so `_topup_pending_store` asked ONLY the ps store, missed, and gave up: "cannot find" for a
#     bead that exists. No caller asks for them today; a future one would get a wrong answer. FIX: when the HOME store was asked and gave a
#     CLEAN miss, ask HQ once. The real bd (1.1.0) prints the SAME stdout (rc 1 + {"error":"no issues found matching the provided IDs"}) for a
#     clean miss AND for a resolve/Dolt error (i/o timeout, ambiguous id); ONLY stderr tells them apart: 'Error fetching <id>: no issue found
#     matching "<id>"' = miss, anything else (or no stderr text at all) = cannot tell. A home store that FAILED is "cannot tell":
#     HQ is NOT asked — a scan on top of a store that is already struggling is the load amplifier ga-vt8x2xu removed.
#
# Parts:  A  _pilot_bead_home_store observability (corrupt / unreadable fail loudly; no file / unlisted / healthy stay quiet).
#         B  the callers keep the line (_topup_pending_store, _ownership_guard_flag_orphan_branch) and keep their fail-open result.
#         C  foreign-prefix bead in HQ (clean miss -> HQ once; failed home store -> not asked; absent everywhere -> exactly one HQ ask;
#            home hit and "pool does not serve the home store" unchanged).
#
# Falsifiable: against the pre-fix dispatcher A1b/A1c/A2b/B2/B3 and C1/C1b/C3b fail (8 of 20; the rest are the controls that must not move):
#   PILOT_DISPATCHER_PATH=<pre-fix pilot-dispatcher.sh> bash pilot-dispatcher.routes-unreadable.selftest.sh
#
# Conventions: verbatim function extraction (awk) from the live dispatcher + PATH-stubbed bd/timeout inside the sandbox PATH
# (selftest-sandbox-path.lib.sh: the REAL bd cannot resolve). bash 3.2-safe. Exit 0 iff every assertion holds.
#
# Run:  bash packs/town-deltas/assets/pilot-dispatcher.routes-unreadable.selftest.sh

set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
DISPATCHER="${PILOT_DISPATCHER_PATH:-$HERE/pilot-dispatcher.sh}"
. "$HERE/selftest-sandbox-path.lib.sh" || { echo "FATAL: selftest-sandbox-path.lib.sh missing" >&2; exit 2; }

P=0; F=0
ok()  { echo "  ok: $*"; P=$((P+1)); }
bad() { echo "  BAD: $*"; F=$((F+1)); }
check() { # check <label> <expected> <got>
  if [ "$2" = "$3" ]; then ok "$1"; else bad "$1 (expected '$2', got '$3')"; fi
}

extract_fn() { awk -v fn="$1" '$0 == fn"() {" { p=1 } p { print; if ($0 == "}") exit }' "$2"; }

T="$(mktemp -d "${TMPDIR:-/tmp}/routes-unreadable.XXXXXX")" || exit 2
trap 'chmod -R u+rwx "$T" 2>/dev/null; rm -rf "$T"' EXIT
T="$(cd -P "$T" && pwd -P)"
mkdir -p "$T/bin" "$T/city/.beads" "$T/wa_rig" "$T/ps_rig"
CITY="$T/city"; WA="$T/wa_rig"; PS="$T/ps_rig"
for s in "$CITY" "$WA" "$PS"; do mkdir -p "$s/issues"; done
ROUTES="$CITY/.beads/routes.jsonl"
write_routes()  { printf '{"prefix":"ga","path":"."}\n{"prefix":"wa","path":"../wa_rig"}\n{"prefix":"ps","path":"../ps_rig"}\n' > "$ROUTES"; chmod 644 "$ROUTES"; }
write_corrupt() { printf 'this is not json\n{"prefix":"wa","path":"../wa_rig"}\n' > "$ROUTES"; chmod 644 "$ROUTES"; }
write_routes

# ── a bd that answers like the real one: an id that lives in the store it is pointed at (-C) -> rc 0 + [{id}]; a CLEAN miss ->
#    rc 1 + {"error":"no issues found matching the provided IDs"} (measured on the real bd, 14/12) and logged as a SCAN (the partial-id
#    LIKE over the whole store); a store holding a `.fail` file -> prints nothing and exits with the rc in it (124 = `timeout` fired) ──
CALLS="$T/calls.log"
cat > "$T/bin/bd" <<'STUB'
#!/usr/bin/env bash
dir=""; if [ "${1:-}" = "-C" ]; then dir="$2"; shift 2; fi
sub="${1:-}"; shift || true
pos=(); for a in "$@"; do case "$a" in -*) ;; *) pos+=("$a") ;; esac; done
id="${pos[0]:-}"; [ "$sub" = "label" ] && id="${pos[1]:-}"
case "$sub" in
  show)
    echo "show|$dir|$id" >> "$BD_CALLS"
    if [ -f "$dir/.fail" ]; then echo "scan|$dir|$id" >> "$BD_CALLS"; exit "$(cat "$dir/.fail")"; fi
    # ga-vucnwf3 (gate ga-dcu9wg3, blocking 2): the failure the real bd 1.1.0 actually produces — a resolve/Dolt error prints the SAME stdout as a
    # clean miss (rc 1 + the "no issues found" JSON); only stderr tells them apart ('Error fetching <id>: <text>'). `.failerr` holds <text>; an EMPTY
    # file = rc 1 + the clean-miss JSON and NO stderr line at all (the third state: nothing to tell the two apart by).
    if [ -f "$dir/.failerr" ]; then
      echo "scan|$dir|$id" >> "$BD_CALLS"
      printf '{\n  "error": "no issues found matching the provided IDs",\n  "schema_version": 1\n}\n'
      [ -s "$dir/.failerr" ] && echo "Error fetching $id: $(cat "$dir/.failerr")" >&2
      exit 1
    fi
    if [ -f "$dir/issues/$id" ]; then
      printf '[{"id":"%s","labels":[%s]}]\n' "$id" "$(awk 'BEGIN{ORS=""} NF{ if (n++) print ","; printf "\"%s\"", $0 }' "$dir/issues/$id")"
      exit 0
    fi
    echo "scan|$dir|$id" >> "$BD_CALLS"
    printf '{\n  "error": "no issues found matching the provided IDs",\n  "schema_version": 1\n}\n'
    echo "Error fetching $id: no issue found matching \"$id\"" >&2     # the real bd's clean-miss line (measured 14/12, bd 1.1.0)
    exit 1 ;;
  label)
    echo "label|$dir|$id" >> "$BD_CALLS"
    [ -f "$dir/issues/$id" ] || exit 1
    echo "${pos[2]:-}" >> "$dir/issues/$id"; exit 0 ;;
  comment)
    echo "comment|$dir|$id" >> "$BD_CALLS"
    [ -f "$dir/issues/$id" ] || exit 1
    echo "$id" >> "$dir/comments.log"; exit 0 ;;
esac
exit 0
STUB
chmod +x "$T/bin/bd"
cat > "$T/bin/timeout" <<'STUB'
#!/usr/bin/env bash
shift; exec "$@"
STUB
chmod +x "$T/bin/timeout"
export BD_CALLS="$CALLS"
sandbox_path_init "$T" jq awk grep cat sed tr head dirname basename date || { echo "FATAL: sandbox" >&2; exit 2; }
SP="$T/bin:$SANDBOX_PATH"

# ── the functions under test, verbatim from the dispatcher (a helper the pre-fix file lacks is simply not defined) ───────────────
for fn in _pilot_routes_unreadable_note _pilot_bead_home_store _pilot_show_store _ownership_guard_flag_orphan_branch _topup_pending_store; do
  src="$(extract_fn "$fn" "$DISPATCHER")"
  if [ -n "$src" ]; then eval "$src"; else echo "  note: $fn not defined in $(basename "$DISPATCHER")"; fi
done
_topup_rig_serves_pool() { return 0; }
export GC_CITY="$CITY"
unset PILOT_TEST_NOOP_ORPHAN_FLAG
DETAIL=$'/some/repo\tcrew/x/wa-x\t9'
ERR="$T/stderr.txt"
FOREIGN="ps-property_scrapers-crew-x"     # an agent bead: prefix `ps`, but it lives in HQ

reset() { : > "$CALLS"; : > "$ERR"; rm -f "$CITY"/comments.log "$WA"/comments.log "$PS"/comments.log "$CITY"/.fail "$WA"/.fail "$PS"/.fail "$CITY"/.failerr "$WA"/.failerr "$PS"/.failerr
          rm -f "$CITY"/issues/* "$WA"/issues/* "$PS"/issues/*; write_routes; }
issue() { : > "$1/issues/$2"; echo open > "$1/issues/$2"; }     # issue <store> <id>
n_calls() { grep -c -E "$1" "$CALLS" 2>/dev/null || true; }
err_lines() { grep -c 'routes unreadable' "$ERR" 2>/dev/null || true; }

echo "A  _pilot_bead_home_store — a FAILED read of routes.jsonl is not silent; an ANSWER of none is"
reset; write_corrupt
GOT="$(PATH="$SP" _pilot_bead_home_store wa-x 2>"$ERR")"
check "A1  corrupt routes.jsonl: nothing printed on stdout (no guessed store)"  ""  "$GOT"
check "A1b corrupt routes.jsonl: ONE 'routes unreadable' line on stderr"        "1" "$(err_lines)"
check "A1c the line names the bead it could not place"                          "1" "$(grep -c 'wa-x' "$ERR" 2>/dev/null || true)"
reset
if [ "$(id -u)" = "0" ]; then
  echo "  note: A2 skipped (root reads a mode-000 file)"
else
  chmod 000 "$ROUTES"
  GOT="$(PATH="$SP" _pilot_bead_home_store wa-x 2>"$ERR")"
  check "A2  routes.jsonl present but unreadable: nothing on stdout"            ""  "$GOT"
  check "A2b routes.jsonl present but unreadable: ONE 'routes unreadable' line" "1" "$(err_lines)"
  chmod 644 "$ROUTES"
fi
reset; rm -f "$ROUTES"
GOT="$(PATH="$SP" _pilot_bead_home_store wa-x 2>"$ERR")"
check "A3  no routes file at all (single-store city): quiet, nothing printed"   "|0" "$GOT|$(err_lines)"
reset; : > "$ROUTES"
GOT="$(PATH="$SP" _pilot_bead_home_store wa-x 2>"$ERR")"
check "A3b routes.jsonl truncated to 0 bytes: nothing on stdout, ONE line (not read as 'prefix not listed')" "|1" "$GOT|$(err_lines)"
reset; : > "$T/empty.jsonl"; rm -f "$ROUTES"; ln -s "$T/empty.jsonl" "$ROUTES"
GOT="$(PATH="$SP" _pilot_bead_home_store wa-x 2>"$ERR")"
check "A3b2 routes.jsonl is a symlink to a 0-byte file: same ONE line"           "|1" "$GOT|$(err_lines)"
rm -f "$ROUTES"
reset
if [ "$(id -u)" = "0" ]; then
  echo "  note: A3c skipped (root searches a mode-000 directory)"
else
  chmod 000 "$CITY/.beads"
  GOT="$(PATH="$SP" _pilot_bead_home_store wa-x 2>"$ERR")"
  check "A3c .beads not searchable (routes.jsonl cannot even be looked up): nothing on stdout, ONE line" "|1" "$GOT|$(err_lines)"
  chmod 755 "$CITY/.beads"
fi
reset
GOT="$(PATH="$SP" _pilot_bead_home_store zz-q 2>"$ERR")"
check "A4  prefix not listed: quiet, nothing printed"                            "|0" "$GOT|$(err_lines)"
reset
GOT="$(PATH="$SP" _pilot_bead_home_store wa-x 2>"$ERR")"
check "A5  healthy routes: the home store is printed, quiet"                     "$WA|0" "$GOT|$(err_lines)"

echo "B  the callers keep the line and keep their fail-open result"
reset; write_corrupt; issue "$WA" wa-x
export _TOPUP_RIG_PATHS="$WA"
GOT="$(PATH="$SP" _topup_pending_store wa-worker wa-x 2>"$ERR")"
check "B1  _topup_pending_store, corrupt routes: the old walk still finds it"    "$WA" "$GOT"
check "B2  _topup_pending_store, corrupt routes: the line reaches stderr"        "1" "$(err_lines)"
reset; write_corrupt; issue "$WA" wa-x
PATH="$SP" _ownership_guard_flag_orphan_branch wa-x "$CITY" "$DETAIL" 2>"$ERR" >/dev/null
check "B3  _ownership_guard_flag_orphan_branch, corrupt routes: the line reaches stderr" "1" "$(err_lines)"
check "B3b the flag attempt still went to HQ as before (fail-open unchanged)"    "1" "$(n_calls "^show\|$CITY\|wa-x")"

echo "C  a foreign-prefix bead that lives in HQ"
reset; issue "$CITY" "$FOREIGN"
export _TOPUP_RIG_PATHS="$PS"
GOT="$(PATH="$SP" _topup_pending_store wa-worker "$FOREIGN" 2>"$ERR"; echo "rc=$?")"
# the store is printed with printf '%s' (no newline), so the rc line from `echo` lands right after it: exactly "<store>rc=0"
check "C1  home store (ps) cleanly misses: the bead is found in HQ"              "${CITY}rc=0" "$GOT"
check "C1b the home store was asked first, HQ exactly once"                      "1|1" "$(n_calls "^show\|$PS\|$FOREIGN")|$(n_calls "^show\|$CITY\|$FOREIGN")"
reset; issue "$CITY" "$FOREIGN"; echo 124 > "$PS/.fail"
GOT="$(PATH="$SP" _topup_pending_store wa-worker "$FOREIGN" 2>"$ERR"; echo "rc=$?")"
check "C2  home store FAILED (timeout): cannot tell, rc 1"                       "rc=1" "${GOT##*$'\n'}"
check "C2b home store FAILED: HQ is NOT asked (no scan on top of a struggling store)" "0" "$(n_calls "\|$CITY\|$FOREIGN")"
# C2c-C2e: the failures the real bd produces (rc 1 + the SAME clean-miss JSON on stdout; only stderr differs). Each one must be "cannot tell": rc 1, HQ not asked.
reset; issue "$CITY" "$FOREIGN"; printf '%s' 'get issue: dolt read: i/o timeout' > "$PS/.failerr"
GOT="$(PATH="$SP" _topup_pending_store wa-worker "$FOREIGN" 2>"$ERR"; echo "rc=$?")"
check "C2c home store i/o timeout (rc 1 + clean-miss JSON, error only on stderr): rc 1, HQ NOT asked" "rc=1|0" "${GOT##*$'\n'}|$(n_calls "\|$CITY\|$FOREIGN")"
reset; issue "$CITY" "$FOREIGN"; printf '%s' "ambiguous issue ID: \"$FOREIGN\" matches 2 issues: [a b]" > "$PS/.failerr"
GOT="$(PATH="$SP" _topup_pending_store wa-worker "$FOREIGN" 2>"$ERR"; echo "rc=$?")"
check "C2d home store resolve error (ambiguous id): rc 1, HQ NOT asked"          "rc=1|0" "${GOT##*$'\n'}|$(n_calls "\|$CITY\|$FOREIGN")"
reset; issue "$CITY" "$FOREIGN"; : > "$PS/.failerr"
GOT="$(PATH="$SP" _topup_pending_store wa-worker "$FOREIGN" 2>"$ERR"; echo "rc=$?")"
check "C2e rc 1 + clean-miss JSON but NO stderr text (cannot tell): rc 1, HQ NOT asked" "rc=1|0" "${GOT##*$'\n'}|$(n_calls "\|$CITY\|$FOREIGN")"
reset
GOT="$(PATH="$SP" _topup_pending_store wa-worker ps-nowhere 2>"$ERR"; echo "rc=$?")"
check "C3  absent everywhere: rc 1"                                              "rc=1" "${GOT##*$'\n'}"
check "C3b absent everywhere: HQ asked once, no more"                            "1" "$(n_calls "^show\|$CITY\|ps-nowhere")"
reset; issue "$WA" wa-x
export _TOPUP_RIG_PATHS="$WA"
GOT="$(PATH="$SP" _topup_pending_store wa-worker wa-x 2>"$ERR")"
check "C4  a wa- bead that lives in its home store: found there, HQ never asked"  "$WA|0" "$GOT|$(n_calls "\|$CITY\|wa-x")"
reset; issue "$WA" wa-x
export _TOPUP_RIG_PATHS=""
GOT="$(PATH="$SP" _topup_pending_store wa-worker wa-x 2>"$ERR"; echo "rc=$?")"
check "C5  home store not among the pool's stores: nobody was asked, HQ not asked" "rc=1|0" "${GOT##*$'\n'}|$(n_calls "\|$CITY\|wa-x")"

echo "routes.jsonl unreadable / foreign-prefix selftest: PASS=$P FAIL=$F"
[ "$F" -eq 0 ]
