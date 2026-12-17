#!/usr/bin/env bash
# prod-tests/gascity/story-ga-9tpaw1i.sh — prod test da ga-9tpaw1i (lastro hq-mutants: sobreviventes de gate-lane-lowrisk-report.py).
#
# ## Contents
#   O que verifica · Por que é seguro rodar
#
# O QUE VERIFICA (nos arquivos IMPLANTADOS, não numa cópia): o selftest do relatório da lane de baixo risco parseia sob o /bin/bash 3.2 do macOS, roda verde contra o
#   relatório vivo e traz os casos novos (a borda da janela, a linha cortada no ts, o arredondamento de 1 casa da estimativa, o corte de 20 vereditos, o teto de 3650 dias,
#   o --json ordenado e sem escape de acento, a leitura de GC_CITY_PATH antes de GC_CITY); a declaração `# EQUIVALENT 147f0f7d4c` está no formato que o registro lê.
# POR QUE É SEGURO RODAR: o selftest só escreve numa pasta temporária que ele mesmo apaga e lê um log de fixture (--log); não toca no .gc/quality-gate.jsonl vivo, no bd nem no Dolt.
#
# Chamado por run.sh depois do deploy (STORY_ID=ga-9tpaw1i). Sai 0 se passar.
set -uo pipefail

CITY="${GC_CITY_PATH:-/Users/athos/gt/.gascity-gastown-hq}"
ASSETS="$CITY/packs/town-deltas/assets"
SELFTEST="$ASSETS/gate-lane-lowrisk-report.selftest.sh"
REPORT="$ASSETS/gate-lane-lowrisk-report.py"
BASH32=/bin/bash
log()  { echo "[prod-test:gascity ga-9tpaw1i] $*"; }
fail() { echo "[prod-test:gascity ga-9tpaw1i] FAIL: $*" >&2; exit 1; }

[[ -x "$BASH32" ]] || fail "$BASH32 não executa — não dá para checar a sintaxe no interpretador de verdade"
for f in "$SELFTEST" "$REPORT"; do [[ -f "$f" ]] || fail "arquivo implantado ausente: $f"; done
"$BASH32" -n "$SELFTEST" || fail "o selftest não parseia sob $BASH32"

# os casos novos estão no arquivo implantado (um marcador por bloco: sem eles o selftest voltou a ser o que deixava os mutantes vivos)
for marker in "the window edge is inclusive" "the estimate of escapes is printed with one decimal" "a small sample says so" \
              "ceiling of 3650 days" "keys sorted, accents written as they are" "GC_CITY_PATH, then GC_CITY"; do
  grep -qF -- "$marker" "$SELFTEST" || fail "o selftest implantado não traz o bloco '$marker'"
done
grep -qE '^[[:space:]]*#[[:space:]]*EQUIVALENT[[:space:]]+147f0f7d4c[[:space:]]*:.{12,}' "$SELFTEST" || fail "a declaração '# EQUIVALENT 147f0f7d4c: <razão>' não está no formato do registro"

out="$( ( ulimit -f 524288; timeout -k 5 180 "$BASH32" "$SELFTEST" ) 2>&1 )" || { printf '%s\n' "$out" | tail -25 >&2; fail "o selftest falhou (ou estourou o tempo) contra a árvore viva"; }
line="$(printf '%s\n' "$out" | grep -E '^gate-lane-lowrisk-report\.selftest: [0-9]+ passed, [0-9]+ failed$' | tail -1)"
[[ -n "$line" ]] || fail "o selftest não imprimiu a linha de resultado: $(printf '%s\n' "$out" | tail -3)"
passed="$(printf '%s' "$line" | sed -E 's/^.*: ([0-9]+) passed, ([0-9]+) failed$/\1/')"
failed="$(printf '%s' "$line" | sed -E 's/^.*: ([0-9]+) passed, ([0-9]+) failed$/\2/')"
[[ "$failed" == "0" && "$passed" -ge 86 ]] || fail "o selftest reportou '$line' (esperado 0 falhas e pelo menos 86 casos)"
log "selftest do relatório da lane de baixo risco: $passed casos, 0 falhas ✓"
log "PASS"
exit 0
