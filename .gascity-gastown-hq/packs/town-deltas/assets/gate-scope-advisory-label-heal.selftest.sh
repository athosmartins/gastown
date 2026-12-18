#!/usr/bin/env bash
# gate-scope-advisory-label-heal.selftest.sh — ga-qr216vw (RARO do gate em ga-slef4d6).
#
# gate_scope_advisory_post writes two things: the comment (the record) and the scope:advisory label (a marker).
# When the label add fails right after a good comment, the helper WARNs and returns 0 — and every later sweep
# finds the fingerprint and returns 10 BEFORE it reaches the label add, so the bead never gets the label.
# Before ga-slef4d6 the label was re-attempted every sweep. This pins the heal: on rc 10 the helper looks at the
# bead's labels and adds scope:advisory when it is missing — and only then. No live Dolt/gc.
set -uo pipefail

SELF_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
GUARD="${GATE_GUARD_UNDER_TEST:-$SELF_DIR/quality-gate-guard.sh}"

PASS=0
FAIL=0
ok()  { echo "  ✓ $*"; PASS=$((PASS+1)); }
bad() { echo "  ✗ $*"; FAIL=$((FAIL+1)); }
eq()  { if [ "$2" = "$3" ]; then ok "$1 (=$2)"; else bad "$1: expected [$3], got [$2]"; fi; }

T=$(mktemp -d "${TMPDIR:-/tmp}/gsalh.XXXXXX") || exit 1
trap 'rm -rf "$T"' EXIT

GATE_GUARD_LIB_ONLY=1 source "$GUARD" || { echo "FATAL: cannot source $GUARD"; exit 1; }
set +e   # the guard lib turns errexit on; the helper's non-zero returns (10/11/12) are the values under test
type gate_scope_advisory_post >/dev/null 2>&1 || { echo "FATAL: gate_scope_advisory_post missing from $GUARD"; exit 1; }
warn() { echo "WARN: $*" >> "$T/warn.log"; }

# ── in-shell bd: comments + labels persist in files; every failure is switchable ─
C="$T/comments.json"; L="$T/labels.txt"; ADDS="$T/label-adds.log"
reset() {
  echo '[]' > "$C"; : > "$L"; : > "$ADDS"
  rm -f "$T/fail-read" "$T/fail-write" "$T/fail-label" "$T/fail-label-read" "$T/empty-label-read" "$T/garbage-label-read" "$T/warn.log"
}
bd() {
  [ "${1:-}" = "-C" ] && shift 2
  local cmd="${1:-}"; shift
  case "$cmd" in
    comments)
      [ -e "$T/fail-read" ] && return 1
      cat "$C" ;;
    comment)
      [ -e "$T/fail-write" ] && return 1
      jq --arg t "$2" '. + [{text: $t}]' "$C" > "$C.tmp" && mv "$C.tmp" "$C" ;;
    label)
      local sub="${1:-}"; shift
      case "$sub" in
        add)
          echo "$*" >> "$ADDS"
          [ -e "$T/fail-label" ] && return 1
          printf '%s\n' "${2:-}" >> "$L" ;;
        list)
          [ -e "$T/fail-label-read" ] && return 1
          [ -e "$T/empty-label-read" ] && return 0
          [ -e "$T/garbage-label-read" ] && { echo '{"not":"an array"'; return 0; }
          # a bead with other labels and, when the add worked, scope:advisory
          { echo "exec:auto"; cat "$L"; } | jq -R . | jq -s . ;;
      esac ;;
  esac
}
n_comments() { jq 'length' "$C"; }
n_adds() { wc -l < "$ADDS" | tr -d ' '; }
has_label() { grep -c '^scope:advisory$' "$L"; }

F1=$'escopo-multiplo:possivel — lista numerada sem cabecalho reconhecivel.\n1. um\n2. dois\n3. tres'

echo "── 1. a label that failed once is added by a later sweep ──"
reset; : > "$T/fail-label"
gate_scope_advisory_post S ps-1 abc123 "$F1" "P"; eq "first call: comment ok, label add fails → rc 0 (the comment is the record)" "$?" "0"
eq "...the comment is there" "$(n_comments)" "1"
eq "...the label is not" "$(has_label)" "0"
rm -f "$T/fail-label" "$T/warn.log"
gate_scope_advisory_post S ps-1 abc123 "$F1" "P"; eq "next sweep (label add works again): already posted → rc" "$?" "10"
eq "...and the bead now carries scope:advisory" "$(has_label)" "1"
eq "...without a second comment" "$(n_comments)" "1"
gate_scope_advisory_post S ps-1 abc123 "$F1" "P"; eq "sweep after that: still rc" "$?" "10"
eq "...label not written again (it is there)" "$(has_label)" "1"
eq "...and exactly 2 label writes in all (the failed one + the heal)" "$(n_adds)" "2"

echo "── 2. a label that is already there is not rewritten ──"
reset
gate_scope_advisory_post S ps-1 abc123 "$F1" "P"; eq "post + label (rc)" "$?" "0"
gate_scope_advisory_post S ps-1 abc123 "$F1" "P"; eq "repeat 1 (rc)" "$?" "10"
gate_scope_advisory_post S ps-1 abc123 "$F1" "P"; eq "repeat 2 (rc)" "$?" "10"
eq "one label write in all" "$(n_adds)" "1"

echo "── 3. a label read that cannot answer writes nothing (unknown is not 'absent') ──"
for mode in fail-label-read empty-label-read garbage-label-read; do
  reset
  gate_scope_advisory_post S ps-1 abc123 "$F1" "P" >/dev/null   # posts and labels
  : > "$L"; : > "$ADDS"                                         # the bead lost the label...
  : > "$T/$mode"; rm -f "$T/warn.log"                           # ...and the label read cannot say so
  gate_scope_advisory_post S ps-1 abc123 "$F1" "P"; eq "$mode → still rc" "$?" "10"
  eq "$mode → no label write" "$(n_adds)" "0"
  eq "$mode → a WARN says the labels could not be read" "$(grep -c 'labels could not be read' "$T/warn.log" 2>/dev/null)" "1"
done

echo "── 4. a heal whose label write fails is warned and retried, never fatal ──"
reset
gate_scope_advisory_post S ps-1 abc123 "$F1" "P" >/dev/null
: > "$L"; : > "$ADDS"; : > "$T/fail-label"; rm -f "$T/warn.log"
gate_scope_advisory_post S ps-1 abc123 "$F1" "P"; eq "heal write fails → rc stays" "$?" "10"
eq "...a WARN names the label" "$(grep -c 'label could not be added' "$T/warn.log")" "1"
rm -f "$T/fail-label"
gate_scope_advisory_post S ps-1 abc123 "$F1" "P"; eq "next sweep → rc" "$?" "10"
eq "...label is there" "$(has_label)" "1"

echo ""
echo "PASS=$PASS FAIL=$FAIL"
[ "$FAIL" -eq 0 ]
