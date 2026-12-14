#!/usr/bin/env bash
# prod-tests/gascity/story-ga-tnd1fg2.sh — prod test da ga-tnd1fg2: o vigia de crew ociosa (crew-idle-wake) vê bead OPEN P0/P1 da crew, respeita espera declarada e solta P0/P1 presa ao pool.
#
# Contents
#   O que verifica · O que não verifica · Por que é seguro rodar
#
# O QUE VERIFICA (nos arquivos IMPLANTADOS): o vigia parseia; os dois programas que a soltura chama — crew-context-note.py e pilot-manual-reclaim.sh — existem NOS CAMINHOS QUE O VIGIA USA
#   (um caminho errado faria toda soltura sair «nota não gravada», em silêncio: o estado inerte esconde o defeito); os três selftests passam contra a árvore viva: o que reproduz o defeito, o
#   da soltura (+400 verificações: nota antes do reclaim, bead relida depois da nota, rc do reclaim e marcas do Pilot relidos, soltura que falha fechada — só solta o que reconhece como seguro, park canônico, Mayor nunca, uma por passada, espera declarada, três estados, tela ilegível não soma ociosidade) e o de sempre do vigia.
# O QUE NÃO VERIFICA — e não diz que verifica: uma soltura de verdade (a nota chama o claude headless e o reclaim muda bead de produção) nem o comportamento do tmux real. Isso é a primeira
#   noite com crew ociosa e bead P0/P1 presa, e o log do vigia (.gc/logs/crew-idle-wake.log) mostra «SOLTA ao pool» ou «NÃO solta (…)» com o motivo.
# POR QUE É SEGURO RODAR: os selftests usam runner falso e diretório temporário; nada é digitado em pane, nada é solto, nenhum bead é lido ou escrito.
#
# Chamado por run.sh depois do deploy (STORY_ID=ga-tnd1fg2). Sai 0 se passar.
set -uo pipefail

CITY="${GC_CITY_PATH:-/Users/athos/gt/.gascity-gastown-hq}"
SC="$CITY/packs/town-deltas/assets/scripts"
log()  { echo "[prod-test:gascity ga-tnd1fg2] $*"; }
fail() { echo "[prod-test:gascity ga-tnd1fg2] FAIL: $*" >&2; exit 1; }

for f in crew-idle-wake.py crew-idle-wake.selftest.py crew-idle-wake-open-p01.selftest.py crew-idle-wake-release.selftest.py crew-context-note.py; do
  [[ -f "$SC/$f" ]] || fail "arquivo implantado ausente: $SC/$f"
done
python3 -I -c 'import ast,sys; ast.parse(open(sys.argv[1]).read())' "$SC/crew-idle-wake.py" || fail "o vigia não parseia"
# os caminhos que o vigia USA, lidos do próprio módulo implantado (não repetidos aqui)
paths="$(CREW_IDLE_WAKE_STATE="$(mktemp -d "${TMPDIR:-/tmp}/ga-tnd1fg2-prod.XXXXXX")" python3 -I -c '
import importlib.util, sys
spec = importlib.util.spec_from_file_location("ciw", sys.argv[1]); m = importlib.util.module_from_spec(spec); spec.loader.exec_module(m)
print(m.NOTE_SCRIPT); print(m.RECLAIM_SCRIPT)' "$SC/crew-idle-wake.py")" || fail "não consegui importar o vigia implantado"
note="$(printf '%s\n' "$paths" | sed -n 1p)"; reclaim="$(printf '%s\n' "$paths" | sed -n 2p)"
[[ -f "$note" ]] || fail "o vigia chama $note e ele não existe: toda soltura sairia «nota não gravada»"
[[ -f "$reclaim" ]] || fail "o vigia chama $reclaim e ele não existe: nenhuma soltura confirmaria"
log "o vigia parseia e chama programas que existem ($note, $reclaim) ✓"

run_st() { # <rótulo> <mínimo de verificações> <arquivo>
  local label="$1" min="$2" file="$3" out line okn
  out="$(timeout 300 python3 "$SC/$file" 2>&1)" || { printf '%s\n' "$out" | tail -15 >&2; fail "$label: saiu ≠ 0 contra a árvore viva"; }
  line="$(printf '%s\n' "$out" | grep -E '^[0-9]+ (ok, [0-9]+ FAIL|passaram)$' | tail -1)"
  [[ -n "$line" ]] || { printf '%s\n' "$out" | tail -8 >&2; fail "$label: sem a linha final de resultado"; }
  okn="${line%% *}"
  [[ "$okn" -ge "$min" ]] || fail "$label: '$line' (esperado pelo menos $min verificações)"
  [[ "$line" == *" FAIL" && "$line" != *" 0 FAIL" ]] && fail "$label: '$line'"
  log "$label: $line ✓"
}
run_st "reprodução do defeito (open P0 recebe ordem)" 3 crew-idle-wake-open-p01.selftest.py
run_st "soltura, espera declarada e três estados" 270 crew-idle-wake-release.selftest.py
run_st "vigia: selftest de sempre" 55 crew-idle-wake.selftest.py

log "PASS"
exit 0
