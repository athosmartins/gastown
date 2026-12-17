#!/usr/bin/env bash
# quality-gate-dispatcher.roster-shim-unreadable-mutants.selftest.sh — ga-1zdh6co: the mutant bench of
# quality-gate-dispatcher.roster-shim-unreadable.selftest.sh (the repro-locked test; it cannot carry its own mutants because the anchors only exist
# AFTER the fix). Each mutant is ONE exact replacement in a COPY of the dispatcher (the anchor must occur exactly once), it must still parse
# (`bash -n`, and the node's 3.2.57 when present: an invalid mutant is not a dead one), and the locked test is run against it
# (GATE_DISPATCHER_PATH). A mutant is KILLED when the test exits non-zero AND printed its RESULTADO line with falhas>0 (a crash or a timeout is not a kill).
# First the alive control: the unmutated dispatcher must pass the test, otherwise the bench says nothing (on the base this is the red, by design).
# No equivalent mutants are declared: every one below is killed (a surviving one means a hole in the test, fix the TEST in a new file, never the lock).
# The last mutant row is about the harness edit in gate-phase-c-roster-memo.selftest.sh: without GATE_PHASE_C_ROSTER_VIA_CACHE=0 that harness reads no roster at all.
# GATE_DISPATCHER_PATH=<file> benches another copy of the dispatcher. Bash 3.2 compatible. Last line: RESULTADO mutantes=N mortos=K vivos=<names>.

set -uo pipefail

SELF_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
GATE="${GATE_DISPATCHER_PATH:-$SELF_DIR/quality-gate-dispatcher.sh}"
TEST="$SELF_DIR/quality-gate-dispatcher.roster-shim-unreadable.selftest.sh"
MEMO="$SELF_DIR/gate-phase-c-roster-memo.selftest.sh"
B32="${GATE_BASH32:-/home/runner/gt-remote/tools/bash-3.2.57/bin/bash}"
JOBS="${BENCH_JOBS:-6}"

for _f in "$GATE" "$TEST" "$MEMO"; do [ -f "$_f" ] || { echo "FATAL: $_f not found" >&2; exit 2; }; done
command -v python3 >/dev/null 2>&1 || { echo "FATAL: python3 not found" >&2; exit 2; }
WORK="$(mktemp -d "${TMPDIR:-/tmp}/gate-roster-mutants.XXXXXX")"
trap 'rm -rf "$WORK"' EXIT
mkdir -p "$WORK/mut" "$WORK/out"

# alive control: the unmutated dispatcher passes the locked test (and the memo harness)
if ! GATE_DISPATCHER_PATH="$GATE" timeout 60 bash "$TEST" > "$WORK/alive.out" 2>&1; then
  echo "FATAL: the unmutated dispatcher does not pass $(basename "$TEST") — the bench has nothing to say"; tail -1 "$WORK/alive.out" | cut -c1-200
  echo "RESULTADO mutantes=0 mortos=0 vivos=controle"; exit 1
fi
if ! DISPATCHER="$GATE" timeout 60 bash "$MEMO" > "$WORK/alive-memo.out" 2>&1; then
  echo "FATAL: the unmutated dispatcher does not pass $(basename "$MEMO")"; tail -1 "$WORK/alive-memo.out" | cut -c1-200
  echo "RESULTADO mutantes=0 mortos=0 vivos=controle-memo"; exit 1
fi

# name@@exact text@@replacement   (\n in a field = a newline; the anchor must occur exactly once)
cat > "$WORK/table.txt" <<'TABLE_EOF'
M01-branch-off@@  elif [ "${GATE_PHASE_C_ROSTER_VIA_CACHE-1}" = "1" ]; then@@  elif false; then
M02-rc0@@    return 1\n  elif ! _gpcr_new=$(gc_json_or_unknown gc --city@@    return 0\n  elif ! _gpcr_new=$(gc_json_or_unknown gc --city
M03-no-warn@@      warn "  Phase C: the roster cache shim@@      : "  Phase C: the roster cache shim
M04-warn-every-call@@    if [ -z "${_GPCR_SHIM_WARNED:-}" ]; then@@    if true; then
M05-flag-never-set@@      _GPCR_SHIM_WARNED=1@@      :
M06-warn-without-shim@@the roster cache shim '$_gpcr_shim' cannot be read@@the roster cache shim cannot be read
M07-warn-without-knob@@Restore the shim, or set GATE_PHASE_C_ROSTER_VIA_CACHE=0 to ask for the direct read.@@Restore the shim.
M08-any-switch@@  elif [ "${GATE_PHASE_C_ROSTER_VIA_CACHE-1}" = "1" ]; then@@  elif true; then
M09-unset-is-rollback@@  elif [ "${GATE_PHASE_C_ROSTER_VIA_CACHE-1}" = "1" ]; then@@  elif [ "${GATE_PHASE_C_ROSTER_VIA_CACHE:-}" = "1" ]; then
M10-r-to-e@@[ -r "$_gpcr_shim" ]; then@@[ -e "$_gpcr_shim" ]; then
M11-r-to-f@@[ -r "$_gpcr_shim" ]; then@@[ -f "$_gpcr_shim" ]; then
M12-r-to-x@@[ -r "$_gpcr_shim" ]; then@@[ -x "$_gpcr_shim" ]; then
M13-no-return@@    return 1\n  elif ! _gpcr_new=$(gc_json_or_unknown gc --city@@    :\n  elif ! _gpcr_new=$(gc_json_or_unknown gc --city
M14-latch-after-warn@@  _GPCR_OUT=""\n  # vazio (variável ausente ou vazia)@@  _GPCR_OUT=""; [ -z "${_GPCR_SHIM_WARNED:-}" ] || return 1\n  # vazio (variável ausente ou vazia)
M15-keep-failed-pass@@    return 1\n  elif ! _gpcr_new=$(gc_json_or_unknown gc --city@@    _GPCR_JSON='{"sessions":[]}'; _GPCR_AT=$SECONDS\n    return 1\n  elif ! _gpcr_new=$(gc_json_or_unknown gc --city
M16-empty-roster-on-failure@@    return 1\n  elif ! _gpcr_new=$(gc_json_or_unknown gc --city@@    _GPCR_OUT='{"sessions":[]}'\n    return 1\n  elif ! _gpcr_new=$(gc_json_or_unknown gc --city
M17-switch-ignored-for-a-readable-shim@@  if [ "${GATE_PHASE_C_ROSTER_VIA_CACHE-1}" = "1" ] && [ -r "$_gpcr_shim" ]; then@@  if [ -r "$_gpcr_shim" ]; then
TABLE_EOF
cat > "$WORK/mut.py" <<'PY_EOF'
import os, sys
gate, table, outdir = sys.argv[1:4]
src = open(gate, encoding="utf-8").read()
names = []
for ln in open(table, encoding="utf-8"):
    ln = ln.rstrip("\n")
    if not ln or ln.startswith("#"):
        continue
    name, old, new = ln.split("@@")
    old = old.replace("\\n", "\n")
    new = new.replace("\\n", "\n")
    if src.count(old) != 1:
        print("ANCHOR %s: %d occurrences" % (name, src.count(old)))
        sys.exit(3)
    open(os.path.join(outdir, name + ".sh"), "w", encoding="utf-8").write(src.replace(old, new, 1))
    names.append(name)
print(" ".join(names))
PY_EOF
NAMES="$(python3 -I "$WORK/mut.py" "$GATE" "$WORK/table.txt" "$WORK/mut")" || { echo "FATAL: mutant table: $NAMES" >&2; exit 2; }

TOTAL=0; DEAD=0; ALIVE=""
run_one() { # <name>: test against the mutant, result in $WORK/out/<name>.rc
  local _n="$1" _rc
  GATE_DISPATCHER_PATH="$WORK/mut/$_n.sh" timeout 90 bash "$TEST" > "$WORK/out/$_n.out" 2>&1; _rc=$?
  echo "$_rc" > "$WORK/out/$_n.rc"
}
_k=0
for _n in $NAMES; do
  _bad=""
  bash -n "$WORK/mut/$_n.sh" 2>/dev/null || _bad="bash 5"
  if [ -z "$_bad" ] && [ -x "$B32" ]; then "$B32" -n "$WORK/mut/$_n.sh" 2>/dev/null || _bad="bash 3.2.57"; fi
  if [ -n "$_bad" ]; then echo "FATAL: mutant $_n does not parse on $_bad — an invalid mutant is not a dead one" >&2; exit 2; fi
  run_one "$_n" &
  _k=$((_k+1))
  if [ "$_k" -ge "$JOBS" ]; then wait; _k=0; fi
done
wait
for _n in $NAMES; do
  TOTAL=$((TOTAL+1))
  _rc="$(cat "$WORK/out/$_n.rc" 2>/dev/null || echo '?')"
  _res="$(grep '^RESULTADO falhas=' "$WORK/out/$_n.out" | tail -1 | cut -c1-120)"
  _f="$(printf '%s' "$_res" | sed -n 's/^RESULTADO falhas=\([0-9][0-9]*\) .*/\1/p')"
  if [ "$_rc" != "0" ] && [ "$_rc" != "124" ] && [ -n "$_f" ] && [ "$_f" -gt 0 ]; then
    DEAD=$((DEAD+1)); echo "  ✓ killed   $_n ($_res)"
  else
    ALIVE="${ALIVE:+$ALIVE,}$_n"; echo "  ✗ SURVIVED $_n (rc=$_rc, ${_res:-no RESULTADO line})"
  fi
done

# the harness edit: without the switch the memo harness has no roster to read (GC_CITY=/fake/city, no shim), so it must go red
sed 's/GATE_PHASE_C_ROSTER_VIA_CACHE=0 "\$@"/"$@"/' "$MEMO" > "$WORK/memo-mutant.sh"
TOTAL=$((TOTAL+1))
if cmp -s "$MEMO" "$WORK/memo-mutant.sh"; then
  ALIVE="${ALIVE:+$ALIVE,}M18-memo-harness-switch(anchor)"; echo "  ✗ SURVIVED M18-memo-harness-switch (the sed anchor did not match: bench bug)"
elif DISPATCHER="$GATE" timeout 90 bash "$WORK/memo-mutant.sh" > "$WORK/out/memo.out" 2>&1; then
  ALIVE="${ALIVE:+$ALIVE,}M18-memo-harness-switch"; echo "  ✗ SURVIVED M18-memo-harness-switch (the harness passes without the switch)"
else
  DEAD=$((DEAD+1)); echo "  ✓ killed   M18-memo-harness-switch ($(tail -1 "$WORK/out/memo.out" | cut -c1-80))"
fi

echo ""
echo "RESULTADO mutantes=$TOTAL mortos=$DEAD vivos=${ALIVE:-nenhum}"
[ -z "$ALIVE" ]
