#!/usr/bin/env bash
# third-state-reads-check.columns-gyv37ez.selftest.sh (bead ga-gyv37ez)
#
# Selftest for the finding the builder of ga-mq4fd21 left on third-state-reads-check.selftest.sh (same class as the RARO of ga-2me3qfh):
#
#   R1  its case "--help prints the one-line description taken from the docstring" greps the RAW help for "refuses a NEW failable read". The checker hands
#       argparse the first line of its docstring as the description, and argparse wraps it at $COLUMNS - 2 (COLUMNS unset and no terminal: 80 - 2). grep
#       reads one line at a time and the phrase sits in the middle of that description, so with COLUMNS EXPORTED at a width where a break falls inside it
#       (20-28, 32-39, 46-54 and 87-106, measured) the case goes red. Measured on the unfixed selftest: COLUMNS unset -> 226 passed, 0 failed; COLUMNS=100
#       -> 225 passed, 1 failed; COLUMNS=25 -> 225 passed, 1 failed; always that one case. Even with COLUMNS unset the phrase starts exactly at the head of
#       the second line: the selftest was answering to the environment of whoever ran it and to the exact wording of the docstring, not to the checker.
#       Now every call of the checker made through chk pins its own width (wider than the description), so the answer is the same whatever COLUMNS was exported.
#
# This runs the REAL selftest with COLUMNS=100 exported and wants it green: every case, not only --help, since a width must not move any other one either.
# One width on purpose: a run takes about 15 s and the gate's A/B base test gives a new selftest 30 s, so a second width would turn "red on base" into
# "could not measure". Before the run it checks that the width still breaks the help inside the phrase: if the checker's description is reworded and 100 no
# longer does, the case says its width is stale instead of passing without reproducing anything. To pick another one, list the widths that break it:
#   for c in $(seq 20 200); do COLUMNS=$c python3 -I third-state-reads-check.py --help | grep -qF 'refuses a NEW failable read' || echo $c; done
#
# The selftest is started with its output captured and its stdin closed, so no terminal takes part in the width it sees, and under the same bash as this
# file ($BASH): /bin/bash 3.2 checks 3.2. Exit 0 iff it is green at that width. The last line is `RESULTADO falhas=N de M:<ids of the failed cases>`
# (repro-lock --expect reads the tail only).
set -uo pipefail

# vazio/falhou → HERE fica vazio, os dois caminhos abaixo não existem e o caso "files" falha dizendo qual falta
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
CHECKER="$HERE/third-state-reads-check.py"
SELFTEST="$HERE/third-state-reads-check.selftest.sh"
PHRASE="refuses a NEW failable read"   # what the --help case greps for
WIDTH=100                              # a COLUMNS in the 87-106 band, where a break falls inside PHRASE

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

echo "== third-state-reads-check.columns-gyv37ez.selftest =="
for f in "$CHECKER" "$SELFTEST"; do
  [ -r "$f" ] || { bad "files" "missing: $f"; finish; }
done

w=$WIDTH
# vazio → a ajuda saiu sem texto: a descrição não está nela e o caso falha dizendo isso, nunca "ok"; falhou/ilegível (rc != 0) → o checker não rodou: o caso falha dizendo isso
helptxt="$(COLUMNS=$w python3 -I "$CHECKER" --help 2>&1)"; hrc=$?
folded="$(printf '%s\n' "$helptxt" | tr '\n' ' ')"
if [ "$hrc" != "0" ]; then
  bad "w$w" "the checker's --help did not run (rc=$hrc): nothing to measure"
elif ! grep -qF -- "$PHRASE" <<<"$folded"; then
  bad "w$w" "the help no longer holds \"$PHRASE\" at all: the case this test reproduces is gone or reworded, update PHRASE"
elif grep -qF -- "$PHRASE" <<<"$helptxt"; then
  bad "w$w" "COLUMNS=$w no longer breaks the help inside \"$PHRASE\": the width of this case is stale, measure it again (loop in the header)"
else
  # vazio → sem linha "selftest: N passed, M failed" (a selftest morreu antes do fim): o caso falha dizendo "no result line", nunca vale como "0 falhas"; falhou/ilegível (rc != 0) → o caso falha e mostra as linhas FAIL/FATAL dela
  out="$(COLUMNS=$w "$BASH" "$SELFTEST" 2>&1 </dev/null)"; rc=$?
  summary="$(printf '%s\n' "$out" | grep -E '^selftest: [0-9]+ passed, [0-9]+ failed$' | tail -1)"
  if [ "$rc" = "0" ] && grep -Eq '^selftest: [1-9][0-9]* passed, 0 failed$' <<<"$summary"; then
    ok "w$w" "COLUMNS=$w exported: the selftest is green ($summary)"
  else
    bad "w$w" "COLUMNS=$w exported: the selftest is red (rc=$rc, ${summary:-no result line}): $(printf '%s\n' "$out" | grep -E 'FAIL|FATAL' | head -2 | cut -c1-110 | tr '\n' ' ')"
  fi
fi

finish
