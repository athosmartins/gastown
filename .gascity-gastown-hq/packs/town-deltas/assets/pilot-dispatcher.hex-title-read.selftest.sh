#!/usr/bin/env bash
# pilot-dispatcher.hex-title-read.selftest.sh — ga-t8d8akf
#
# bead_domain()'s hex clause, tier 2, reads the bead TITLE with a second jq call (the first jq read built `hay` from the
# whole bead). When that second read FAILS, hex_title used to become "" — the same value as a bead whose title is simply
# empty or does not name Hex — and the function answered the same inert "no pin" with no log and no count. The inert
# direction is right (a doubt never pins a bead to the persistent owner, ga-flvi4w4); the silence is the defect: nobody
# can tell "this bead is not about Hex" from "I could not read the title of a bead that cites a notebook".
#
# Found by the gate in the review of ga-flvi4w4 (run ga-q4ntka5, finding RARO), filed as ga-t8d8akf.
#
# What this file pins, one derived value per case — the domain on stdout and the diagnostic on stderr:
#   R  the title read fails            -> domain is NOT hex (inert, unchanged) AND exactly one WARN line on stderr that
#                                         names the function, the bead and the jq exit code
#   E  empty / missing / null title    -> no WARN: "empty" is a normal answer, not a failure
#   K  the title reads fine            -> no WARN, and the verdict is the one ga-flvi4w4 pinned (hex iff the title names Hex)
#   T  tier 1 vocabulary, or no notebook mention at all -> the title is never read, so there is nothing to warn about
#
# Harness: cuts the REAL bead_domain() out of pilot-dispatcher.sh (the awk idiom of the other selftests) and runs it on
# synthetic bead JSON, with a jq shadow that fails the title-only filter. No bd, gc, Dolt or network.
# HEX_TITLE_SUT=<file> runs the same cases against another copy of the dispatcher (A/B against `git show HEAD:<file>`,
# mutants). Exit 0 iff every case holds. The last line is always `RESULTADO falhas=N de M: <ids>`.

set -uo pipefail

SELF_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
DISPATCHER="${HEX_TITLE_SUT:-$SELF_DIR/pilot-dispatcher.sh}"

if [ ! -f "$DISPATCHER" ]; then
  echo "FATAL: dispatcher not found at $DISPATCHER" >&2
  exit 2
fi

_body="$(awk '/^bead_domain\(\) *\{/ {f=1} f {print} f && /^}$/ {exit}' "$DISPATCHER")"
if [ -z "$_body" ]; then
  echo "FATAL: bead_domain() not found in $DISPATCHER (renamed/removed?)" >&2
  exit 2
fi
eval "$_body"

CASES=0
FAILS=0
FAILED_IDS=""

note_fail() { # $1=id $2=what was seen
  FAILS=$((FAILS+1))
  FAILED_IDS="${FAILED_IDS:+$FAILED_IDS,}$1"
  echo "  ✗ $1 $2"
}

mkbead() { # $1=title $2=description $3=labels json (default [])
  jq -nc --arg t "$1" --arg d "$2" --argjson l "${3:-[]}" \
    '{id:"tt-fx", title:$t, description:$d, labels:$l, priority:2, issue_type:"task", metadata:{"story.rig":"whatsapp_automation"}}'
}

# The title-only filter is exactly (.title // ""): the shadow fails THAT call (exit 5) and passes everything else through,
# so the first jq read (hay) still succeeds on the same JSON, which is the trigger the finding describes.
FAIL_TITLE_READ=0
jq() {
  local _a
  if [ "$FAIL_TITLE_READ" = 1 ]; then
    for _a in "$@"; do [ "$_a" = '(.title // "")' ] && return 5; done
  fi
  command jq "$@"
}

# run_case <bead json> <fail title read: 0|1> — sets DOM (stdout) and ERR (stderr) of one bead_domain call.
run_case() {
  local _tmp
  FAIL_TITLE_READ="$2"
  _tmp="$(mktemp)"
  DOM="$(bead_domain "$1" 2>"$_tmp")"
  ERR="$(cat "$_tmp")"
  rm -f "$_tmp"
  FAIL_TITLE_READ=0
}

err_lines() { if [ -z "$ERR" ]; then echo 0; else printf '%s\n' "$ERR" | wc -l | tr -d ' '; fi; }

expect_warn() { # $1=id $2=bead json $3=note — title read fails: not hex, one WARN line naming function, bead and rc
  CASES=$((CASES+1))
  run_case "$2" 1
  if [ "$DOM" = hex ]; then
    note_fail "$1" "domain=hex on a failed title read (a doubt must never pin) ($3)"
  elif [ "$(err_lines)" != 1 ]; then
    note_fail "$1" "stderr has $(err_lines) line(s), want exactly 1 WARN line: '${ERR:-<empty>}' ($3)"
  elif ! printf '%s' "$ERR" | grep -E 'WARN' >/dev/null \
       || ! printf '%s' "$ERR" | grep -F 'bead_domain' >/dev/null \
       || ! printf '%s' "$ERR" | grep -F 'tt-fx' >/dev/null \
       || ! printf '%s' "$ERR" | grep -E 'rc=5' >/dev/null; then
    note_fail "$1" "the stderr line does not name WARN, bead_domain, the bead id and rc=5: '$ERR' ($3)"
  else
    echo "  ✓ $1 domain='${DOM:-}' + 1 WARN line ($3)"
  fi
}

expect_quiet() { # $1=id $2=want domain ("hex" or "not-hex") $3=bead json $4=fail title read 0|1 $5=note
  local ok=1
  CASES=$((CASES+1))
  run_case "$3" "$4"
  case "$2" in
    hex)     [ "$DOM" = hex ] || ok=0 ;;
    not-hex) [ "$DOM" != hex ] || ok=0 ;;
  esac
  if [ "$ok" = 0 ]; then
    note_fail "$1" "domain='$DOM' want $2 ($5)"
  elif [ -n "$ERR" ]; then
    note_fail "$1" "stderr must be silent, got: '$ERR' ($5)"
  else
    echo "  ✓ $1 domain='${DOM:-}' and silent ($5)"
  fi
}

echo "── R. the title read fails: inert answer, but one WARN line ──"
_R_DESC='O job noturno dispara notebook do Hex e espera; o retry fica no wrapper do job, no repo.'
expect_warn R1 "$(mkbead 'retry do job noturno de consolidação' "$_R_DESC")" 'notebook mention, title does not name Hex'
# Even when the title WOULD have named Hex (the read that would have pinned is the one that failed): still inert, still loud.
expect_warn R2 "$(mkbead 'Owner Consolidator (Hex): Download files sem retry' 'O passo do notebook Hex falha quando o arquivo é renomeado.')" 'title names Hex but could not be read'
# The accented spelling of the mention.
LC_ALL=C expect_warn R3 "$(mkbead 'Consolidação semanal' 'Investigar a célula no Hex e onde o status é congelado.')" 'célula ... Hex mention, LC_ALL=C'

echo "── E. empty / missing / null title is an answer, not a failure: silent ──"
expect_quiet E1 not-hex '{"id":"tt-fx","description":"dispara notebook do Hex: soft","labels":[]}' 0 'no title field'
expect_quiet E2 not-hex '{"id":"tt-fx","title":null,"description":"dispara notebook do Hex: soft","labels":[]}' 0 'title null'
expect_quiet E3 not-hex "$(mkbead '' "$_R_DESC")" 0 'title empty string'

echo "── K. the title reads fine: the ga-flvi4w4 verdict, silent ──"
expect_quiet K1 not-hex "$(mkbead 'retry do job noturno de consolidação' "$_R_DESC")" 0 'title does not name Hex'
expect_quiet K2 hex "$(mkbead 'Owner Consolidator (Hex): Download files sem retry' 'O passo do notebook Hex falha quando o arquivo é renomeado.')" 0 'title names Hex'
expect_quiet K3 hex "$(mkbead 'Dedup de proprietário decide quem fica' 'o codigo e uma celula de notebook Hex (cloud-side).')" 0 'no-git phrase corroborates the mention'

echo "── T. the title is never read: nothing to warn about, even with a failing title read ──"
expect_quiet T1 hex "$(mkbead 'Ajustar a cobertura do relatório semanal' 'hex run list <projeto> mostra a rodada KILLED; hex run cancel antes de repetir.')" 1 'tier 1 vocabulary needs no title'
expect_quiet T2 not-hex "$(mkbead 'Ajustar o css do painel' 'trocar o layout do kanban; sem notebook algum envolvido.')" 1 'no notebook mention'
expect_quiet T3 hex "$(mkbead 'Qualquer' 'dispara notebook do Hex' '["domain:hex"]')" 1 'label override is read before the title'

echo
echo "RESULTADO falhas=$FAILS de $CASES: ${FAILED_IDS:--}"
[ "$FAILS" -eq 0 ]
