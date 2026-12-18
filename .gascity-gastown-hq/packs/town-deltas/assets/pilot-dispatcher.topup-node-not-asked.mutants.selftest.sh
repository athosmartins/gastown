#!/usr/bin/env bash
# pilot-dispatcher.topup-node-not-asked.mutants.selftest.sh — ga-qll5h4i: controle negativo do conserto «o top-up diz quando NÃO perguntou ao nó».
# O teste que reproduz o bug (pilot-dispatcher.topup-node-not-asked.selftest.sh, travado pelo repro-lock) prova que o conserto FUNCIONA; este arquivo prova que ele PEGA o conserto quebrado: cada mutante desfaz UMA peça numa cópia
# do dispatcher e o teste travado, rodando contra a cópia, tem que reprovar. Mutante que passa = peça sem teste. Âncora que não casa exatamente 1 vez no dispatcher reprova o próprio mutante (e é o que acontece contra o
# dispatcher de ANTES do conserto: as linhas novas não existem, nenhuma âncora casa).
# Variáveis: PILOT_DISPATCHER_PATH
set -uo pipefail
SELF_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
DISPATCHER="${PILOT_DISPATCHER_PATH:-$SELF_DIR/pilot-dispatcher.sh}"
LOCKED="$SELF_DIR/pilot-dispatcher.topup-node-not-asked.selftest.sh"
PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); echo "  ✓ $*"; }
bad() { FAIL=$((FAIL+1)); echo "  ✗ $*"; }
[ -f "$DISPATCHER" ] || { echo "FATAL: dispatcher not found at $DISPATCHER" >&2; exit 2; }
[ -f "$LOCKED" ] || { echo "FATAL: $LOCKED not found" >&2; exit 2; }

WORK="$(mktemp -d "${TMPDIR:-/tmp}/pilot-tna-mut.XXXXXX")" || { echo "FATAL: mktemp falhou" >&2; exit 2; }
[ -n "$WORK" ] && [ -d "$WORK" ] || { echo "FATAL: o diretório de trabalho não existe" >&2; exit 2; }
trap 'chmod -R u+rwX "$WORK" 2>/dev/null; rm -rf "$WORK"' EXIT

echo "── o teste travado passa contra o dispatcher de verdade (sem isso o controle negativo não prova nada)"
if PILOT_DISPATCHER_PATH="$DISPATCHER" bash "$LOCKED" >"$WORK/base.out" 2>&1; then ok "teste travado verde contra o dispatcher"; else bad "teste travado VERMELHO contra o dispatcher: $(tail -3 "$WORK/base.out" | tr '\n' ' ')"; fi

echo "── cada peça desfeita numa cópia do dispatcher tem que reprovar o teste travado"
nm=0
mutant() {
  nm=$((nm+1)); local m="$WORK/disp.mut$nm.sh"
  python3 -I -c 'import sys
s=open(sys.argv[1],encoding="utf-8").read()
if s.count(sys.argv[2])!=1: sys.exit(3)
open(sys.argv[4],"w",encoding="utf-8").write(s.replace(sys.argv[2],sys.argv[3]))' "$DISPATCHER" "$2" "$3" "$m" 2>/dev/null \
    || { bad "mutante '$1': a âncora não casa exatamente 1 vez"; return; }
  # sintaxe quebrada reprovaria o teste por motivo nenhum: o mutante tem que ser um bash válido
  bash -n "$m" 2>/dev/null || { bad "mutante '$1': a cópia não é bash válido (o mutante está errado, não o teste)"; return; }
  if PILOT_DISPATCHER_PATH="$m" bash "$LOCKED" >"$WORK/mut$nm.out" 2>&1; then
    bad "mutante '$1' NÃO foi pego (o teste travado passou contra a cópia quebrada)"
  else
    ok "mutante '$1' pego ($(grep -cE '^  ✗' "$WORK/mut$nm.out") reprovações)"
  fi
}

# a linha por bead (_topup_node_first_try)
mutant "a loja ilegível volta a ser muda" $'    warn "ga-qll5h4i: top-up de $_pool NÃO pergunta ao nó para $_id — reason=store-unreadable' $'    : "ga-qll5h4i: top-up de $_pool NÃO pergunta ao nó para $_id — reason=store-unreadable'
mutant "a adoção recusada volta a ser muda" $'    warn "ga-qll5h4i: top-up de $_pool NÃO pergunta ao nó para $_id — reason=adopt-refused' $'    : "ga-qll5h4i: top-up de $_pool NÃO pergunta ao nó para $_id — reason=adopt-refused'
mutant "a linha da loja traz o motivo da adoção" $'— reason=store-unreadable (nenhuma loja' $'— reason=adopt-refused (nenhuma loja'
mutant "a linha da adoção traz o motivo da loja" $'— reason=adopt-refused (a adoção devolveu 1' $'— reason=store-unreadable (a adoção devolveu 1'
mutant "a loja ilegível sai com duas linhas" $'    _TNF_NOT_ASKED="store-unreadable"\n' $'    _TNF_NOT_ASKED="store-unreadable"\n    log "reason=store-unreadable $_id"\n'
# o fluxo não pode mudar: o conserto só diz
mutant "a loja ilegível deixa de segurar a pergunta" $'  if [ -z "$_store" ]; then\n    _TNF_NOT_ASKED="store-unreadable"' $'  if false; then\n    _TNF_NOT_ASKED="store-unreadable"'
mutant "a adoção recusada deixa de segurar a pergunta" $'  if ! _pilot_wa_node_adopt "$_id" "$_store"; then\n    _TNF_NOT_ASKED="adopt-refused"' $'  _pilot_wa_node_adopt "$_id" "$_store" || true\n  if false; then\n    _TNF_NOT_ASKED="adopt-refused"'

# o canal entre a função e o laço (_TNF_NOT_ASKED)
mutant "o motivo da bead anterior vaza para a seguinte" $'  _TNF_STOP=0\n  _TNF_NOT_ASKED=""\n  [ "$_pool" = "wa-worker" ] || return 1' $'  _TNF_STOP=0\n  [ "$_pool" = "wa-worker" ] || return 1'

# a conta e o fim da passada (_pilot_pool_topup)
mutant "o laço não conta nada" $'      [ -z "${_TNF_NOT_ASKED:-}" ] || _tnf_na=$((_tnf_na + 1))' $'      :'
mutant "o laço conta também a recusa do nó" $'      [ -z "${_TNF_NOT_ASKED:-}" ] || _tnf_na=$((_tnf_na + 1))' $'      [ "$_tnf_rc" = 0 ] || _tnf_na=$((_tnf_na + 1))'
mutant "o laço conta toda pergunta tentada" $'      [ -z "${_TNF_NOT_ASKED:-}" ] || _tnf_na=$((_tnf_na + 1))' $'      _tnf_na=$((_tnf_na + 1))'
# (sem mutante para «not-asked=0 explícito quando nada falhou»: o contrato do teste travado aceita os dois — o que ele proíbe é contagem ≥ 1 onde nada falhou, e isso o mutante «o laço conta toda pergunta tentada» já cobre)
mutant "o fim da passada some" $'  if [ "$_tnf_na" -gt 0 ]; then\n    log "  ga-qll5h4i:' $'  if false; then\n    log "  ga-qll5h4i:'
mutant "o fim da passada perde o N" $'fim da passada: not-asked=$_tnf_na (beads' $'fim da passada: not-asked=? (beads'

echo "── $PASS ok, $FAIL falhas ($nm mutantes)"
[ "$FAIL" = 0 ]
