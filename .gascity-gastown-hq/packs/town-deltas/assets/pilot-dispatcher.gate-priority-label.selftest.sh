#!/usr/bin/env bash
# pilot-dispatcher.gate-priority-label.selftest.sh — ga-paum19s: _filter_built must not read the operator label gate:priority as proof
# that a bead is already built.
#
# What went wrong (06/12). _filter_built drops every candidate that "carries a gate:* lifecycle label". The test was the bare prefix `gate:`
# minus a short carve-out list (gate:needs-fix, gate:needs-human, gate:fix-attempt:N, gate:prod-deploy:*). gate:priority is none of the gate's
# states: the Mayor sets it by hand on a bead to move it up the gate queue, the gate has ignored it since ga-q8tj7p, and no code writes it.
# On a bead that was NOT built yet it vetoed the dispatch in every sweep — wa-66odj7 (a P0 panel fix), ga-5apvwd3 and ga-kh8d3mi sat
# unbuilt behind `EXCLUÍDO <id> por _filter_built: gate:* lifecycle label present`.
#
# Proved here on the REAL function text cut out of the dispatcher, through the filter's own test seams (PILOT_TEST_*: no bd, no git, no Dolt):
#   (1) a bead whose only gate label is gate:priority stays a candidate and leaves no exclusion line;
#   (2) the carve-out does not swallow a real gate state: queued / reviewing / passed / failed / needs-rebase / needs-remerge still veto,
#       alone and next to gate:priority, and the veto is still logged with its reason;
#   (3) the harness reads labels at all: a bead with no gate label is kept.
# Env: GPL_DISPATCHER_UNDER_TEST points at a mutant dispatcher. Exit 0 iff every check holds.
set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
DISPATCHER="${GPL_DISPATCHER_UNDER_TEST:-$HERE/pilot-dispatcher.sh}"
[ -f "$DISPATCHER" ] || { echo "FATAL: dispatcher not found at $DISPATCHER" >&2; exit 2; }
command -v jq >/dev/null 2>&1 || { echo "FATAL: jq is required" >&2; exit 2; }
. "$HERE/selftest-sandbox-path.lib.sh" || { echo "FATAL: cannot source $HERE/selftest-sandbox-path.lib.sh" >&2; exit 2; }

P=0; F=0; FAILS=""
ok()  { echo "  ok: $*"; P=$((P+1)); }
bad() { echo "  BAD: $*"; F=$((F+1)); FAILS="${FAILS}  BAD: $*"$'\n'; }

WORK="$(mktemp -d "${TMPDIR:-/tmp}/ga-paum19s-gpl.XXXXXX")" || { echo "FATAL: mktemp failed" >&2; exit 2; }
trap 'rm -rf "$WORK"' EXIT
mkdir -p "$WORK/bin" || { echo "FATAL: cannot create $WORK/bin" >&2; exit 2; }
# jq is the filter's own JSON tool; bd and gc stay absent, so a call that slips past the test seams dies "command not found" instead of reaching the town
sandbox_path_init "$WORK" jq || exit 2

# vazio (the function is not in the dispatcher) → FATAL exit 2 in the loop below, never a verdict; falhou (sed cannot read the file) → same FATAL
fn() { sed -n "/^$1() {/,/^}\$/p" "$DISPATCHER"; }
FB="$(fn _filter_built)"; HOM="$(fn _beadid_has_open_gate_marker)"; HAA="$(fn _beadid_has_active_gate_artifact)"
for pair in "FB:_filter_built" "HOM:_beadid_has_open_gate_marker" "HAA:_beadid_has_active_gate_artifact"; do
  v="${pair%%:*}"; [ -n "${!v}" ] || { echo "FATAL: ${pair#*:} not found in $DISPATCHER" >&2; exit 2; }
done

cat > "$WORK/in.json" <<'JSON'
[
 {"id":"gp-plain",          "labels":["ctx:ready","exec:auto","story:approved"]},
 {"id":"gp-prio",           "labels":["ctx:ready","exec:auto","gate:priority","story:approved"]},
 {"id":"gp-queued",         "labels":["story:approved","gate:queued"]},
 {"id":"gp-reviewing",      "labels":["story:approved","gate:reviewing"]},
 {"id":"gp-passed",         "labels":["story:approved","gate:passed"]},
 {"id":"gp-failed",         "labels":["story:approved","gate:failed"]},
 {"id":"gp-rebase",         "labels":["story:approved","gate:needs-rebase"]},
 {"id":"gp-remerge",        "labels":["story:approved","gate:needs-remerge"]},
 {"id":"gp-prio-queued",    "labels":["gate:priority","gate:queued"]},
 {"id":"gp-prio-reviewing", "labels":["gate:reviewing","gate:priority"]},
 {"id":"gp-prio-rebase",    "labels":["gate:priority","gate:needs-rebase"]}
]
JSON

# the real function in a child /bin/bash under the dispatcher's strictness; the seams (defined, empty) mean "no branch, no open marker, no active gate run anywhere"
cat > "$WORK/run.sh" <<EOF
set -euo pipefail
export PATH='$SANDBOX_PATH'
log()  { echo "[pilot-dispatcher] \$*"; }
warn() { echo "[pilot-dispatcher] WARN: \$*"; }
GC_CITY='$WORK/city'
$HOM
$HAA
$FB
PILOT_TEST_BRANCH_BEADS=""
PILOT_TEST_GATE_OPEN_BEADS=""
PILOT_TEST_GATE_ACTIVE_BEADS=""
_filter_built < '$WORK/in.json'
EOF
/bin/bash "$WORK/run.sh" > "$WORK/out" 2> "$WORK/err"
RC=$?
[ "$RC" -eq 0 ] || { echo "FATAL: the harness died (rc $RC) before any verdict:" >&2; tail -5 "$WORK/err" >&2; exit 2; }

# vazio ([] — every bead dropped) → KEPT is blank and each check_kept below fails BY NAME; falhou/ilegível (jq error, not an id list) → FATAL harness, never a verdict
KEPT=" $(jq -r '.[].id' "$WORK/out" | tr '\n' ' ')"
jq -e 'type == "array"' "$WORK/out" >/dev/null 2>&1 || { echo "FATAL: the filter's output is not a JSON array" >&2; exit 2; }
is_kept() { case "$KEPT" in *" $1 "*) return 0 ;; esac; return 1; }

# the trace is read with grep: an unreadable file would look like "no exclusion line" and let every kept check pass, so prove it is readable first
[ -r "$WORK/err" ] || { echo "FATAL: cannot read the filter's trace $WORK/err" >&2; exit 2; }

check_kept() { # <id> <what it is>
  if ! is_kept "$1"; then bad "$2 ($1) — the bead was DROPPED by _filter_built (kept:$KEPT)"; return; fi
  if grep -qF "EXCLUÍDO $1 por" "$WORK/err"; then bad "$2 ($1) — kept, but an exclusion line was logged for it"; return; fi
  ok "$2 ($1) — kept, no exclusion line"
}
check_dropped() { # <id> <what it is>
  if is_kept "$1"; then bad "$2 ($1) — expected the gate veto, but the bead was KEPT (kept:$KEPT)"; return; fi
  if ! grep -qF "EXCLUÍDO $1 por _filter_built: gate:* lifecycle label present" "$WORK/err"; then bad "$2 ($1) — dropped, but the veto was not logged with its reason"; return; fi
  ok "$2 ($1) — dropped, logged: gate:* lifecycle label present"
}

echo "(1) gate:priority is not a gate state"
check_kept    gp-prio           "gate:priority alone"
echo "(2) real gate states still veto, alone and next to gate:priority"
check_dropped gp-queued         "gate:queued"
check_dropped gp-reviewing      "gate:reviewing"
check_dropped gp-passed         "gate:passed"
check_dropped gp-failed         "gate:failed"
check_dropped gp-rebase         "gate:needs-rebase"
check_dropped gp-remerge        "gate:needs-remerge"
check_dropped gp-prio-queued    "gate:priority + gate:queued"
check_dropped gp-prio-reviewing "gate:reviewing + gate:priority"
check_dropped gp-prio-rebase    "gate:priority + gate:needs-rebase"
echo "(3) the harness reads labels"
check_kept    gp-plain          "no gate label"

echo
if [ "$F" -gt 0 ]; then
  printf '%s' "$FAILS"
  echo "SELFTEST FAIL: $P ok, $F bad"
  exit 1
fi
echo "SELFTEST PASS: $P ok"
exit 0
