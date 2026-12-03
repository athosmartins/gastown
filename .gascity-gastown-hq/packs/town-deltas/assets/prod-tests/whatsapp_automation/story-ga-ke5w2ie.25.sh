#!/usr/bin/env bash
# prod-tests/whatsapp_automation/story-ga-ke5w2ie.25.sh
#
# Story-specific prod test for ga-ke5w2ie.25 — Mini64 9-F3: the spatial step of
# the SPE alert and the lot adjacency graph run locally on the mini 64.
# Invoked by run.sh when STORY_ID=ga-ke5w2ie.25.
#
# WHAT THIS PROVES, against the WA runtime and this machine's launchd:
#   1. both installed LaunchAgents ask for `local`;
#   2. what launchd has loaded says `local` too (a reload the deploy put off
#      because the job was running is reported as PENDING, not failed);
#   3. the deployed SPE build defaults to `local`, also for an unrecognised value;
#   4. the per-round line carries the swap read from this machine, the deployed
#      adjacency entry point writes it (run with a refused setting, so it computes
#      nothing) and the SPE build source calls it.
#
# DOES NOT PROVE a nightly round (time, RAM/swap, no fallback): that is the
# 3-night verdict bead. The last round of each job is only reported here.
#
# No network, nothing is computed, no data file is written.

set -uo pipefail

WA_ROOT="${WA_ROOT:-/Users/athos/gt/whatsapp_automation}"
WA_PY="${WA_PY:-$WA_ROOT/venv/bin/python3}"
LA_DIR="${LA_DIR:-$HOME/Library/LaunchAgents}"
DEFERRED="${DEPLOY_DEFERRED_RELOADS_FILE:-/tmp/daemon_deploy_deferred_reloads.txt}"

log()  { echo "[prod-test:ga-ke5w2ie.25] $*"; }
fail() { echo "[prod-test:ga-ke5w2ie.25] FAIL: $*" >&2; exit 1; }

for f in scripts/map_viewer/build_spe_alert.py scripts/map_viewer/lot_adjacency_no.py lib/mem_pico.py; do
  [ -f "$WA_ROOT/$f" ] || fail "$f not found under $WA_ROOT — deploy incomplete?"
done
[ -x "$WA_PY" ] || fail "no WA interpreter at $WA_PY"

check_installed() { # <label> <key>
  local file="$LA_DIR/$1.plist" value
  # empty → the key holds an empty string: not local, fail; failed (no file, no key, unreadable plist) → fail
  value=$(plutil -extract "EnvironmentVariables.$2" raw -o - "$file" 2>/dev/null) || fail "$file has no $2 (or cannot be read) — the deploy did not install it"
  [ "$value" = local ] || fail "$file has $2='$value', expected local"
  log "installed: $1 has $2=local"
}

check_loaded() { # <label> <key>
  local out value
  # empty → no key in the output, judged below as not local; failed → the job is not loaded: fail
  out=$(launchctl print "gui/$(id -u)/$1" 2>/dev/null) || fail "$1 is not loaded in launchd"
  value=$(printf '%s\n' "$out" | awk -v k="$2" '$1 == k && $2 == "=>" {print $3; exit}')
  if [ "$value" = local ]; then log "loaded: $1 has $2=local"; return 0; fi
  # empty → no reload pending: fail below; unreadable or missing file → same, a pending reload is never assumed
  if grep -qF "/$1.plist" "$DEFERRED" 2>/dev/null; then
    log "PENDING: $1 still loaded with $2='${value:-<absent>}' — the deploy put the reload off ($DEFERRED)"
    return 0
  fi
  fail "$1 is loaded with $2='${value:-<absent>}', expected local"
}

for pair in com.whatsapp.spe-alert-build:SPE_ALERT_ONDE com.whatsapp.lotes-rebuild:LOTES_ADJ_ONDE; do
  check_installed "${pair%%:*}" "${pair##*:}"
  check_loaded "${pair%%:*}" "${pair##*:}"
done

log "asserting the deployed defaults and the per-round line in $WA_ROOT ..."
env -u SPE_ALERT_ONDE NOTIFY_DISABLE=1 PYTHONDONTWRITEBYTECODE=1 "$WA_PY" - "$WA_ROOT" <<'PY' || fail "deployed code does not behave as the story requires"
import io, logging, os, sys
from pathlib import Path
root = Path(sys.argv[1])
sys.path[:0] = [str(root), str(root / "scripts" / "map_viewer")]
import build_spe_alert as bsa
from lib import mem_pico

def check(cond, what):
    if not cond:
        raise SystemExit(f"assertion failed: {what}")

check(bsa._onde_do_ambiente() == "local", "unset SPE_ALERT_ONDE must mean local")
os.environ["SPE_ALERT_ONDE"] = "valor-que-ninguem-conhece"
check(bsa._onde_do_ambiente() == "local", "an unrecognised SPE_ALERT_ONDE must mean local")

# empty → impossible (a number or None); failed → None, which fails here
swap = mem_pico.swap_usado_mb()
check(swap is not None and swap >= 0, f"swap must be readable on this machine, got {swap!r}")
buf = io.StringIO()
lg = logging.getLogger("prod-test")
lg.addHandler(logging.StreamHandler(buf))
lg.setLevel(logging.INFO)
lg.propagate = False
mem_pico.registrar_rodada(lg, "prod-test", "local", 1, swap, "rc 0")
line = buf.getvalue()
check(line.startswith("rodada [prod-test]: passo espacial: local · rc 0 · tempo 1 s · swap da máquina: antes "), f"round line: {line!r}")
check("ILEGÍVEL" not in line, f"round line with a readable swap: {line!r}")
PY

log "asserting both jobs write the round line ..."
# empty output or a crash before the line → no match below → fail; rc 1 is the expected refusal, any other rc fails
out=$(cd "$WA_ROOT" && LOTES_ADJ_ONDE=recusa-do-prod-test NOTIFY_DISABLE=1 PYTHONDONTWRITEBYTECODE=1 "$WA_PY" scripts/map_viewer/lot_adjacency_no.py rodar 2>&1)
rc=$?
[ "$rc" = 1 ] || fail "adjacency entry point with a refused setting: expected rc 1, got $rc: $(printf '%s\n' "$out" | tail -n 3)"
printf '%s\n' "$out" | grep -qF "rodada [grafo de vizinhança]: passo espacial: n/a · rc 1 · tempo " || fail "adjacency entry point wrote no round line: $(printf '%s\n' "$out" | tail -n 3)"
# empty (no call) and unreadable source → both fail
grep -qF 'mem_pico.registrar_rodada(logger, "spe-alert-build"' "$WA_ROOT/scripts/map_viewer/build_spe_alert.py" || fail "SPE build does not call the round line"

report_round() { # <log file> <name in the round line>
  local line rc
  # empty → no round with the new line yet; unreadable or missing → said as such, never as "none yet"
  [ -r "$1" ] || { log "last round of $2: unknown — $1 is missing or unreadable"; return 0; }
  line=$(grep -F "rodada [$2]:" "$1"); rc=$?
  if [ "$rc" -gt 1 ]; then log "last round of $2: unknown — could not read $1 (grep rc $rc)"; return 0; fi
  line=$(printf '%s\n' "$line" | tail -n 1)
  log "last round of $2: ${line:-none with the new line yet}"
}
report_round "$WA_ROOT/logs/spe_alert_build_stderr.log" "spe-alert-build"
report_round "$WA_ROOT/logs/lotes_rebuild.log" "grafo de vizinhança"

log "PASS"
