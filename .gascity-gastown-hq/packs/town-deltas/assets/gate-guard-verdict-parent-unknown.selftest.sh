#!/usr/bin/env bash
# A pending verdict whose parent gate-run does not exist (gate-run:unknown) must be skipped, never kill the guard sweep (15/12-16/12/2026 outage).
# Runs the REAL block of Step 0b.1, cut out of the guard, under the guard's own `set -euo pipefail`, with a stub `bd`.
set -u
DIR=$(cd "$(dirname "$0")" && pwd); G="${GUARD_UNDER_TEST:-$DIR/quality-gate-guard.sh}"
T=$(mktemp -d "${TMPDIR:-/tmp}/guard-unknown.XXXXXX") || exit 2
trap 'rm -rf "$T"' EXIT
awk '/^if DEAD_VERDICT_JSON=/{p=1} /^log "Step 0b\.2/{p=0} p' "$G" > "$T/block.sh"
[ "$(wc -l < "$T/block.sh")" -gt 30 ] || { echo "BAD could not cut Step 0b.1 out of $G"; exit 1; }
cat > "$T/run.sh" <<'R'
set -euo pipefail
GC_CITY=/nonexistent GATE_DEAD_VERDICT_GRACE_MINUTES=15 SESS_SNAP_JSON='{"sessions":[{"session_name":"some-other-session","closed":false}]}'
log(){ echo "LOG $*"; }; warn(){ echo "WARN $*"; }
bd(){ case " $* " in
  *" list "*) echo '[{"id":"v-1","assignee":"gate-reviewer-x","updated_at":"2026-01-01T00:00:00Z","labels":["gate-run:unknown","verdict:pending"]}]' ;;
  *" show "*) return 1 ;;
  *) echo "MUTATION $*"; return 0 ;; esac; }
age_minutes_of(){ echo 600; }
marker_status_from_labels(){ echo ""; }; gaterun_status_terminal(){ echo 0; }
R
# ga-kpnklx0: the block now asks session_snapshot_valid before it reads the assignee's liveness. Use the
# guard's REAL function (not a stub) and hand the block a READABLE list (a non-empty sessions array whose
# rows are objects; an EMPTY list is unreadable too since ga-hsfbo5t): a list that is not readable skips the
# verdict before the parent lookup, and this test would then pass without ever reaching the
# unresolvable-parent branch it claims to cover.
awk '/^session_snapshot_valid\(\)/{p=1} p{print} p&&/^}/{exit}' "$G" >> "$T/run.sh"
# every helper the block calls that is defined in the guard and not stubbed above answers "not alive"
grep -oE '\b(reviewer|session|verdict|assignee)[a-z_]*(alive|live)[a-z_]*\b' "$T/block.sh" | sort -u | while read -r f; do
  grep -qE "^${f}\(\)" "$G" && echo "$f(){ echo 0; }"; done >> "$T/run.sh"
cat "$T/block.sh" >> "$T/run.sh"; echo 'echo SWEEP-CONTINUED' >> "$T/run.sh"
out=$(/bin/bash "$T/run.sh" 2>&1); rc=$?
ok=0; bad=0; t(){ if eval "$2"; then ok=$((ok+1)); echo "ok  $1"; else bad=$((bad+1)); echo "BAD $1"; fi; }
t "the sweep survives an unresolvable parent" '[ $rc -eq 0 ] && printf "%s" "$out" | grep -q SWEEP-CONTINUED'
t "the skip is visible in the log" 'printf "%s" "$out" | grep -q "unresolvable via bd show"'
t "nothing was written" '! printf "%s" "$out" | grep -q MUTATION'
[ "$bad" -eq 0 ] || printf '%s\n' "$out"
echo "$ok ok, $bad BAD"; [ "$bad" -eq 0 ]
