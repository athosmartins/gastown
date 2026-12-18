#!/usr/bin/env bash
# gate-scope-advisory-post.selftest.sh — ga-slef4d6.
#
# gate_scope_advisory_post (quality-gate-guard.sh) posts the non-blocking "Gate scope advisory" ONCE per
# (bead, sha, finding). The locked repro (story-delivery-scope-advisory-dedup.selftest.sh) drives the real
# task-reconciler backstop; this file pins the helper's own contract, including what the dispatcher relies on
# (the branch tip is part of the key) and the three-state read of the bead's comments. No live Dolt/gc.
set -uo pipefail

SELF_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
GUARD="${GATE_GUARD_UNDER_TEST:-$SELF_DIR/quality-gate-guard.sh}"

PASS=0
FAIL=0
ok()  { echo "  ✓ $*"; PASS=$((PASS+1)); }
bad() { echo "  ✗ $*"; FAIL=$((FAIL+1)); }
eq()  { if [ "$2" = "$3" ]; then ok "$1 (=$2)"; else bad "$1: expected [$3], got [$2]"; fi; }

T=$(mktemp -d "${TMPDIR:-/tmp}/gsap.XXXXXX") || exit 1
trap 'rm -rf "$T"' EXIT

GATE_GUARD_LIB_ONLY=1 source "$GUARD" || { echo "FATAL: cannot source $GUARD"; exit 1; }
set +e   # the guard lib turns errexit on; the helper's non-zero returns (10/11/12) are the values under test
type gate_scope_advisory_post >/dev/null 2>&1 || { echo "FATAL: gate_scope_advisory_post missing from $GUARD"; exit 1; }
warn() { echo "WARN: $*" >> "$T/warn.log"; }

# ── in-shell bd: comments + labels persist in files; failures are switchable ─
C="$T/comments.json"; L="$T/labels.txt"
reset() { echo '[]' > "$C"; : > "$L"; rm -f "$T/fail-read" "$T/fail-write" "$T/fail-label" "$T/garbage-read" "$T/empty-read" "$T/warn.log"; }
bd() {
  [ "${1:-}" = "-C" ] && shift 2
  local cmd="${1:-}"; shift
  case "$cmd" in
    comments)
      [ -e "$T/fail-read" ] && return 1
      [ -e "$T/empty-read" ] && return 0
      [ -e "$T/garbage-read" ] && { echo '{"not":"an array"'; return 0; }
      cat "$C" ;;
    comment)
      [ -e "$T/fail-write" ] && return 1
      jq --arg t "$2" '. + [{text: $t}]' "$C" > "$C.tmp" && mv "$C.tmp" "$C" ;;
    label)
      [ -e "$T/fail-label" ] && return 1
      echo "$*" >> "$L" ;;
  esac
}
n_comments() { jq 'length' "$C"; }

F1=$'escopo-multiplo:possivel — lista numerada sem cabecalho reconhecivel.\n1. um\n2. dois\n3. tres'
F2=$'escopo-multiplo:possivel — lista numerada sem cabecalho reconhecivel.\n1. outro\n2. dois\n3. tres'

echo "── 1. fingerprint ──"
a=$(gate_scope_advisory_fp ps-1 abc123 "$F1"); b=$(gate_scope_advisory_fp ps-1 abc123 "$F1")
eq "same (bead, sha, finding) → same fingerprint" "$a" "$b"
eq "fingerprint is 16 hex chars" "$(printf '%s' "$a" | grep -cE '^[0-9a-f]{16}$')" "1"
[ "$a" != "$(gate_scope_advisory_fp ps-2 abc123 "$F1")" ] && ok "other bead → other fingerprint" || bad "other bead gave the same fingerprint"
[ "$a" != "$(gate_scope_advisory_fp ps-1 def456 "$F1")" ] && ok "other sha → other fingerprint" || bad "other sha gave the same fingerprint"
[ "$a" != "$(gate_scope_advisory_fp ps-1 abc123 "$F2")" ] && ok "other finding → other fingerprint" || bad "other finding gave the same fingerprint"

echo "── 2. once per (bead, sha, finding) ──"
reset
gate_scope_advisory_post S ps-1 abc123 "$F1" "Gate scope advisory (t)"; eq "first call posts (rc)" "$?" "0"
gate_scope_advisory_post S ps-1 abc123 "$F1" "Gate scope advisory (t)"; eq "second call, same triple: skip (rc)" "$?" "10"
gate_scope_advisory_post S ps-1 abc123 "$F1" "Gate scope advisory (t)"; eq "third call, same triple: skip (rc)" "$?" "10"
eq "one comment after three calls" "$(n_comments)" "1"
eq "scope:advisory label added once" "$(grep -c 'scope:advisory' "$L")" "1"
eq "comment carries the prefix and the finding" "$(jq -r '.[0].text' "$C" | grep -c -e '^Gate scope advisory (t): escopo-multiplo:possivel' -e '1. um')" "2"
gate_scope_advisory_post S ps-1 def456 "$F1" "Gate scope advisory (t)"; eq "same finding on a NEW sha (dispatcher: new commit) posts again (rc)" "$?" "0"
gate_scope_advisory_post S ps-1 def456 "$F1" "Gate scope advisory (t)"; eq "...and only once (rc)" "$?" "10"
gate_scope_advisory_post S ps-1 abc123 "$F2" "Gate scope advisory (t)"; eq "a changed finding on the old sha posts again (rc)" "$?" "0"
eq "three distinct triples → three comments" "$(n_comments)" "3"
# the prefix is wording, not identity: the dispatcher and the backstop reporting the same (bead, sha, finding) speak once
gate_scope_advisory_post S ps-1 abc123 "$F1" "Gate scope advisory (other path)"; eq "same triple under another prefix: skip (rc)" "$?" "10"

echo "── 3. unknown is not 'not posted yet' ──"
reset; : > "$T/fail-read"
gate_scope_advisory_post S ps-1 abc123 "$F1" "P"; eq "comments read fails → rc" "$?" "11"
eq "...nothing written" "$(n_comments)$(wc -l < "$L" | tr -d ' ')" "00"
eq "...and a WARN says why" "$(grep -c 'could not be read' "$T/warn.log")" "1"
reset; : > "$T/empty-read"
gate_scope_advisory_post S ps-1 abc123 "$F1" "P"; eq "comments read answers nothing at all → rc" "$?" "11"
eq "...nothing written" "$(n_comments)" "0"
reset; : > "$T/garbage-read"
gate_scope_advisory_post S ps-1 abc123 "$F1" "P"; eq "comments read answers broken JSON → rc" "$?" "11"
eq "...nothing written" "$(n_comments)" "0"
reset
gate_scope_advisory_post S ps-1 abc123 "$F1" "P"; eq "an empty comment list ([]) is 'nothing said yet': posts (rc)" "$?" "0"

echo "── 4. a failed write is retried, not remembered as done ──"
reset; : > "$T/fail-write"
gate_scope_advisory_post S ps-1 abc123 "$F1" "P"; eq "comment write fails → rc" "$?" "1"
eq "...nothing recorded, no label" "$(n_comments)$(wc -l < "$L" | tr -d ' ')" "00"
rm -f "$T/fail-write"
gate_scope_advisory_post S ps-1 abc123 "$F1" "P"; eq "next call (write works again) posts (rc)" "$?" "0"
eq "...one comment" "$(n_comments)" "1"
reset; : > "$T/fail-label"
gate_scope_advisory_post S ps-1 abc123 "$F1" "P"; eq "label add fails after a good comment → still rc 0 (the comment is the record)" "$?" "0"
eq "...comment is there" "$(n_comments)" "1"
eq "...WARN names the label" "$(grep -c 'label could not be added' "$T/warn.log")" "1"
gate_scope_advisory_post S ps-1 abc123 "$F1" "P"; eq "...and a repeat call does not comment again (rc)" "$?" "10"

echo "── 5. no sha tool → cannot dedupe → posts nothing ──"
reset
mkdir -p "$T/emptybin"
( PATH="$T/emptybin"; gate_scope_advisory_post S ps-1 abc123 "$F1" "P"; echo "rc=$?" > "$T/nosha.rc" ) >/dev/null 2>&1
eq "no sha256 tool → rc" "$(cat "$T/nosha.rc" 2>/dev/null)" "rc=12"
eq "...nothing written" "$(n_comments)" "0"

echo ""
echo "PASS=$PASS FAIL=$FAIL"
[ "$FAIL" -eq 0 ]
