#!/usr/bin/env bash
# prod-tests/gascity/story-ga-pvnh5al.sh — prod test da ga-pvnh5al (fatia 1: o instalador do helper de worktree do MBP e o diagnóstico das duas camadas).
#
# Contents
#   O que verifica · O que não verifica · Por que é seguro rodar
#
# O QUE VERIFICA (no arquivo IMPLANTADO): o instalador (`mbp-worktree-install.py`) e o helper que ele envia existem, o instalador parseia, `plan` não conecta, e o selftest hermético dele passa contra a árvore viva (23+ casos:
#   valida a config antes de tocar no MBP, só instala com o MBP livre, só grava a config depois do helper conferido e do clone, repetir não regrava, auth do git = rc 4 com a causa dita).
# O QUE NÃO VERIFICA: o MBP de verdade (livre ou não, a credencial do git dele): a prova ao vivo e a ligação da rota (PILOT_WA_MBP_ROUTE) ficam na ga-kh8d3mi, que espera a decisão do Athos.
# POR QUE É SEGURO RODAR: `plan` só lê a config; o selftest usa um ssh falso, pastas temporárias e uma origem local; nada fala com o MBP nem escreve na config viva.
#
# Chamado por run.sh depois do deploy (STORY_ID=ga-pvnh5al). Sai 0 se passar.
set -uo pipefail
CITY="${GC_CITY_PATH:-/Users/athos/gt/.gascity-gastown-hq}"
S="$CITY/scripts"
log()  { echo "[prod-test:gascity ga-pvnh5al] $*"; }
fail() { echo "[prod-test:gascity ga-pvnh5al] FAIL: $*" >&2; exit 1; }
for f in mbp-worktree-install.py mbp-worktree-install.selftest.sh node-remote-git.sh; do [[ -f "$S/$f" ]] || fail "arquivo implantado ausente: $S/$f"; done
python3 -I -c "import ast,sys; ast.parse(open(sys.argv[1]).read())" "$S/mbp-worktree-install.py" || fail "o instalador não parseia"
: > /dev/null
before="$(shasum -a 256 "$CITY/.gc/session-ssh.json" 2>/dev/null | cut -d' ' -f1)"
GC_CITY_PATH="$CITY" GC_SSH_BIN=/nonexistent-ssh python3 -I "$S/mbp-worktree-install.py" plan > /dev/null 2>&1; rc=$?
[[ "$rc" == 0 || "$rc" == 1 ]] || fail "plan saiu $rc (esperado 0, ou 1 se a config viva não tem o bloco mbp)"
after="$(shasum -a 256 "$CITY/.gc/session-ssh.json" 2>/dev/null | cut -d' ' -f1)"
[[ "$before" == "$after" ]] || fail "o plan mexeu na config viva"
log "o instalador parseia e o plan não conecta nem grava ✓"
out="$(timeout 200 bash "$S/mbp-worktree-install.selftest.sh" 2>&1)" || { printf '%s\n' "$out" | tail -8 >&2; fail "o selftest do instalador saiu ≠ 0 contra a árvore viva"; }
line="$(printf '%s\n' "$out" | grep -E '^mbp-worktree-install\.selftest: [0-9]+ ok, 0 falha\(s\)$' | tail -1)"
[[ -n "$line" ]] || { printf '%s\n' "$out" | tail -5 >&2; fail "sem a linha final «N ok, 0 falha(s)»"; }
n="${line#mbp-worktree-install.selftest: }"; n="${n%% *}"
[[ "$n" -ge 23 ]] || fail "só $n verificações rodaram (esperado >= 23)"
log "selftest do instalador: $line ✓"
log "PASS"
exit 0
