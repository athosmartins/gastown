#!/usr/bin/env bash
# quality-gate-dispatcher.roster-shim-unreadable.selftest.sh — ga-1zdh6co (RARO the gate's reviewer left on ga-byzxcno.1)
#
# BUG (the gate's reviewer reported it; the 12 cells below MEASURE it on the real function, bash 5.2 and 3.2.57 alike):
# gate_phase_c_roster, Phase C's one-roster-per-pass read, goes through the shared single-flight cache of `gc session list`
# (scripts/gc-session-list-cached.sh) so the gate never makes the uncoordinated live read that took 13-75 s with a hot Dolt and was
# "unreadable this sweep" 7 times in one hour (ga-byzxcno.1). It chose its path with
#     [ "${GATE_PHASE_C_ROSTER_VIA_CACHE-1}" = "1" ] && [ -r "$_gpcr_shim" ]   …   elif <the direct read>
# so a shim that cannot be READ (GC_CITY empty, the file removed, mode 000, a broken or looping link) sent the pass to the direct
# read IN SILENCE, even with the switch at 1: rc 0, the live roster handed on and kept in the memo for its TTL, no line written. The
# parent's own header (quality-gate-dispatcher.session-count-tmux.selftest.sh) says Phase C's roster read "never makes an uncoordinated
# live call": its R2 pins that for "no cache", its R3 is the way back to the direct read (the switch set to something other than 1);
# a shim file that is missing or unreadable was neither of the two.
#
# CONTRACT asserted (three states, never collapsed into one another):
#   A01-A12  switch unset or 1 + a shim that cannot be read → UNKNOWN: rc 1, no roster handed on, nothing kept in the memo, no
#            `gc session list`, and the WARN names the shim it could not read (6 shapes x 2 switch values)
#   L1, L2   the WARN comes ONCE per process (Phase C asks once per run in flight: three calls here), and it names the shim and the
#            knob that asks for the direct read
#   T1       a failed read is never kept: when the shim appears, the very next call reads it
#   K01-K11  controls that already hold on the base and must keep holding: the cache read, the memo, the way back to the direct read
#            (switch 0 / off / empty) with NO shim at all, a shim that fails / prints junk / is a directory = rc 1, and a healthy
#            pass or a rolled-back one writes no WARN
#
# How it runs (same method as quality-gate-dispatcher.session-count-tmux.selftest.sh): the two functions are extracted VERBATIM from
# the script under test and run in a `set -euo pipefail` subshell on a sandbox PATH with REAL executables (a fake `gc` that prints
# DIRECT, fake shims that print CACHED); every scenario writes its state to FILES under $WORK ($(…) swallows assignments). Bash 3.2
# compatible. GATE_DISPATCHER_PATH=<file> runs it against another copy of the dispatcher.
# The last line is `RESULTADO falhas=N de M: <ids>` (the repro-lock reads only the last 12 lines of the output).

set -uo pipefail

SELF_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
GATE="${GATE_DISPATCHER_PATH:-$SELF_DIR/quality-gate-dispatcher.sh}"

PASS=0
FAIL=0
IDS=""
chk() { # <id> <0 = ok | 1 = red> <what> [detail shown only when red]
  if [ "$2" = "0" ]; then PASS=$((PASS+1)); echo "  ✓ $1 $3"
  else FAIL=$((FAIL+1)); IDS="${IDS:+$IDS,}$1"; echo "  ✗ $1 $3${4:+ — $4}"; fi
}

[ -f "$GATE" ] || { echo "FATAL: gate dispatcher not found at $GATE" >&2; exit 2; }
fn_src() { awk -v n="$1" '$0 ~ "^"n"\\(\\) *\\{"{f=1} f{print} f&&/^}$/{exit}' "$GATE"; }
[ -n "$(fn_src gc_json_or_unknown)" ] || { echo "FATAL: gc_json_or_unknown() not found in $GATE" >&2; exit 2; }
[ -n "$(fn_src gate_phase_c_roster)" ] || { echo "FATAL: gate_phase_c_roster() not found in $GATE" >&2; exit 2; }
ROSTER_FUNCS="$(fn_src gc_json_or_unknown)
$(fn_src gate_phase_c_roster)"

WORK="$(mktemp -d "${TMPDIR:-/tmp}/gate-roster-shim-selftest.XXXXXX")"
trap 'rm -rf "$WORK"' EXIT
mkdir -p "$WORK/bin" "$WORK/city0/scripts" "$WORK/city1/scripts" "$WORK/shimdir"
. "$SELF_DIR/selftest-sandbox-path.lib.sh" || { echo "FATAL: cannot source $SELF_DIR/selftest-sandbox-path.lib.sh" >&2; exit 2; }
sandbox_path_init "$WORK" jq timeout bash || exit 2

# Fake gc: counts `session list` calls and answers with a roster whose only session is called DIRECT.
cat > "$WORK/bin/gc" <<'GCEOF'
#!/usr/bin/env bash
W="${SELFTEST_WORK:?}"
case "$*" in
  *"session list"*) echo x >> "$W/gc.calls"; printf '%s' '{"sessions":[{"id":"d1","session_name":"DIRECT","state":"active","closed":false}]}' ;;
  *) echo "$*" >> "$W/gc.other"; exit 0 ;;
esac
GCEOF
chmod +x "$WORK/bin/gc"

# Fake cache shims: each call is counted; the healthy one answers with a roster whose only session is called CACHED.
cat > "$WORK/shim-ok.sh" <<'SHEOF'
#!/usr/bin/env bash
echo x >> "${SELFTEST_WORK:?}/shim.calls"
printf '%s' '{"sessions":[{"id":"c1","session_name":"CACHED","state":"active","closed":false}]}'
SHEOF
cat > "$WORK/shim-fail.sh" <<'SHEOF'
#!/usr/bin/env bash
echo x >> "${SELFTEST_WORK:?}/shim.calls"
exit 1
SHEOF
cat > "$WORK/shim-junk.sh" <<'SHEOF'
#!/usr/bin/env bash
echo x >> "${SELFTEST_WORK:?}/shim.calls"
printf '%s' 'this is not json'
SHEOF
cp "$WORK/shim-ok.sh" "$WORK/city1/scripts/gc-session-list-cached.sh"   # the path form production uses: $GC_CITY/scripts/gc-session-list-cached.sh
cp "$WORK/shim-ok.sh" "$WORK/shim-000.sh"; chmod 000 "$WORK/shim-000.sh"
ln -s "$WORK/no-such-target.sh" "$WORK/shim-broken.sh"
ln -s "$WORK/shim-loop-b.sh" "$WORK/shim-loop-a.sh"
ln -s "$WORK/shim-loop-a.sh" "$WORK/shim-loop-b.sh"

# run_cell <GC_CITY> <GATE_SESSION_LIST_SHIM | -> <switch | UNSET> <calls> [command to run after the first call]
# The function runs in the caller's shell (never via $(…): the memo lives there) under set -euo pipefail, and `|| _rc=$?` lets the harness see an rc 1
# (Phase C itself writes `|| true`); the LAST call's rc, roster and memo go to files.
run_cell() {
  rm -f "$WORK/gc.calls" "$WORK/shim.calls" "$WORK/log.txt" "$WORK/cell.rc" "$WORK/cell.out" "$WORK/cell.memo"
  (
    PATH="$SANDBOX_PATH"; export PATH
    SELFTEST_WORK="$WORK"; export SELFTEST_WORK
    unset GATE_SESSION_LIST_SHIM GATE_PHASE_C_ROSTER_VIA_CACHE GATE_PHASE_C_ROSTER_TTL_SECS GATE_PHASE_C_ROSTER_CACHE_MAX_AGE_SECS 2>/dev/null || true
    GC_CITY="$1"; export GC_CITY
    if [ "$2" != "-" ]; then GATE_SESSION_LIST_SHIM="$2"; export GATE_SESSION_LIST_SHIM; fi
    if [ "$3" != "UNSET" ]; then GATE_PHASE_C_ROSTER_VIA_CACHE="$3"; export GATE_PHASE_C_ROSTER_VIA_CACHE; fi
    set -euo pipefail
    log()  { printf 'log\t%s\n'  "$*" >> "$WORK/log.txt"; }
    warn() { printf 'warn\t%s\n' "$*" >> "$WORK/log.txt"; }
    _GPCR_JSON=""; _GPCR_AT=""; _GPCR_OUT=""   # the memo globals the gate defines right above gate_phase_c_roster
    eval "$ROSTER_FUNCS"
    _i=0; _rc=0
    while [ "$_i" -lt "$4" ]; do
      _rc=0; gate_phase_c_roster || _rc=$?
      _i=$((_i+1))
      if [ "$_i" -eq 1 ] && [ -n "${5:-}" ]; then eval "$5"; fi
    done
    echo "$_rc" > "$WORK/cell.rc"
    printf '%s' "$_GPCR_OUT" > "$WORK/cell.out"
    printf '%s' "$_GPCR_JSON" > "$WORK/cell.memo"
  )
}
count_file() { if [ -f "$WORK/$1" ]; then wc -l < "$WORK/$1" | tr -d ' '; else echo 0; fi; }
cell_rc()    { cat "$WORK/cell.rc" 2>/dev/null || echo "?"; }
cell_roster() { # what the call handed on: CACHED / DIRECT / empty / other
  case "$(cat "$WORK/cell.out" 2>/dev/null)" in *CACHED*) echo CACHED ;; *DIRECT*) echo DIRECT ;; '') echo empty ;; *) echo other ;; esac
}
cell_memo()  { if [ -s "$WORK/cell.memo" ]; then echo kept; else echo none; fi; }
mentions()   { local _n=0; if [ -f "$WORK/log.txt" ]; then _n=$(grep -c -F -- "$1" "$WORK/log.txt" || true); fi; echo "${_n:-0}"; }
loglines()   { count_file log.txt; }

echo "quality-gate-dispatcher.roster-shim-unreadable.selftest — a shim the roster cannot read is UNKNOWN, never a silent direct 'gc session list' (ga-1zdh6co)"

# ── A: the cache is asked for (switch unset or 1) and the shim cannot be read ───
# acell <id> <shape> <GC_CITY> <shim | -> <switch> <the path the WARN must name>
acell() {
  run_cell "$3" "$4" "$5" 1
  local _rc _ro _me _gc _wn _ok=0
  _rc="$(cell_rc)"; _ro="$(cell_roster)"; _me="$(cell_memo)"; _gc="$(count_file gc.calls)"; _wn="$(mentions "$6")"
  [ "$_rc" = 1 ] && [ "$_ro" = empty ] && [ "$_me" = none ] && [ "$_gc" = 0 ] && [ "$_wn" -ge 1 ] || _ok=1
  chk "$1" "$_ok" "$2, switch $5: rc 1, no roster, nothing kept, no direct 'gc session list', WARN names the shim" "rc=$_rc roster=$_ro memo=$_me gc_calls=$_gc warned=$_wn"
}
echo "A: the switch asks for the cache and the shim cannot be read"
NOPE="$WORK/nope.sh"
acell A01 "shim file missing"          "$WORK/city1" "$NOPE"                   UNSET "$NOPE"
acell A02 "shim file missing"          "$WORK/city1" "$NOPE"                   1     "$NOPE"
acell A03 "GC_CITY empty"              ""            "-"                       UNSET "/scripts/gc-session-list-cached.sh"
acell A04 "GC_CITY empty"              ""            "-"                       1     "/scripts/gc-session-list-cached.sh"
acell A05 "no shim under GC_CITY"      "$WORK/city0" "-"                       UNSET "$WORK/city0/scripts/gc-session-list-cached.sh"
acell A06 "no shim under GC_CITY"      "$WORK/city0" "-"                       1     "$WORK/city0/scripts/gc-session-list-cached.sh"
if [ "$(id -u)" = "0" ]; then
  chk A07 0 "mode 000 shim: SKIPPED — root reads a mode-000 file, the case cannot exist"
  chk A08 0 "mode 000 shim: SKIPPED — root reads a mode-000 file, the case cannot exist"
else
  acell A07 "shim mode 000"            "$WORK/city1" "$WORK/shim-000.sh"       UNSET "$WORK/shim-000.sh"
  acell A08 "shim mode 000"            "$WORK/city1" "$WORK/shim-000.sh"       1     "$WORK/shim-000.sh"
fi
acell A09 "shim is a broken link"      "$WORK/city1" "$WORK/shim-broken.sh"    UNSET "$WORK/shim-broken.sh"
acell A10 "shim is a broken link"      "$WORK/city1" "$WORK/shim-broken.sh"    1     "$WORK/shim-broken.sh"
acell A11 "shim is a looping link"     "$WORK/city1" "$WORK/shim-loop-a.sh"    UNSET "$WORK/shim-loop-a.sh"
acell A12 "shim is a looping link"     "$WORK/city1" "$WORK/shim-loop-a.sh"    1     "$WORK/shim-loop-a.sh"

# ── L: one WARN per process, and it says what to do ────────────────────────────
echo "L: three calls in one process (Phase C asks once per run in flight)"
run_cell "$WORK/city1" "$NOPE" UNSET 3
_ok=0; _n="$(mentions "$NOPE")"; _rc="$(cell_rc)"; _gc="$(count_file gc.calls)"
[ "$_n" = 1 ] && [ "$_rc" = 1 ] && [ "$_gc" = 0 ] || _ok=1
chk L1 "$_ok" "three calls with an unreadable shim: still rc 1, no direct read, and exactly ONE log line names the shim" "lines naming the shim=$_n last_rc=$_rc gc_calls=$_gc"
_ok=0; _k=0
if [ -f "$WORK/log.txt" ]; then _k=$(grep -F -- "$NOPE" "$WORK/log.txt" | grep -c -F 'GATE_PHASE_C_ROSTER_VIA_CACHE' || true); fi
[ "${_k:-0}" = 1 ] || _ok=1
chk L2 "$_ok" "that line also names GATE_PHASE_C_ROSTER_VIA_CACHE (how to ask for the direct read on purpose)" "lines naming both=${_k:-0}"

# ── T: a failed read is never kept ──────────────────────────────────────────────
echo "T: the shim appears after a failed pass"
LATE="$WORK/late-shim.sh"
run_cell "$WORK/city1" "$LATE" UNSET 2 "cp '$WORK/shim-ok.sh' '$LATE'"
_ok=0; _rc="$(cell_rc)"; _ro="$(cell_roster)"; _sh="$(count_file shim.calls)"; _gc="$(count_file gc.calls)"
[ "$_rc" = 0 ] && [ "$_ro" = CACHED ] && [ "$_sh" = 1 ] && [ "$_gc" = 0 ] || _ok=1
chk T1 "$_ok" "unreadable shim, then the shim appears: the next call reads the CACHE (nothing from the failed pass was kept)" "rc=$_rc roster=$_ro shim_calls=$_sh gc_calls=$_gc"

# ── K: controls (they pass on the base too; a wrong fix breaks them) ────────────
echo "K: controls"
kcell() { # <id> <what> <expect rc> <expect roster> <expect gc calls> <expect shim calls> <expect memo> <expect log lines, * = not pinned> run_cell arguments…
  local _id="$1" _what="$2" _erc="$3" _ero="$4" _egc="$5" _esh="$6" _eme="$7" _elg="$8"
  shift 8
  run_cell "$@"
  local _rc _ro _gc _sh _me _lg _ok=0
  _rc="$(cell_rc)"; _ro="$(cell_roster)"; _gc="$(count_file gc.calls)"; _sh="$(count_file shim.calls)"; _me="$(cell_memo)"; _lg="$(loglines)"
  [ "$_rc" = "$_erc" ] && [ "$_ro" = "$_ero" ] && [ "$_gc" = "$_egc" ] && [ "$_sh" = "$_esh" ] && [ "$_me" = "$_eme" ] && { [ "$_elg" = "*" ] || [ "$_lg" = "$_elg" ]; } || _ok=1
  chk "$_id" "$_ok" "$_what" "rc=$_rc roster=$_ro gc_calls=$_gc shim_calls=$_sh memo=$_me log_lines=$_lg (want rc=$_erc roster=$_ero gc_calls=$_egc shim_calls=$_esh memo=$_eme log_lines=$_elg)"
}
#     id   what                                                                      rc  roster  gc shim memo  log   city          shim              switch  calls
kcell K01 "readable shim, switch unset: the cache answers, no WARN"                   0 CACHED  0 1 kept 0 "$WORK/city1" "$WORK/shim-ok.sh" UNSET 1
kcell K02 "readable shim, switch 1: the cache answers, no WARN"                       0 CACHED  0 1 kept 0 "$WORK/city1" "$WORK/shim-ok.sh" 1     1
kcell K03 "default path \$GC_CITY/scripts/gc-session-list-cached.sh is read"          0 CACHED  0 1 kept 0 "$WORK/city1" "-"                UNSET 1
kcell K04 "switch 0 + NO shim at all: the old direct read, no WARN"                   0 DIRECT  1 0 kept 0 "$WORK/city0" "$NOPE"            0     1
kcell K05 "switch off + NO shim at all: the old direct read, no WARN"                 0 DIRECT  1 0 kept 0 "$WORK/city0" "$NOPE"            off   1
kcell K06 "switch empty + NO shim at all: the old direct read, no WARN"               0 DIRECT  1 0 kept 0 "$WORK/city0" "$NOPE"            ""    1
kcell K07 "switch 0 beats a readable shim: direct read, the shim is not called"       0 DIRECT  1 0 kept 0 "$WORK/city1" "$WORK/shim-ok.sh" 0     1
kcell K08 "shim that exits 1: rc 1, no direct read"                                   1 empty   0 1 none "*" "$WORK/city1" "$WORK/shim-fail.sh" UNSET 1
kcell K09 "shim that prints junk: rc 1, no direct read"                               1 empty   0 1 none "*" "$WORK/city1" "$WORK/shim-junk.sh" UNSET 1
kcell K10 "shim path is a directory: rc 1, never the direct read"                     1 empty   0 0 none "*" "$WORK/city1" "$WORK/shimdir"     UNSET 1
kcell K11 "two calls on a healthy cache: ONE shim read (the memo still works)"        0 CACHED  0 1 kept 0 "$WORK/city1" "$WORK/shim-ok.sh" UNSET 2

echo ""
echo "RESULTADO falhas=$FAIL de $((PASS+FAIL)): ${IDS:-nenhuma}"
[ "$FAIL" -eq 0 ]
