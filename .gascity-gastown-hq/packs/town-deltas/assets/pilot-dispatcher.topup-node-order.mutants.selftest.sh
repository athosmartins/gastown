#!/usr/bin/env bash
# pilot-dispatcher.topup-node-order.mutants.selftest.sh — ga-r3jqo3p (gate-fix 1): controle negativo de pilot-dispatcher.topup-node-order.selftest.sh.
# O teste da ordem prova que o dispatcher REAL está em ordem; este arquivo prova que ele PEGA a ordem quebrada: cada mutante é uma cópia do dispatcher com UMA peça do gancho do nó movida para o fim do arquivo (depois da chamada
# de nível de cima do top-up), a chamada movida para antes do bloco das peças, o aviso de «peça ausente» apagado, repetido a cada bead, ou a guarda deixada de pé; o teste da ordem rodando contra a cópia tem que reprovar.
# Mutante que passa = o teste não vê aquele defeito. Âncora que não casa exatamente 1 vez reprova o próprio mutante (e não o teste). Contra o dispatcher de ANTES do conserto o teste da ordem reprova sozinho (as 3 peças do gancho
# ficavam ~2.500 linhas abaixo da chamada).
# Variáveis: PILOT_DISPATCHER_PATH
set -uo pipefail
SELF_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
DISPATCHER="${PILOT_DISPATCHER_PATH:-$SELF_DIR/pilot-dispatcher.sh}"
ORDER="$SELF_DIR/pilot-dispatcher.topup-node-order.selftest.sh"
PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); echo "  ✓ $*"; }
bad() { FAIL=$((FAIL+1)); echo "  ✗ $*"; }
[ -f "$DISPATCHER" ] || { echo "FATAL: dispatcher not found at $DISPATCHER" >&2; exit 2; }
[ -f "$ORDER" ] || { echo "FATAL: $ORDER not found" >&2; exit 2; }

WORK="$(mktemp -d "${TMPDIR:-/tmp}/pilot-tno-mut.XXXXXX")"
trap 'chmod -R u+rwX "$WORK" 2>/dev/null; rm -rf "$WORK"' EXIT

echo "── o teste da ordem passa contra o dispatcher de verdade (sem isso o controle negativo não prova nada)"
if PILOT_DISPATCHER_PATH="$DISPATCHER" bash "$ORDER" >"$WORK/base.out" 2>&1; then ok "teste da ordem verde contra o dispatcher"; else bad "teste da ordem VERMELHO contra o dispatcher: $(grep -E '✗' "$WORK/base.out" | head -2 | tr '\n' ' ')"; fi

nm=0
run_mutant() {   # run_mutant <rótulo> <cópia>
  local label="$1" m="$2"
  # sintaxe quebrada reprovaria o teste por motivo nenhum: o mutante tem que ser um bash válido
  bash -n "$m" 2>/dev/null || { bad "mutante '$label': a cópia não é bash válido (o mutante está errado, não o teste)"; return; }
  if PILOT_DISPATCHER_PATH="$m" bash "$ORDER" >"$WORK/mut$nm.out" 2>&1; then
    bad "mutante '$label' NÃO foi pego (o teste da ordem passou contra a cópia quebrada)"
  else
    ok "mutante '$label' pego ($(grep -cE '^  ✗' "$WORK/mut$nm.out") reprovações)"
  fi
}
# mutant_move <rótulo> <função>: a definição (com o comentário colado em cima) vai para o FIM do arquivo = depois da chamada do top-up
mutant_move() {
  nm=$((nm+1)); local m="$WORK/disp.mut$nm.sh"
  python3 -I - "$DISPATCHER" "$2" "$m" <<'PY' 2>/dev/null || { bad "mutante '$1': a função $2 não está definida exatamente 1 vez no dispatcher"; return; }
import re, sys
L = open(sys.argv[1], encoding='utf-8').read().split('\n')
name = sys.argv[2]
d = [i for i, l in enumerate(L) if re.match(r'^' + re.escape(name) + r'\(\) *\{', l)]
if len(d) != 1: sys.exit(3)
a = d[0]; b = a
while L[b] != '}': b += 1
c = a
while c > 0 and L[c - 1].startswith('#'): c -= 1
blk = L[c:b + 1]
rest = L[:c] + L[b + 1:]
while rest and rest[-1] == '': rest.pop()
open(sys.argv[3], 'w', encoding='utf-8').write('\n'.join(rest + [''] + blk) + '\n')
PY
  run_mutant "$1" "$m"
}
# mutant_sub <rótulo> <âncora> <troca>: troca a âncora (que casa exatamente 1 vez) por outro texto
mutant_sub() {
  nm=$((nm+1)); local m="$WORK/disp.mut$nm.sh"
  python3 -I -c 'import sys
s=open(sys.argv[1],encoding="utf-8").read()
if s.count(sys.argv[2])!=1: sys.exit(3)
open(sys.argv[4],"w",encoding="utf-8").write(s.replace(sys.argv[2],sys.argv[3]))' "$DISPATCHER" "$2" "$3" "$m" 2>/dev/null \
    || { bad "mutante '$1': a âncora não casa exatamente 1 vez"; return; }
  run_mutant "$1" "$m"
}

echo "── uma peça do gancho definida DEPOIS da chamada do top-up tem que reprovar"
mutant_move "adopt depois da chamada"                 _pilot_wa_node_adopt
mutant_move "unadopt depois da chamada"               _pilot_wa_node_unadopt
mutant_move "decide depois da chamada"                _pilot_wa_node_decide
mutant_move "disjuntor do nó depois da chamada"       _pilot_node_breaker_open
mutant_move "leitura da loja depois da chamada"       _topup_pending_store
mutant_move "peça funda (abrir a sessão) depois"      _pilot_node_remote_open
mutant_move "peça funda (reserva do nó) depois"       _pilot_node_reserve_set
mutant_move "peça funda (mini 16) depois"             _pilot_mini16_node_try

echo "── a chamada de nível de cima movida para ANTES do bloco das peças tem que reprovar"
nm=$((nm+1)); m="$WORK/disp.mut$nm.sh"
python3 -I - "$DISPATCHER" "$m" <<'PY' 2>/dev/null && run_mutant "a chamada sobe para antes do bloco das peças" "$m" || bad "mutante 'a chamada sobe': a chamada ou o bloco não foram achados exatamente 1 vez"
import sys
L = open(sys.argv[1], encoding='utf-8').read().split('\n')
call = [i for i, l in enumerate(L) if l.startswith('_pilot_pool_topup "wa-worker"')]
hdr = [i for i, l in enumerate(L) if l.startswith('# ── ga-r3jqo3p: as peças do gancho do nó ficam ANTES do top-up')]
if len(call) != 1 or len(hdr) != 1: sys.exit(3)
line = L.pop(call[0])
L.insert(hdr[0], line)
open(sys.argv[2], 'w', encoding='utf-8').write('\n'.join(L))
PY

echo "── o aviso de «peça ausente» tem que ser exigido"
mutant_sub "aviso apagado (volta o return 1 mudo)"    'warn "ga-r3jqo3p: $_f ausente' ': "ga-r3jqo3p: $_f ausente'
mutant_sub "aviso a cada bead (sem «uma vez»)"        '        _TNF_MISSING_WARNED=1
' ''
mutant_sub "peça ausente não deixa o top-up inerte"   '      _TNF_STOP=1
      return 1
    fi
  done' '      _TNF_STOP=0
      return 1
    fi
  done'
mutant_sub "guarda de peça ausente removida"          '    if ! declare -F "$_f" >/dev/null 2>&1; then' '    if false; then'

echo "── a releitura que devolve a bead que o nó levou"
mutant_sub "rc 0 não grava a bead em _spawned_here"   '0) _spawned_here="$_spawned_here$_pending "; continue ;;' '0) continue ;;'

echo "── $PASS ok, $FAIL falhas"
[ "$FAIL" = 0 ]
