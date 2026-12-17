#!/usr/bin/env bash
# prod-tests/gascity/story-ga-2me3qfh.sh — prod test da ga-2me3qfh (lastro hq-mutants: sobreviventes de gate-lane-lowrisk-report.py e de gate-pytest.sh).
#
# ## Contents
#   O que verifica · Por que é seguro rodar
#
# O QUE VERIFICA (nos arquivos IMPLANTADOS, não numa cópia): os dois selftests parseiam sob o /bin/bash 3.2 do macOS; o do relatório da lane de baixo risco roda verde contra o
#   relatório vivo e traz os blocos novos (a linha sem ts posta pela anterior, a decisão sem marcador, o desfecho no mesmo segundo, a taxa 1 e a taxa 0, a fatia da amostra no texto,
#   o --help e o --now inválido); a declaração `# EQUIVALENT 11d484b01e` do gate-pytest está no formato que o registro lê.
# POR QUE É SEGURO RODAR: o selftest do relatório só escreve numa pasta temporária que ele mesmo apaga e lê logs de fixture (--log); não toca no .gc/quality-gate.jsonl vivo, no bd nem no Dolt.
#   O selftest do gate-pytest só é PARSEADO aqui (bash -n), não executado.
#
# Chamado por run.sh depois do deploy (STORY_ID=ga-2me3qfh). Sai 0 se passar.
set -uo pipefail

CITY="${GC_CITY_PATH:-/Users/athos/gt/.gascity-gastown-hq}"
ASSETS="$CITY/packs/town-deltas/assets"
SELFTEST="$ASSETS/gate-lane-lowrisk-report.selftest.sh"
REPORT="$ASSETS/gate-lane-lowrisk-report.py"
GPST="$CITY/scripts/gate-pytest.selftest.sh"
BASH32=/bin/bash
log()  { echo "[prod-test:gascity ga-2me3qfh] $*"; }
fail() { echo "[prod-test:gascity ga-2me3qfh] FAIL: $*" >&2; exit 1; }

[[ -x "$BASH32" ]] || fail "$BASH32 não executa — não dá para checar a sintaxe no interpretador de verdade"
for f in "$SELFTEST" "$REPORT" "$GPST"; do [[ -f "$f" ]] || fail "arquivo implantado ausente: $f"; done
"$BASH32" -n "$SELFTEST" || fail "o selftest do relatório não parseia sob $BASH32"
"$BASH32" -n "$GPST" || fail "o selftest do gate-pytest não parseia sob $BASH32"

# os blocos novos estão no arquivo implantado (um marcador por bloco: sem eles o selftest voltou a ser o que deixava os mutantes vivos)
for marker in "a line without a ts is placed by the line BEFORE it" "a decision with no marker has a key of its own" \
              "an outcome written in the SAME second as the decision" "the sample rate is a whole number above zero" \
              "the sample's share of the eligible is in the text" "--help says what the report is"; do
  grep -qF -- "$marker" "$SELFTEST" || fail "o selftest implantado não traz o bloco '$marker'"
done
grep -qE '^[[:space:]]*#[[:space:]]*EQUIVALENT[[:space:]]+147f0f7d4c[[:space:]]*:.{12,}' "$SELFTEST" || fail "a declaração '# EQUIVALENT 147f0f7d4c: <razão>' do relatório sumiu ou saiu do formato do registro"
grep -qE '^[[:space:]]*#[[:space:]]*EQUIVALENT[[:space:]]+([0-9a-f]{10}[[:space:]]+)*11d484b01e([[:space:]]+[0-9a-f]{10})*[[:space:]]*:.{12,}' "$GPST" || fail "a declaração '# EQUIVALENT 11d484b01e: <razão>' não está no formato do registro"

out="$( ( ulimit -f 524288; timeout -k 5 180 "$BASH32" "$SELFTEST" ) 2>&1 )" || { printf '%s\n' "$out" | tail -25 >&2; fail "o selftest falhou (ou estourou o tempo) contra a árvore viva"; }
line="$(printf '%s\n' "$out" | grep -E '^gate-lane-lowrisk-report\.selftest: [0-9]+ passed, [0-9]+ failed$' | tail -1)"
[[ -n "$line" ]] || fail "o selftest não imprimiu a linha de resultado: $(printf '%s\n' "$out" | tail -3)"
passed="$(printf '%s' "$line" | sed -E 's/^.*: ([0-9]+) passed, ([0-9]+) failed$/\1/')"
failed="$(printf '%s' "$line" | sed -E 's/^.*: ([0-9]+) passed, ([0-9]+) failed$/\2/')"
[[ "$failed" == "0" && "$passed" -ge 109 ]] || fail "o selftest reportou '$line' (esperado 0 falhas e pelo menos 109 casos)"
log "selftest do relatório da lane de baixo risco: $passed casos, 0 falhas ✓"
log "PASS"
exit 0
