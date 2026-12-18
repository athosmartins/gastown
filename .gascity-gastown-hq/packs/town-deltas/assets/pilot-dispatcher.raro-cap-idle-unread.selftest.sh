#!/usr/bin/env bash
# pilot-dispatcher.raro-cap-idle-unread.selftest.sh — ga-2a92d5b (BUG, achado RARO do gate em ga-ilj4rlj, run ga-vd76cvza)
#
# _pilot_raro_idle_free devolvia rc 1 para duas coisas diferentes: «há feature esperando» (o normal, o teto fica em ativas/4 por desenho) e «não consegui ler/medir» (vagas ou candidatas
# ilegíveis, lista que não é array, contagem de story:in-flight que falhou, passada só-nó em que SMALL_SLOTS/BIG_SLOTS são orçamento de sonda e não vaga medida). Nos dois o motivo do hold dizia o
# mesmo «(N sessoes ativas)»: um afrouxamento que parou de funcionar parecia um teto segurado por feature, e o sintoma de ga-ilj4rlj (vaga ociosa) voltaria sem marca. Pior: com a contagem de
# in-flight ilegível (ou na passada só-nó) as vagas lidas NÃO são vagas livres medidas, mas a soma entrava no denominador do teto como se fossem.
#
# CONTRATO (escrito ANTES do conserto), três estados em vez de dois:
#   _pilot_raro_idle_free: rc 0 = afrouxa · rc 1 = há feature esperando (ou o botão PILOT_RARO_IDLE_RELAX está off: escolha, não falha) · rc 2 = NÃO AVALIADO (e _PRARO_IDLE_UNREAD diz por quê);
#   rc 2 também quando IN_FLIGHT_QUERY_OK != 1 ou _PILOT_NODE_ONLY = 1: as vagas das pistas não foram medidas, então não somam no teto (lado inerte: ativas/4);
#   o motivo do hold (_PRARO_WHY) de um rc 2 traz «relax nao avaliado» + a razão; o de rc 1 (feature esperando) e o do botão off NÃO trazem.
# COMO RODA: igual ao raro-cap-idle.selftest.sh (funções VERBATIM do dispatcher num shell filho; `bd` e `gc` falsos). Variáveis: PILOT_DISPATCHER_PATH · IDLE_UNREAD_MUTANT=1 (para no 1º ✗).
set -uo pipefail
SELF_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
DISPATCHER="${PILOT_DISPATCHER_PATH:-$SELF_DIR/pilot-dispatcher.sh}"
PASS=0; FAIL=0
CELL=""
ok()  { PASS=$((PASS+1)); [ -n "${IDLE_UNREAD_MUTANT:-}" ] || echo "  ✓ $CELL $*"; }
bad() { FAIL=$((FAIL+1)); echo "  ✗ $CELL $*"; [ -z "${IDLE_UNREAD_MUTANT:-}" ] || { echo "RESULT $FAIL falhas / $((PASS+FAIL)) casos"; exit 1; }; }
[ -f "$DISPATCHER" ] || { echo "FATAL: dispatcher not found at $DISPATCHER" >&2; exit 2; }
. "$SELF_DIR/selftest-sandbox-path.lib.sh" || { echo "FATAL: cannot source $SELF_DIR/selftest-sandbox-path.lib.sh" >&2; exit 2; }

fn_src() { awk -v n="$1" '$0 ~ "^"n"\\(\\) *\\{"{f=1} f{print} f&&/^}$/{exit}' "$DISPATCHER"; }
need_fn() { local s; s="$(fn_src "$1")"; [ -n "$s" ] || { echo "FATAL: $1() not found in $DISPATCHER" >&2; exit 2; }; printf '%s' "$s"; }

# Todas as funções do teto de raro, qualquer que seja o nome delas (o conserto pode criar ajudantes novos) + o que o Pilot usa para ler as sessões.
FUNCS=""
for n in $(grep -oE '^(_pilot_raro_[A-Za-z0-9_]*|_topup_exclude_raro_capped)\(\)' "$DISPATCHER" | sed 's/()$//' | sort -u); do FUNCS="$FUNCS
$(need_fn "$n")"; done
for n in gc_json_or_unknown _pilot_live_session_count _pilot_session_roster _pilot_session_roster_drop; do FUNCS="$FUNCS
$(need_fn "$n")"; done
[ -n "$(fn_src _pilot_raro_cap_full_for)" ] || { echo "FATAL: _pilot_raro_cap_full_for() not found in $DISPATCHER" >&2; exit 2; }
INIT="$(grep -E '^(_PRARO_[A-Z0-9_]*|_PSR_[A-Z]*|_PLSC_[A-Z]*)=' "$DISPATCHER")"
[ -n "$INIT" ] || { echo "FATAL: initialisers not found in $DISPATCHER" >&2; exit 2; }

WORK="$(mktemp -d "${TMPDIR:-/tmp}/pilot-raro-idle-unread.XXXXXX")"
trap 'chmod -R u+rwX "$WORK" 2>/dev/null; rm -rf "$WORK"' EXIT
mkdir -p "$WORK/bin" "$WORK/city" "$WORK/rig-wa" "$WORK/rig-ps" "$WORK/state"
sandbox_path_init "$WORK" jq timeout mkdir dirname cat date grep sed mv rm wc tr head awk basename ls sort || exit 2

# bd falso: inprog.json / inflight.json por store
cat > "$WORK/bin/bd" <<'EOF'
#!/usr/bin/env bash
store=""; if [ "${1:-}" = "-C" ]; then store="$2"; shift 2; fi
case "$*" in
  *"list --json --status in_progress"*) if [ -f "$store/inprog.json" ]; then cat "$store/inprog.json"; else echo '[]'; fi ;;
  *"list --json -l story:in-flight"*)   if [ -f "$store/inflight.json" ]; then cat "$store/inflight.json"; else echo '[]'; fi ;;
esac
exit 0
EOF
# gc falso: `session list --json` devolve o roster do teste; $WORK/gc.fail → falha
cat > "$WORK/bin/gc" <<'EOF'
#!/usr/bin/env bash
W="${SELFTEST_WORK:?}"
[ -f "$W/gc.fail" ] && { echo "boom" >&2; exit 1; }
case "$*" in
  *"session list --json"*) cat "$W/roster.json" ;;
  *) echo '{}' ;;
esac
exit 0
EOF
chmod +x "$WORK/bin/bd" "$WORK/bin/gc"

reset() { rm -f "$WORK"/gc.fail "$WORK"/roster.json "$WORK"/*/inprog.json "$WORK"/*/inflight.json; rm -rf "$WORK/state" "$WORK/city/agents"; mkdir -p "$WORK/state"; }
# roster '<template>:<estado>:<n>' ... → o `gc session list --json` desta cidade de mentira
roster() { local s="" t st n spec; for spec in "$@"; do IFS=: read -r t st n <<<"$spec"; s="$s $(jq -cn --arg t "$t" --arg st "$st" --argjson n "$n" '[range($n) | {template:$t, state:$st}]')"; done
  printf '%s' "$s" | jq -cs '{sessions: (add // [])}' > "$WORK/roster.json"; }
raro_bead() { jq -cn --arg id "$1" --arg a "$2" --arg r "$3" '{id:$id, status:"in_progress", labels:["raro-de:ga-src","story:approved"], assignee:$a, metadata:(if $r == "" then {} else {"gc.routed_to":$r} end)}'; }
put() { printf '%s\n' "$3" > "$WORK/$1/$2.json"; }

# run '<código>' — roda o código num filho, depois das definições. As variáveis da varredura (vagas livres, candidatas) entram no código de cada caso.
run() {
  (
    set -uo pipefail
    PATH="$SANDBOX_PATH"; SELFTEST_WORK="$WORK"; export SELFTEST_WORK
    log()  { :; }
    warn() { :; }
    GC_CITY="$WORK/city"; DRY_RUN=0
    PILOT_RARO_STATE_DIR="$WORK/state"; export PILOT_RARO_STATE_DIR
    unset PILOT_RARO_CAP PILOT_RARO_CAP_DIV PILOT_TEST_RARO_IN_FLIGHT_COUNT PILOT_RARO_IDLE_RELAX SMALL_SLOTS BIG_SLOTS SMALL_CANDIDATES BIG_CANDIDATES IN_FLIGHT_QUERY_OK _PILOT_NODE_ONLY
    PILOT_WA_WORKER_MAX=10; PILOT_PS_WORKER_MAX=2
    PILOT_SESSION_ROSTER_TTL_SECS=0
    _TOPUP_RIG_PATHS="$WORK/rig-wa
$WORK/rig-ps"
    _TOPUP_RIG_PATHS_JSON='{"rigs":[]}'
    eval "$INIT"; _PRARO_T0=1
    eval "$FUNCS"
    _pilot_priority_pool_bound_pre() { return 1; }
    eval "$1"
  ) 2>&1 | tail -1
}
RARO='{"id":"ga-cand","labels":["raro-de:ga-src","story:approved"],"metadata":{"gc.routed_to":"wa-worker"}}'
FEAT='{"id":"ga-feat","issue_type":"feature","labels":["story:approved"],"metadata":{"gc.routed_to":"wa-worker"}}'
ASK='_pilot_raro_cap_full_for "$JS" wa-worker; echo "rc=$? kind=${_PRARO_KIND:-} n=${_PRARO_N:-} teto=${_PRARO_TETO:-}"'
NIGHT='SMALL_SLOTS=10; BIG_SLOTS=1; SMALL_CANDIDATES="[$RARO]"; BIG_CANDIDATES="[]"; '

IDLE='_pilot_raro_idle_free; echo "rc=$? free=${_PRARO_FREE:-} why=[${_PRARO_IDLE_UNREAD:-}]"'
IDLEW='_pilot_raro_idle_free "$LST"; echo "rc=$? free=${_PRARO_FREE:-} why=[${_PRARO_IDLE_UNREAD:-}]"'
ASKW='_pilot_raro_cap_full_for "$JS" wa-worker; echo "rc=$? kind=${_PRARO_KIND:-} teto=${_PRARO_TETO:-} why=[${_PRARO_WHY:-}]"'
two_in_flight() { put rig-wa inprog "[$(raro_bead ga-run1 wa-worker-1 wa-worker),$(raro_bead ga-run2 wa-worker-2 wa-worker)]"; }
OKSLOTS='SMALL_SLOTS=10; BIG_SLOTS=1; SMALL_CANDIDATES="[]"; BIG_CANDIDATES="[]"; '

echo "── (U1) _pilot_raro_idle_free separa os três estados: afrouxa (0) · feature esperando (1) · NÃO AVALIADO (2, com a razão)"; CELL=U1
reset
r=$(RARO="$RARO" run "$OKSLOTS $IDLE")
case "$r" in "rc=0 free=11 "*) ok "sem feature, vagas lidas: afrouxa (0), vagas livres 11 — $r" ;; *) bad "devia afrouxar (rc 0, free=11): $r" ;; esac
r=$(FEAT="$FEAT" run 'SMALL_SLOTS=10; BIG_SLOTS=1; SMALL_CANDIDATES="[$FEAT]"; BIG_CANDIDATES="[]"; '"$IDLE")
case "$r" in "rc=1 free= why=[]") ok "feature esperando: rc 1 e SEM razão de não-avaliado — $r" ;; *) bad "feature esperando é rc 1 sem razão (o normal, não é falha de leitura): $r" ;; esac
r=$(run 'SMALL_SLOTS=x; BIG_SLOTS=1; SMALL_CANDIDATES="[]"; BIG_CANDIDATES="[]"; '"$IDLE")
case "$r" in "rc=2 free= why=["?*"]") ok "SMALL_SLOTS que não é número: rc 2 (não avaliado) com razão — $r" ;; *) bad "vagas ilegíveis é rc 2 com razão (relax nao avaliado), não o rc 1 de «feature esperando»: $r" ;; esac
r=$(run 'SMALL_SLOTS=10; BIG_SLOTS=1; SMALL_CANDIDATES="{"; BIG_CANDIDATES="[]"; '"$IDLE")
case "$r" in "rc=2 free= why=["?*"]") ok "candidatas que o jq não lê: rc 2 com razão — $r" ;; *) bad "candidatas ilegíveis é rc 2 com razão (relax nao avaliado): $r" ;; esac
r=$(LST='{"a":1}' run "$OKSLOTS $IDLEW")
case "$r" in "rc=2 free= why=["?*"]") ok "lista que não é array: rc 2 com razão — $r" ;; *) bad "lista que não é array é rc 2 com razão (relax nao avaliado): $r" ;; esac
r=$(run 'SMALL_SLOTS=10; BIG_SLOTS=1; '"$IDLE")
case "$r" in "rc=2 free= why=["?*"]") ok "candidatas ausentes (nem SMALL_ nem BIG_CANDIDATES): rc 2 com razão — $r" ;; *) bad "candidatas ausentes é rc 2 com razão (relax nao avaliado): $r" ;; esac
r=$(run 'IN_FLIGHT_QUERY_OK=0; '"$OKSLOTS $IDLE")
case "$r" in "rc=2 free= why=["?*"]") ok "contagem de story:in-flight que falhou (IN_FLIGHT_QUERY_OK=0): vagas não medidas, rc 2 — $r" ;; *) bad "com IN_FLIGHT_QUERY_OK=0 as vagas lidas não são vagas livres medidas: rc 2 (relax nao avaliado), não rc 0: $r" ;; esac
r=$(run '_PILOT_NODE_ONLY=1; '"$OKSLOTS $IDLE")
case "$r" in "rc=2 free= why=["?*"]") ok "passada só-nó (SMALL_/BIG_SLOTS são orçamento de sonda): rc 2 — $r" ;; *) bad "na passada só-nó as vagas não são vagas livres medidas: rc 2 (relax nao avaliado), não rc 0: $r" ;; esac
r=$(run 'PILOT_RARO_IDLE_RELAX=off; '"$OKSLOTS $IDLE")
case "$r" in "rc=1 free= why=[]") ok "botão off: rc 1 (escolha, não falha de leitura), sem razão — $r" ;; *) bad "botão off é rc 1 sem razão de não-avaliado: $r" ;; esac

echo "── (U2) o MOTIVO do hold diz «relax nao avaliado» só quando não deu para avaliar"; CELL=U2
reset; roster wa-worker:active:1 gastown.dog:active:1; two_in_flight
r=$(JS="$RARO" RARO="$RARO" run 'SMALL_SLOTS=x; BIG_SLOTS=1; SMALL_CANDIDATES="[]"; BIG_CANDIDATES="[]"; '"$ASKW")
case "$r" in "rc=0 kind=full teto=1 why=["*"relax nao avaliado"*) ok "vagas ilegíveis: segura em ativas/4 E o motivo diz «relax nao avaliado» — $r" ;; *) bad "o hold por vagas ilegíveis tem de dizer «relax nao avaliado» (hoje lê igual ao hold por feature esperando): $r" ;; esac
r=$(JS="$RARO" RARO="$RARO" FEAT="$FEAT" run 'SMALL_SLOTS=10; BIG_SLOTS=1; SMALL_CANDIDATES="[$FEAT,$RARO]"; BIG_CANDIDATES="[]"; '"$ASKW")
case "$r" in *"nao avaliado"*) bad "feature esperando é o desenho, não uma falha: o motivo NÃO pode dizer «nao avaliado»: $r" ;; "rc=0 kind=full teto=1 why=["*) ok "feature esperando: segura em ativas/4 sem «nao avaliado» — $r" ;; *) bad "feature esperando devia segurar (teto 1): $r" ;; esac
r=$(JS="$RARO" RARO="$RARO" run "PILOT_RARO_IDLE_RELAX=off; $NIGHT $ASKW")
case "$r" in *"nao avaliado"*) bad "botão off é escolha: o motivo NÃO pode dizer «nao avaliado»: $r" ;; "rc=0 kind=full teto=1 why=["*) ok "botão off: segura em ativas/4 sem «nao avaliado» — $r" ;; *) bad "botão off devia segurar (teto 1): $r" ;; esac

echo "── (U3) vagas NÃO medidas não entram no denominador do teto: ativas/4, e o motivo diz por quê"; CELL=U3
reset; roster wa-worker:active:1 gastown.dog:active:1; two_in_flight
r=$(JS="$RARO" RARO="$RARO" run "IN_FLIGHT_QUERY_OK=0; $NIGHT $ASKW")
case "$r" in "rc=0 kind=full teto=1 why=["*"relax nao avaliado"*) ok "IN_FLIGHT_QUERY_OK=0: teto 1 (ativas/4), segura, motivo com «relax nao avaliado» — $r" ;; *) bad "com a contagem de in-flight ilegível as vagas não somam (teto 1, segura, relax nao avaliado): $r" ;; esac
r=$(JS="$RARO" RARO="$RARO" run "_PILOT_NODE_ONLY=1; $NIGHT $ASKW")
case "$r" in "rc=0 kind=full teto=1 why=["*"relax nao avaliado"*) ok "passada só-nó: teto 1 (ativas/4), segura, motivo com «relax nao avaliado» — $r" ;; *) bad "na passada só-nó as vagas não somam (teto 1, segura, relax nao avaliado): $r" ;; esac

echo "── (U4) controle: o afrouxamento que funciona continua funcionando e não diz «nao avaliado»"; CELL=U4
reset; roster wa-worker:active:1 gastown.dog:active:1
put rig-wa inprog "[$(raro_bead ga-run1 wa-worker-1 wa-worker),$(raro_bead ga-run2 wa-worker-2 wa-worker),$(raro_bead ga-run3 wa-worker-3 wa-worker)]"
r=$(JS="$RARO" RARO="$RARO" run "IN_FLIGHT_QUERY_OK=1; _PILOT_NODE_ONLY=0; $NIGHT $ASKW")
case "$r" in *"nao avaliado"*) bad "relax medido não pode dizer «nao avaliado»: $r" ;; "rc=0 kind=full teto=3 why=["*"vagas livres"*) ok "vagas medidas: teto 3, cheio com 3 em curso, motivo cita as vagas livres — $r" ;; *) bad "relax medido: teto 3 e motivo com «vagas livres»: $r" ;; esac

echo
echo "RESULT $FAIL falhas / $((PASS+FAIL)) casos"
[ "$FAIL" -eq 0 ]
