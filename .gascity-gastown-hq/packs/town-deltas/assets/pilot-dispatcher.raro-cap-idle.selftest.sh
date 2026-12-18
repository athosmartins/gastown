#!/usr/bin/env bash
# pilot-dispatcher.raro-cap-idle.selftest.sh — ga-ilj4rlj (BUG: o teto de conserto raro usa sessões ATIVAS/4 mesmo quando NÃO há feature na fila e as vagas estão livres)
#
# Medido pelo Mayor em 18/12 01:40–04:00: small_slots=10-11 livres, 1-2 builds em curso, 38 beads construíveis paradas — quase todas conserto raro — seguradas por «teto 1 (= max(1, N sessões ativas / 4))»:
# 728 linhas SEGURA em 1h40, com a Triagem vazia (nenhuma feature esperando). O teto de ativas/4 nasceu (ga-dnap4dj.3) para o raro não comer o trabalho das FEATURES (13/12: 45 features esperando × 31 raros);
# sem feature na fila ele só deixa a vaga ociosa. A ordem (feature antes de raro) continua sendo do work-order.sh e não muda.
#
# O QUE ESTE ARQUIVO PROVA (o contrato do conserto, escrito ANTES dele — só a porta que já existe, _pilot_raro_cap_full_for, mais _topup_exclude_raro_capped, e o que o Pilot lê do mundo:
# SMALL_SLOTS/BIG_SLOTS = vagas livres da varredura, SMALL_CANDIDATES/BIG_CANDIDATES = as candidatas das pistas):
#   (I1) o incidente: 2 sessões ativas, 11 vagas livres, NENHUMA feature nas candidatas, 2 raros em curso → o 3º cabe (teto = max(1, (2 ativas + 11 livres)/4) = 3);
#   (I2) a mesma conta COM uma feature nas candidatas → continua SEGURANDO (teto = ativas/4 = 1): a regra do 13/12 não afrouxa quando há feature esperando;
#   (I3) o teto folgado ainda é teto: 3 raros em curso, teto 3 → SEGURA (cheio);
#   (I4) vagas livres que não se leram (variável ausente ou não-número) → NÃO afrouxa (ativas/4), nunca assume vagas;
#   (I5) botão PILOT_RARO_IDLE_RELAX=off volta ao ativas/4 da ga-dnap4dj.3;
#   (I6) roster que não se leu → NÃO SEI: segura (kind=unread) mesmo com vagas livres;
#   (I7) o top-up (por onde os raros de pool realmente passam): lista só de raros + vagas livres → o raro SAI do filtro só se o teto cheio; lista com feature → o filtro segura o raro como antes.
# COMO RODA: as funções saem VERBATIM do dispatcher (awk) e rodam num shell filho; `bd` e `gc` são executáveis falsos num PATH sem os de verdade (selftest-sandbox-path.lib.sh).
# Variáveis: PILOT_DISPATCHER_PATH · IDLE_MUTANT=1 (para no 1º ✗: a bancada de mutantes)
set -uo pipefail
SELF_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
DISPATCHER="${PILOT_DISPATCHER_PATH:-$SELF_DIR/pilot-dispatcher.sh}"
PASS=0; FAIL=0
CELL=""
ok()  { PASS=$((PASS+1)); [ -n "${IDLE_MUTANT:-}" ] || echo "  ✓ $CELL $*"; }
bad() { FAIL=$((FAIL+1)); echo "  ✗ $CELL $*"; [ -z "${IDLE_MUTANT:-}" ] || { echo "RESULT $FAIL falhas / $((PASS+FAIL)) casos"; exit 1; }; }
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

WORK="$(mktemp -d "${TMPDIR:-/tmp}/pilot-raro-idle.XXXXXX")"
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
    unset PILOT_RARO_CAP PILOT_RARO_CAP_DIV PILOT_TEST_RARO_IN_FLIGHT_COUNT PILOT_RARO_IDLE_RELAX SMALL_SLOTS BIG_SLOTS SMALL_CANDIDATES BIG_CANDIDATES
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
two_in_flight() { put rig-wa inprog "[$(raro_bead ga-run1 wa-worker-1 wa-worker),$(raro_bead ga-run2 wa-worker-2 wa-worker)]"; }

echo "── (I1) o incidente: 2 ativas, 11 vagas livres, nenhuma feature na fila, 2 raros em curso → o 3º cabe"; CELL=I1
reset; roster wa-worker:active:1 gastown.dog:active:1 wa-worker:asleep:14 ps-worker:asleep:13; two_in_flight
r=$(JS="$RARO" RARO="$RARO" run "$NIGHT $ASK")
case "$r" in "rc=1 "*"teto=3") ok "sem feature esperando, vagas livres: CABE com teto 3 — $r" ;; *) bad "devia caber (teto = max(1, (2 ativas + 11 livres)/4) = 3; o Pilot segurou com teto ativas/4 = 1): $r" ;; esac

echo "── (I2) a mesma conta com uma FEATURE esperando: a regra do 13/12 não afrouxa"; CELL=I2
reset; roster wa-worker:active:1 gastown.dog:active:1 wa-worker:asleep:14; two_in_flight
r=$(JS="$RARO" RARO="$RARO" FEAT="$FEAT" run 'SMALL_SLOTS=10; BIG_SLOTS=1; SMALL_CANDIDATES="[$FEAT,$RARO]"; BIG_CANDIDATES="[]"; '"$ASK")
case "$r" in "rc=0 kind=full "*"teto=1") ok "feature na fila: SEGURA com teto ativas/4 = 1 — $r" ;; *) bad "com feature esperando o teto fica em ativas/4 (1) e segura: $r" ;; esac

echo "── (I3) o teto folgado ainda é teto: 3 raros em curso, teto 3 → segura"; CELL=I3
reset; roster wa-worker:active:1 gastown.dog:active:1
put rig-wa inprog "[$(raro_bead ga-run1 wa-worker-1 wa-worker),$(raro_bead ga-run2 wa-worker-2 wa-worker),$(raro_bead ga-run3 wa-worker-3 wa-worker)]"
r=$(JS="$RARO" RARO="$RARO" run "$NIGHT $ASK")
case "$r" in "rc=0 kind=full "*"teto=3") ok "3 em curso >= teto 3: SEGURA (cheio) — $r" ;; *) bad "3 raros em curso com teto 3 devia segurar (cheio, teto=3): $r" ;; esac

echo "── (I4) vagas livres que não se leram → não afrouxa"; CELL=I4
reset; roster wa-worker:active:1 gastown.dog:active:1; put rig-wa inprog "[$(raro_bead ga-run1 wa-worker-1 wa-worker)]"
r=$(JS="$RARO" RARO="$RARO" run 'SMALL_CANDIDATES="[]"; BIG_CANDIDATES="[]"; '"$ASK")
case "$r" in "rc=0 kind=full "*"teto=1") ok "SMALL_SLOTS/BIG_SLOTS ausentes: ativas/4 = 1, SEGURA — $r" ;; *) bad "sem as vagas livres lidas o teto não pode subir (teto 1): $r" ;; esac
r=$(JS="$RARO" RARO="$RARO" run 'SMALL_SLOTS=x; BIG_SLOTS=""; SMALL_CANDIDATES="[]"; BIG_CANDIDATES="[]"; '"$ASK")
case "$r" in "rc=0 kind=full "*"teto=1") ok "vagas que não são número: ativas/4 = 1, SEGURA — $r" ;; *) bad "vagas ilegíveis não afrouxam (teto 1): $r" ;; esac

echo "── (I5) o botão PILOT_RARO_IDLE_RELAX=off volta ao ativas/4"; CELL=I5
reset; roster wa-worker:active:1 gastown.dog:active:1; two_in_flight
r=$(JS="$RARO" RARO="$RARO" run "PILOT_RARO_IDLE_RELAX=off; $NIGHT $ASK")
case "$r" in "rc=0 kind=full "*"teto=1") ok "botão off: teto 1, SEGURA — $r" ;; *) bad "com o botão off o teto volta a ativas/4 (1): $r" ;; esac

echo "── (I6) roster que não se leu → NÃO SEI, segura, mesmo com vagas livres"; CELL=I6
reset; touch "$WORK/gc.fail"; two_in_flight
r=$(JS="$RARO" RARO="$RARO" run "$NIGHT $ASK")
case "$r" in "rc=0 kind=unread "*) ok "gc falhou: SEGURA (unread) — $r" ;; *) bad "roster ilegível segura como unread: $r" ;; esac

echo "── (I7) o top-up: o raro só sai do filtro se o teto estiver cheio, e a feature na lista mantém o teto de ativas/4"; CELL=I7
reset; roster wa-worker:active:1 gastown.dog:active:1; put rig-wa inprog "[$(raro_bead ga-run1 wa-worker-1 wa-worker),$(raro_bead ga-run2 wa-worker-2 wa-worker)]"
r=$(RARO="$RARO" run 'SMALL_SLOTS=10; BIG_SLOTS=1; SMALL_CANDIDATES="[]"; BIG_CANDIDATES="[]"; printf "%s" "[$RARO]" | _topup_exclude_raro_capped wa-worker | jq -c "[.[].id]"')
case "$r" in '["ga-cand"]') ok "lista só de raros, vagas livres: o raro FICA na lista (cabe) — $r" ;; *) bad "o raro devia ficar na lista do top-up (teto 3, 2 em curso): $r" ;; esac
r=$(RARO="$RARO" FEAT="$FEAT" run 'SMALL_SLOTS=10; BIG_SLOTS=1; SMALL_CANDIDATES="[]"; BIG_CANDIDATES="[]"; printf "%s" "[$FEAT,$RARO]" | _topup_exclude_raro_capped wa-worker | jq -c "[.[].id]"')
case "$r" in '["ga-feat"]') ok "lista com feature: o raro SAI (teto ativas/4 = 1, 2 em curso) — $r" ;; *) bad "com feature na lista do top-up o raro segue segurado (esperado [\"ga-feat\"]): $r" ;; esac

echo
echo "RESULT $FAIL falhas / $((PASS+FAIL)) casos"
[ "$FAIL" -eq 0 ]
