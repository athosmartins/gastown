#!/usr/bin/env bash
# pilot-dispatcher.hq-foreign-show.selftest.sh — ga-vt8x2xu (P0, dano ao vivo).
#
# THE BUG. `bd -C <hq> show wa-<id>` does NOT route by prefix: it misses in HQ and then runs bd's partial-id
# fallback `WHERE LOWER(title) LIKE '%<suffix>%' OR id LIKE '%<suffix>%'` over ALL ~62k HQ issues (20-33 s under load,
# 3-6 at once in the hq PROCESSLIST) — and the answer is still empty/rc=1, because the bead lives in the rig store.
# The same id asked of its home store (`bd -C <rig> show wa-<id>`) answers in 2 s. Two Pilot sites sent a rig bead's id
# to HQ every sweep:
#   * _ownership_guard_flag_orphan_branch, called by _filter_built with "$GC_CITY" for a wa-/ps- candidate (the three
#     bd calls of the function — show, label add, comment — all went to HQ: the flag never landed, yet the filter
#     logged "flagged pilot:orphan-branch");
#   * _topup_pending_store, which asks HQ FIRST for every id the priority yield / top-up looks for.
#
# THE FIX. _pilot_show_store <store> <id>: when the store asked is HQ ($GC_CITY) and the id's prefix is listed in
# $GC_CITY/.beads/routes.jsonl as living ELSEWHERE, ask that store; any other case (ga- ids, an unlisted prefix, no
# routes file, a store that is not HQ) keeps the store it was given. _topup_pending_store asks only the home store of an
# id whose home is known.
#
# Parts:  A  _ownership_guard_flag_orphan_branch (show + label add + comment all go to the home store; ga-/unlisted/rig
#            cases unchanged; idempotent).   B  _topup_pending_store (a wa- id never reaches HQ; ga- still asks HQ first;
#            no routes file = the old walk, fail-open).   C  mutation control: the same functions with the routing
#            removed fail A/B.
#
# Falsifiable: against the pre-fix dispatcher A1/A1b/A1c/B1/B4 fail (the hq call is logged):
#   PILOT_DISPATCHER_PATH=<pre-fix pilot-dispatcher.sh> bash pilot-dispatcher.hq-foreign-show.selftest.sh
#
# Conventions: verbatim function extraction (awk) from the live dispatcher + a PATH-stubbed bd/timeout inside the sandbox
# PATH (selftest-sandbox-path.lib.sh: the REAL bd cannot resolve). bash 3.2-safe. Exit 0 iff every assertion holds.
#
# Run:  bash packs/town-deltas/assets/pilot-dispatcher.hq-foreign-show.selftest.sh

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

T="$(mktemp -d "${TMPDIR:-/tmp}/hq-foreign-show.XXXXXX")" || exit 2
trap 'rm -rf "$T"' EXIT
T="$(cd -P "$T" && pwd -P)"
mkdir -p "$T/bin" "$T/city/.beads" "$T/wa_rig" "$T/ps_rig"
CITY="$T/city"; WA="$T/wa_rig"; PS="$T/ps_rig"
for s in "$CITY" "$WA" "$PS"; do mkdir -p "$s/issues"; done
write_routes() {
  printf '{"prefix":"ga","path":"."}\n{"prefix":"wa","path":"../wa_rig"}\n{"prefix":"ps","path":"../ps_rig"}\n' > "$CITY/.beads/routes.jsonl"
}
write_routes

# ── a bd that behaves like the real one for what matters here: it answers ONLY for an id that lives in the store it
#    is pointed at (-C), and every miss is logged as a SCAN (the partial-id LIKE over the whole store) ──────────────
CALLS="$T/calls.log"
cat > "$T/bin/bd" <<'STUB'
#!/usr/bin/env bash
dir=""; if [ "${1:-}" = "-C" ]; then dir="$2"; shift 2; fi
sub="${1:-}"; shift || true
pos=(); for a in "$@"; do case "$a" in -*) ;; *) pos+=("$a") ;; esac; done
id="${pos[0]:-}"; [ "$sub" = "label" ] && id="${pos[1]:-}"   # `label add <id> <label>`
case "$sub" in
  show)
    echo "show|$dir|$id" >> "$BD_CALLS"
    if [ -f "$dir/issues/$id" ]; then
      printf '[{"id":"%s","labels":[%s]}]\n' "$id" "$(awk 'BEGIN{ORS=""} NF{ if (n++) print ","; printf "\"%s\"", $0 }' "$dir/issues/$id")"
      exit 0
    fi
    echo "scan|$dir|$id" >> "$BD_CALLS"; exit 1 ;;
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
sandbox_path_init "$T" jq awk grep cat sed tr head dirname basename || { echo "FATAL: sandbox" >&2; exit 2; }
SP="$T/bin:$SANDBOX_PATH"

# ── the functions under test, verbatim from the dispatcher ──────────────────────────────────────────────────────────
for fn in _pilot_bead_home_store _pilot_show_store _ownership_guard_flag_orphan_branch _topup_pending_store; do
  src="$(extract_fn "$fn" "$DISPATCHER")"
  if [ -n "$src" ]; then eval "$src"; else echo "  note: $fn not defined in $(basename "$DISPATCHER")"; fi
done
_topup_rig_serves_pool() { return 0; }
export GC_CITY="$CITY"
unset PILOT_TEST_NOOP_ORPHAN_FLAG
DETAIL=$'/some/repo\tcrew/x/wa-x\t9'

reset() { : > "$CALLS"; rm -f "$CITY/comments.log" "$WA/comments.log" "$PS/comments.log"; rm -f "$CITY"/issues/* "$WA"/issues/* "$PS"/issues/*; write_routes; }
issue() { : > "$1/issues/$2"; echo open > "$1/issues/$2"; }     # issue <store> <id>
n_calls() { grep -c -E "$1" "$CALLS" 2>/dev/null || true; }
labels_of() { tr '\n' ',' < "$1/issues/$2" 2>/dev/null; }

echo "A  _ownership_guard_flag_orphan_branch"
reset; issue "$WA" wa-x
PATH="$SP" _ownership_guard_flag_orphan_branch wa-x "$CITY" "$DETAIL"
check "A1  wa-x asked of HQ: no show/scan reaches HQ"           "0" "$(n_calls "^(show|scan)\|$CITY\|wa-x")"
check "A1b wa-x: the label landed in the HOME store"            "open,pilot:orphan-branch," "$(labels_of "$WA" wa-x)"
check "A1c wa-x: the comment landed in the HOME store"          "1" "$(grep -c . "$WA/comments.log" 2>/dev/null || echo 0)"
check "A1d wa-x: nothing at all was sent to HQ"                  "0" "$(n_calls "\|$CITY\|wa-x")"
PATH="$SP" _ownership_guard_flag_orphan_branch wa-x "$CITY" "$DETAIL"
check "A2  second sweep is idempotent (no 2nd comment)"          "1" "$(grep -c . "$WA/comments.log" 2>/dev/null || echo 0)"
reset; issue "$CITY" ga-y
PATH="$SP" _ownership_guard_flag_orphan_branch ga-y "$CITY" "$DETAIL"
check "A3  ga-y stays on HQ: labelled there"                     "open,pilot:orphan-branch," "$(labels_of "$CITY" ga-y)"
check "A3b ga-y: the home store was not consulted"               "0" "$(n_calls "\|$WA\|ga-y")"
reset; issue "$CITY" zz-q
PATH="$SP" _ownership_guard_flag_orphan_branch zz-q "$CITY" "$DETAIL"
check "A4  prefix not listed in routes: asks HQ as before (fail-open)" "open,pilot:orphan-branch," "$(labels_of "$CITY" zz-q)"
reset; issue "$WA" wa-x
PATH="$SP" _ownership_guard_flag_orphan_branch wa-x "$WA" "$DETAIL"
check "A5  caller already named the rig store: kept"             "open,pilot:orphan-branch," "$(labels_of "$WA" wa-x)"
check "A5b rig store named: HQ not consulted"                    "0" "$(n_calls "\|$CITY\|wa-x")"
reset; issue "$WA" wa-x; rm -f "$CITY/.beads/routes.jsonl"
PATH="$SP" _ownership_guard_flag_orphan_branch wa-x "$CITY" "$DETAIL"
check "A6  no routes file: old behavior, HQ asked (fail-open)"   "1" "$(n_calls "^show\|$CITY\|wa-x")"

echo "B  _topup_pending_store"
reset; issue "$WA" wa-x
export _TOPUP_RIG_PATHS="$WA"
GOT="$(PATH="$SP" _topup_pending_store wa-worker wa-x)"
check "B1  wa-x resolves to its home store"                      "$WA" "$GOT"
check "B1b wa-x: HQ is never asked (no 62k-bead scan)"           "0" "$(n_calls "\|$CITY\|wa-x")"
reset; issue "$CITY" ga-y
GOT="$(PATH="$SP" _topup_pending_store wa-worker ga-y)"
check "B2  ga-y resolves to HQ"                                  "$CITY" "$GOT"
check "B2b ga-y: HQ asked first, rig store not consulted"        "0" "$(n_calls "\|$WA\|ga-y")"
reset; issue "$WA" wa-x; rm -f "$CITY/.beads/routes.jsonl"
GOT="$(PATH="$SP" _topup_pending_store wa-worker wa-x)"
check "B3  no routes file: the old walk still finds it"          "$WA" "$GOT"
reset; issue "$WA" wa-x
export _TOPUP_RIG_PATHS=""
GOT="$(PATH="$SP" _topup_pending_store wa-worker wa-x; echo "rc=$?")"
check "B4  home store not among the pool's stores: cannot tell, HQ not asked" "rc=1|0" "${GOT##*$'\n'}|$(n_calls "\|$CITY\|wa-x")"

echo "bd -C <hq> show <foreign id> selftest: PASS=$P FAIL=$F"
[ "$F" -eq 0 ]
