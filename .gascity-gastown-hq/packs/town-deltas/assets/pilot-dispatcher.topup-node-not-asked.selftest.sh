#!/usr/bin/env bash
# pilot-dispatcher.topup-node-not-asked.selftest.sh — ga-qll5h4i (achado RARO do gate em ga-r3jqo3p; root-class:error-vs-empty)
#
# O defeito: _topup_node_first_try (o top-up do pool wa-worker pergunta ao nó ANTES de abrir sessão no mini) devolvia 1 SEM UMA LINHA quando
#   (a) _topup_pending_store não achava ou não conseguia ler a loja da bead (o bd show falhou ou estourou o prazo, ou a bead não está nas lojas que o top-up lê), ou
#   (b) _pilot_wa_node_adopt devolvia 1 (a leitura ou a escrita da bead falhou, ou ela já não está livre).
# O nó NUNCA era perguntado, nada dizia isso e o mini abria a sessão como antes do conserto. Gatilho: um bd show/update estourando o prazo na loja do rig wa numa
# varredura em que o Dolt NÃO foi marcado saturado no início. Efeito: o spawn local de antes para aquela bead (refeito na varredura seguinte) e o desencontro
# «36 spawns do top-up contra 3 decisões node-first (on)» (medido 15/12) sem como ser explicado pelo log.
#
# O CONTRATO que este teste trava (os dois tokens são o que um humano ou um monitor procura; o resto do texto da linha é livre):
#   1. uma linha por bead que o top-up TENTOU perguntar ao nó e não chegou a perguntar: nomeia a bead (id inteiro) e traz reason=store-unreadable ou reason=adopt-refused;
#   2. no fim da passada do pool em que alguma bead não foi perguntada, UMA linha not-asked=N com o N (≥ 1) dessas beads; onde nenhuma falhou (o nó respondeu, ou não cabia perguntar) não pode haver not-asked=N com N ≥ 1;
#   3. onde o nó não é perguntado POR DESENHO (rota off/shadow, id que não é wa-*, ps-worker, DRY_RUN, disjuntor aberto) nada disso aparece: não é falha, é o top-up de antes;
#   4. o fluxo não muda: o mini abre a sessão como antes e o nó não é adotado nem perguntado (o conserto é só dizer).
# O que cada caso pega (a mutação de produção que o derruba): a linha por bead calada (a, b) · o motivo trocado ou na bead errada (c) · o motivo da bead anterior vazando para
# a seguinte, ou o contador somando recusa do nó (c) · log a cada resposta do nó (d) · log nos estados «não se aplica» (e) · a conta somando spawns em vez de tentativas (f).
#
# O PILOT real: _pilot_pool_topup + _topup_node_first_try + _topup_node_first_max + _pilot_topup_spawn verbatim; do nó só os pontos de decisão (loja, adoção, gancho), controlados por env.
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
FUNC_NF_TRY="$(need_fn _topup_node_first_try)"
FUNC_NF_MAX="$(need_fn _topup_node_first_max)"

WORK="$(mktemp -d "${TMPDIR:-/tmp}/pilot-tna-selftest.XXXXXX")" || { echo "FATAL: mktemp falhou" >&2; exit 2; }
[ -n "$WORK" ] && [ -d "$WORK" ] || { echo "FATAL: o diretório de trabalho não existe" >&2; exit 2; }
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

reset() { rm -f "$WORK"/new.log "$WORK"/sl.json "$WORK"/breaker.open; : > "$WORK/lines.txt"; : > "$WORK/calls.txt"; printf '{"sessions":[]}' > "$WORK/sl.json"; }
spawns() { [ -f "$WORK/new.log" ] && wc -l < "$WORK/new.log" | tr -d ' ' || echo 0; }
ncalls() { { [ -f "$WORK/calls.txt" ] && grep -c "^$1 " "$WORK/calls.txt"; } || true; }
# linhas do log que trazem o texto <t> (literal)
nlit() { { grep -cF -- "$1" "$WORK/lines.txt" 2>/dev/null; } || true; }
# linhas do log que falam da bead <id> (o id INTEIRO: wa-pend1 não é wa-pend10) e trazem reason=<motivo> / qualquer reason=
nreason() { { grep -E -- "$1([^0-9A-Za-z_-]|\$)" "$WORK/lines.txt" 2>/dev/null | grep -cF -- "reason=$2"; } || true; }
nreason_any() { { grep -E -- "$1([^0-9A-Za-z_-]|\$)" "$WORK/lines.txt" 2>/dev/null | grep -cF -- "reason="; } || true; }
# linhas not-asked=<N> com o N exato (not-asked=2 não é not-asked=20)
nnotasked() { { grep -cE -- "not-asked=$1([^0-9]|\$)" "$WORK/lines.txt" 2>/dev/null; } || true; }
# linhas not-asked=<N> com N ≥ 1 (um not-asked=0 explícito não é falha: o que não pode haver é contagem positiva onde nada falhou)
npositive() { { grep -cE -- 'not-asked=[1-9]' "$WORK/lines.txt" 2>/dev/null; } || true; }
# nenhum dos tokens do contrato apareceu (usado onde o nó não é perguntado por desenho, ou respondeu)
quiet() {
  local a b c
  a="$(nlit reason=store-unreadable)"; b="$(nlit reason=adopt-refused)"; c="$(npositive)"
  [ "${a:-x}" = 0 ] && [ "${b:-x}" = 0 ] && [ "${c:-x}" = 0 ] && ok "$1: nenhuma linha de «não perguntada» (nem por bead, nem a contagem)" \
    || bad "$1: apareceu linha de «não perguntada» onde ela não cabe (store=${a:-?} adopt=${b:-?} not-asked>=1: ${c:-?}): $(grep -E 'reason=|not-asked=' "$WORK/lines.txt" | head -2 | tr '\n' ';')"
}

# run_topup <max do pool> <pools...>. Env que o caso pode pôr:
#   NA_STORE_FAIL  ids (separados por espaço) cuja loja NÃO é achada/lida (_topup_pending_store devolve 1 sem imprimir) · NA_ADOPT_FAIL  ids cuja adoção devolve 1
#   NF_AVAIL  quantas beads pendentes existem (padrão 50) · NF_PREFIX  prefixo do id (padrão wa-) · NF_RCS  os rc de _pilot_wa_node_decide, um por chamada («0 1 ...»; o que passa do fim = 1)
#   NF_ROUTE  PILOT_WA_NODE_ROUTE (padrão auto) · NF_TMAX  PILOT_TOPUP_NODE_MAX (ausente = não definida) · NF_DRY=1  DRY_RUN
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
    for _f in "$FUNC_JSON" "$FUNC_LIVE" "$FUNC_VSC" "$FUNC_GVSC" "$FUNC_SLOW" "$FUNC_TIMING" "$FUNC_TOPSPAWN" "$FUNC_TOPUP" "$FUNC_NF_TRY" "$FUNC_NF_MAX"; do eval "$_f"; done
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
    # os pontos de decisão do nó, cada ramo com o seu próprio fixture: a loja que não responde e a adoção recusada são POR BEAD, para o ramo errado não satisfazer a expectativa
    _topup_pending_store() { echo "TSTORE $*" >> "$WORK/calls.txt"; case " ${NA_STORE_FAIL:-} " in *" $2 "*) return 1 ;; esac; printf '%s' "$WORK/store"; }
    _pilot_wa_node_adopt() { echo "ADOPT $*" >> "$WORK/calls.txt"; case " ${NA_ADOPT_FAIL:-} " in *" $1 "*) return 1 ;; esac; return 0; }
    _pilot_wa_node_unadopt() { echo "UNADOPT $*" >> "$WORK/calls.txt"; return 0; }
    _pilot_node_breaker_open() { [ -f "$WORK/breaker.open" ]; }
    _pilot_wa_node_decide() {
      echo "DECIDE $*" >> "$WORK/calls.txt"
      local _rc="${_RCS[$_DN]:-1}"; _DN=$((_DN + 1))
      _PWN_APPLY_RC=""
      [ "$_DN" -lt 40 ] || { PILOT_TEST_WA_WORKER_TOPUP_PENDING=""; return 1; }   # válvula do teste: um laço sem teto não pode prender o selftest
      [ "$_rc" != 0 ] || _advance
      return "$_rc"
    }
    local _p
    for _p in "$@"; do _pilot_pool_topup "$_p" "$_max"; done
    echo "END" >> "$WORK/lines.txt"
  ) >/dev/null 2>&1
}

echo "── (a) a loja da bead não responde: o nó não é perguntado e o log DIZ isso"
reset
NA_STORE_FAIL="wa-pend1" NF_AVAIL=1 NF_RCS="0" run_topup 2 wa-worker
[ "$(spawns)" = 1 ] && [ "$(ncalls ADOPT)" = 0 ] && [ "$(ncalls DECIDE)" = 0 ] && ok "o fluxo de sempre: o mini abre UMA sessão e o nó não é adotado nem perguntado" || bad "o fluxo mudou com a loja ilegível (spawns=$(spawns) adopt=$(ncalls ADOPT) decide=$(ncalls DECIDE))"
[ "$(nreason wa-pend1 store-unreadable)" = 1 ] && ok "UMA linha diz que wa-pend1 NÃO foi perguntada ao nó, com reason=store-unreadable" || bad "esperava 1 linha com wa-pend1 + reason=store-unreadable, deu $(nreason wa-pend1 store-unreadable): o nó nunca foi perguntado e nada diz isso ($(grep -F wa-pend1 "$WORK/lines.txt" | head -2 | tr '\n' ';'))"
[ "$(nnotasked 1)" = 1 ] && ok "o fim da passada diz not-asked=1" || bad "esperava UMA linha not-asked=1 no fim da passada, deu $(nnotasked 1)"

echo "── (b) a adoção da bead é recusada: o nó não é perguntado e o log DIZ isso"
reset
NA_ADOPT_FAIL="wa-pend1" NF_AVAIL=1 NF_RCS="0" run_topup 2 wa-worker
[ "$(spawns)" = 1 ] && [ "$(ncalls ADOPT)" = 1 ] && [ "$(ncalls DECIDE)" = 0 ] && ok "o fluxo de sempre: adotou (e foi recusada), o gancho nem foi perguntado e o mini abre UMA sessão" || bad "o fluxo mudou com a adoção recusada (spawns=$(spawns) adopt=$(ncalls ADOPT) decide=$(ncalls DECIDE))"
[ "$(nreason wa-pend1 adopt-refused)" = 1 ] && ok "UMA linha diz que wa-pend1 NÃO foi perguntada ao nó, com reason=adopt-refused" || bad "esperava 1 linha com wa-pend1 + reason=adopt-refused, deu $(nreason wa-pend1 adopt-refused): o nó nunca foi perguntado e nada diz isso ($(grep -F wa-pend1 "$WORK/lines.txt" | head -2 | tr '\n' ';'))"
[ "$(nnotasked 1)" = 1 ] && ok "o fim da passada diz not-asked=1" || bad "esperava UMA linha not-asked=1 no fim da passada, deu $(nnotasked 1)"

echo "── (c) numa passada só: o nó leva uma, uma sem loja, uma sem adoção, uma recusada pelo nó, e o resto passa do teto de perguntas"
reset
NA_STORE_FAIL="wa-pend2" NA_ADOPT_FAIL="wa-pend3" NF_AVAIL=50 NF_TMAX=4 NF_RCS="0 1" run_topup 5 wa-worker
[ "$(ncalls DECIDE)" = 2 ] && ok "o gancho do nó foi perguntado 2 vezes (wa-pend1 e wa-pend4)" || bad "esperava 2 perguntas ao gancho, deu $(ncalls DECIDE)"
[ "$(nreason wa-pend2 store-unreadable)" = 1 ] && [ "$(nreason wa-pend2 adopt-refused)" = 0 ] && ok "wa-pend2 (sem loja): UMA linha, com o motivo certo (store-unreadable)" || bad "wa-pend2: esperava 1 linha reason=store-unreadable e 0 reason=adopt-refused, deu $(nreason wa-pend2 store-unreadable) e $(nreason wa-pend2 adopt-refused)"
[ "$(nreason wa-pend3 adopt-refused)" = 1 ] && [ "$(nreason wa-pend3 store-unreadable)" = 0 ] && ok "wa-pend3 (adoção recusada): UMA linha, com o motivo certo (adopt-refused)" || bad "wa-pend3: esperava 1 linha reason=adopt-refused e 0 reason=store-unreadable, deu $(nreason wa-pend3 adopt-refused) e $(nreason wa-pend3 store-unreadable)"
[ "$(nreason_any wa-pend1)" = 0 ] && ok "wa-pend1 (o nó levou): nenhuma linha de «não perguntada»" || bad "wa-pend1 foi ao nó e mesmo assim saiu como não perguntada"
[ "$(nreason_any wa-pend4)" = 0 ] && ok "wa-pend4 (o nó foi perguntado e recusou): nenhuma linha de «não perguntada» — e o motivo da wa-pend3 não vazou para ela" || bad "wa-pend4 foi perguntada ao nó (recusou) e saiu como não perguntada: o motivo da bead anterior vazou ou a recusa foi contada"
[ "$(nreason_any wa-pend5)" = 0 ] && ok "wa-pend5 (passou do teto de perguntas, nem foi tentada): nenhuma linha" || bad "wa-pend5 não foi tentada (teto de 4 perguntas) e saiu como não perguntada"
[ "$(nnotasked 2)" = 1 ] && [ "$(nlit not-asked=)" = 1 ] && ok "o fim da passada diz not-asked=2 (só as duas que falharam), uma vez" || bad "esperava UMA linha not-asked=2, deu $(nnotasked 2) (linhas not-asked= no total: $(nlit not-asked=))"

echo "── (d) o nó respondeu (aceitou ou recusou): nenhuma linha de «não perguntada» — sem ruído por varredura"
reset
NF_AVAIL=3 NF_RCS="0 1 1" run_topup 3 wa-worker
[ "$(ncalls DECIDE)" = 3 ] && ok "o nó foi perguntado nas 3 beads (1 aceitou, 2 recusaram)" || bad "esperava 3 perguntas ao nó, deu $(ncalls DECIDE)"
quiet "o nó respondeu"

echo "── (e) onde o nó não é perguntado POR DESENHO nada é «não perguntada» (é o top-up de antes, não uma falha)"
for r in off shadow bogus; do
  reset
  NA_STORE_FAIL="wa-pend1" NA_ADOPT_FAIL="wa-pend1" NF_AVAIL=1 NF_ROUTE="$r" run_topup 2 wa-worker
  quiet "PILOT_WA_NODE_ROUTE=$r"
done
reset
NA_STORE_FAIL="ga-pend1" NA_ADOPT_FAIL="ga-pend1" NF_AVAIL=1 NF_PREFIX=ga- run_topup 2 wa-worker
quiet "id que não é wa-*"
reset
NA_STORE_FAIL="ps-pend1" NA_ADOPT_FAIL="ps-pend1" NF_AVAIL=1 run_topup 2 ps-worker
quiet "ps-worker"
reset
NA_STORE_FAIL="wa-pend1" NA_ADOPT_FAIL="wa-pend1" NF_AVAIL=1 NF_DRY=1 run_topup 2 wa-worker
quiet "DRY_RUN"
reset; : > "$WORK/breaker.open"
NA_STORE_FAIL="wa-pend1" NA_ADOPT_FAIL="wa-pend1" NF_AVAIL=1 run_topup 2 wa-worker
quiet "disjuntor do nó aberto"

echo "── (f) tudo falhando (o Dolt doente): uma linha por bead TENTADA (até o teto de 6 por passada), a conta é de tentativas e o mini abre como antes"
reset
ALL=""; i=1; while [ "$i" -le 60 ]; do ALL="$ALL wa-pend$i"; i=$((i + 1)); done
NA_STORE_FAIL="$ALL" NF_AVAIL=50 run_topup 10 wa-worker
[ "$(spawns)" = 10 ] && ok "o mini abre as 10 vagas dele, como antes (o conserto só diz, não muda o fluxo)" || bad "esperava 10 spawns do mini, deu $(spawns)"
[ "$(nlit reason=store-unreadable)" = 6 ] && ok "6 linhas reason=store-unreadable (o teto de 6 perguntas por passada), nenhuma a mais" || bad "esperava 6 linhas reason=store-unreadable, deu $(nlit reason=store-unreadable)"
one=1; i=1; while [ "$i" -le 6 ]; do [ "$(nreason "wa-pend$i" store-unreadable)" = 1 ] || one=0; i=$((i + 1)); done
[ "$one" = 1 ] && [ "$(nreason_any wa-pend7)" = 0 ] && ok "exatamente UMA linha para cada uma das 6 primeiras (wa-pend1..6) e nenhuma para a wa-pend7" || bad "uma linha por bead tentada: wa-pend1..6 com 1 cada = $one; wa-pend7 com $(nreason_any wa-pend7)"
[ "$(nnotasked 6)" = 1 ] && [ "$(nlit not-asked=)" = 1 ] && ok "o fim da passada diz not-asked=6 (tentativas que não chegaram ao nó, não os 10 spawns), uma vez" || bad "esperava UMA linha not-asked=6, deu $(nnotasked 6) (linhas not-asked= no total: $(nlit not-asked=))"

echo "── $PASS ok, $FAIL falhas"
[ "$FAIL" = 0 ]
