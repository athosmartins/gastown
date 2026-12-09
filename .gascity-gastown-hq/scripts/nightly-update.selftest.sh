#!/usr/bin/env bash
# nightly-update.selftest.sh — hermético: a bateria Python (test_nightly_update.py) com stubs de brew, npm, claude, ssh, bd, notify e secret, e depois os
# mutantes, que a bateria TEM que reprovar. Nada toca o brew, o claude, as máquinas, o notify ou o bd reais (ga-3gh8dx7.1).
#
# Contents
#   Etapas · Saída
#
# ETAPAS  1) bateria (47 casos, ~3 min no mini sob carga)  2) 17 mutantes em paralelo, cada um roda só o teste que o deve matar.
# SAÍDA   rc 0 só se a bateria passou E todos os mutantes morreram.
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"
T="$HERE/test_nightly_update.py"
[ -f "$T" ] || { echo "nightly-update.selftest: $T ausente" >&2; exit 2; }
python3 -I "$T" || { echo "nightly-update.selftest: FALHOU (bateria)" >&2; exit 1; }
python3 -I "$T" --mutants || { echo "nightly-update.selftest: FALHOU (mutante sobreviveu)" >&2; exit 1; }
echo "nightly-update.selftest: OK"
