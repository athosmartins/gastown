#!/usr/bin/env bash
# crew-stop-gate.selftest.sh (ga-gjako09): roda os dois selftests herméticos do hook Stop das crews -- o do hook (crew-stop-gate.selftest.py)
# e o do ativador (crew-stop-gate-activate.selftest.sh). Saída 0 = os dois passaram.
set -uo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
RC=0
python3 "$HERE/crew-stop-gate.selftest.py" || RC=1
bash "$HERE/crew-stop-gate-activate.selftest.sh" || RC=1
exit "$RC"
