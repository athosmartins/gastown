#!/usr/bin/env bash
# prod-tests/gascity/story-ga-hfpu1bv.sh — prod test da ga-hfpu1bv: os 8 mutantes sobreviventes de scripts/node-remote-git.sh morrem (7) ou estão declarados equivalentes (1).
#
# Contents
#   O que verifica · O que não verifica · Por que é seguro rodar
#
# O QUE VERIFICA (no arquivo IMPLANTADO): o selftest do node-remote-git passa contra a árvore viva com os casos novos (rc do wt-add repetido, branch worker/<nome> reusado, wt-rm que confere o que removeu, status que
#   só cita erro quando há erro, o prazo com timeout e gtimeout no PATH) e a linha `# EQUIVALENT 5202279da7` está lá; e, com o motor `hq-mutate.py`, cada id dos 7 mutantes que se espera mortos, aplicado ao
#   script vivo, FAZ o selftest reprovar (o teste não protege só no papel).
# O QUE NÃO VERIFICA: a varredura inteira do nó (hq-mutants); o motor é o do próprio repositório implantado.
# POR QUE É SEGURO RODAR: o selftest é hermético (origin = bare local em file://, HOME e git config isolados, sem rede); os mutantes são gravados num diretório temporário, nunca no script implantado.
#
# Chamado por run.sh depois do deploy (STORY_ID=ga-hfpu1bv). Sai 0 se passar.
set -uo pipefail
CITY="${GC_CITY_PATH:-/Users/athos/gt/.gascity-gastown-hq}"
S="$CITY/scripts"
log()  { echo "[prod-test:gascity ga-hfpu1bv] $*"; }
fail() { echo "[prod-test:gascity ga-hfpu1bv] FAIL: $*" >&2; exit 1; }
for f in node-remote-git.sh node-remote-git.selftest.sh hq-mutate.py; do [[ -f "$S/$f" ]] || fail "arquivo implantado ausente: $S/$f"; done
grep -q '^# EQUIVALENT 5202279da7:' "$S/node-remote-git.selftest.sh" || fail "a linha «# EQUIVALENT 5202279da7» sumiu do selftest implantado"
out="$(timeout 200 bash "$S/node-remote-git.selftest.sh" 2>&1)" || { printf '%s\n' "$out" | tail -8 >&2; fail "o selftest do node-remote-git saiu ≠ 0 contra a árvore viva"; }
line="$(printf '%s\n' "$out" | grep -E '^node-remote-git\.selftest: [0-9]+ ok, 0 falha\(s\)$' | tail -1)"
[[ -n "$line" ]] || { printf '%s\n' "$out" | tail -5 >&2; fail "sem a linha final «N ok, 0 falha(s)»"; }
n="${line#node-remote-git.selftest: }"; n="${n%% *}"
[[ "$n" -ge 40 ]] || fail "só $n verificações rodaram (esperado >= 40)"
log "selftest implantado: $line ✓"
W="$(mktemp -d "${TMPDIR:-/tmp}/ga-hfpu1bv-prod.XXXXXX")"; trap 'rm -rf "$W"' EXIT
for id in cccb775a80 0c66ea515f 0da9d7f8e2 4738ec1a11 9d49760885 58bdd96679 ee99540e1c; do
  d="$W/$id"; mkdir -p "$d"
  python3 -I "$S/hq-mutate.py" apply "$S/node-remote-git.sh" --tree "$CITY" --id "$id" --out "$d/node-remote-git.sh" >/dev/null 2>&1 || fail "o motor não aplicou o mutante $id (o id andou?)"
  cp "$S/node-remote-git.selftest.sh" "$d/"; chmod +x "$d/node-remote-git.sh"
  if timeout 200 bash "$d/node-remote-git.selftest.sh" >/dev/null 2>&1; then fail "o mutante $id SOBREVIVE: o selftest passou com o script quebrado"; fi
done
log "os 7 mutantes esperados mortos reprovam o selftest ✓"
log "PASS"
exit 0
