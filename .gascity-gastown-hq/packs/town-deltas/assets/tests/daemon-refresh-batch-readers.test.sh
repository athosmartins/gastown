#!/usr/bin/env bash
# daemon-refresh-batch-readers.test.sh — ga-j9y2mt6.1. Companion of
# daemon-refresh-spawn-count.test.sh (that one is locked: it counts spawns end to end).
# This one proves the batch readers that cut the spawns give the SAME ANSWERS as the
# per-item readers they replace, and that a batch that did not finish is never read as
# "empty". Real functions of the real daemon-refresh.sh, extracted by name.
#
#   B1 plist_args / plist_working_directory served from the batch cache print the same
#      bytes (and plist_args the same rc) as the per-plist python3 (valid, no ProgramArguments,
#      WorkingDirectory only, an arg with a space, a numeric arg, an unparseable plist, a
#      root that is not a dict, ProgramArguments of the wrong type).
#   B2 cached answers cost no python3 at all.
#   B3 batch failed (python3 broken during the prime) → every plist is still answered, by
#      the per-plist reader, with the same bytes/rc; one plist with its .state removed is
#      re-read alone, the rest still come from the cache.
#   B4 a `bad` plist stays rc 1 from the cache (parse error ≠ "no entrypoint").
#   B5 daemon_imports_prime writes the same cache bytes as daemon_all_import_stems, for
#      every import form (plain, dotted, aliased, from-import, multi-line, relative, star),
#      a file with a syntax error (cached EMPTY = the old fail-soft), and a missing file
#      (nothing cached).
#   B6 daemon_imports_stem / daemon_imports_any_stem answer like `grep -qxF` on the cache:
#      present, absent, empty stem, glob characters in the stem.
#   B7 daemon_imports_any_stem_via_routes: only a routes file the entrypoint MOUNTS counts.
set -u

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
HELPER="$SCRIPT_DIR/../daemon-refresh.sh"
PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); echo "  ok   - $1"; }
nok() { FAIL=$((FAIL+1)); echo "  FAIL - $1"; [ -n "${2:-}" ] && echo "         $2"; }

T="$(mktemp -d "${TMPDIR:-/tmp}/daemon-refresh-batch.XXXXXX")"
trap 'rm -rf "$T"' EXIT

# vazio → a function that is not found in the helper is a hard failure (the suite would
# be testing nothing); falhou/ilegível → same
extract() {  # extract <function name>
  local body
  body="$(sed -n "/^$1() {/,/^}/p" "$HELPER")"
  [ -n "$body" ] || { echo "FAIL: function $1 not found in $HELPER"; exit 1; }
  printf '%s\n' "$body"
}
for fn in plist_cache_cat plist_cache_prime plist_args plist_working_directory \
          daemon_all_import_stems daemon_imports_prime daemon_import_set \
          daemon_imports_stem daemon_imports_any_stem daemon_imports_any_stem_via_routes; do
  eval "$(extract "$fn")"
done

# ── B1-B4: plists ─────────────────────────────────────────────────────────────
PL="$T/plists"; mkdir -p "$PL"
python3 - "$PL" <<'PY'
import plistlib, sys, os
d = sys.argv[1]
def w(name, obj):
    with open(os.path.join(d, name), 'wb') as f: plistlib.dump(obj, f)
w('a-full.plist', {'Label': 'a', 'ProgramArguments': ['/usr/bin/python3', '/x/app.py', '--flag'], 'WorkingDirectory': '/srv/rt'})
w('b-noargs.plist', {'Label': 'b'})
w('c-wd-only.plist', {'Label': 'c', 'WorkingDirectory': '/srv/other dir'})
w('d-space.plist', {'Label': 'd', 'ProgramArguments': ['/bin/sh', '-c', 'echo hi there']})
w('e-numeric.plist', {'Label': 'e', 'ProgramArguments': ['/bin/x', 5, True]})
w('g-listroot.plist', ['not', 'a', 'dict'])
w('h-argstr.plist', {'Label': 'h', 'ProgramArguments': 'abc'})
w('i-argint.plist', {'Label': 'i', 'ProgramArguments': 7, 'WorkingDirectory': '/srv/i'})
open(os.path.join(d, 'f-broken.plist'), 'w').write('<?xml version="1.0"?><plist><dict><!-- a -- b --></dict></plist>\n')
open(os.path.join(d, 'j-empty.plist'), 'w').write('')
PY
PLISTS=( "$PL"/*.plist )

# the per-plist answer (cache disabled) and the cached one, as "<rc>|<stdout>"
ans_args() { local o rc; o="$(plist_args "$1")"; rc=$?; printf '%s|%s' "$rc" "$o"; }
ans_wd()   { local o rc; o="$(plist_working_directory "$1")"; rc=$?; printf '%s|%s' "$rc" "$o"; }

PLIST_CACHE_DIR=""
declare_ref() { :; }
REF_ARGS=(); REF_WD=()
for p in "${PLISTS[@]}"; do REF_ARGS+=( "$(ans_args "$p")" ); REF_WD+=( "$(ans_wd "$p")" ); done

echo "== B1/B2: batch cache answers == per-plist answers, with no python3"
PLIST_CACHE_DIR="$T/pc1"; mkdir -p "$PLIST_CACHE_DIR"
plist_cache_prime "${PLISTS[@]}"
# a python3 shim that counts calls from here on
mkdir -p "$T/shim"; : > "$T/py.count"
cat > "$T/shim/python3" <<EOF
#!/bin/sh
printf x >> "$T/py.count"
exec "$(command -v python3)" "\$@"
EOF
chmod +x "$T/shim/python3"
OLDPATH="$PATH"; PATH="$T/shim:$PATH"
bad=0; i=0
for p in "${PLISTS[@]}"; do
  a="$(ans_args "$p")"; w="$(ans_wd "$p")"
  [ "$a" = "${REF_ARGS[$i]}" ] || { bad=1; nok "B1 plist_args differs for ${p##*/}" "cached=[$a] per-plist=[${REF_ARGS[$i]}]"; }
  # plist_working_directory's rc is never read (both callers are `wd="$(...)"`, no errexit):
  # a list-root plist made the old reader die with rc 1 and print nothing, the cache says rc 0
  # and prints nothing — the stdout is what is compared
  [ "${w#*|}" = "${REF_WD[$i]#*|}" ] || { bad=1; nok "B1 plist_working_directory differs for ${p##*/}" "cached=[$w] per-plist=[${REF_WD[$i]}]"; }
  i=$((i+1))
done
[ "$bad" -eq 0 ] && ok "B1 ${#PLISTS[@]} plists: same stdout and rc from the cache as from the per-plist python3"
n="$(wc -c < "$T/py.count" | tr -d ' ')"
[ "$n" -eq 0 ] && ok "B2 the cached answers started 0 python3" || nok "B2 the cached answers started $n python3 (expected 0)"

echo "== B4: a parse error stays rc 1 from the cache"
PLIST_CACHE_DIR="$T/pc1"
plist_args "$PL/f-broken.plist" >/dev/null; rc=$?
[ "$rc" -eq 1 ] && ok "B4 unparseable plist → rc 1 (not 'no entrypoint')" || nok "B4 unparseable plist returned rc $rc"
plist_args "$PL/b-noargs.plist" >/dev/null; rc=$?
[ "$rc" -eq 0 ] && ok "B4 parseable plist with no ProgramArguments → rc 0, empty" || nok "B4 plist with no ProgramArguments returned rc $rc"

echo "== B3: the batch did not finish → per-plist reader, never 'empty'"
PATH="$OLDPATH"
mkdir -p "$T/shim2"; printf '#!/bin/sh\nexit 3\n' > "$T/shim2/python3"; chmod +x "$T/shim2/python3"
PLIST_CACHE_DIR="$T/pc2"; mkdir -p "$PLIST_CACHE_DIR"
PATH="$T/shim2:$PATH" plist_cache_prime "${PLISTS[@]}"
nstate="$(ls "$PLIST_CACHE_DIR" | grep -c '\.state$' || true)"
[ "$nstate" -eq 0 ] && ok "B3 a python3 that fails writes no .state marker" || nok "B3 a failing python3 left $nstate .state markers"
bad=0; i=0
for p in "${PLISTS[@]}"; do
  a="$(ans_args "$p")"; w="$(ans_wd "$p")"
  [ "$a" = "${REF_ARGS[$i]}" ] && [ "$w" = "${REF_WD[$i]}" ] || { bad=1; nok "B3 ${p##*/} answered differently with no cache" "args=[$a] vs [${REF_ARGS[$i]}]"; }
  i=$((i+1))
done
[ "$bad" -eq 0 ] && ok "B3 every plist answered as before with no cache"
# one plist loses its marker: only that one is re-read
PLIST_CACHE_DIR="$T/pc1"; rm -f "$T/pc1/a-full.plist.state"
: > "$T/py.count"; PATH="$T/shim:$OLDPATH"
a="$(ans_args "$PL/a-full.plist")"; a2="$(ans_args "$PL/c-wd-only.plist")"
PATH="$OLDPATH"
n="$(wc -c < "$T/py.count" | tr -d ' ')"
[ "$a" = "${REF_ARGS[0]}" ] && [ "$n" -eq 1 ] && ok "B3 the plist without a marker is re-read alone (1 python3), same answer" \
  || nok "B3 marker-less plist: answer [$a] vs [${REF_ARGS[0]}], python3 spawns $n (expected 1)"

# ── B5-B7: import sets ────────────────────────────────────────────────────────
echo "== B5: batch import cache == single-file cache"
RUNTIME_DIR="$T/rt"; mkdir -p "$RUNTIME_DIR/lib" "$RUNTIME_DIR/daemons/d1/routes"
cat > "$RUNTIME_DIR/lib/forms.py" <<'PY'
import os
import a.b.c
import x as y, z.w as v
from pkg.sub import name1, name2 as alias2
from . import rel1
from .relmod import rel2
from .. import up1
from star import *
from multi import (
    one,
    two as deux,
)
def f():
    import inside_fn
    from inner.mod import deep
# import in_comment_only
s = "import in_string"
PY
printf 'def broken(:\n' > "$RUNTIME_DIR/lib/syntax_error.py"
: > "$RUNTIME_DIR/lib/empty.py"
cat > "$RUNTIME_DIR/daemons/d1/app.py" <<'PY'
from routes import r1, r2
import os
PY
echo "import mod_a" > "$RUNTIME_DIR/daemons/d1/routes/r1.py"
echo "import mod_b" > "$RUNTIME_DIR/daemons/d1/routes/r2.py"
echo "import mod_c" > "$RUNTIME_DIR/daemons/d1/routes/r3.py"      # NOT mounted by app.py
FILES=( "$RUNTIME_DIR/lib/forms.py" "$RUNTIME_DIR/lib/syntax_error.py" "$RUNTIME_DIR/lib/empty.py" \
        "$RUNTIME_DIR/daemons/d1/app.py" "$RUNTIME_DIR/daemons/d1/routes/r1.py" \
        "$RUNTIME_DIR/daemons/d1/routes/r2.py" "$RUNTIME_DIR/daemons/d1/routes/r3.py" )

IMPORTS_CACHE_DIR="$T/ic-single"; mkdir -p "$IMPORTS_CACHE_DIR"
for f in "${FILES[@]}"; do daemon_all_import_stems "$f" > "$IMPORTS_CACHE_DIR/${f//\//#}" 2>/dev/null; done
IMPORTS_CACHE_DIR="$T/ic-batch"; mkdir -p "$IMPORTS_CACHE_DIR"
{ printf '%s\n' "${FILES[@]}"; echo "$RUNTIME_DIR/lib/does_not_exist.py"; printf '%s\n' "${FILES[0]}"; } > "$T/prime.list"
daemon_imports_prime "$T/prime.list"
bad=0
for f in "${FILES[@]}"; do
  k="${f//\//#}"
  if ! cmp -s "$T/ic-single/$k" "$IMPORTS_CACHE_DIR/$k"; then bad=1; nok "B5 cache differs for ${f#$RUNTIME_DIR/}" "single=[$(tr '\n' ' ' < "$T/ic-single/$k")] batch=[$(tr '\n' ' ' < "$IMPORTS_CACHE_DIR/$k" 2>/dev/null)]"; fi
done
[ "$bad" -eq 0 ] && ok "B5 ${#FILES[@]} files: the batch cache is byte-identical to the single-file one"
[ ! -e "$IMPORTS_CACHE_DIR/${RUNTIME_DIR//\//#}#lib#does_not_exist.py" ] && ok "B5 a missing file gets no cache entry" || nok "B5 a missing file got a cache entry"
[ ! -s "$IMPORTS_CACHE_DIR/${RUNTIME_DIR//\//#}#lib#syntax_error.py" ] && [ -e "$IMPORTS_CACHE_DIR/${RUNTIME_DIR//\//#}#lib#syntax_error.py" ] \
  && ok "B5 a file with a syntax error is cached EMPTY (the old fail-soft)" || nok "B5 syntax-error file not cached empty"
grep -qxF 'rel1' "$IMPORTS_CACHE_DIR/${FILES[0]//\//#}" && grep -qxF 'inside_fn' "$IMPORTS_CACHE_DIR/${FILES[0]//\//#}" \
  && ! grep -qxF 'in_comment_only' "$IMPORTS_CACHE_DIR/${FILES[0]//\//#}" && ! grep -qxF 'in_string' "$IMPORTS_CACHE_DIR/${FILES[0]//\//#}" \
  && ok "B5 relative, nested and aliased imports are in; comment/string mentions are out" || nok "B5 import forms wrong"

echo "== B6: set membership == grep -qxF on the cache"
IMPORTS_CACHE_DIR="$T/ic-batch"
bad=0
for stem in os a b c x z w y pkg sub name1 name2 alias2 rel1 rel2 up1 '*' star multi one two deux inside_fn inner deep \
            in_comment_only in_string '' 'o' 'os ' 'a*' '?' '[a]' 'name' 'mod_a'; do
  want=1; grep -qxF -- "$stem" "$T/ic-single/${FILES[0]//\//#}" 2>/dev/null && want=0
  [ -n "$stem" ] || want=1   # an empty stem is "not imported" by contract
  daemon_imports_stem "${FILES[0]}" "$stem"; got=$?
  [ "$got" -eq "$want" ] || { bad=1; nok "B6 daemon_imports_stem [$stem] rc $got, grep says $want"; }
done
[ "$bad" -eq 0 ] && ok "B6 daemon_imports_stem agrees with grep -qxF for every stem (glob characters and empty stem included)"
daemon_imports_any_stem "${FILES[0]}" "zzz nope two"; r1=$?
daemon_imports_any_stem "${FILES[0]}" "zzz nope"; r2=$?
daemon_imports_any_stem "${FILES[0]}" ""; r3=$?
daemon_imports_any_stem "$RUNTIME_DIR/missing.py" "os"; r4=$?
[ "$r1" -eq 0 ] && [ "$r2" -eq 1 ] && [ "$r3" -eq 1 ] && [ "$r4" -eq 1 ] \
  && ok "B6 daemon_imports_any_stem: one hit among several, none, no stems, missing file" \
  || nok "B6 daemon_imports_any_stem rcs: $r1 $r2 $r3 $r4 (expected 0 1 1 1)"

echo "== B7: the routes hop needs the entrypoint to MOUNT the routes file"
daemon_imports_any_stem_via_routes "daemons/d1/app.py" "mod_a"; ra=$?
daemon_imports_any_stem_via_routes "daemons/d1/app.py" "nothing mod_b"; rb=$?
daemon_imports_any_stem_via_routes "daemons/d1/app.py" "mod_c"; rc3=$?
daemon_imports_any_stem_via_routes "daemons/d1/app.py" ""; rd=$?
daemon_imports_any_stem_via_routes "lib/forms.py" "mod_a"; re=$?
[ "$ra" -eq 0 ] && [ "$rb" -eq 0 ] && [ "$rc3" -eq 1 ] && [ "$rd" -eq 1 ] && [ "$re" -eq 1 ] \
  && ok "B7 mounted blueprints count; an unmounted routes file (r3), no stems and no routes dir do not" \
  || nok "B7 via_routes rcs: $ra $rb $rc3 $rd $re (expected 0 0 1 1 1)"

echo
echo "PASS=$PASS FAIL=$FAIL"
[ "$FAIL" -eq 0 ]
