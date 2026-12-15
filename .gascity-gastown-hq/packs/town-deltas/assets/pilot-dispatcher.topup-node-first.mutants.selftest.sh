#!/usr/bin/env bash
# pilot-dispatcher.topup-node-first.mutants.selftest.sh — ga-r3jqo3p: controle negativo do conserto «o top-up do wa-worker passa pelo node-first».
# O teste que reproduz o bug (pilot-dispatcher.topup-node-first.selftest.sh, travado pelo repro-lock) prova que o conserto FUNCIONA; este arquivo prova que ele PEGA o conserto quebrado: cada mutante desliga UMA guarda numa cópia
# do dispatcher e o teste travado, rodando contra a cópia, tem que reprovar. Mutante que passa = guarda sem teste. Âncora que não casa exatamente 1 vez no dispatcher reprova o próprio mutante (e é o que acontece contra o
# dispatcher de ANTES do conserto: as funções novas não existem, nenhuma âncora casa).
# Variáveis: PILOT_DISPATCHER_PATH
set -uo pipefail
SELF_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
DISPATCHER="${PILOT_DISPATCHER_PATH:-$SELF_DIR/pilot-dispatcher.sh}"
LOCKED="$SELF_DIR/pilot-dispatcher.topup-node-first.selftest.sh"
ORDER="$SELF_DIR/pilot-dispatcher.topup-node-first-order.selftest.sh"
PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); echo "  ✓ $*"; }
bad() { FAIL=$((FAIL+1)); echo "  ✗ $*"; }
[ -f "$DISPATCHER" ] || { echo "FATAL: dispatcher not found at $DISPATCHER" >&2; exit 2; }
[ -f "$LOCKED" ] || { echo "FATAL: $LOCKED not found" >&2; exit 2; }
[ -f "$ORDER" ] || { echo "FATAL: $ORDER not found" >&2; exit 2; }

WORK="$(mktemp -d "${TMPDIR:-/tmp}/pilot-tnf-mut.XXXXXX")"
trap 'chmod -R u+rwX "$WORK" 2>/dev/null; rm -rf "$WORK"' EXIT

echo "── o teste travado passa contra o dispatcher de verdade (sem isso o controle negativo não prova nada)"
if PILOT_DISPATCHER_PATH="$DISPATCHER" bash "$LOCKED" >"$WORK/base.out" 2>&1; then ok "teste travado verde contra o dispatcher"; else bad "teste travado VERMELHO contra o dispatcher: $(tail -3 "$WORK/base.out" | tr '\n' ' ')"; fi

echo "── cada guarda desligada numa cópia do dispatcher tem que reprovar o teste travado"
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

# ── checagens diretas das peças que o teste travado não alcança (a escrita de pilot.dispatched_at, o rc que o gancho não promete, a leitura do teto): rodam contra o dispatcher e contra cada mutante «_u»
unit_run() {
  local D="$1" bad_n=0 src
  src="$(awk -v n1="_topup_node_first_try" -v n2="_topup_node_first_max" '$0 ~ "^("n1"|"n2")\\(\\) *\\{"{f=1} f{print} f&&/^}$/{f=0}' "$D")"
  [ -n "$src" ] || { echo "u:bad as funções novas não existem em $D"; return 1; }
  (
    W="$WORK/unit"; rm -rf "$W"; mkdir -p "$W"; : > "$W/calls.txt"; : > "$W/lines.txt"
    PILOT_WA_NODE_ROUTE=auto; PILOT_WA_NODE_SPAWN=local; unset PILOT_TOPUP_NODE_MAX
    log()  { echo "LOG $*" >> "$W/lines.txt"; }
    warn() { echo "WARN $*" >> "$W/lines.txt"; }
    bd() { echo "BD $*" >> "$W/calls.txt"; return 0; }
    _topup_pending_store() { printf '%s' "$W/store"; }
    _pilot_wa_node_adopt() { return 0; }
    _pilot_wa_node_unadopt() { echo "UNADOPT $*" >> "$W/calls.txt"; return 0; }
    _pilot_node_breaker_open() { return 1; }
    _pilot_wa_node_decide() { _PWN_APPLY_RC=""; return "${U_RC:-1}"; }
    eval "$src"
    n=0; f=0
    chk() { n=$((n+1)); if eval "$2"; then echo "u:ok $1"; else echo "u:bad $1"; f=$((f+1)); fi; }
    U_RC=0; : > "$W/calls.txt"; : > "$W/lines.txt"; rc=0; _topup_node_first_try wa-worker wa-u1 || rc=$?
    chk "rc 0 do gancho: a bead é do nó (retorna 0)" '[ "$rc" = 0 ]'
    chk "rc 0 do gancho: grava story:in-flight" 'grep -q "label add wa-u1 story:in-flight" "$W/calls.txt"'
    chk "rc 0 do gancho: grava pilot:dispatched" 'grep -q "label add wa-u1 pilot:dispatched" "$W/calls.txt"'
    chk "rc 0 do gancho: grava pilot.dispatched_at (o detector de «nunca começou» lê)" 'grep -qE "update wa-u1 --set-metadata pilot.dispatched_at=[0-9]+" "$W/calls.txt"'
    chk "rc 0 do gancho: não devolve a rota (a bead é do nó)" '! grep -q "^UNADOPT" "$W/calls.txt"'
    U_RC=7; : > "$W/calls.txt"; : > "$W/lines.txt"; rc=0; _topup_node_first_try wa-worker wa-u2 || rc=$?
    chk "rc que o gancho não promete: o mini abre como antes (retorna 1)" '[ "$rc" = 1 ]'
    chk "rc que o gancho não promete: devolve a rota (a bead não fica sem fila)" 'grep -q "^UNADOPT wa-u2" "$W/calls.txt"'
    chk "rc que o gancho não promete: para as perguntas da passada (_TNF_STOP=1)" '[ "${_TNF_STOP:-0}" = 1 ]'
    for v in "6:" "6:@" "0:0" "3:3" "7:0007" "9999:9999" "0:12345" "0:99999999999999999999" "0:abc" "0:-1" "0:2.5" "0: 3"; do
      want="${v%%:*}"; val="${v#*:}"
      if [ "$val" = "" ]; then unset PILOT_TOPUP_NODE_MAX; elif [ "$val" = "@" ]; then PILOT_TOPUP_NODE_MAX=""; else PILOT_TOPUP_NODE_MAX="$val"; fi
      got="$(_topup_node_first_max 2>/dev/null)"
      chk "teto: PILOT_TOPUP_NODE_MAX='${val}' → $want" '[ "$got" = "$want" ]'
    done
    exit "$f"
  )
}
mutant_u() {
  nm=$((nm+1)); local m="$WORK/disp.mut$nm.sh"
  python3 -I -c 'import sys
s=open(sys.argv[1],encoding="utf-8").read()
if s.count(sys.argv[2])!=1: sys.exit(3)
open(sys.argv[4],"w",encoding="utf-8").write(s.replace(sys.argv[2],sys.argv[3]))' "$DISPATCHER" "$2" "$3" "$m" 2>/dev/null \
    || { bad "mutante '$1': a âncora não casa exatamente 1 vez"; return; }
  bash -n "$m" 2>/dev/null || { bad "mutante '$1': a cópia não é bash válido (o mutante está errado, não o teste)"; return; }
  if unit_run "$m" >"$WORK/mut$nm.out" 2>&1; then
    bad "mutante '$1' NÃO foi pego (as checagens diretas passaram contra a cópia quebrada)"
  else
    ok "mutante '$1' pego ($(grep -c '^u:bad' "$WORK/mut$nm.out") reprovações)"
  fi
}

echo "── as checagens diretas passam contra o dispatcher de verdade"
if unit_run "$DISPATCHER" >"$WORK/unit.out" 2>&1; then ok "checagens diretas verdes ($(grep -c '^u:ok' "$WORK/unit.out"))"; else bad "checagens diretas VERMELHAS: $(grep '^u:bad' "$WORK/unit.out" | head -4 | tr '\n' ';')"; fi

# o laço (_pilot_pool_topup)
mutant "o nó ficou com a bead e o mini abre sessão mesmo assim" $'        0) _spawned_here="$_spawned_here$_pending "; continue ;;' $'        0) : ;;'
mutant "«segura» (rc 2) não para o top-up" $'        2) break ;;' $'        2) : ;;'
mutant "o top-up pergunta ao nó no DRY_RUN" $'if [ "$_tnf_stop" = 0 ] && [ "${DRY_RUN:-0}" != "1" ] && [ "$_tnf_n" -lt "$_tnf_max" ]; then' $'if [ "$_tnf_stop" = 0 ] && [ "$_tnf_n" -lt "$_tnf_max" ]; then'
mutant "sem teto de perguntas por passada" $'if [ "$_tnf_stop" = 0 ] && [ "${DRY_RUN:-0}" != "1" ] && [ "$_tnf_n" -lt "$_tnf_max" ]; then' $'if [ "$_tnf_stop" = 0 ] && [ "${DRY_RUN:-0}" != "1" ]; then'
mutant "nó cheio não para as perguntas do laço" $'      [ "${_TNF_STOP:-0}" != 1 ] || _tnf_stop=1' $'      :'

# a pergunta (_topup_node_first_try)
mutant "a pergunta vale para id que não é wa-*" $'  [[ "$_id" == wa-* ]] || return 1\n  # vazio (variável ausente ou vazia) → o nó NÃO é perguntado' $'  [[ "$_id" == * ]] || return 1\n  # vazio (variável ausente ou vazia) → o nó NÃO é perguntado'
mutant "o shadow (que só observa) também adota e pergunta" $'  case "${PILOT_WA_NODE_ROUTE-}" in label|auto) ;; *) _TNF_STOP=1; return 1 ;; esac' $'  case "${PILOT_WA_NODE_ROUTE-}" in label|auto|shadow) ;; *) _TNF_STOP=1; return 1 ;; esac'
mutant "modo de rota ilegível pergunta ao nó" $'  case "${PILOT_WA_NODE_ROUTE-}" in label|auto) ;; *) _TNF_STOP=1; return 1 ;; esac' $'  case "${PILOT_WA_NODE_ROUTE-}" in off|shadow) _TNF_STOP=1; return 1 ;; esac'
mutant "o disjuntor aberto não segura a pergunta" $'  if _pilot_node_breaker_open; then\n    log "  ga-r3jqo3p:' $'  if false; then\n    log "  ga-r3jqo3p:'
mutant "loja ilegível não deixa a pergunta inerte" $'  [ -n "$_store" ] || return 1' $'  :'
mutant "adoção que falhou não impede a pergunta" $'  _pilot_wa_node_adopt "$_id" "$_store" || return 1' $'  _pilot_wa_node_adopt "$_id" "$_store" || true'
mutant "o nó que recusa não recebe a rota de volta" $'      _pilot_wa_node_unadopt "$_id" "$_store" || true\n      [ "${_PWN_APPLY_RC:-}" != 12 ] || _TNF_STOP=1\n      return 1 ;;' $'      [ "${_PWN_APPLY_RC:-}" != 12 ] || _TNF_STOP=1\n      return 1 ;;'
mutant "nó cheio (apply rc 12) não para as perguntas" $'      [ "${_PWN_APPLY_RC:-}" != 12 ] || _TNF_STOP=1\n      return 1 ;;' $'      return 1 ;;'
mutant "«segura» (rc 2) vira «o mini abre»" $'      _TNF_STOP=1\n      return 2 ;;' $'      _TNF_STOP=1\n      return 1 ;;'
mutant "«segura» (rc 2) devolve a rota que o nó pode ter" $'      warn "ga-r3jqo3p: o nó não soube dizer se ficou com $_id — segura: sem sessão do mini e sem devolver a rota (o nó pode ter a bead); a próxima varredura relê."' $'      _pilot_wa_node_unadopt "$_id" "$_store" || true'
mutant "a bead que foi ao nó sai sem story:in-flight" $'"story:in-flight" -q 2>/dev/null || warn "ga-r3jqo3p' $'"story:xin-flight" -q 2>/dev/null || warn "ga-r3jqo3p'
mutant "a bead que foi ao nó sai sem pilot:dispatched" $'label add "$_id" "pilot:dispatched" -q' $'label add "$_id" "xpilot:dispatched" -q'
mutant_u "a bead que foi ao nó sai sem pilot.dispatched_at" $'--set-metadata "pilot.dispatched_at=$(date +%s)" -q 2>/dev/null || warn "ga-r3jqo3p' $'--set-metadata "pilot.dispatched_x=$(date +%s)" -q 2>/dev/null || warn "ga-r3jqo3p'
mutant "o log não diz «VAI ao nó»" $'node-first (top-up): $_id VAI ao nó' $'node-first (top-up): $_id foi'
mutant_u "rc que o gancho não promete deixa a bead sem rota" $'    *)\n      # rc que o gancho não promete: nada a confiar; devolve o carimbo (só se a bead segue como foi deixada), para as perguntas desta passada e o mini abre como antes\n      _pilot_wa_node_unadopt "$_id" "$_store" || true' $'    *)\n      # rc que o gancho não promete: nada a confiar; devolve o carimbo (só se a bead segue como foi deixada), para as perguntas desta passada e o mini abre como antes\n      :'

# o teto (_topup_node_first_max)
mutant "teto ilegível liga o nó" $'    *[!0-9]*) printf \'0\' ;;' $'    *[!0-9]*) printf \'6\' ;;'
mutant "teto vazio desliga o nó" $'    \'\') printf \'6\' ;;' $'    \'\') printf \'0\' ;;'
mutant_u "o teto lê inteiro com mais de 4 dígitos" $'if [ "${#_v}" -gt 4 ]; then printf \'0\'; else' $'if false; then printf \'0\'; else'

# ── a ORDEM das definições (gate ga-wv26z1u, 15/12): o teste travado inventa as peças do gancho e nunca vê em que ordem o arquivo de verdade as define; quem vê é pilot-dispatcher.topup-node-first-order.selftest.sh.
# Cada mutante mexe no dispatcher e o teste de ordem, rodando contra a cópia (na camada indicada: static | dynamic | warn), tem que reprovar.
echo "── o teste de ordem passa contra o dispatcher de verdade (sem isso os mutantes de ordem não provam nada)"
if PILOT_DISPATCHER_PATH="$DISPATCHER" bash "$ORDER" >"$WORK/order-base.out" 2>&1; then ok "teste de ordem verde contra o dispatcher ($(grep -c '^  ✓' "$WORK/order-base.out") verificações)"; else bad "teste de ordem VERMELHO contra o dispatcher: $(grep '^  ✗' "$WORK/order-base.out" | head -3 | cut -c1-160 | tr '\n' ';')"; fi

# mutant_order <rótulo> <função> <camada> — tira o CÓDIGO da função de onde está e o põe no fim do arquivo (depois da chamada de topo, que é onde ele estava antes do conserto); a cópia continua sendo bash válido
mutant_order() {
  nm=$((nm+1)); local m="$WORK/disp.mut$nm.sh"
  python3 -I -c 'import re, sys
lines = open(sys.argv[1], encoding="utf-8").read().split("\n")
pat = re.compile(r"^" + re.escape(sys.argv[2]) + r"\(\) *\{")
hits = [i for i, l in enumerate(lines) if pat.match(l)]
if len(hits) != 1: sys.exit(3)
s = hits[0]
e = next(i for i in range(s, len(lines)) if lines[i].startswith("}"))
blk = lines[s:e + 1]
del lines[s:e + 1]
lines.append("")
lines.extend(blk)
lines.append("")
open(sys.argv[3], "w", encoding="utf-8").write("\n".join(lines))' "$DISPATCHER" "$2" "$m" 2>/dev/null \
    || { bad "mutante '$1': a função $2 não está definida exatamente 1 vez no dispatcher"; return; }
  bash -n "$m" 2>/dev/null || { bad "mutante '$1': a cópia não é bash válido (o mutante está errado, não o teste)"; return; }
  if PILOT_DISPATCHER_PATH="$m" TNF_ORDER_ONLY="$3" bash "$ORDER" >"$WORK/mut$nm.out" 2>&1; then
    bad "mutante '$1' [$3] NÃO foi pego (o teste de ordem passou contra a cópia com $2 definida depois da chamada de topo)"
  else
    ok "mutante '$1' [$3] pego ($(grep -cE '^  ✗' "$WORK/mut$nm.out") reprovações)"
  fi
}
# mutant_o <rótulo> <âncora> <troca> <camada> — como `mutant`, mas quem tem que reprovar é o teste de ordem na camada indicada
mutant_o() {
  nm=$((nm+1)); local m="$WORK/disp.mut$nm.sh"
  python3 -I -c 'import sys
s=open(sys.argv[1],encoding="utf-8").read()
if s.count(sys.argv[2])!=1: sys.exit(3)
open(sys.argv[4],"w",encoding="utf-8").write(s.replace(sys.argv[2],sys.argv[3]))' "$DISPATCHER" "$2" "$3" "$m" 2>/dev/null \
    || { bad "mutante '$1': a âncora não casa exatamente 1 vez"; return; }
  bash -n "$m" 2>/dev/null || { bad "mutante '$1': a cópia não é bash válido (o mutante está errado, não o teste)"; return; }
  if PILOT_DISPATCHER_PATH="$m" TNF_ORDER_ONLY="$4" bash "$ORDER" >"$WORK/mut$nm.out" 2>&1; then
    bad "mutante '$1' [$4] NÃO foi pego (o teste de ordem passou contra a cópia quebrada)"
  else
    ok "mutante '$1' [$4] pego ($(grep -cE '^  ✗' "$WORK/mut$nm.out") reprovações)"
  fi
}

echo "── cada peça do gancho definida DEPOIS da chamada de topo tem que reprovar o teste de ordem (nas duas camadas que a enxergam)"
for _fn in _pilot_wa_node_unadopt _pilot_wa_node_adopt _pilot_wa_node_decide; do
  mutant_order "$_fn definida depois da chamada de topo (as três que o laço de declare -F lista)" "$_fn" static
  mutant_order "$_fn definida depois da chamada de topo (as três que o laço de declare -F lista)" "$_fn" dynamic
done
# peças FUNDAS, que o laço de `declare -F` não lista: sem o fechamento de chamadas elas passariam. Chamadas pelo decide (que roda sob `||`, onde o set -e NÃO vale), elas não derrubam o processo: o veto de rótulo ausente deixa
# `_bv=$(_pilot_node_first_veto …)` sair 127 com _bv vazio e o veto de node:never é IGNORADO em silêncio (a bead que o humano proibiu de ir ao nó iria); o 16 e a abertura da sessão ausentes viram um 127 que o decide lê como «não foi».
# Só o processo de verdade, cortado na chamada, deixa rastro: a frase «command not found» no log do dispatcher (o stderr dele vai para o próprio log), que o teste de ordem exige limpa em todo cenário.
for _fn in _pilot_node_first_veto _pilot_mini16_node_try _pilot_node_remote_open _pilot_node_reserved_for; do
  mutant_order "$_fn (peça funda do gancho) definida depois da chamada de topo" "$_fn" static
  mutant_order "$_fn (peça funda do gancho) definida depois da chamada de topo" "$_fn" dynamic
done

echo "── o aviso de peça ausente: cada guarda desligada tem que reprovar a camada warn"
mutant_o "o aviso de peça ausente sai mudo (a volta de antes: o nó some calado)" $'      warn "ga-r3jqo3p: o top-up NÃO pergunta ao nó — peça(s) do gancho AUSENTE(S)' $'      : "ga-r3jqo3p: o top-up NÃO pergunta ao nó — peça(s) do gancho AUSENTE(S)' warn
mutant_o "peça ausente não para o laço (sem _TNF_STOP)" $'    fi\n    _TNF_STOP=1\n    return 1\n  fi\n  # disjuntor do nó (ga-h3027mt)' $'    fi\n    return 1\n  fi\n  # disjuntor do nó (ga-h3027mt)' warn
mutant_o "o aviso sai a cada chamada (sem a trava de uma vez por varredura)" $'    if [ "${_TNF_MISSING_WARNED:-0}" != 1 ]; then' $'    if true; then' warn
mutant_o "a guarda deixa de olhar o adopt" $'for _f in _topup_pending_store _pilot_wa_node_adopt _pilot_wa_node_unadopt _pilot_wa_node_decide _pilot_node_breaker_open; do\n    declare -F "$_f" >/dev/null 2>&1 || _tnf_missing' $'for _f in _topup_pending_store _pilot_wa_node_unadopt _pilot_wa_node_decide _pilot_node_breaker_open; do\n    declare -F "$_f" >/dev/null 2>&1 || _tnf_missing' warn
mutant_o "peça ausente cai no top-up de antes SEM aviso nem parada (o ramo calado original)" $'  if [ -n "$_tnf_missing" ]; then\n    if [ "${_TNF_MISSING_WARNED:-0}" != 1 ]; then' $'  if false; then\n    if [ "${_TNF_MISSING_WARNED:-0}" != 1 ]; then' warn

echo "── $PASS ok, $FAIL falhas ($nm mutantes)"
[ "$FAIL" = 0 ]
