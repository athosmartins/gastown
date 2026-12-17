#!/usr/bin/env bash
# daemon-refresh-spawn-count.test.sh — ga-j9y2mt6.1 (P0 bug): every daemon-refresh.sh
# run cost 90-280 s because discovery and the import scan REPEAT work instead of doing
# it once. story-delivery.sh runs the helper three times per story (attribution probe,
# refresh, freshness re-probe), so a 10-story sweep could not fit in 10 minutes.
#
# Measured on the live mini (17/12, xtrace, 420 s): the import scan
# (daemon_imports_stem / daemon_imports_stem_via_routes) spent ~3.900 calls x
# (echo|tr + grep -qxF [+ dirname + basename]) = ~170 s; plist_args = 633 python3
# spawns (37 s) and plist_working_directory = 340 (19,5 s), one python per plist per
# query, and ~144 plists never resolve an entrypoint yet each paid the full lap.
#
# What this proves, against the REAL daemon-refresh.sh on a real git fixture, with
# counting shims for the external tools on PATH (the cost is process SPAWNS, not
# computation — the same finding as ga-pntex):
#   S1 PLISTS   — the number of python3 spawns does not grow with the number of
#                 plists that resolve to NO entrypoint (fillers 4 -> 24). Before the
#                 fix: +2 per plist (plist_args + plist_working_directory).
#   S2 PLISTS-T — nor does the number of text-tool spawns (grep/tr/sed/sort/basename/
#                 dirname/awk/cat/head/cut/wc): a no-entrypoint plist costs no spawn.
#   S3 IMPORTS  — the number of text-tool spawns does not grow with changed-stems x
#                 entrypoints x routes-files (stems 2 -> 8, none of them imported, so
#                 the whole scan runs). Before the fix: ~5-7 spawns per (stem, entry,
#                 routes file) triple.
#   S4 VERDICT  — what the scan FINDS is unchanged: a stem imported directly by one
#                 entrypoint and a stem imported only through a routes/*.py blueprint
#                 of another still mark exactly those two daemons AFFECTED, and the
#                 third (which imports neither) stays clean. Passes before AND after:
#                 it is the guard that the speed-up did not change an answer.
#   S5 PARSE    — a plist plistlib cannot parse is still told apart from "no
#                 entrypoint" (PARSE_ERROR_UNLOADED lists it): the batch reader must
#                 not collapse "could not read" into "nothing there".
#
# The fixtures run in parallel (each in its own temp dir) so the suite stays short on a
# loaded host. No `pipefail` at file level (ga-uel7sb). Bounds are generous on purpose
# (a handful of spawns of slack): the bug is growth proportional to the input, hundreds
# to thousands of spawns, not a constant.
set -u

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
HELPER="$SCRIPT_DIR/../daemon-refresh.sh"

PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); echo "  ok   - $1"; }
nok() { FAIL=$((FAIL+1)); echo "  FAIL - $1"; [ -n "${2:-}" ] && echo "         $2"; }

# vazio → no tool path found: the suite cannot count, so it stops (never a silent pass);
# falhou/ilegível → same
TOOLS="python3 grep tr sed sort basename dirname awk cat head cut wc"
for t in $TOOLS git; do
  command -v "$t" >/dev/null 2>&1 || { echo "FAIL: tool '$t' not found on PATH — cannot count spawns"; exit 1; }
done

T_ROOT="$(mktemp -d "${TMPDIR:-/tmp}/daemon-refresh-spawn.XXXXXX")"
trap 'rm -rf "$T_ROOT"' EXIT

NE=3   # entrypoint daemons (each mounts NR routes blueprints)
NR=6   # routes/*.py files per daemon

# build_and_run <name> <fillers> <stems> <scenario>
#   scenario "scan"    — no changed stem is imported by anyone (the whole scan runs)
#   scenario "verdict" — mod1 is imported by dash2's entrypoint; mod2 only by dash1's
#                        routes/r2.py (dash1's entrypoint mounts all its routes)
#   scenario "parse"   — "scan" plus one plist plistlib cannot parse
# Leaves in $T_ROOT/<name>/: out.txt, count.<tool> (one byte per spawn)
build_and_run() {
  local name="$1" nf="$2" ns="$3" scen="$4"
  local T="$T_ROOT/$name" RT AG BIN SH MK i e r d names real
  RT="$T/rt"; AG="$T/ag"; BIN="$T/bin"; SH="$T/shim"; MK="$T/mock"
  mkdir -p "$RT/lib" "$AG" "$BIN" "$SH" "$MK"
  git -C "$RT" init -q
  git -C "$RT" config user.email t@t.t; git -C "$RT" config user.name t
  # launchctl: nothing is loaded; ps: no process (the daemons are not running)
  printf '#!/bin/sh\nexit 1\n' > "$BIN/launchctl"; printf '#!/bin/sh\nexit 0\n' > "$BIN/ps"
  chmod +x "$BIN/launchctl" "$BIN/ps"

  i=1; while [ "$i" -le "$ns" ]; do echo "x = $i" > "$RT/lib/mod$i.py"; i=$((i+1)); done
  e=1
  while [ "$e" -le "$NE" ]; do
    d="$RT/daemons/dash$e"; mkdir -p "$d/routes"
    names=""; r=1
    while [ "$r" -le "$NR" ]; do
      echo "import os" > "$d/routes/r$r.py"; names="$names${names:+, }r$r"; r=$((r+1))
    done
    printf 'import os\nfrom routes import %s\n' "$names" > "$d/app.py"
    cat > "$AG/com.t.dash$e.plist" <<P
<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict><key>Label</key><string>com.t.dash$e</string><key>ProgramArguments</key><array><string>python3</string><string>$d/app.py</string></array></dict></plist>
P
    e=$((e+1))
  done
  if [ "$scen" = "verdict" ]; then
    echo "import mod1" >> "$RT/daemons/dash2/app.py"          # direct import of stem mod1
    echo "import mod2" >> "$RT/daemons/dash1/routes/r2.py"    # blueprint-only import of mod2
  fi
  i=1
  while [ "$i" -le "$nf" ]; do
    # no entrypoint; every other one carries a WorkingDirectory outside the runtime
    if [ $((i % 2)) -eq 0 ]; then
      wd="<key>WorkingDirectory</key><string>/nonexistent/elsewhere</string>"
    else
      wd=""
    fi
    cat > "$AG/com.filler.f$i.plist" <<P
<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict><key>Label</key><string>com.filler.f$i</string>$wd<key>ProgramArguments</key><array><string>/usr/bin/true</string></array></dict></plist>
P
    i=$((i+1))
  done
  if [ "$scen" = "parse" ]; then
    printf '<?xml version="1.0"?><plist><dict><!-- a -- b --></dict></plist>\n' > "$AG/com.broken.p.plist"
  fi
  ( cd "$RT" && git add -A >/dev/null 2>&1 && git commit -q -m base )
  local PRE POST
  PRE="$(git -C "$RT" rev-parse HEAD)"
  # a REAL statement per stem (ga-jjgcaw ignores a comment-only edit)
  i=1; while [ "$i" -le "$ns" ]; do echo "x = $i + $RANDOM" >> "$RT/lib/mod$i.py"; i=$((i+1)); done
  ( cd "$RT" && git add -A >/dev/null 2>&1 && git commit -q -m deploy )
  POST="$(git -C "$RT" rev-parse HEAD)"

  # counting shims: one byte per spawn, then the real tool
  for t in $TOOLS; do
    real="$(command -v "$t")"
    cat > "$SH/$t" <<EOF
#!/bin/sh
printf x >> "$T/count.$t"
exec "$real" "\$@"
EOF
    chmod +x "$SH/$t"
  done

  PATH="$SH:$PATH" MOCK_DIR="$MK" RUNTIME_DIR="$RT" \
  PRE_DEPLOY_SHA="$PRE" POST_DEPLOY_SHA="$POST" DEPLOY_EPOCH="$(( $(date +%s) - 600 ))" \
  SENSITIVE_DAEMONS="" EXTRA_RUNTIME_ROOTS="" FORCE_RESTART_LABELS="" \
  LAUNCH_AGENTS_DIR="$AG" LAUNCHCTL_BIN="$BIN/launchctl" PS_BIN="$BIN/ps" \
  VERIFY_TIMEOUT=2 VERIFY_INTERVAL=0.2 RIG_STALE_DETECTOR_TIMEOUT=3 \
  RESTART_STABLE_SECS=0 DRY_RUN=1 \
    bash "$HELPER" > "$T/out.txt" 2> "$T/err.txt"
  echo "$?" > "$T/rc"
}

# count <name> <tool...>: total spawns of the listed tools in fixture <name>
count() {
  local name="$1" t n total=0; shift
  for t in "$@"; do
    n=0; [ -f "$T_ROOT/$name/count.$t" ] && n="$(wc -c < "$T_ROOT/$name/count.$t" | tr -d ' ')"
    total=$((total + n))
  done
  echo "$total"
}
field() { grep "^$1=" "$T_ROOT/$2/out.txt" | head -1 | sed "s/^$1=//"; }

TEXT_TOOLS="grep tr sed sort basename dirname awk cat head cut wc"

# small / many-plists / many-stems / verdict / parse — all at once
build_and_run small   4  2 scan    & P1=$!
build_and_run plists  24 2 scan    & P2=$!
build_and_run stems   4  8 scan    & P3=$!
build_and_run verdict 4  2 verdict & P4=$!
build_and_run parse   4  2 parse   & P5=$!
wait "$P1" "$P2" "$P3" "$P4" "$P5"

for n in small plists stems verdict parse; do
  [ -s "$T_ROOT/$n/out.txt" ] || { echo "FAIL: fixture '$n' printed nothing (rc=$(cat "$T_ROOT/$n/rc" 2>/dev/null))"; sed -n 1,15p "$T_ROOT/$n/err.txt" 2>/dev/null; exit 1; }
done

echo "== S1/S2: 20 extra plists with no entrypoint"
PY_SMALL="$(count small python3)"; PY_PL="$(count plists python3)"
TX_SMALL="$(count small $TEXT_TOOLS)"; TX_PL="$(count plists $TEXT_TOOLS)"
echo "     python3: $PY_SMALL -> $PY_PL   text tools: $TX_SMALL -> $TX_PL"
if [ $((PY_PL - PY_SMALL)) -le 4 ]; then
  ok "S1 python3 spawns do not grow with the number of no-entrypoint plists ($PY_SMALL -> $PY_PL)"
else
  nok "S1 python3 spawns grow with the number of plists ($PY_SMALL -> $PY_PL for +20 plists)" \
      "expected <= 4 extra; the helper starts a python3 per plist per question"
fi
if [ $((TX_PL - TX_SMALL)) -le 4 ]; then
  ok "S2 text-tool spawns do not grow with the number of no-entrypoint plists ($TX_SMALL -> $TX_PL)"
else
  nok "S2 text-tool spawns grow with the number of plists ($TX_SMALL -> $TX_PL for +20 plists)" \
      "expected <= 4 extra"
fi

echo "== S3: 6 extra changed stems, none imported (full import scan)"
TX_ST="$(count stems $TEXT_TOOLS)"
echo "     text tools: $TX_SMALL -> $TX_ST"
if [ $((TX_ST - TX_SMALL)) -le 24 ]; then
  ok "S3 text-tool spawns do not grow with stems x entrypoints x routes files ($TX_SMALL -> $TX_ST)"
else
  nok "S3 text-tool spawns grow with stems x entrypoints x routes files ($TX_SMALL -> $TX_ST for +6 stems x $NE entrypoints x $NR routes)" \
      "expected <= 24 extra (4 per stem); the scan spawns tr+grep (+dirname+basename) per candidate"
fi

echo "== S4: what the scan finds is unchanged"
AFF="$(field AFFECTED verdict)"
echo "     VERDICT=$(field VERDICT verdict) AFFECTED=[$AFF]"
case " $AFF " in *" com.t.dash2 "*) ok "S4a direct import of mod1 marks com.t.dash2 AFFECTED" ;; *) nok "S4a direct import of mod1 does not mark com.t.dash2 AFFECTED" "AFFECTED=[$AFF]" ;; esac
case " $AFF " in *" com.t.dash1 "*) ok "S4b blueprint-only import of mod2 marks com.t.dash1 AFFECTED" ;; *) nok "S4b blueprint-only import of mod2 does not mark com.t.dash1 AFFECTED" "AFFECTED=[$AFF]" ;; esac
case " $AFF " in *" com.t.dash3 "*) nok "S4c com.t.dash3 imports neither stem but is AFFECTED" "AFFECTED=[$AFF]" ;; *) ok "S4c com.t.dash3 (imports neither) stays clean" ;; esac

echo "== S5: an unparseable plist is not silently 'no entrypoint'"
PU="$(field PARSE_ERROR_UNLOADED parse)"
echo "     PARSE_ERROR_UNLOADED=[$PU]"
case "$PU" in *com.broken.p*) ok "S5 the unparseable plist is reported in PARSE_ERROR_UNLOADED" ;; *) nok "S5 the unparseable plist is not reported" "PARSE_ERROR_UNLOADED=[$PU]" ;; esac

echo
echo "PASS=$PASS FAIL=$FAIL"
[ "$FAIL" -eq 0 ]
