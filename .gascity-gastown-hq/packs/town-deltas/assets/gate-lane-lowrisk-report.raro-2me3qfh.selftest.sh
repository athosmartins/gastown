#!/usr/bin/env bash
# gate-lane-lowrisk-report.raro-2me3qfh.selftest.sh (bead ga-mq4fd21)
#
# Selftest for the RARO finding the gate left on ga-2me3qfh, in gate-lane-lowrisk-report.selftest.sh:
#
#   R1  its --help case greps "low-risk lane let defects escape" after folding the line breaks of argparse's description to spaces. argparse wraps that
#       description at $COLUMNS (80 when it is unset and nothing is a terminal) and textwrap also breaks a line after a hyphen: with COLUMNS EXPORTED
#       between 64 and 67 the first line ends in "low-", the fold reads "low- risk", and the case goes red. The selftest was answering to the caller's
#       environment, not to the report. Measured: COLUMNS=64..67 -> 108 passed, 1 failed; 63 and 68 -> 109 passed, 0 failed.
#       Now the width is part of that case (pinned, wider than the description), so the answer is the same whatever COLUMNS the caller exported.
#
# This runs the REAL selftest with each of those widths exported and wants it green: every case, not only --help, since a width must not move any other
# one either. Before each run it checks that the width still lands the break on the hyphen (a help line that ends in "low-"): if the report's description
# is reworded and no width does, the case says its widths are stale instead of passing without reproducing anything.
#
# The inner selftest is started with its output captured through a pipe, on purpose: a bash 5 whose output is a terminal rewrites an exported COLUMNS to
# the window's width, and then no width would reproduce anything. It runs under the same bash as this file ($BASH), so /bin/bash 3.2 checks 3.2.
# Exit 0 iff every width gives a green selftest. The last line is `RESULTADO falhas=N de M: <ids of the failed cases>` (repro-lock --expect reads the tail only).
set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPORT="$HERE/gate-lane-lowrisk-report.py"
SELFTEST="$HERE/gate-lane-lowrisk-report.selftest.sh"
# COLUMNS values: the first help line is 62 characters long up to and including "low-", argparse keeps 2 of margin, and "low-risk" needs 4 more
WIDTHS="64 65 66 67"

PASS=0; FAIL=0; FAILED=""
ok()  { PASS=$((PASS+1)); printf '  ✓ %s: %s\n' "$1" "$2"; }
bad() { FAIL=$((FAIL+1)); FAILED="$FAILED $1"; printf '  ✗ %s: %s\n' "$1" "$2"; }
finish() {
  echo
  echo "RESULT: $PASS passed, $FAIL failed"
  echo "RESULTADO falhas=$FAIL de $((PASS + FAIL)):$FAILED"
  [ "$FAIL" -eq 0 ]
  exit $?
}

echo "== gate-lane-lowrisk-report.raro-2me3qfh.selftest =="
for f in "$REPORT" "$SELFTEST"; do
  [ -r "$f" ] || { bad "files" "missing: $f"; finish; }
done

for w in $WIDTHS; do
  # vazio → nenhuma linha da ajuda termina em "low-": a largura já não reproduz nada, o caso falha dizendo que está velha; falhou/ilegível → o relatório não rodou (rc != 0): falha também, e nunca "ok"
  helptxt="$(COLUMNS=$w python3 -I "$REPORT" --help 2>&1)"; hrc=$?
  if [ "$hrc" != "0" ] || ! grep -q 'low-$' <<<"$helptxt"; then
    bad "w$w" "COLUMNS=$w no longer breaks the help after \"low-\" (report rc=$hrc): the widths of this case are stale, measure them again"
    continue
  fi
  # vazio → sem linha de resultado: o caso falha dizendo "no result line", nunca vale como "0 falhas"; falhou/ilegível → rc != 0 da selftest: o caso falha e mostra as linhas ✗ dela
  out="$(COLUMNS=$w "$BASH" "$SELFTEST" 2>&1)"; rc=$?
  summary="$(printf '%s\n' "$out" | grep -E '^gate-lane-lowrisk-report\.selftest: [0-9]+ passed, [0-9]+ failed$' | tail -1)"
  if [ "$rc" = "0" ] && grep -Eq ': [1-9][0-9]* passed, 0 failed$' <<<"$summary"; then
    ok "w$w" "COLUMNS=$w exported: the report's selftest is green ($summary)"
  else
    bad "w$w" "COLUMNS=$w exported: the report's selftest is red (rc=$rc, ${summary:-no result line}): $(printf '%s\n' "$out" | grep '✗' | head -2 | cut -c1-120 | tr '\n' ' ')"
  fi
done

finish
