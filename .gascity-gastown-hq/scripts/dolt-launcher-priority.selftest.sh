#!/usr/bin/env bash
# dolt-launcher-priority.selftest.sh (ga-ugq1lum) — every launchd job that can (re)start Dolt, or
# that measures Dolt's priority, must run in the Interactive class.
#
# WHY: a launchd job with no ProcessType runs in the "daemon" class and every child it spawns
# gets macOS scheduling priority 20 (`ps -o pri=`); Interactive gives 31. `nice` does NOT move
# it (a nice-15 shell still reads pri 31). Measured 17/12/2026 with throwaway jobs: default 20,
# Standard 20, Interactive 31, Adaptive 4, Background 4. Dolt launched by a no-ProcessType job
# (com.gastown.dolt-server, the `gc dolt restart` in dolt-hang-watchdog.sh, or `_resurrect_dolt`
# in dolt-disk-floor-guard.sh) came back at pri 20 after the supervisor religou on 17/12 03:53
# and the whole city ran 3-5x slower until the Mayor restarted it from a pri-31 shell. The
# nice detector (ga-0k78d4) read ni=0 = "ok" the whole time: it was blind to this.
#
# WHAT THIS CHECKS (hermetic: reads repo files only, touches no launchd, no Dolt):
#   1. DISCOVERY finds the launcher plists by what they RUN, not by a hand list, so a new
#      launcher cannot slip in. It must find at least MIN_LAUNCHERS (a broken glob / a plutil
#      that fails must FAIL the run — "found nothing" is never "all good").
#   2. Each one must carry ProcessType == Interactive. Absent, Standard, Adaptive and
#      Background all fail (Adaptive/Background measured pri 4).
#   3. The checker is itself tested on mutants (ProcessType removed / Standard / Adaptive /
#      Background / unreadable plist) — it must FAIL each one — and on a good plist.
#
# `--live` (read-only, NOT part of the hermetic run): also compares ~/Library/LaunchAgents/<label>.plist
# with the repo copy and prints the drift. This is how the Mayor checks that the reload happened.
# A live copy that is missing or unreadable is reported as UNKNOWN, never as OK.
set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO="$(cd "$HERE/.." && pwd)"
MIN_LAUNCHERS=4
LIVE=0
[ "${1:-}" = "--live" ] && LIVE=1

pass=0; fail=0
ok()  { pass=$((pass+1)); echo "  ok   $*"; }
bad() { fail=$((fail+1)); echo "  FAIL $*"; }

# plist_json FILE — the plist as JSON on stdout. Prints nothing and returns 1 when it cannot be
# read: an unreadable plist is a FAILURE of the check, never "has no ProcessType so skip it".
plist_json() { plutil -convert json -o - "$1" 2>/dev/null; }

# process_type FILE — prints the ProcessType ("" when the key is absent); rc 1 when unreadable.
process_type() {
  local _j
  _j="$(plist_json "$1")" || return 1
  [ -n "$_j" ] || return 1
  printf '%s' "$_j" | python3 -I -c 'import json,sys; print(json.load(sys.stdin).get("ProcessType",""))' 2>/dev/null
}

# launches_dolt FILE — rc 0 when the job's own command line (ProgramArguments) is one of the
# things that start Dolt or that read its priority: the boot launcher (`gc dolt start`), the
# hang watchdog (`gc dolt restart`), the disk-floor guard (`_resurrect_dolt` → `gc dolt start`),
# and the latency alarm (its own priority is the baseline the Dolt priority is compared with).
launches_dolt() {
  plist_json "$1" | python3 -I -c '
import json, re, sys
d = json.load(sys.stdin)
cmd = " ".join(d.get("ProgramArguments", []))
pat = r"gc dolt (start|restart)|dolt-hang-watchdog\.sh|dolt-disk-floor-guard\.sh|dolt-latency-alarm\.sh|dolt sql-server"
sys.exit(0 if re.search(pat, cmd) else 1)
' 2>/dev/null
}

# check_plist FILE — rc 0 only when ProcessType is exactly Interactive; says why otherwise.
check_plist() {
  local _pt
  if ! _pt="$(process_type "$1")"; then
    echo "unreadable plist: $1"; return 1
  fi
  case "$_pt" in
    Interactive) return 0 ;;
    '')          echo "no ProcessType (launchd 'daemon' class → children at pri 20): $1"; return 1 ;;
    *)           echo "ProcessType=$_pt (want Interactive; Standard=20, Adaptive/Background=4): $1"; return 1 ;;
  esac
}

echo "== 1. launcher plists in the repo =="
# (while-read, not mapfile: this must run under macOS /bin/bash 3.2 too)
CANDIDATES=(); LAUNCHERS=()
while IFS= read -r p; do
  [ -n "$p" ] || continue
  CANDIDATES+=("$p")
  if launches_dolt "$p"; then LAUNCHERS+=("$p"); fi
done < <(ls "$REPO"/scripts/*.plist "$REPO"/packs/*/assets/*.plist 2>/dev/null)
if [ "${#LAUNCHERS[@]}" -ge "$MIN_LAUNCHERS" ]; then
  ok "discovery found ${#LAUNCHERS[@]} Dolt launcher/measurer plists (>= $MIN_LAUNCHERS)"
else
  bad "discovery found only ${#LAUNCHERS[@]} (< $MIN_LAUNCHERS) of ${#CANDIDATES[@]} plists — a broken glob or plutil must not pass as 'all good'"
fi
for want in com.gastown.dolt-server com.gascity.dolt-hang-watchdog com.gascity.dolt-disk-floor-guard com.gascity.dolt-latency-alarm; do
  hit=0
  for p in "${LAUNCHERS[@]}"; do
    [ "$(plist_json "$p" | python3 -I -c 'import json,sys; print(json.load(sys.stdin).get("Label",""))' 2>/dev/null)" = "$want" ] && hit=1
  done
  if [ "$hit" = 1 ]; then ok "$want is versioned in the repo"; else bad "$want is NOT versioned in the repo (live-only plists drift and cannot be linted)"; fi
done

echo "== 2. every launcher is Interactive =="
for p in "${LAUNCHERS[@]}"; do
  if msg="$(check_plist "$p")"; then ok "Interactive: ${p#$REPO/}"; else bad "$msg"; fi
done

echo "== 3. the checker catches mutants =="
SCRATCH="$(mktemp -d "${TMPDIR:-/tmp}/dolt-launcher-prio.XXXXXX")"
trap 'rm -rf "$SCRATCH"' EXIT
GOOD='<?xml version="1.0" encoding="UTF-8"?><!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd"><plist version="1.0"><dict><key>Label</key><string>x</string><key>ProgramArguments</key><array><string>/bin/bash</string><string>/x/dolt-hang-watchdog.sh</string></array>%s</dict></plist>'
mutant() { # NAME EXTRA-XML EXPECT(pass|fail)
  local f="$SCRATCH/$1.plist"
  # shellcheck disable=SC2059
  printf "$GOOD" "$2" > "$f"
  if check_plist "$f" >/dev/null; then got=pass; else got=fail; fi
  if [ "$got" = "$3" ]; then ok "mutant $1 → $got"; else bad "mutant $1 → $got (want $3)"; fi
}
mutant interactive '<key>ProcessType</key><string>Interactive</string>' pass
mutant absent      '' fail
mutant standard    '<key>ProcessType</key><string>Standard</string>' fail
mutant adaptive    '<key>ProcessType</key><string>Adaptive</string>' fail
mutant background  '<key>ProcessType</key><string>Background</string>' fail
mutant lowercase   '<key>ProcessType</key><string>interactive</string>' fail
printf 'not a plist' > "$SCRATCH/garbage.plist"
if check_plist "$SCRATCH/garbage.plist" >/dev/null; then bad "mutant garbage → pass (an unreadable plist must FAIL)"; else ok "mutant garbage → fail"; fi
if check_plist "$SCRATCH/does-not-exist.plist" >/dev/null; then bad "mutant missing → pass"; else ok "mutant missing → fail"; fi

if [ "$LIVE" = 1 ]; then
  echo "== 4. --live: ~/Library/LaunchAgents vs repo (read-only) =="
  for p in "${LAUNCHERS[@]}"; do
    label="$(plist_json "$p" | python3 -I -c 'import json,sys; print(json.load(sys.stdin).get("Label",""))' 2>/dev/null)"
    live="$HOME/Library/LaunchAgents/$label.plist"
    if [ ! -f "$live" ]; then echo "  UNKNOWN $label: no live plist at $live"; continue; fi
    if msg="$(check_plist "$live")"; then echo "  ok   live $label Interactive"; else echo "  DRIFT live: $msg  → reload needed (Mayor)"; fi
  done
fi

echo
echo "dolt-launcher-priority.selftest: $pass ok, $fail FAIL"
[ "$fail" -eq 0 ]
