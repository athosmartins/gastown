#!/usr/bin/env bash
# pilot-dispatcher.topup-node-first.selftest.sh — ga-r3jqo3p (o top-up do pool wa-worker abre sessão só no mini e ignora o node-first)
#
# Medido 15/12 08:41: Hetzner 0/10, mini16 0/3, fila de 84 — e 36 spawns do top-up («ga-93yxc: pool top-up — wa-worker has free capacity ... spawning») no mini no mesmo dia, contra 3 decisões «node-first (on)».
# Causa: a bead enfileirada no teto do pool fica com gc.routed_to=wa-worker; quem a leva dali é o Step 2d (_pilot_pool_topup → _pilot_topup_spawn), que abre `gc session new` LOCAL e nunca pergunta ao nó
# (o gancho do nó, _pilot_wa_node_decide, só roda em dispatch_one, para bead nova, e a passada de WA que reaproveitaria a enfileirada fica desligada com PILOT_WA_NODE_EXEMPT=off).
#
# O QUE PROVA (o PILOT real: _pilot_pool_topup + _pilot_topup_spawn verbatim; do nó só os pontos de decisão, controlados por env):
#   o nó com vaga fica com a bead e o mini NÃO abre sessão (e a bead sai marcada story:in-flight + pilot:dispatched, como toda bead despachada ao nó) · o nó que recusa devolve a rota e o mini abre como sempre ·
#   «segura» (rc 2) não abre nada e não devolve a rota · bead que não é de WA, modo de rota off/shadow, disjuntor aberto, loja ilegível e adoção que falhou = o top-up de antes · ps-worker nunca pergunta ao nó ·
#   nó cheio (apply rc 12) para as perguntas da passada · o teto de perguntas por passada (PILOT_TOPUP_NODE_MAX: vazio = 6, 0 = desligado, ilegível = desligado) · DRY_RUN não pergunta nem escreve · sem as funções do nó o top-up é o de antes.
# Variáveis: PILOT_DISPATCHER_PATH
set -uo pipefail
SELF_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
DISPATCHER="${PILOT_DISPATCHER_PATH:-$SELF_DIR/pilot-dispatcher.sh}"
PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); echo "  ✓ $*"; }
bad() { FAIL=$((FAIL+1)); echo "  ✗ $*"; }
[ -f "$DISPATCHER" ] || { echo "FATAL: dispatcher not found at $DISPATCHER" >&2; exit 2; }
. "$SELF_DIR/selftest-sandbox-path.lib.sh" || { echo "FATAL: cannot source $SELF_DIR/selftest-sandbox-path.lib.sh" >&2; exit 2; }

fn_src() { awk -v n="$1" '$0 ~ "^"n"\\(\\) *\\{"{f=1} f{print} f&&/^}$/{exit}' "$DISPATCHER"; }
need_fn() { local s; s="$(fn_src "$1")"; [ -n "$s" ] || { echo "FATAL: $1() not found in $DISPATCHER" >&2; exit 2; }; printf '%s' "$s"; }
FUNC_JSON="$(need_fn gc_json_or_unknown)"
FUNC_LIVE="$(need_fn _pilot_live_session_count)"
FUNC_VSC="$(need_fn _pilot_variable_session_count)"
FUNC_GVSC="$(need_fn gc_variable_session_count)"
FUNC_SLOW="$(need_fn _pilot_slow_spawn_budget_spent)"
FUNC_TIMING="$(need_fn _pilot_note_spawn_timing)"
FUNC_TOPSPAWN="$(need_fn _pilot_topup_spawn)"
FUNC_TOPUP="$(need_fn _pilot_pool_topup)"
# o conserto mora em duas funções novas; contra o dispatcher de ANTES elas não existem e o harness segue sem elas — o vermelho é o comportamento (o mini abriu a sessão), não um «FATAL»
FUNC_NF_TRY="$(fn_src _topup_node_first_try)"
FUNC_NF_MAX="$(fn_src _topup_node_first_max)"

WORK="$(mktemp -d "${TMPDIR:-/tmp}/pilot-tnf-selftest.XXXXXX")"
trap 'chmod -R u+rwX "$WORK" 2>/dev/null; rm -rf "$WORK"' EXIT
mkdir -p "$WORK/bin"
# gc falso: `session list` devolve $WORK/sl.json; `session new` grava o argv (cada linha = uma sessão do MINI aberta)
cat > "$WORK/bin/gc" <<'EOF'
#!/usr/bin/env bash
W="${SELFTEST_WORK:?}"
case "$*" in
  *"session list"*) cat "$W/sl.json"; exit 0 ;;
  *"session new"*) echo "$*" >> "$W/new.log"; exit 0 ;;
esac
exit 0
EOF
# bd falso: só registra (os rótulos que a bead ganha ao ir ao nó)
cat > "$WORK/bin/bd" <<'EOF'
#!/usr/bin/env bash
echo "BD $*" >> "${SELFTEST_WORK:?}/calls.txt"
exit 0
EOF
chmod +x "$WORK/bin/gc" "$WORK/bin/bd"
sandbox_path_init "$WORK" jq timeout mkdir dirname cat date grep sed || exit 2

reset() { rm -f "$WORK"/new.log "$WORK"/sl.json "$WORK"/breaker.open "$WORK"/adopt.fail "$WORK"/store.fail; : > "$WORK/lines.txt"; : > "$WORK/calls.txt"; printf '{"sessions":[]}' > "$WORK/sl.json"; }
spawns() { [ -f "$WORK/new.log" ] && wc -l < "$WORK/new.log" | tr -d ' ' || echo 0; }
ncalls() { { [ -f "$WORK/calls.txt" ] && grep -c "^$1 " "$WORK/calls.txt"; } || true; }
logged() { grep -qF -- "$1" "$WORK/lines.txt" 2>/dev/null; }
called() { grep -qF -- "$1" "$WORK/calls.txt" 2>/dev/null; }

# run_topup <max do pool> <pools...>. Env que o caso pode pôr:
#   NF_AVAIL  quantas beads pendentes existem (padrão 50) · NF_PREFIX  prefixo do id (padrão wa-) · NF_RCS  os rc de _pilot_wa_node_decide, um por chamada («0 1 ...»; o que passa do fim = 1) · NF_APPLY  o _PWN_APPLY_RC
#   NF_ROUTE  PILOT_WA_NODE_ROUTE (padrão auto) · NF_TMAX  PILOT_TOPUP_NODE_MAX (ausente = não definida) · NF_NOFUNCS=1  harness «antigo»: as funções novas não são definidas · NF_DRY=1  DRY_RUN
run_topup() {
  local _max="$1"; shift
  (
    PATH="$SANDBOX_PATH"; SELFTEST_WORK="$WORK"; export SELFTEST_WORK
    GC_CITY="test-city"; DRY_RUN="${NF_DRY:-0}"; GC_VARIABLE_SESSION_MAX=99
    PILOT_DOLT_SATURATED_AT_START=0; PILOT_SPAWN_TIMEOUT_SECS=5; PILOT_TOPUP_RETRY_DELAY_SECS=0; PILOT_SESSION_LIST_TIMEOUT_SECS=5
    unset GC_VARIABLE_SESSION_COUNT_OVERRIDE PILOT_TEST_WA_WORKER_LIVE_COUNT PILOT_TEST_PS_WORKER_LIVE_COUNT PILOT_TEST_LOCAL_BUILDER_COUNT PILOT_LOCAL_BUILDER_MAX PILOT_TOPUP_NODE_MAX
    PILOT_WA_NODE_ROUTE="${NF_ROUTE:-auto}"
    if [ "${NF_TMAX+x}" = x ]; then PILOT_TOPUP_NODE_MAX="$NF_TMAX"; export PILOT_TOPUP_NODE_MAX; fi
    log()  { echo "LOG $*" >> "$WORK/lines.txt"; }
    warn() { echo "WARN $*" >> "$WORK/lines.txt"; }
    for _f in "$FUNC_JSON" "$FUNC_LIVE" "$FUNC_VSC" "$FUNC_GVSC" "$FUNC_SLOW" "$FUNC_TIMING" "$FUNC_TOPSPAWN" "$FUNC_TOPUP"; do eval "$_f"; done
    [ -n "${NF_NOFUNCS:-}" ] || { [ -z "$FUNC_NF_TRY" ] || eval "$FUNC_NF_TRY"; [ -z "$FUNC_NF_MAX" ] || eval "$FUNC_NF_MAX"; }
    # a fila de pendentes: a bead que sai da fila (o nó ficou com ela, ou o bind a claimou) faz a próxima aparecer
    _PN=1; _DN=0; NF_AVAIL="${NF_AVAIL:-50}"; NF_PREFIX="${NF_PREFIX:-wa-}"; read -r -a _RCS <<< "${NF_RCS:-}"
    _advance() {
      _PN=$((_PN + 1))
      local _next="${NF_PREFIX}pend$_PN"; [ "$_PN" -le "$NF_AVAIL" ] || _next=""
      PILOT_TEST_WA_WORKER_TOPUP_PENDING="$_next"; PILOT_TEST_PS_WORKER_TOPUP_PENDING="${_next/#wa-/ps-}"
    }
    _first="${NF_PREFIX}pend1"; [ "$NF_AVAIL" -ge 1 ] || _first=""
    PILOT_TEST_WA_WORKER_TOPUP_PENDING="$_first"; PILOT_TEST_PS_WORKER_TOPUP_PENDING="${_first/#wa-/ps-}"
    _topup_bind_after_spawn() { echo "BIND $*" >> "$WORK/calls.txt"; _advance; return 0; }
    # os pontos de decisão do nó (existem no dispatcher; aqui controlados por env/arquivo)
    _topup_pending_store() { echo "TSTORE $*" >> "$WORK/calls.txt"; [ ! -f "$WORK/store.fail" ] || return 1; printf '%s' "$WORK/store"; }
    _pilot_wa_node_adopt() { echo "ADOPT $*" >> "$WORK/calls.txt"; [ ! -f "$WORK/adopt.fail" ] || return 1; return 0; }
    _pilot_wa_node_unadopt() { echo "UNADOPT $*" >> "$WORK/calls.txt"; return 0; }
    _pilot_node_breaker_open() { [ -f "$WORK/breaker.open" ]; }
    _pilot_wa_node_decide() {
      echo "DECIDE $*" >> "$WORK/calls.txt"
      local _rc="${_RCS[$_DN]:-1}"; _DN=$((_DN + 1))
      _PWN_APPLY_RC="${NF_APPLY:-}"
      [ "$_DN" -lt 40 ] || { PILOT_TEST_WA_WORKER_TOPUP_PENDING=""; return 1; }   # válvula do teste: um laço sem teto não pode prender o selftest
      [ "$_rc" != 0 ] || _advance
      return "$_rc"
    }
    local _p
    for _p in "$@"; do _pilot_pool_topup "$_p" "$_max"; done
    echo "END" >> "$WORK/lines.txt"
  ) >/dev/null 2>&1
}

echo "── o nó com vaga fica com a bead: o mini NÃO abre sessão"
reset
NF_AVAIL=1 NF_RCS="0" run_topup 2 wa-worker
[ "$(spawns)" = 0 ] && ok "nó diz sim (rc 0): 0 sessões do mini" || bad "o top-up abriu sessão no mini com o nó aceitando a bead ($(spawns) spawns)"
[ "$(ncalls DECIDE)" = 1 ] && called "DECIDE wa-pend1 $WORK/store wa-worker" && ok "o gancho do nó foi perguntado UMA vez, com a bead, a loja que a tem e o alvo wa-worker" || bad "o gancho do nó não foi perguntado como devia: $(grep -E '^(DECIDE|ADOPT|TSTORE)' "$WORK/calls.txt" 2>/dev/null | tr '\n' ';')"
[ "$(ncalls UNADOPT)" = 0 ] && ok "a rota NÃO é devolvida (a bead é do nó)" || bad "devolveu a rota de uma bead que foi ao nó"
logged "VAI ao nó" && ok "o log diz «VAI ao nó» (o que o Mayor conta para o critério de aceite)" || bad "sem a linha «VAI ao nó» no log"
called "label add wa-pend1 story:in-flight" && called "label add wa-pend1 pilot:dispatched" && ok "a bead sai marcada story:in-flight + pilot:dispatched, como a que o despacho normal leva ao nó (o detector de «nunca começou» e a conta de vagas leem isso)" || bad "a bead foi ao nó sem story:in-flight/pilot:dispatched"
[ "$(ncalls BIND)" = 0 ] && ok "nenhum bind de sessão do mini (não há sessão do mini)" || bad "chamou o bind sem sessão do mini"

echo "── o nó recusa (rc 1): a rota volta e o mini abre como sempre"
reset
NF_AVAIL=1 NF_RCS="1" run_topup 2 wa-worker
[ "$(spawns)" = 1 ] && ok "nó diz não: o mini abre UMA sessão (o top-up de antes)" || bad "esperava 1 spawn do mini com o nó recusando, deu $(spawns)"
[ "$(ncalls ADOPT)" = 1 ] && [ "$(ncalls DECIDE)" = 1 ] && [ "$(ncalls UNADOPT)" = 1 ] && ok "adota → pergunta → devolve a rota, uma vez cada" || bad "sequência do nó errada: $(grep -E '^(DECIDE|ADOPT|UNADOPT)' "$WORK/calls.txt" 2>/dev/null | tr '\n' ';')"
seq_ok=$(grep -E '^(ADOPT|DECIDE|UNADOPT) ' "$WORK/calls.txt" 2>/dev/null | cut -d' ' -f1 | tr '\n' ' ')
[ "$seq_ok" = "ADOPT DECIDE UNADOPT " ] && ok "e nessa ordem" || bad "ordem errada: $seq_ok"
! called "label add wa-pend1 story:in-flight" && ok "a bead que o nó recusou NÃO ganha story:in-flight (quem a leva é o mini, pelo caminho de sempre)" || bad "marcou in-flight uma bead que ficou no mini"

echo "── o nó diz «segura» (rc 2): nem mini, nem devolve a rota"
reset
NF_AVAIL=3 NF_RCS="2" run_topup 2 wa-worker
[ "$(spawns)" = 0 ] && ok "rc 2: nenhuma sessão do mini" || bad "rc 2 abriu sessão no mini ($(spawns))"
[ "$(ncalls UNADOPT)" = 0 ] && ok "rc 2: a rota NÃO volta (o nó pode ter ficado com a bead)" || bad "rc 2 devolveu a rota"
[ "$(ncalls DECIDE)" = 1 ] && ok "rc 2: o top-up do pool para nesta varredura (1 pergunta)" || bad "rc 2 não parou o top-up ($(ncalls DECIDE) perguntas)"

echo "── onde o nó NÃO é perguntado: o top-up de antes, byte a byte"
reset
NF_AVAIL=1 NF_PREFIX=ga- NF_RCS="0" run_topup 2 wa-worker
[ "$(spawns)" = 1 ] && [ "$(ncalls DECIDE)" = 0 ] && [ "$(ncalls ADOPT)" = 0 ] && ok "id que não é wa-*: nem adota nem pergunta, o mini abre" || bad "bead ga-* mexeu com o nó (spawns=$(spawns) decide=$(ncalls DECIDE) adopt=$(ncalls ADOPT))"
for r in off shadow bogus; do
  reset
  NF_AVAIL=1 NF_ROUTE="$r" NF_RCS="0" run_topup 2 wa-worker
  [ "$(spawns)" = 1 ] && [ "$(ncalls DECIDE)" = 0 ] && [ "$(ncalls ADOPT)" = 0 ] && ok "PILOT_WA_NODE_ROUTE=$r: não adota, não pergunta, o mini abre (adotar para o nó que só observa seria escrever à toa)" || bad "route=$r mexeu com o nó (spawns=$(spawns) decide=$(ncalls DECIDE) adopt=$(ncalls ADOPT))"
done
reset
NF_AVAIL=1 NF_RCS="0" run_topup 2 ps-worker
[ "$(spawns)" = 1 ] && [ "$(ncalls DECIDE)" = 0 ] && ok "ps-worker: nunca pergunta ao nó (PILOT_PS_NODE_ROUTE=shadow não move nada)" || bad "ps-worker perguntou ao nó (spawns=$(spawns) decide=$(ncalls DECIDE))"
reset; : > "$WORK/breaker.open"
NF_AVAIL=1 NF_RCS="0" run_topup 2 wa-worker
[ "$(spawns)" = 1 ] && [ "$(ncalls DECIDE)" = 0 ] && [ "$(ncalls ADOPT)" = 0 ] && ok "disjuntor do nó aberto: não adota nem pergunta, o mini abre" || bad "disjuntor aberto e mesmo assim mexeu com o nó (spawns=$(spawns) decide=$(ncalls DECIDE) adopt=$(ncalls ADOPT))"
reset; : > "$WORK/store.fail"
NF_AVAIL=1 NF_RCS="0" run_topup 2 wa-worker
[ "$(spawns)" = 1 ] && [ "$(ncalls DECIDE)" = 0 ] && [ "$(ncalls ADOPT)" = 0 ] && ok "loja da bead ilegível: INERTE (não adota nem pergunta); o mini abre como antes" || bad "loja ilegível virou ação (spawns=$(spawns) decide=$(ncalls DECIDE) adopt=$(ncalls ADOPT))"
reset; : > "$WORK/adopt.fail"
NF_AVAIL=1 NF_RCS="0" run_topup 2 wa-worker
[ "$(spawns)" = 1 ] && [ "$(ncalls DECIDE)" = 0 ] && ok "a bead não ficou sem rota (adoção falhou): o gancho nem é perguntado e o mini abre como antes" || bad "adoção falhou e mesmo assim perguntou ao nó (spawns=$(spawns) decide=$(ncalls DECIDE))"
reset
NF_DRY=1 NF_AVAIL=1 NF_RCS="0" run_topup 2 wa-worker
[ "$(spawns)" = 0 ] && [ "$(ncalls DECIDE)" = 0 ] && [ "$(ncalls ADOPT)" = 0 ] && [ "$(ncalls BD)" = 0 ] && logged "WOULD" && ok "DRY_RUN: só o «WOULD»; nada adotado, perguntado ou escrito" || bad "DRY_RUN mexeu com o nó (spawns=$(spawns) decide=$(ncalls DECIDE) adopt=$(ncalls ADOPT) bd=$(ncalls BD))"
reset
NF_NOFUNCS=1 NF_AVAIL=3 NF_RCS="0 0 0" run_topup 2 wa-worker
[ "$(spawns)" = 2 ] && [ "$(ncalls DECIDE)" = 0 ] && ok "harness antigo (as funções novas NÃO existem — os selftests que extraem só _pilot_pool_topup): o laço é o de sempre" || bad "função ausente mudou o top-up (spawns=$(spawns) decide=$(ncalls DECIDE))"

echo "── o laço: o nó leva as primeiras, o mini fica com o resto — e o nó cheio para as perguntas"
reset
NF_AVAIL=50 NF_RCS="0 0 0 0 0 0 0 0 0 0" run_topup 2 wa-worker
[ "$(ncalls DECIDE)" = 6 ] && [ "$(spawns)" = 2 ] && ok "nó aceita tudo: 6 perguntas (o teto padrão por passada) e o mini abre as 2 vagas dele com as beads seguintes" || bad "esperava 6 perguntas e 2 spawns, deu $(ncalls DECIDE) e $(spawns)"
reset
NF_AVAIL=50 NF_TMAX=2 NF_RCS="0 0 0 0 0 0" run_topup 2 wa-worker
[ "$(ncalls DECIDE)" = 2 ] && [ "$(spawns)" = 2 ] && ok "PILOT_TOPUP_NODE_MAX=2: 2 perguntas e o mini abre as 2 vagas dele" || bad "teto de 2 perguntas: deu $(ncalls DECIDE) perguntas e $(spawns) spawns"
reset
NF_AVAIL=50 NF_TMAX=0 NF_RCS="0 0 0 0" run_topup 2 wa-worker
[ "$(ncalls DECIDE)" = 0 ] && [ "$(ncalls ADOPT)" = 0 ] && [ "$(spawns)" = 2 ] && ok "PILOT_TOPUP_NODE_MAX=0: desligado — o top-up de antes (o nó nem é adotado)" || bad "teto 0 não desligou (decide=$(ncalls DECIDE) spawns=$(spawns))"
reset
NF_AVAIL=50 NF_TMAX=abc NF_RCS="0 0 0 0" run_topup 2 wa-worker
[ "$(ncalls DECIDE)" = 0 ] && [ "$(spawns)" = 2 ] && ok "PILOT_TOPUP_NODE_MAX=abc (ilegível): INERTE = desligado, o top-up de antes" || bad "valor ilegível ligou o nó (decide=$(ncalls DECIDE) spawns=$(spawns))"
reset
NF_AVAIL=50 NF_RCS="1" NF_APPLY=12 run_topup 2 wa-worker
[ "$(ncalls DECIDE)" = 1 ] && [ "$(spawns)" = 2 ] && [ "$(ncalls UNADOPT)" = 1 ] && ok "nó CHEIO (apply rc 12): a 1ª pergunta recusa e as beads seguintes nem são perguntadas — o mini abre as 2 vagas dele" || bad "nó cheio: decide=$(ncalls DECIDE) spawns=$(spawns) unadopt=$(ncalls UNADOPT)"
reset
NF_AVAIL=50 NF_RCS="1 1 1 1" run_topup 2 wa-worker
[ "$(ncalls DECIDE)" = 2 ] && [ "$(spawns)" = 2 ] && [ "$(ncalls UNADOPT)" = 2 ] && ok "recusa que não é «cheio» (bead que o classificador manda ao mini): pergunta de novo na bead seguinte" || bad "recusa por bead: decide=$(ncalls DECIDE) spawns=$(spawns) unadopt=$(ncalls UNADOPT)"

echo "── $PASS ok, $FAIL falhas"
[ "$FAIL" = 0 ]
