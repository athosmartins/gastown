#!/usr/bin/env bash
# pilot-dispatcher.raro-cap.selftest.sh — ga-dnap4dj.1 (fatia 2 da ga-dnap4dj; decisão do Athos 11/12 ~03h, AskUserQuestion, opção recomendada)
#
# Conserto de achado raro (bead com rótulo raro-de:<fonte>, aberta por quality-gate-guard.sh, regra ga-5taq701) (a) fica ATRÁS das features da mesma prioridade e (b) usa no MÁXIMO 1 de cada 4 vagas
# de worker, por pool (wa-worker, ps-worker, gastown.dog). Medido pelo Mayor em 11/12: 57 de 69 aprovadas eram raro. Este arquivo prova as duas metades no Pilot.
#
# Contents
#   O que prova · Como roda · Controle negativo
#
# O QUE PROVA: (A) a ORDEM — feature P2 antes de raro P2, raro P2 antes só de P3, pela própria _pilot_order_pool do Pilot (esta parte já passava antes do conserto: é regressão TRAVADA, não conserto) ·
#   (B) o teto = max(1, vagas/4); vagas que não são número → "não sei" · (C) o rótulo: sim / não / ilegível · (D) o teto em ação com um `bd` falso: cabe / cheio / não consegui ler; "4 vagas e 3 raro na
#   fila → só 1 despachada"; só raro em curso DO POOL conta (o da sessão -remote- dele inclusive, ga-5lb1rct), em TODO store; contagem ou vagas ilegíveis SEGURAM o raro (nunca liberam), e bead que não é raro nunca é tocada;
#   pool sem rota conhecida não decide aqui; botão PILOT_RARO_CAP=off; a contagem é lida UMA vez por varredura (cache) · (E) o filtro do top-up tira o raro segurado e deixa o resto (uma raro P2 presa
#   não bloqueia a feature P3 atrás) · (F) a LIGAÇÃO: dispatch_lane (pulo pré-claim, antes do teto do pool), dispatch_one (ANTES de carimbar gc.routed_to, depois do nó), os 4 pipelines do top-up, a nota
#   de spawn do top-up e a classe do evento pilot_sweep.
# COMO RODA: as funções saem VERBATIM do dispatcher (awk) e rodam num shell filho; `bd` e `gc` são executáveis falsos num PATH sem os de verdade (selftest-sandbox-path.lib.sh). Contra um dispatcher
#   sem as funções o arquivo se recusa a começar (exit 2) — o vermelho honesto de "o teto de raro não existe".
# CONTROLE NEGATIVO: cada guarda desligada numa cópia do dispatcher (RCAP_NO_MUTANTS=1 pula) tem que reprovar este arquivo.
# Variáveis: PILOT_DISPATCHER_PATH · RCAP_NO_MUTANTS=1
set -uo pipefail
SELF_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
DISPATCHER="${PILOT_DISPATCHER_PATH:-$SELF_DIR/pilot-dispatcher.sh}"
WORK_ORDER_LIB="$SELF_DIR/scripts/work-order.sh"
PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); [ -n "${RCAP_MUTANT:-}" ] || echo "  ✓ $*"; }
bad() { FAIL=$((FAIL+1)); echo "  ✗ $*"; [ -z "${RCAP_MUTANT:-}" ] || { echo "RESULT $FAIL/$((PASS+FAIL))"; exit 1; }; }
[ -f "$DISPATCHER" ] || { echo "FATAL: dispatcher not found at $DISPATCHER" >&2; exit 2; }
[ -r "$WORK_ORDER_LIB" ] || { echo "FATAL: work-order.sh not found at $WORK_ORDER_LIB" >&2; exit 2; }
. "$SELF_DIR/selftest-sandbox-path.lib.sh" || { echo "FATAL: cannot source $SELF_DIR/selftest-sandbox-path.lib.sh" >&2; exit 2; }

fn_src() { awk -v n="$1" '$0 ~ "^"n"\\(\\) *\\{"{f=1} f{print} f&&/^}$/{exit}' "$DISPATCHER"; }
need_fn() { local s; s="$(fn_src "$1")"; [ -n "$s" ] || { echo "FATAL: $1() not found in $DISPATCHER (ga-dnap4dj.1 not applied: o teto de raro nao existe)" >&2; exit 2; }; printf '%s' "$s"; }

WORK="$(mktemp -d "${TMPDIR:-/tmp}/pilot-raro-selftest.XXXXXX")"
trap 'chmod -R u+rwX "$WORK" 2>/dev/null; rm -rf "$WORK"' EXIT
mkdir -p "$WORK/bin" "$WORK/city" "$WORK/rig-wa" "$WORK/rig-ps" "$WORK/state"
# o PATH dos filhos: só ferramentas inofensivas e os stubs de $WORK/bin (o bd falso é escrito mais abaixo); nenhum gc/bd de verdade
sandbox_path_init "$WORK" jq timeout mkdir dirname cat date grep sed mv rm wc tr head || exit 2

# ── (A) ORDEM — pela _pilot_order_pool do Pilot (a lib work-order.sh carregada como o Pilot a carrega) ─────────────────────────────────────────────
FUNC_ORDER="$(need_fn _pilot_order_pool)"
echo "── (A) ordem: feature antes de raro na mesma prioridade; raro P2 antes só de P3"
# idades de propósito CONTRA a regra: o raro é o mais velho. Se a idade mandasse, ele iria na frente.
POOL_JSON='[
 {"id":"ga-raro-p3","priority":3,"issue_type":"bug","created_at":"2026-12-09T08:00:00Z","labels":["raro-de:ga-x"]},
 {"id":"ga-raro-p2","priority":2,"issue_type":"bug","created_at":"2026-12-09T09:00:00Z","labels":["raro-de:ga-y"]},
 {"id":"ga-feat-p3","priority":3,"issue_type":"feature","created_at":"2026-12-11T11:00:00Z","labels":[]},
 {"id":"ga-feat-p2","priority":2,"issue_type":"feature","created_at":"2026-12-11T10:00:00Z","labels":[]}
]'
got=$( (
  set -uo pipefail
  PATH="$SANDBOX_PATH"
  . "$WORK_ORDER_LIB" >/dev/null 2>&1
  _PILOT_WORK_ORDER_AGE="created"
  eval "$FUNC_ORDER"
  _pilot_order_pool "$POOL_JSON" 2>/dev/null | jq -r '[.[].id] | join(",")'
) 2>/dev/null ) || got="erro"
[ "$got" = "ga-feat-p2,ga-raro-p2,ga-feat-p3,ga-raro-p3" ] \
  && ok "ordem do Pilot: ga-feat-p2, ga-raro-p2, ga-feat-p3, ga-raro-p3 (feature antes de raro; prioridade antes de tipo)" \
  || bad "ordem do Pilot errada: $got (esperado ga-feat-p2,ga-raro-p2,ga-feat-p3,ga-raro-p3)"

# ── a partir daqui precisa das funções novas: sem elas o arquivo se recusa a começar ─────────────────────────────────────────────────────────────
FUNC_LABEL="$(need_fn _pilot_raro_label_state)"
FUNC_TETO="$(need_fn _pilot_raro_teto)"
FUNC_PMAX="$(need_fn _pilot_raro_pool_max)"
FUNC_POT="$(need_fn _pilot_raro_pool_of_target)"
FUNC_POB="$(need_fn _pilot_raro_pool_of_bead)"
FUNC_COUNT="$(need_fn _pilot_raro_in_flight_count)"
FUNC_ADMIT="$(need_fn _pilot_raro_admit)"
FUNC_FULL="$(need_fn _pilot_raro_cap_full_for)"
FUNC_SAY="$(need_fn _pilot_raro_hold_say)"
FUNC_STAGE="$(need_fn _topup_exclude_raro_capped)"
FUNC_NOTE="$(need_fn _pilot_raro_note_open)"
RARO_INIT="$(grep -E '^_PRARO_(T0|N|POOL|MAX|TETO|WHY)=' "$DISPATCHER")"
[ "$(printf '%s\n' "$RARO_INIT" | grep -c .)" = 6 ] || { echo "FATAL: _PRARO_* initialisers (T0, N, POOL, MAX, TETO, WHY) not found in $DISPATCHER" >&2; exit 2; }

# bd falso (executável de verdade): lê os arquivos do próprio store. $store/bd.fail → falha; $store/bd.junk → responde algo que não é JSON; inprog.json / inflight.json → as duas listas.
cat > "$WORK/bin/bd" <<'EOF'
#!/usr/bin/env bash
W="${SELFTEST_WORK:?}"
store=""; if [ "${1:-}" = "-C" ]; then store="$2"; shift 2; fi
echo "$store $*" >> "$W/bd.calls"
[ -f "$store/bd.fail" ] && { echo "boom" >&2; exit 1; }
[ -f "$store/bd.junk" ] && { echo "Error: database not found"; exit 0; }
case "$*" in
  *"list --json --status in_progress"*) if [ -f "$store/inprog.json" ]; then cat "$store/inprog.json"; else echo '[]'; fi ;;
  *"list --json -l story:in-flight"*)   if [ -f "$store/inflight.json" ]; then cat "$store/inflight.json"; else echo '[]'; fi ;;
  show*) id="$1"; id="${2:-}"; if [ -f "$store/show-$id.json" ]; then cat "$store/show-$id.json"; else exit 1; fi ;;
esac
exit 0
EOF
chmod +x "$WORK/bin/bd"

reset() { rm -f "$WORK"/bd.calls "$WORK"/lines.txt "$WORK"/*/inprog.json "$WORK"/*/inflight.json "$WORK"/*/bd.fail "$WORK"/*/bd.junk "$WORK"/*/show-*.json; rm -rf "$WORK/state"; mkdir -p "$WORK/state"; }
bdcalls() { [ -f "$WORK/bd.calls" ] && wc -l < "$WORK/bd.calls" | tr -d ' ' || echo 0; }
# bead '<id>' '<labels json>' '<assignee>' '<routed_to>' → um objeto bd
bead() { jq -cn --arg id "$1" --argjson l "$2" --arg a "$3" --arg r "$4" '{id:$id, labels:$l, assignee:$a, status:"in_progress", metadata:(if $r == "" then {} else {"gc.routed_to":$r} end)}'; }
RARO='["raro-de:ga-src","story:approved"]'

# run_rc '<código>' — roda o código num filho sob `set -uo pipefail`, depois das definições. Env do teste: RC_WA_MAX / RC_PS_MAX / RC_DOG_MAX (vazio-mas-definido = vazio) · RC_RIGS_JSON=none tira a lista de rigs.
run_rc() {
  (
    set -uo pipefail
    PATH="$SANDBOX_PATH"; SELFTEST_WORK="$WORK"; export SELFTEST_WORK
    log()  { echo "LOG $*" >> "$WORK/lines.txt"; }
    warn() { echo "WARN $*" >> "$WORK/lines.txt"; }
    GC_CITY="$WORK/city"; DRY_RUN=0
    PILOT_RARO_STATE_DIR="$WORK/state"; export PILOT_RARO_STATE_DIR
    unset PILOT_RARO_CAP PILOT_RARO_CAP_DIV PILOT_DOG_POOL_MAX PILOT_TEST_RARO_IN_FLIGHT_COUNT
    PILOT_WA_WORKER_MAX=4; PILOT_PS_WORKER_MAX=2
    [ "${RC_WA_MAX+x}" = x ] && PILOT_WA_WORKER_MAX="$RC_WA_MAX"
    [ "${RC_PS_MAX+x}" = x ] && PILOT_PS_WORKER_MAX="$RC_PS_MAX"
    [ "${RC_DOG_MAX+x}" = x ] && PILOT_DOG_POOL_MAX="$RC_DOG_MAX"
    [ "${RC_OFF+x}" = x ] && PILOT_RARO_CAP="$RC_OFF"
    _TOPUP_RIG_PATHS="$WORK/rig-wa
$WORK/rig-ps"
    _TOPUP_RIG_PATHS_JSON='{"rigs":[]}'
    [ "${RC_RIGS_JSON:-}" = none ] && _TOPUP_RIG_PATHS_JSON=""
    eval "$RARO_INIT"; _PRARO_T0=1
    eval "$FUNC_LABEL"; eval "$FUNC_TETO"; eval "$FUNC_PMAX"; eval "$FUNC_POT"; eval "$FUNC_POB"; eval "$FUNC_COUNT"; eval "$FUNC_ADMIT"; eval "$FUNC_FULL"; eval "$FUNC_SAY"; eval "$FUNC_STAGE"; eval "$FUNC_NOTE"
    # o que o resto do Pilot dá a estas funções: só o ponto de decisão "presa ao dog sem crew", controlado por arquivo, e a busca do store de uma bead pendente
    _pilot_priority_pool_bound_pre() { [ -f "$WORK/dogbound.yes" ]; }
    _topup_pending_store() { local s; for s in "$WORK/city" "$WORK/rig-wa" "$WORK/rig-ps"; do [ -f "$s/show-$2.json" ] && { printf '%s' "$s"; return 0; }; done; return 1; }
    eval "$1"
  ) 2>&1 | tail -"${RC_TAIL:-1}"
}

echo "── (F) a ligação no Pilot: pontos de chamada e a ordem entre eles"
DL="$(fn_src dispatch_lane)"; DO="$(fn_src dispatch_one)"
[ -n "$DL" ] && [ -n "$DO" ] || { echo "FATAL: dispatch_lane/dispatch_one not found in $DISPATCHER" >&2; exit 2; }
ln_of() { awk -v pat="$1" 'index($0, pat) { print NR; exit }' <<<"$2"; }
has() { grep -qF -- "$1" <<<"$2"; }
a=$(ln_of '_pilot_raro_cap_full_for "$pick"' "$DL"); b=$(ln_of '_pilot_pool_cap_full_for "$pick"' "$DL")
{ [ -n "$a" ] && [ -n "$b" ] && [ "$a" -lt "$b" ]; } && ok "dispatch_lane: o pulo do raro (linha $a) vem ANTES do pulo do teto do pool (linha $b), pré-claim" || bad "dispatch_lane sem o pulo do raro antes do teto do pool (raro=$a pool=$b)"
has '"raro_cap_queued"' "$DL" && ok "dispatch_lane anota o resultado raro_cap_queued" || bad "dispatch_lane não anota raro_cap_queued"
s=$(ln_of '_SLING_TARGET=$(wa_worker_template' "$DO"); g=$(ln_of '_pilot_raro_cap_full_for "$STORY" "$_raro_pool"' "$DO")
st=$(ln_of 'gc.routed_to=wa-worker" -q' "$DO"); nf=$(ln_of '_pilot_node_first_dispatch "$STORY_ID"' "$DO"); dr=$(ln_of 'WOULD DISPATCH (tier=' "$DO")
{ [ -n "$g" ] && [ -n "$s" ] && [ -n "$st" ] && [ -n "$nf" ] && [ -n "$dr" ] && [ "$s" -lt "$g" ] && [ "$g" -lt "$nf" ] && [ "$g" -lt "$st" ] && [ "$g" -lt "$dr" ]; } \
  && ok "dispatch_one: o teto do raro (linha $g) fica depois do alvo ($s) e ANTES do nó ($nf: o nó entra no teto, ga-5lb1rct), do carimbo de gc.routed_to ($st) e do ramo DRY_RUN ($dr)" \
  || bad "dispatch_one: posição do teto do raro errada (alvo=$s nó=$nf teto=$g carimbo=$st dry=$dr)"
has '_pilot_release_pool_cap_queued "$STORY_ID" "$STORY_BEAD_CITY" "$BUILDER_TARGET"' "$DO" && has 'DISPATCH_RESULT="raro_cap_queued"' "$DO" && ok "dispatch_one: raro segurada solta a claim e diz raro_cap_queued" || bad "dispatch_one não solta a claim da raro segurada"
has '_pilot_raro_admit "$_PRARO_POOL"' "$DO" && ok "dispatch_one: a raro admitida soma 1 no teto da varredura" || bad "dispatch_one não soma a raro admitida"
n_pick=$(grep -cE '\| *_topup_pick_first' "$DISPATCHER"); n_stage=$(grep -cF '_topup_exclude_raro_capped "$_pool"' "$DISPATCHER")
{ [ "$n_pick" = 4 ] && [ "$n_stage" = 4 ]; } && ok "top-up: os 4 pipelines que escolhem a bead (2 sementes de teste, HQ e rigs) passam pelo filtro do raro" || bad "top-up: pipelines que chamam _topup_pick_first=$n_pick, com o filtro do raro=$n_stage (esperado 4 e 4)"
# as duas formas multi-linha trazem o filtro na linha anterior
multi_bad=0
while IFS= read -r ln; do prev=$(sed -n "$((ln-1))p" "$DISPATCHER"); case "$prev" in *_topup_exclude_raro_capped*) ;; *) multi_bad=$((multi_bad+1)) ;; esac; done < <(grep -nE '^ *\| *_topup_pick_first' "$DISPATCHER" | cut -d: -f1)
[ "$multi_bad" = 0 ] && ok "top-up: nas formas de várias linhas o filtro do raro vem logo antes do _topup_pick_first" || bad "top-up: $multi_bad pipeline(s) de várias linhas sem o filtro do raro na linha anterior"
grep -qF '_pilot_raro_note_open "$_pool" "$_pending"' "$DISPATCHER" && ok "top-up: o spawn que deu certo soma o raro ao teto da varredura" || bad "top-up não soma o raro depois do spawn"
grep -qF 'or $o.r == "raro_cap_queued" then "queued_pool_cap"' "$DISPATCHER" && ok "evento pilot_sweep: raro_cap_queued conta como fila de capacidade do pool (não como falha)" || bad "pilot_sweep não classifica raro_cap_queued"


echo "── (B) teto = max(1, vagas/4); vagas que não são número → não sei (rc 1, nada impresso)"
for tc in "4|1" "3|1" "2|1" "1|1" "5|1" "6|1" "8|2" "12|3" "16|4" "0|X" "|X" "abc|X" "-4|X" "4.0|X" "99999|X" " 4|X" "04|1"; do
  v="${tc%%|*}"; want="${tc#*|}"
  r=$(run_rc "out=\$(_pilot_raro_teto '$v'); rc=\$?; echo \"rc=\$rc out=[\$out]\"")
  if [ "$want" = X ]; then [ "$r" = "rc=1 out=[]" ] && ok "vagas '$v' → não sei (rc 1, nada)" || bad "vagas '$v' devia ser ilegível: $r"
  else [ "$r" = "rc=0 out=[$want]" ] && ok "vagas '$v' → teto $want" || bad "vagas '$v': esperado teto $want, deu $r"; fi
done
r=$(run_rc "PILOT_RARO_CAP_DIV=2; out=\$(_pilot_raro_teto 4); echo \"[\$out]\"")
[ "$r" = "[2]" ] && ok "botão PILOT_RARO_CAP_DIV=2: 4 vagas → teto 2" || bad "PILOT_RARO_CAP_DIV=2 não valeu: $r"
r=$(run_rc "PILOT_RARO_CAP_DIV=abc; out=\$(_pilot_raro_teto 8); echo \"[\$out]\"")
[ "$r" = "[2]" ] && ok "divisor que não é número volta ao 4 da decisão do Athos (8 vagas → 2), não vira 'sem teto'" || bad "divisor ilegível mudou a regra: $r"

echo "── (C) o rótulo: sim / não / ilegível"
for tc in 'yes|{"id":"a","labels":["raro-de:ga-x"]}' 'yes|[{"id":"a","labels":["story:approved","raro-de:wa-1"]}]' 'no|{"id":"a","labels":[]}' 'no|{"id":"a"}' 'no|{"id":"a","labels":["raro-de"]}' 'no|{"id":"a","labels":["x:raro-de:y"]}' \
          'unreadable|{"id":"a","labels":null}' 'unreadable|{"id":"a","labels":"raro-de:x"}' 'unreadable|{"id":"a","labels":["raro-de:x",1]}' 'unreadable|not json' 'unreadable|' 'unreadable|[]' 'unreadable|"str"'; do
  want="${tc%%|*}"; js="${tc#*|}"
  r=$(JS="$js" run_rc 'echo "[$(_pilot_raro_label_state "$JS")]"')
  [ "$r" = "[$want]" ] && ok "rótulo $want ← $js" || bad "rótulo de $js: esperado $want, deu $r"
done

echo "── (D) o teto em ação (bd falso). wa-worker com 4 vagas → teto 1"
# (D1) nada em curso → cabe; a contagem é lida e o raro segue
reset
r=$(JS="$(bead ga-r1 "$RARO" '' wa-worker)" run_rc '_pilot_raro_cap_full_for "$JS" wa-worker; echo "rc=$? n=$_PRARO_N teto=$_PRARO_TETO"')
[ "$r" = "rc=1 n=0 teto=1" ] && ok "0 raro em curso, teto 1: CABE (rc 1, segue) — $r" || bad "0 em curso devia caber: $r"
# (D2) 1 raro em curso (in_progress, dono wa-worker-1) → cheio, segura
reset; jq -cn --argjson b "$(bead ga-run "$RARO" wa-worker-1 wa-worker)" '[$b]' > "$WORK/rig-wa/inprog.json"
r=$(JS="$(bead ga-r1 "$RARO" '' wa-worker)" run_rc '_pilot_raro_cap_full_for "$JS" wa-worker; echo "rc=$? n=$_PRARO_N teto=$_PRARO_TETO pool=$_PRARO_POOL"')
[ "$r" = "rc=0 n=1 teto=1 pool=wa-worker" ] && ok "1 raro em curso no rig, teto 1: CHEIO (rc 0, segura) — $r" || bad "1 em curso devia segurar: $r"
# (D3) só com story:in-flight (sem status in_progress) também conta
reset; jq -cn --argjson b "$(bead ga-run "$RARO" '' wa-worker)" '[$b | .status="open"]' > "$WORK/rig-wa/inflight.json"
r=$(JS="$(bead ga-r1 "$RARO" '' wa-worker)" run_rc '_pilot_raro_cap_full_for "$JS" wa-worker; echo "rc=$? n=$_PRARO_N"')
[ "$r" = "rc=0 n=1" ] && ok "raro só com story:in-flight (rota wa-worker, sem dono) conta: segura" || bad "story:in-flight não contou: $r"
# (D4) o mesmo raro nas duas listas e em dois stores conta UMA vez (unique por id)
reset; b="$(bead ga-run "$RARO" wa-worker-1 wa-worker)"; jq -cn --argjson b "$b" '[$b]' > "$WORK/rig-wa/inprog.json"; jq -cn --argjson b "$b" '[$b]' > "$WORK/rig-wa/inflight.json"
r=$(JS="$(bead ga-r1 "$RARO" '' wa-worker)" RC_WA_MAX=8 run_rc '_pilot_raro_cap_full_for "$JS" wa-worker; echo "rc=$? n=$_PRARO_N teto=$_PRARO_TETO"')
[ "$r" = "rc=1 n=1 teto=2" ] && ok "a mesma bead nas duas listas conta 1; 8 vagas → teto 2: cabe" || bad "contagem duplicada: $r"
# (D5) raro de OUTRO pool não conta (nem o da sessão -remote- dele; a do nó do PRÓPRIO pool conta: pilot-dispatcher.raro-cap-node.selftest.sh); bead que não é raro não conta
reset; jq -cn --argjson a "$(bead ga-ps "$RARO" ps-worker-1 ps-worker)" --argjson b "$(bead ga-rem "$RARO" dog-remote-1 '')" --argjson c "$(bead ga-feat '["story:approved"]' wa-worker-2 wa-worker)" --argjson d "$(bead ga-dog "$RARO" gastown.dog-1 gastown.dog)" '[$a,$b,$c,$d]' > "$WORK/rig-wa/inprog.json"
r=$(JS="$(bead ga-r1 "$RARO" '' wa-worker)" run_rc '_pilot_raro_cap_full_for "$JS" wa-worker; echo "rc=$? n=$_PRARO_N"')
[ "$r" = "rc=1 n=0" ] && ok "raro de ps-worker e de dog (inclusive a de sessão dog-remote-1) e feature em curso NÃO contam para o wa-worker" || bad "contou o que não devia: $r"
# (D6) o raro em curso no HQ (outro store) conta
reset; jq -cn --argjson b "$(bead ga-run "$RARO" gastown.dog-3 gastown.dog)" '[$b]' > "$WORK/city/inprog.json"
r=$(JS="$(bead ga-r1 "$RARO" '' gastown.dog)" RC_DOG_MAX=3 run_rc '_pilot_raro_cap_full_for "$JS" gastown.dog; echo "rc=$? n=$_PRARO_N teto=$_PRARO_TETO"')
[ "$r" = "rc=0 n=1 teto=1" ] && ok "dog com 3 vagas (PILOT_DOG_POOL_MAX), 1 raro em curso no HQ: segura" || bad "dog: $r"
# (D7) "4 vagas e 3 raro na fila → só 1 despachada" — a mesma varredura (cache + admit)
reset
r=$(RC_TAIL=1 run_rc '
  disp=0; held=0
  for id in ga-r1 ga-r2 ga-r3; do
    js="{\"id\":\"$id\",\"labels\":[\"raro-de:ga-src\",\"story:approved\"],\"metadata\":{\"gc.routed_to\":\"wa-worker\"}}"
    if _pilot_raro_cap_full_for "$js" wa-worker; then held=$((held+1)); else disp=$((disp+1)); _pilot_raro_admit "$_PRARO_POOL"; fi
  done
  echo "despachadas=$disp seguradas=$held"')
[ "$r" = "despachadas=1 seguradas=2" ] && ok "4 vagas e 3 raro na fila → só 1 despachada, 2 seguradas ($r)" || bad "4 vagas, 3 raro: $r"
# (D8) a contagem é lida UMA vez por varredura: 20 perguntas, 2 stores × 3 = 6 chamadas ao bd (HQ + 2 rigs, 2 listas cada)
reset
r=$(run_rc '
  for i in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20; do
    _pilot_raro_cap_full_for "{\"id\":\"ga-x$i\",\"labels\":[\"raro-de:z\"],\"metadata\":{\"gc.routed_to\":\"wa-worker\"}}" wa-worker || true
  done; echo done')
n=$(bdcalls)
[ "$n" = "6" ] && ok "20 perguntas na mesma varredura → 6 chamadas ao bd (3 stores × 2 listas), não 120: a contagem é cacheada" || bad "chamadas ao bd: $n (esperado 6)"
# (D9) varredura nova (chave nova) relê o bd
reset; r=$(run_rc '_pilot_raro_cap_full_for "{\"id\":\"ga-x\",\"labels\":[\"raro-de:z\"],\"metadata\":{\"gc.routed_to\":\"wa-worker\"}}" wa-worker || true; echo ok'); n1=$(bdcalls)
r=$(run_rc '_PRARO_T0=2; _pilot_raro_cap_full_for "{\"id\":\"ga-x\",\"labels\":[\"raro-de:z\"],\"metadata\":{\"gc.routed_to\":\"wa-worker\"}}" wa-worker || true; echo ok'); n2=$(bdcalls)
[ "$n1" = "6" ] && [ "$n2" = "12" ] && ok "outra varredura (outra chave) relê o bd: 6 → 12 chamadas" || bad "cache de uma varredura valeu na outra: $n1 → $n2"

echo "── (D) o terceiro estado: NÃO SEI segura o raro e nunca toca em quem não é raro"
reset; : > "$WORK/rig-wa/bd.fail"
r=$(JS="$(bead ga-r1 "$RARO" '' wa-worker)" run_rc '_pilot_raro_cap_full_for "$JS" wa-worker; echo "rc=$? why=[$_PRARO_WHY]"')
case "$r" in "rc=0 why=[contagem de raro em curso"*) ok "bd falhando num store: SEGURA o raro (rc 0), com o motivo — $r" ;; *) bad "bd falhando liberou o raro: $r" ;; esac
r=$(JS="$(bead ga-f1 '["story:approved"]' '' wa-worker)" run_rc '_pilot_raro_cap_full_for "$JS" wa-worker; echo "rc=$?"')
[ "$r" = "rc=1" ] && ok "a MESMA falha não toca numa feature (rc 1: segue)" || bad "feature segurada pela falha do bd: $r"
reset; : > "$WORK/city/bd.junk"
r=$(JS="$(bead ga-r1 "$RARO" '' wa-worker)" run_rc '_pilot_raro_cap_full_for "$JS" wa-worker; echo "rc=$?"')
[ "$r" = "rc=0" ] && ok "bd que responde algo que não é JSON: SEGURA (não é '0 em curso')" || bad "resposta ilegível liberou o raro: $r"
reset
r=$(JS="$(bead ga-r1 "$RARO" '' wa-worker)" RC_RIGS_JSON=none run_rc '_pilot_raro_cap_full_for "$JS" wa-worker; echo "rc=$?"')
[ "$r" = "rc=0" ] && ok "lista de rigs que não veio (contagem só do HQ seria incompleta): SEGURA" || bad "sem lista de rigs liberou o raro: $r"
for mx in "" abc 0; do
  reset
  r=$(JS="$(bead ga-r1 "$RARO" '' wa-worker)" RC_WA_MAX="$mx" run_rc '_pilot_raro_cap_full_for "$JS" wa-worker; echo "rc=$? why=[$_PRARO_WHY]"')
  case "$r" in "rc=0 why=[vagas de wa-worker ilegiveis"*) ok "vagas do pool '$mx': SEGURA — $r" ;; *) bad "vagas '$mx' liberaram o raro: $r" ;; esac
done
reset
r=$(JS="$(bead ga-r1 "$RARO" '' gastown.dog)" run_rc '_pilot_raro_cap_full_for "$JS" gastown.dog; echo "rc=$? why=[$_PRARO_WHY]"')
case "$r" in "rc=0 why=[vagas de gastown.dog ilegiveis"*) ok "dog sem PILOT_DOG_POOL_MAX e sem teto do motor: SEGURA (sem vagas lidas não há como dizer que cabe)" ;; *) bad "dog sem vagas liberou o raro: $r" ;; esac
reset
r=$(JS="$(bead ga-f1 '["story:approved"]' '' wa-worker)" RC_WA_MAX=abc run_rc '_pilot_raro_cap_full_for "$JS" wa-worker; echo "rc=$?"')
[ "$r" = "rc=1" ] && ok "vagas ilegíveis também não tocam numa feature" || bad "feature segurada por vagas ilegíveis: $r"
reset
r=$(JS='{"id":"ga-x","labels":null}' run_rc '_pilot_raro_cap_full_for "$JS" wa-worker; echo "rc=$?"')
[ "$r" = "rc=1" ] && ok "bead com rótulos ilegíveis: não é tratada como raro (como o work-order.sh: sem rótulo legível não segura)" || bad "rótulo ilegível segurou a bead: $r"

echo "── (D) pool sem rota conhecida não decide aqui; botão; alvo → pool"
reset
r=$(JS="$(bead ga-r1 "$RARO" '' '')" run_rc '_pilot_raro_cap_full_for "$JS"; echo "rc=$? pool=[$_PRARO_POOL]"')
[ "$r" = "rc=1 pool=[]" ] && ok "raro de primeira vista (sem rota, sem rig→dog): a pré-claim não decide (rc 1); dispatch_one decide com o alvo" || bad "raro sem pool foi decidido na pré-claim: $r"
touch "$WORK/dogbound.yes"
r=$(JS="$(bead ga-r1 "$RARO" '' '')" RC_DOG_MAX=3 run_rc '_pilot_raro_cap_full_for "$JS"; echo "rc=$? pool=[$_PRARO_POOL]"')
[ "$r" = "rc=1 pool=[gastown.dog]" ] && ok "raro presa ao dog por rig (sem rota): o pool vem de _pilot_priority_pool_bound_pre" || bad "pool do dog por rig: $r"
rm -f "$WORK/dogbound.yes"
reset; jq -cn --argjson b "$(bead ga-run "$RARO" wa-worker-1 wa-worker)" '[$b]' > "$WORK/rig-wa/inprog.json"
r=$(JS="$(bead ga-r1 "$RARO" '' wa-worker)" RC_OFF=off run_rc '_pilot_raro_cap_full_for "$JS" wa-worker; echo "rc=$?"')
[ "$r" = "rc=1" ] && ok "PILOT_RARO_CAP=off: a regra inteira desliga (rc 1 mesmo cheio)" || bad "botão off não desligou: $r"
for tc in "wa-worker|wa-worker" "wa-worker-3|wa-worker" "ps-worker|ps-worker" "ps-worker-1|ps-worker" "gastown.dog|gastown.dog" "gastown.dog-2|gastown.dog" "wa-worker-remote|" "wa-worker-remote-1|" "ps-worker-remote|" "dog-remote-1|" "mila-wa|" "|"; do
  t="${tc%%|*}"; want="${tc#*|}"
  r=$(run_rc "echo \"[\$(_pilot_raro_pool_of_target '$t')]\"")
  [ "$r" = "[$want]" ] && ok "alvo '$t' → pool '$want'" || bad "alvo '$t': esperado '$want', deu $r"
done
reset; jq -cn --argjson b "$(bead ga-run "$RARO" ps-worker-1 ps-worker)" '[$b]' > "$WORK/rig-ps/inprog.json"
r=$(JS="$(bead ga-r1 "$RARO" '' ps-worker)" run_rc '_pilot_raro_cap_full_for "$JS" ps-worker; echo "rc=$? n=$_PRARO_N teto=$_PRARO_TETO"')
[ "$r" = "rc=0 n=1 teto=1" ] && ok "ps-worker com 2 vagas: teto 1 (piso) e 1 raro em curso → segura" || bad "ps-worker: $r"

echo "── (E) o filtro do top-up: tira o raro segurado, deixa o resto, só lê o bd quando há raro"
IN_ARR="$(jq -cn --argjson r "$RARO" '[ {id:"ga-raro-p2",priority:2,issue_type:"bug",labels:$r}, {id:"ga-feat-p3",priority:3,issue_type:"feature",labels:["story:approved"]} ]')"
reset; jq -cn --argjson b "$(bead ga-run "$RARO" wa-worker-1 wa-worker)" '[$b]' > "$WORK/rig-wa/inprog.json"
r=$(IN="$IN_ARR" run_rc 'printf "%s" "$IN" | _topup_exclude_raro_capped wa-worker 2>/dev/null | jq -c "[.[].id]"')
[ "$r" = '["ga-feat-p3"]' ] && ok "teto cheio: a raro P2 SAI da lista e a feature P3 atrás dela FICA (não bloqueia o top-up)" || bad "filtro com teto cheio: $r"
reset
r=$(IN="$IN_ARR" run_rc 'printf "%s" "$IN" | _topup_exclude_raro_capped wa-worker 2>/dev/null | jq -c "[.[].id]"')
[ "$r" = '["ga-raro-p2","ga-feat-p3"]' ] && ok "teto com vaga: as duas ficam, na ordem de entrada" || bad "filtro com vaga: $r"
reset; : > "$WORK/rig-wa/bd.fail"
r=$(IN="$IN_ARR" run_rc 'printf "%s" "$IN" | _topup_exclude_raro_capped wa-worker 2>/dev/null | jq -c "[.[].id]"')
[ "$r" = '["ga-feat-p3"]' ] && ok "contagem ilegível: a raro sai (inerte) e a feature fica" || bad "filtro com bd falhando: $r"
reset
r=$(IN='[{"id":"ga-feat","labels":["story:approved"]}]' run_rc 'printf "%s" "$IN" | _topup_exclude_raro_capped wa-worker 2>/dev/null | jq -c "[.[].id]"')
[ "$(bdcalls)" = "0" ] && ok "lista sem nenhuma raro: nenhuma leitura ao bd (0 chamadas)" || bad "leu o bd sem raro na lista: $(bdcalls) chamadas"
r=$(IN='{"ok":false,"error":"boom"}' run_rc 'printf "%s" "$IN" | _topup_exclude_raro_capped wa-worker 2>/dev/null')
[ "$r" = '{"ok":false,"error":"boom"}' ] && ok "entrada que não é array passa sem toque (o jq final a trata como 'nada pendente')" || bad "não-array alterado: $r"
# nota do spawn: a raro que abriu sessão soma 1; a feature não
reset; jq -cn --argjson b "$(bead ga-raro-p2 "$RARO" '' wa-worker)" '$b' > "$WORK/rig-wa/show-ga-raro-p2.json"; jq -cn --argjson b "$(bead ga-feat-p3 '["story:approved"]' '' wa-worker)" '$b' > "$WORK/rig-wa/show-ga-feat-p3.json"
r=$(run_rc '
  _pilot_raro_cap_full_for "{\"id\":\"ga-q\",\"labels\":[\"raro-de:z\"],\"metadata\":{\"gc.routed_to\":\"wa-worker\"}}" wa-worker || true
  _pilot_raro_note_open wa-worker ga-feat-p3; a=$(cat "$PILOT_RARO_STATE_DIR/wa-worker.n"); _pilot_raro_note_open wa-worker ga-raro-p2; b=$(cat "$PILOT_RARO_STATE_DIR/wa-worker.n")
  echo "depois_da_feature=[${a#* }] depois_da_raro=[${b#* }]"')
[ "$r" = "depois_da_feature=[0] depois_da_raro=[1]" ] && ok "spawn de top-up para uma raro soma 1 na contagem da varredura; para uma feature não soma" || bad "nota de spawn: $r"

echo
echo "RESULT $FAIL/$((PASS+FAIL)) falhas"

# ── CONTROLE NEGATIVO: cada guarda desligada numa cópia do dispatcher tem que reprovar este arquivo ───────────────────────────────────────────────
if [ -z "${RCAP_MUTANT:-}" ] && [ -z "${RCAP_NO_MUTANTS:-}" ] && [ "$FAIL" = 0 ]; then
  echo "── controle negativo: cada guarda desligada tem que reprovar"
  mutate() { # nome | trecho exato | troca
    local name="$1" from="$2" to="$3" copy="$WORK/mut-$1.sh"
    python3 -I - "$DISPATCHER" "$copy" "$from" "$to" <<'PY' || { echo "FATAL: mutante $name: trecho não encontrado exatamente 1 vez" >&2; exit 2; }
import sys
src, dst, a, b = sys.argv[1:5]
s = open(src, encoding='utf-8').read()
if s.count(a) != 1:
    sys.exit(1)
open(dst, 'w', encoding='utf-8').write(s.replace(a, b))
PY
    if RCAP_MUTANT=1 PILOT_DISPATCHER_PATH="$copy" bash "$0" >/dev/null 2>&1; then bad "mutante '$name' NÃO foi pego (o teste passou com a guarda desligada)"; else ok "mutante '$name' reprovado, como deve"; fi
  }
  mutate teto-ignorado       '[ "$_PRARO_N" -ge "$_teto" ]'                                         '[ "$_PRARO_N" -ge 999999 ]'
  mutate contagem-ilegivel   'if ! _pilot_raro_in_flight_count "$_pool"; then'                       'if false; then'
  mutate vagas-ilegiveis     'if ! _teto=$(_pilot_raro_teto "$_max"); then'                           'if false; then'
  mutate pulo-lane-removido  'if [ "$_mbp_pass" != 1 ] && _pilot_raro_cap_full_for "$pick"; then'    'if false; then'
  mutate gate-one-removido   'if [ -n "$_raro_pool" ] && _pilot_raro_cap_full_for "$STORY" "$_raro_pool"; then' 'if false; then'
  mutate filtro-topup-mudo   'if _pilot_raro_cap_full_for "$_b" "$_pool"; then'                      'if false; then'
  mutate feature-segurada    'any(startswith("raro-de:"))'                                            'any(startswith(""))'
  mutate outro-pool-contado  '($o == $pool or ($o | startswith($pool + "-")))'                        'true'
  mutate cache-sem-chave     '[ "$_k" = "$_key" ]'                                                    'true'
fi
[ "$FAIL" = 0 ] || { echo "FALHOU"; exit 1; }
echo "OK"
