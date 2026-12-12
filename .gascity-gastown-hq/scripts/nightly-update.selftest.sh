#!/usr/bin/env bash
# nightly-update.selftest.sh — hermético: a bateria Python (test_nightly_update.py) com stubs de brew, e depois os mutantes, que a bateria TEM que reprovar.
# Nada toca o brew, o npm, o chromium, o node ou a rede reais da máquina (ga-3gh8dx7.1, fatias 1 a 5); o node real só roda o snippet do browser contra um playwright-core de mentira (etapa 7, ga-ynnscvo), e o ssh das 3 máquinas é sempre um stub (etapas 8 e 9).
#
# Contents
#   Etapas · Saída
#
# ETAPAS  1) a bateria (68 casos, ~3 min no mini sob carga)  2) os 7 casos da fila pending_beads (ga-5353jch, test_nightly_update_pending_beads.py, travado)  3) os 6 casos do `holds` torto (ga-3d3a09i, test_nightly_update_holds.py, travado)  4) os 8 casos do VALOR de cada entrada do `holds` (ga-752mtvw, test_nightly_update_holds_values.py, travado)  5) os 9 casos dos achados RARO do gate (ga-a32iyof, test_nightly_update_raro.py, travado)  6) os 18 casos da fatia 4, pacotes npm (ga-3gh8dx7.1.3, test_nightly_update_npm.py)  7) os 8 casos dos 2 achados RARO da fatia 4 (ga-ynnscvo, test_nightly_update_npm_raro.py, travado)  8) os 20 casos da fatia 5, mini16/MBP por ssh, --report e o plist (ga-3gh8dx7.1.4, test_nightly_update_machines.py)  9) os 12 casos dos 4 achados RARO da fatia 5 (ga-9cd9r5k, test_nightly_update_machines_raro.py, travado)  10) 189 mutantes em paralelo, cada um roda só o teste que o deve matar.
# SAÍDA   rc 0 só se as nove baterias passaram E todos os mutantes morreram.
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"
T="$HERE/test_nightly_update.py"
P="$HERE/test_nightly_update_pending_beads.py"
H="$HERE/test_nightly_update_holds.py"
R="$HERE/test_nightly_update_raro.py"
V="$HERE/test_nightly_update_holds_values.py"
N="$HERE/test_nightly_update_npm.py"
Q="$HERE/test_nightly_update_npm_raro.py"
M="$HERE/test_nightly_update_machines.py"
X="$HERE/test_nightly_update_machines_raro.py"
[ -f "$T" ] || { echo "nightly-update.selftest: $T ausente" >&2; exit 2; }
[ -f "$P" ] || { echo "nightly-update.selftest: $P ausente" >&2; exit 2; }
[ -f "$H" ] || { echo "nightly-update.selftest: $H ausente" >&2; exit 2; }
[ -f "$V" ] || { echo "nightly-update.selftest: $V ausente" >&2; exit 2; }
[ -f "$R" ] || { echo "nightly-update.selftest: $R ausente" >&2; exit 2; }
[ -f "$N" ] || { echo "nightly-update.selftest: $N ausente" >&2; exit 2; }
[ -f "$Q" ] || { echo "nightly-update.selftest: $Q ausente" >&2; exit 2; }
[ -f "$M" ] || { echo "nightly-update.selftest: $M ausente" >&2; exit 2; }
[ -f "$X" ] || { echo "nightly-update.selftest: $X ausente" >&2; exit 2; }
python3 -I "$T" || { echo "nightly-update.selftest: FALHOU (bateria)" >&2; exit 1; }
python3 -I "$P" || { echo "nightly-update.selftest: FALHOU (fila pending_beads)" >&2; exit 1; }
python3 -I "$H" || { echo "nightly-update.selftest: FALHOU (holds torto)" >&2; exit 1; }
python3 -I "$V" || { echo "nightly-update.selftest: FALHOU (valor das entradas do holds)" >&2; exit 1; }
python3 -I "$R" || { echo "nightly-update.selftest: FALHOU (achados RARO)" >&2; exit 1; }
python3 -I "$N" || { echo "nightly-update.selftest: FALHOU (pacotes npm)" >&2; exit 1; }
python3 -I "$Q" || { echo "nightly-update.selftest: FALHOU (achados RARO do npm)" >&2; exit 1; }
python3 -I "$M" || { echo "nightly-update.selftest: FALHOU (3 máquinas e --report)" >&2; exit 1; }
python3 -I "$X" || { echo "nightly-update.selftest: FALHOU (achados RARO das 3 máquinas)" >&2; exit 1; }
python3 -I "$T" --mutants || { echo "nightly-update.selftest: FALHOU (mutante sobreviveu)" >&2; exit 1; }
echo "nightly-update.selftest: OK"
