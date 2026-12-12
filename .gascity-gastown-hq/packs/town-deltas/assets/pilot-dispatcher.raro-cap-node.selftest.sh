#!/usr/bin/env bash
# pilot-dispatcher.raro-cap-node.selftest.sh — ga-5lb1rct (seguimento da ga-dnap4dj.1; decisão do Mayor 12/12 na ga-hp76k0f, opção 1)
#
# O teto de conserto raro (no máximo 1 de cada 4 vagas) só valia para as vagas do MINI: a raro que o nó levava (PILOT_NODE_FIRST=on, veredito node) não passava por ele, e a contagem ignorava sessão
# -remote-. Medido em 11/12: 40 beads «foram ao nó» contra 81 spawns locais. A decisão: o nó entra no MESMO teto — a raro em curso em sessão -remote- conta no pool dela, as vagas do nó
# (agents/<pool>-remote*/agent.toml) entram na conta, e o teto roda ANTES de a bead ir ao nó.
#
# Contents
#   O que prova · Como roda · Controle negativo
#
# O QUE PROVA: (A) a raro em sessão do nó conta para o pool DELA e só para ele (dog-remote*, wa-worker-remote*, ps-worker-remote*), na forma REAL (dono, sem rota, pilot.sling_bead = ela mesma: nenhuma
#   sling lida); o que não é nó de pool nenhum (kimi, revisor) segue de fora · (B) vagas = mini + soma dos max_active_sessions dos agent.toml do nó: sem agent.toml = só o mini; comentário não é lido; o
#   que existe e não se lê (sem número, 2 chaves, 5 dígitos, texto, pasta, elo quebrado) SEGURA como NÃO SEI e nunca vira 0 vaga · (C) em dispatch_one o teto vem ANTES de qualquer entrega ao nó e não
#   depende de _PNF_RESULT (a faixa Kimi fica de fora, como era).
# COMO RODA: as funções saem VERBATIM do dispatcher (awk) e rodam num shell filho com `bd` falso num PATH sem o de verdade; o agent.toml do nó é arquivo de verdade sob $GC_CITY/agents. Contra o dispatcher
#   da ga-dnap4dj.1 (sem o nó na conta) este arquivo reprova. CONTROLE NEGATIVO: cada guarda desligada numa cópia do dispatcher tem que reprovar este arquivo (RNODE_NO_MUTANTS=1 pula).
# Variáveis: PILOT_DISPATCHER_PATH · RNODE_NO_MUTANTS=1
set -uo pipefail
SELF_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
DISPATCHER="${PILOT_DISPATCHER_PATH:-$SELF_DIR/pilot-dispatcher.sh}"
PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); [ -n "${RNODE_MUTANT:-}" ] || echo "  ✓ $*"; }
bad() { FAIL=$((FAIL+1)); echo "  ✗ $*"; [ -z "${RNODE_MUTANT:-}" ] || { echo "RESULT $FAIL/$((PASS+FAIL))"; exit 1; }; }
[ -f "$DISPATCHER" ] || { echo "FATAL: dispatcher not found at $DISPATCHER" >&2; exit 2; }
. "$SELF_DIR/selftest-sandbox-path.lib.sh" || { echo "FATAL: cannot source $SELF_DIR/selftest-sandbox-path.lib.sh" >&2; exit 2; }

fn_src() { awk -v n="$1" '$0 ~ "^"n"\\(\\) *\\{"{f=1} f{print} f&&/^}$/{exit}' "$DISPATCHER"; }
need_fn() { local s; s="$(fn_src "$1")"; [ -n "$s" ] || { echo "FATAL: $1() not found in $DISPATCHER (ga-dnap4dj.1 not applied: o teto de raro nao existe)" >&2; exit 2; }; printf '%s' "$s"; }

WORK="$(mktemp -d "${TMPDIR:-/tmp}/pilot-raro-node.XXXXXX")"
trap 'chmod -R u+rwX "$WORK" 2>/dev/null; rm -rf "$WORK"' EXIT
mkdir -p "$WORK/bin" "$WORK/city" "$WORK/rig-wa" "$WORK/rig-ps" "$WORK/state"
sandbox_path_init "$WORK" jq timeout mkdir dirname cat date grep sed mv rm wc tr head || exit 2

FUNC_LABEL="$(need_fn _pilot_raro_label_state)"; FUNC_TETO="$(need_fn _pilot_raro_teto)"; FUNC_PMAX="$(need_fn _pilot_raro_pool_max)"
FUNC_POT="$(need_fn _pilot_raro_pool_of_target)"; FUNC_POB="$(need_fn _pilot_raro_pool_of_bead)"; FUNC_COUNT="$(need_fn _pilot_raro_in_flight_count)"
FUNC_ADMIT="$(need_fn _pilot_raro_admit)"; FUNC_FULL="$(need_fn _pilot_raro_cap_full_for)"; FUNC_SAY="$(need_fn _pilot_raro_hold_say)"
FUNC_NODE="$(fn_src _pilot_raro_node_slots)"
RARO_INIT="$(grep -E '^_PRARO_(T0|N|POOL|MAX|TETO|WHY)=' "$DISPATCHER")"
[ "$(printf '%s\n' "$RARO_INIT" | grep -c .)" = 6 ] || { echo "FATAL: _PRARO_* initialisers not found in $DISPATCHER" >&2; exit 2; }

# bd falso (executável de verdade): inprog.json / inflight.json = as duas listas por store; bd.fail → falha
cat > "$WORK/bin/bd" <<'EOF'
#!/usr/bin/env bash
W="${SELFTEST_WORK:?}"
store=""; if [ "${1:-}" = "-C" ]; then store="$2"; shift 2; fi
echo "$store $*" >> "$W/bd.calls"
[ -f "$store/bd.fail" ] && { echo "boom" >&2; exit 1; }
case "$*" in
  "list --json --status in_progress"*) if [ -f "$store/inprog.json" ]; then cat "$store/inprog.json"; else echo '[]'; fi ;;
  "list --json -l story:in-flight"*)   if [ -f "$store/inflight.json" ]; then cat "$store/inflight.json"; else echo '[]'; fi ;;
esac
exit 0
EOF
chmod +x "$WORK/bin/bd"

reset() { rm -f "$WORK"/bd.calls "$WORK"/lines.txt "$WORK"/*/inprog.json "$WORK"/*/inflight.json "$WORK"/*/bd.fail; rm -rf "$WORK/state" "$WORK/city/agents"; mkdir -p "$WORK/state"; }
bdcalls() { [ -f "$WORK/bd.calls" ] && wc -l < "$WORK/bd.calls" | tr -d ' ' || echo 0; }
put() { printf '%s\n' "$3" > "$WORK/$1/$2.json"; }   # put <store> <inprog|inflight> '<array json>'
# nbead <id> <dono> [rótulos extras] — a raro em sessão do nó como ga-5lb1rct no HQ: dono = o alias, SEM gc.routed_to, pilot.sling_bead = a própria bead (medido com `bd show`)
nbead() { jq -cn --arg id "$1" --arg a "$2" --argjson x "${3:-[]}" '{id:$id, status:"in_progress", priority:3, issue_type:"bug", assignee:$a,
  labels: (["raro-de:ga-src","story:approved","story:in-flight"] + $x), metadata: {"gc.session_name":"dog-remote-x","gc.work_dir":"/w/x","pilot.dispatched_at":"1797089604","pilot.sling_bead":$id}}'; }
arr() { jq -cs '.' ; }
# agent <pool> [linha(s) da chave] — o agent.toml com a forma REAL: o cabeçalho de comentário CITA max_active_sessions (inclusive numa linha só de comentário: não vale), depois a chave e o resto
agent() { mkdir -p "$WORK/city/agents/$1"; printf '# %s: pool do no. Por que max_active_sessions = 99 (so comentario, nao vale)\n# max_active_sessions = 99\nwork_dir = ".gc/agents/%s"\nmin_active_sessions = 0\n%s\nidle_timeout = "15m"\n' "$1" "$1" "${2-max_active_sessions = 5}" > "$WORK/city/agents/$1/agent.toml"; }
# nodes_real — os 6 pools do nó (5+3, 8+4+3, 1) e os agentes da cidade que NÃO são nó (o wa-worker do mini com 10, ps-worker, kimi, revisor): um glob largo demais soma o que não devia
nodes_real() { agent dog-remote 'max_active_sessions = 5'; agent dog-remote-mini16 'max_active_sessions = 3  # trecho de comentario no fim da linha'; agent wa-worker-remote 'max_active_sessions = 8'
  agent wa-worker-remote-mbp 'max_active_sessions = 4'; agent wa-worker-remote-mini16 'max_active_sessions = 3'; agent ps-worker-remote 'max_active_sessions = 1'
  agent wa-worker 'max_active_sessions = 10'; agent ps-worker 'max_active_sessions = 1'; agent kimi-worker-remote 'max_active_sessions = 1'; agent gate-reviewer-remote 'max_active_sessions = 7'; }

# run_rc '<código>' — roda o código num filho sob `set -uo pipefail`, depois das definições. Env do teste: RC_WA_MAX / RC_PS_MAX / RC_DOG_MAX (vazio-mas-definido = vazio)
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
    _TOPUP_RIG_PATHS="$WORK/rig-wa
$WORK/rig-ps"
    _TOPUP_RIG_PATHS_JSON='{"rigs":[]}'
    eval "$RARO_INIT"; _PRARO_T0=1
    eval "$FUNC_LABEL"; eval "$FUNC_TETO"; eval "$FUNC_PMAX"; eval "$FUNC_POT"; eval "$FUNC_POB"; eval "$FUNC_COUNT"; eval "$FUNC_ADMIT"; eval "$FUNC_FULL"; eval "$FUNC_SAY"; eval "$FUNC_NODE"
    _pilot_priority_pool_bound_pre() { return 1; }
    eval "$1"
  ) 2>&1 | tail -"${RC_TAIL:-1}"
}
NEW='{"id":"ga-r-new","labels":["raro-de:ga-src","story:approved"],"metadata":{}}'   # o raro que o Pilot está julgando agora: de primeira vista
cf() { printf '_pilot_raro_cap_full_for "$JS" %s; echo "rc=$? n=[$_PRARO_N] max=[$_PRARO_MAX] teto=[$_PRARO_TETO] kind=[${_PRARO_KIND:-}]"' "$1"; }
# ask <pool> — a pergunta do Pilot para o raro novo; imprime «rc=… n=[…] max=[…] teto=[…] kind=[…]»
ask() { JS="$NEW" run_rc "$(cf "$1")"; }

echo "── (0) o leitor das vagas do nó existe"
[ -n "$FUNC_NODE" ] && ok "_pilot_raro_node_slots() está no dispatcher" || bad "_pilot_raro_node_slots() não existe no dispatcher: as vagas do nó não entram na conta (ga-5lb1rct não aplicado)"

echo "── (A) a raro em sessão do nó conta para o pool dela (forma real: dono, sem rota, sling = ela mesma)"
reset; put city inflight "$(nbead ga-r-n1 dog-remote-1 | arr)"
r=$(RC_DOG_MAX=4 ask gastown.dog); n=$(bdcalls)
[ "$r" = "rc=0 n=[1] max=[4] teto=[1] kind=[full]" ] && [ "$n" = 6 ] && ok "dog: a raro com dono dog-remote-1 conta 1 → segura, e sem ler sling nenhuma (6 chamadas) — $r" || bad "a raro do nó (dog-remote-1) não contou para o dog: $r, chamadas=$n"
reset; put city inflight "$(nbead ga-r-m16 dog-remote-mini16-2 | arr)"
r=$(RC_DOG_MAX=4 ask gastown.dog)
[ "$r" = "rc=0 n=[1] max=[4] teto=[1] kind=[full]" ] && ok "dog: o dono dog-remote-mini16-2 (o 16) também conta" || bad "dog-remote-mini16-2 não contou: $r"
reset; put rig-wa inprog "$(printf '%s\n' "$(nbead ga-w1 wa-worker-remote-1)" "$(nbead ga-w2 wa-worker-remote-mbp-1)" "$(nbead ga-w3 wa-worker-remote-mini16-1)" | arr)"
r=$(RC_WA_MAX=8 ask wa-worker)
[ "$r" = "rc=0 n=[3] max=[8] teto=[2] kind=[full]" ] && ok "wa-worker: wa-worker-remote-1, -mbp-1 e -mini16-1 contam (3), no store do rig" || bad "os 3 donos do nó de WA não contaram: $r"
reset; put rig-ps inprog "$(nbead ga-p1 ps-worker-remote-1 | arr)"
r=$(ask ps-worker)
[ "$r" = "rc=0 n=[1] max=[2] teto=[1] kind=[full]" ] && ok "ps-worker: ps-worker-remote-1 conta" || bad "ps-worker-remote-1 não contou: $r"
reset; put city inflight "$(printf '%s\n' "$(nbead ga-xd dog-remote-1)" "$(nbead ga-xw wa-worker-remote-1)" "$(nbead ga-xp ps-worker-remote-1)" | arr)"
r="dog$(RC_DOG_MAX=8 ask gastown.dog | sed 's/ max=.*//') wa$(RC_WA_MAX=8 ask wa-worker | sed 's/ max=.*//') ps$(ask ps-worker | sed 's/ max=.*//')"
[ "$r" = "dogrc=1 n=[1] warc=1 n=[1] psrc=0 n=[1]" ] && ok "cada nó conta SÓ no pool dele: dog-remote-1 não é do wa nem do ps, e assim por diante (n=1 em cada)" || bad "o nó vazou para outro pool: $r"
reset; put city inflight "$(printf '%s\n' "$(nbead ga-k1 kimi-worker-remote-1)" "$(nbead ga-k2 kimi-worker-wa-remote-1)" "$(nbead ga-g1 gate-reviewer-remote-1)" "$(nbead ga-b1 dog-remotely-1)" "$(nbead ga-b2 xdog-remote-1)" | arr)"
r="$(RC_DOG_MAX=8 ask gastown.dog | sed 's/ max=.*//') $(RC_WA_MAX=8 ask wa-worker | sed 's/ max=.*//') $(ask ps-worker | sed 's/ max=.*//')"
[ "$r" = "rc=1 n=[0] rc=1 n=[0] rc=1 n=[0]" ] && ok "kimi, revisor remoto e nomes que só PARECEM nó (dog-remotely-1, xdog-remote-1) não contam em pool nenhum" || bad "dono que não é nó de pool contou: $r"
reset; put city inflight "$(printf '%s\n' "$(nbead ga-q1 dog-remote-1 '["gate:queued"]')" "$(nbead ga-q2 dog-remote-2 '["gate:reviewing"]')" "$(nbead ga-q3 dog-remote-3 '["gate:passed"]')" "$(nbead ga-f1 dog-remote-4 | jq -c '.labels=["story:approved","story:in-flight"]')" | arr)"
r=$(RC_DOG_MAX=8 ask gastown.dog | sed 's/ max=.*//')
[ "$r" = "rc=1 n=[0]" ] && ok "raro do nó já no gate (queued/reviewing/passed) e feature do nó não ocupam vaga" || bad "gate/feature do nó contou: $r"
reset; put city inflight "$(printf '%s\n' "$(nbead ga-m1 gastown.dog-1 | jq -c '.metadata["gc.routed_to"]="gastown.dog"')" "$(nbead ga-n1 dog-remote-2)" | arr)"
r=$(RC_DOG_MAX=8 ask gastown.dog | sed 's/ max=.*//')
[ "$r" = "rc=0 n=[2]" ] && ok "mini (gastown.dog-1) + nó (dog-remote-2) somam: n=2 contra o teto 2 de 8 vagas" || bad "mini + nó não somaram: $r"

echo "── (B) vagas = mini + soma dos agent.toml do nó; o que existe e não se lê segura (NÃO SEI)"
reset; nodes_real
r=$(RC_DOG_MAX=4 ask gastown.dog);  [ "$r" = "rc=1 n=[0] max=[12] teto=[3] kind=[]" ] && ok "dog: 4 do mini + 5 (dog-remote) + 3 (dog-remote-mini16, com comentário no fim da linha) = 12 → teto 3" || bad "vagas do dog: $r"
r=$(RC_WA_MAX=4 ask wa-worker);     [ "$r" = "rc=1 n=[0] max=[19] teto=[4] kind=[]" ] && ok "wa-worker: 4 + 8 + 4 (mbp) + 3 (mini16) = 19 → teto 4" || bad "vagas do wa-worker: $r"
r=$(RC_PS_MAX=2 ask ps-worker);     [ "$r" = "rc=1 n=[0] max=[3] teto=[1] kind=[]" ] && ok "ps-worker: 2 + 1 = 3 → teto 1 (o piso)" || bad "vagas do ps-worker: $r"
reset; put city inflight "$(printf '%s\n' "$(nbead ga-a dog-remote-1)" "$(nbead ga-b dog-remote-mini16-1)" | arr)"; nodes_real
r=$(RC_DOG_MAX=4 ask gastown.dog);  [ "$r" = "rc=1 n=[2] max=[12] teto=[3] kind=[]" ] && ok "2 raro em curso (1 no 16) contra o teto 3: CABE" || bad "2 contra o teto 3: $r"
put city inflight "$(printf '%s\n' "$(nbead ga-a dog-remote-1)" "$(nbead ga-b dog-remote-mini16-1)" "$(nbead ga-c gastown.dog-1 | jq -c '.metadata["gc.routed_to"]="gastown.dog"')" | arr)"; rm -rf "$WORK/state"; mkdir -p "$WORK/state"
r=$(RC_DOG_MAX=4 ask gastown.dog);  [ "$r" = "rc=0 n=[3] max=[12] teto=[3] kind=[full]" ] && ok "o 3º (do mini) fecha o teto: SEGURA" || bad "3 contra o teto 3: $r"
r=$(JS="$NEW" RC_DOG_MAX=4 run_rc '_pilot_raro_cap_full_for "$JS" gastown.dog; echo "why=[$_PRARO_WHY]"')
case "$r" in *"3 raro em curso >= teto 3 (= max(1, 12 vagas / 4)"*"mini 4 + node 8"*) ok "o motivo no log mostra a conta: 12 vagas = mini 4 + node 8" ;; *) bad "o motivo não mostra a composição das vagas: $r" ;; esac
reset
r=$(RC_WA_MAX=8 ask wa-worker);     [ "$r" = "rc=1 n=[0] max=[8] teto=[2] kind=[]" ] && ok "sem agent.toml do nó na cidade: vagas = só o mini (8 → teto 2), como antes" || bad "sem agent.toml do nó: $r"
nodes_real; r=$(RC_WA_MAX=0 ask wa-worker);  [ "$r" = "rc=1 n=[0] max=[15] teto=[3] kind=[]" ] && ok "mini pausado (0) com o nó de pé: as vagas são as que existem (15 → teto 3)" || bad "mini 0 + nó: $r"
for mx in "" abc; do r=$(RC_WA_MAX="$mx" ask wa-worker); [ "$r" = "rc=0 n=[] max=[$mx] teto=[] kind=[unread]" ] && ok "vagas do mini '$mx' ilegíveis + nó lido: segura (não vira só as do nó)" || bad "mini '$mx' ilegível liberou/mentiu: $r"; done
echo "   — o agent.toml do nó que existe e não se lê segura (dog-remote-mini16 torto, dog-remote bom):"
bad_toml() { # bad_toml <descrição> <linha(s) da chave | @dir | @elo>
  reset; nodes_real
  case "$2" in
    @dir) rm -f "$WORK/city/agents/dog-remote-mini16/agent.toml"; mkdir "$WORK/city/agents/dog-remote-mini16/agent.toml" ;;
    @elo) rm -f "$WORK/city/agents/dog-remote-mini16/agent.toml"; ln -s "$WORK/nao-existe.toml" "$WORK/city/agents/dog-remote-mini16/agent.toml" ;;
    *) agent dog-remote-mini16 "$2" ;;
  esac
  r=$(JS="$NEW" RC_DOG_MAX=4 run_rc '_pilot_raro_cap_full_for "$JS" gastown.dog; echo "rc=$? kind=[${_PRARO_KIND:-}] n=[$_PRARO_N] why=[$_PRARO_WHY]"')
  case "$r" in "rc=0 kind=[unread] n=[] why=[vagas de gastown.dog ilegiveis"*"agent.toml"*) ok "$1: SEGURA como NÃO SEI (nunca soma 0 vaga)" ;; *) bad "$1: devia segurar como NÃO SEI: $r" ;; esac
}
bad_toml "sem a chave max_active_sessions" ''
bad_toml "valor entre aspas" 'max_active_sessions = "3"'
bad_toml "valor com fração" 'max_active_sessions = 3.5'
bad_toml "valor com 5 dígitos" 'max_active_sessions = 12345'
bad_toml "duas chaves" $'max_active_sessions = 3\nmax_active_sessions = 4'
bad_toml "agent.toml que é uma pasta" '@dir'
bad_toml "agent.toml que é um elo quebrado" '@elo'
reset; nodes_real; agent dog-remote-mini16 'max_active_sessions = "3"'
r=$(RC_WA_MAX=4 ask wa-worker); [ "$r" = "rc=1 n=[0] max=[19] teto=[4] kind=[]" ] && ok "o agent.toml torto do dog não segura o wa-worker (cada pool lê só os seus)" || bad "o torto do dog vazou para o wa-worker: $r"

echo "── (C) a ligação: em dispatch_one o teto vem ANTES de entregar a bead ao nó"
DO="$(fn_src dispatch_one)"; [ -n "$DO" ] || { echo "FATAL: dispatch_one not found in $DISPATCHER" >&2; exit 2; }
ln_of() { awk -v pat="$1" 'index($0, pat) { print NR; exit }' <<<"$2"; }
s=$(ln_of '_SLING_TARGET=$(wa_worker_template' "$DO"); g=$(ln_of '_pilot_raro_cap_full_for "$STORY" "$_raro_pool"' "$DO"); nf=$(ln_of '_pilot_node_first_dispatch "$STORY_ID"' "$DO")
pn=$(ln_of '_pilot_ps_node_decide "$STORY_ID"' "$DO"); wn=$(ln_of '_pilot_wa_node_decide "$STORY_ID"' "$DO"); mn=$(ln_of '_pilot_mbp_node_decide "$STORY_ID"' "$DO"); st=$(ln_of 'gc.routed_to=wa-worker" -q' "$DO")
{ [ -n "$g" ] && [ -n "$s" ] && [ -n "$nf" ] && [ -n "$pn" ] && [ -n "$wn" ] && [ -n "$mn" ] && [ -n "$st" ] && [ "$s" -lt "$g" ] && [ "$g" -lt "$nf" ] && [ "$g" -lt "$pn" ] && [ "$g" -lt "$wn" ] && [ "$g" -lt "$mn" ] && [ "$g" -lt "$st" ]; } \
  && ok "o teto (linha $g) fica depois do alvo ($s) e ANTES do nó-primeiro do dog ($nf), do nó de PS ($pn), do de WA ($wn), do MBP ($mn) e do carimbo da rota ($st)" || bad "posição do teto errada em dispatch_one (alvo=$s teto=$g nó-dog=$nf nó-ps=$pn nó-wa=$wn mbp=$mn carimbo=$st)"
GB="$(awk '/ga-dnap4dj\.1: teto de conserto de achado raro/ {f=1} f {print} f && /_pilot_raro_admit "\$_PRARO_POOL"/ {exit}' <<<"$DO" | grep -v '^[[:space:]]*#')"
[ -n "$GB" ] && ! grep -qF '_PNF_RESULT' <<<"$GB" && ok "o bloco do teto não depende de _PNF_RESULT: a bead que o nó vai levar passa por ele" || bad "o bloco do teto ainda é condicionado ao resultado do nó (_PNF_RESULT) ou não foi achado"
[ -n "$GB" ] && grep -qF '_PILOT_KIMI_PASS' <<<"$GB" && ok "a faixa Kimi segue de fora do teto (como era: o limite está dito no runbook)" || bad "a faixa Kimi não está isenta do teto"

echo
echo "RESULT $FAIL/$((PASS+FAIL)) falhas"

# ── CONTROLE NEGATIVO: cada guarda desligada numa cópia do dispatcher tem que reprovar este arquivo. O trecho tem de aparecer EXATAMENTE 1 vez, a cópia tem de passar `bash -n` (mutante que quebra a
# sintaxe reprova por acidente) e roda com o MESMO bash deste teste; a linha impressa é o ✗ que o matou, para conferir que foi o cenário projetado. A POSIÇÃO do teto (C) não tem mutante de texto: o vermelho
# dela é o dispatcher da ga-dnap4dj.1, onde o teto vinha depois do nó.
if [ -z "${RNODE_MUTANT:-}" ] && [ -z "${RNODE_NO_MUTANTS:-}" ] && [ "$FAIL" = 0 ]; then
  cat > "$WORK/mutants.py" <<'PY'
import os, subprocess, sys
dispatcher, test, work, bash = sys.argv[1:5]
GATE = 'if [ "${_PILOT_KIMI_PASS:-0}" != "1" ]; then\n    local _raro_pool'
CASE_V = 'case "$_v" in \'\'|*[!0-9]*|?????*) return 1 ;; esac'
SUM = 'case "$_max" in \'\'|*[!0-9]*|?????*) ;; *)\n    if declare -F _pilot_raro_node_slots >/dev/null 2>&1; then\n      _nd=$(_pilot_raro_node_slots "$_pool") || _nrc=$?\n      if [ "$_nrc" = 0 ]; then _max=$((10#$_max + 10#$_nd)); else _max=""; fi'
M = [
    ("no-do-dog-nao-conta", ' or (($pool == "gastown.dog") and ($o == "dog-remote" or ($o | startswith("dog-remote-"))))', ''),
    ("no-do-dog-conta-em-todo-pool", '(($pool == "gastown.dog") and ($o == "dog-remote" or ($o | startswith("dog-remote-"))))', '($o == "dog-remote" or ($o | startswith("dog-remote-")))'),
    ("prefixo-do-dog-largo", '($o == "dog-remote" or ($o | startswith("dog-remote-")))', '($o | startswith("dog-remote"))'),
    ("exclusao-do-remote-volta", '($r == $pool) or ($o == $pool or ($o | startswith($pool + "-")))', '($r == $pool) or ((($o | test("(^|-)remote(-|$)")) | not) and ($o == $pool or ($o | startswith($pool + "-"))))'),
    ("soma-do-no-esquecida", '_max=$((10#$_max + 10#$_nd))', '_max=$((10#$_max))'),
    ("no-ilegivel-vira-so-o-mini", 'else _max=""; fi', 'else _max=$((10#$_max)); fi'),
    ("sem-leitura-do-no", 'if declare -F _pilot_raro_node_slots >/dev/null 2>&1; then', 'if false; then'),
    ("motivo-sem-o-agent-toml", '[ "$_nrc" = 0 ] || _PRARO_WHY=', '[ "$_nrc" = 0 ] && _PRARO_WHY='),
    ("motivo-sem-a-composicao", '; mini $_mini + node $_nd)"', ')"'),
    ("mini-ilegivel-vira-zero", SUM, SUM.replace("''|*[!0-9]*|?????*) ;;", "?????*) ;;").replace('10#$_max', '10#${_max:-0}')),
    ("comentario-do-toml-lido", "_re='s/^max_active_sessions", "_re='s/max_active_sessions"),
    ("glob-largo-wa", 'wa-worker) _pfx="wa-worker-remote" ;;', 'wa-worker) _pfx="wa-worker" ;;'),
    ("glob-largo-ps", 'ps-worker) _pfx="ps-worker-remote" ;;', 'ps-worker) _pfx="ps-worker" ;;'),
    ("valor-ruim-vira-vazio", CASE_V, CASE_V.replace('return 1', 'continue')),
    ("cinco-digitos-passa", CASE_V, CASE_V.replace('|?????*', '')),
    ("elo-quebrado-pulado", 'if [ ! -e "$_f" ]; then [ ! -L "$_f" ] || return 1; continue; fi', 'if [ ! -e "$_f" ]; then continue; fi'),
    ("pasta-pulada", 'continue; fi\n    [ -f "$_f" ] && [ -r "$_f" ] || return 1', 'continue; fi\n    [ -f "$_f" ] && [ -r "$_f" ] || continue'),
    ("teto-volta-a-depender-do-no", GATE, GATE.replace('"${_PILOT_KIMI_PASS:-0}" != "1"', '"${_PNF_RESULT:-}" != "node"')),
    ("kimi-nao-isenta", GATE, GATE.replace('[ "${_PILOT_KIMI_PASS:-0}" != "1" ]', 'true')),
]
src = open(dispatcher, encoding='utf-8').read()
for name, a, b in M:
    if src.count(a) != 1:
        print("FATAL|%s|trecho nao encontrado exatamente 1 vez (%d)" % (name, src.count(a)))
        sys.exit(2)
    copy = os.path.join(work, "mut-%s.sh" % name)
    open(copy, 'w', encoding='utf-8').write(src.replace(a, b))
    if subprocess.run([bash, "-n", copy], capture_output=True).returncode != 0:
        print("FATAL|%s|o mutante nao parseia (reprovaria por acidente)" % name)
        sys.exit(2)
    r = subprocess.run([bash, test], capture_output=True, text=True, timeout=300, env=dict(os.environ, RNODE_MUTANT="1", PILOT_DISPATCHER_PATH=copy))
    killer = next((l.strip() for l in r.stdout.splitlines() if "✗" in l), "")
    print("%s|%s|%s" % ("OK" if r.returncode == 1 and killer else "BAD", name, killer[:150] if killer else "rc=%d sem nenhum ✗ (0 = o teste passou com a guarda desligada)" % r.returncode))
PY
  echo "── controle negativo: cada guarda desligada tem que reprovar"
  while IFS='|' read -r verdict name why; do
    if [ "$verdict" = OK ]; then ok "mutante '$name' reprovado por: $why"; else bad "mutante '$name': $verdict $why"; fi
  done < <(python3 -I "$WORK/mutants.py" "$DISPATCHER" "$0" "$WORK" "$BASH")
fi
[ "$FAIL" = 0 ] || { echo "FALHOU"; exit 1; }
echo "OK"
