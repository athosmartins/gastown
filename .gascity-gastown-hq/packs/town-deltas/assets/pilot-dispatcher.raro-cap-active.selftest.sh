#!/usr/bin/env bash
# pilot-dispatcher.raro-cap-active.selftest.sh — ga-dnap4dj.3 (BUG: o teto de conserto raro contava vagas TEÓRICAS, não as sessões que estão trabalhando)
#
# Regra do Athos (11/12, ga-dnap4dj): conserto de achado raro (rótulo raro-de:*) usa no máximo 1 de cada 4 vagas de worker. O Pilot aplicava max(1, vagas/4) com vagas = o TETO CONFIGURADO
# dos pools (mini 10 + nó 15 = 25 → teto 6), mas só ~4 sessões trabalhavam de fato: 6 raros em curso eram a maior parte do trabalho real. Medido em 13/12: 23 raros fechados × 17 features, com 45
# features aprovadas esperando. Além disso a conta era por pool: o raro do dog (HQ) nunca entrava na conta do wa-worker.
#
# O QUE ESTE ARQUIVO PROVA (o contrato do conserto, escrito ANTES dele — sem nome de função nova: só a porta que já existe, _pilot_raro_cap_full_for, e o que o Pilot lê do mundo):
#   (R1) 25 vagas configuradas, 4 sessões ATIVAS (e 14 dormindo, como no roster real), 1 raro em curso → o 2º raro é SEGURADO (teto = max(1, 4/4) = 1), não solto (teto 6);
#   (R2) o teto sobe com as sessões ativas: 8 ativas, 1 raro em curso → cabe (teto 2);
#   (R3) piso 1: 3 ativas e nenhum raro em curso → cabe;
#   (R4) a conta é de TODOS os workers: o raro em curso do dog (HQ) conta contra o raro do wa-worker (4 ativas somando dog + wa-worker, 1 raro → segura);
#   (R5) a sessão do NÓ conta como ativa (wa-worker-remote-mini16) e a faixa Kimi não: 3 do mini + 5 do nó = 8 ativas → teto 2 → cabe; a kimi ativa não sobe o teto;
#   (R6) roster que não se leu (gc falha) → NÃO SEI: segura (kind=unread), nunca solta e nunca "0 sessões".
#   (R7-R9, ga-u69jmnr: a cobertura que o veredito do gate ga-5qsdmht deu por perdida quando a seção (B) do raro-cap-node saiu) · (R7) pasta do nó que não se lê (elo quebrado, agent.toml que é pasta) →
#   NÃO SEI, segura, nunca «só o mini»; pasta -remote sem agent.toml não é pool do nó e não segura · (R8) 0 sessões ativas é leitura VÁLIDA: teto 1 (nunca «não sei») · (R9) o cache da varredura (active.n):
#   a mesma varredura não relê o gc; chave de OUTRA varredura não vale.
#   (R10, ga-u69jmnr) o código morto do teto antigo saiu: _pilot_raro_pool_max, _pilot_raro_dog_max_from_city, _pilot_raro_node_slots e o botão PILOT_DOG_POOL_MAX não existem mais no dispatcher (reprova no
#   dispatcher de antes da remoção, onde as três funções ainda estão).
# COMO RODA: as funções saem VERBATIM do dispatcher (awk) e rodam num shell filho; `bd` e `gc` são executáveis falsos num PATH sem os de verdade (selftest-sandbox-path.lib.sh).
# Variáveis: PILOT_DISPATCHER_PATH · ACT_MUTANT=1 (para no 1º ✗: a bancada de mutantes, pilot-dispatcher.raro-cap-active.mutants.selftest.sh)
set -uo pipefail
SELF_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
DISPATCHER="${PILOT_DISPATCHER_PATH:-$SELF_DIR/pilot-dispatcher.sh}"
PASS=0; FAIL=0
CELL=""
ok()  { PASS=$((PASS+1)); [ -n "${ACT_MUTANT:-}" ] || echo "  ✓ $CELL $*"; }
bad() { FAIL=$((FAIL+1)); echo "  ✗ $CELL $*"; [ -z "${ACT_MUTANT:-}" ] || { echo "RESULT $FAIL falhas / $((PASS+FAIL)) casos"; exit 1; }; }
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

WORK="$(mktemp -d "${TMPDIR:-/tmp}/pilot-raro-active.XXXXXX")"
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
# nó: as vagas configuradas que DEIXAM a conta teórica de 25 (o dado do incidente): o agent.toml de cada pool -remote
node_agent() { mkdir -p "$WORK/city/agents/$1"; printf 'name = "%s"\nmax_active_sessions = %s\n' "$1" "$2" > "$WORK/city/agents/$1/agent.toml"; }
raro_bead() { jq -cn --arg id "$1" --arg a "$2" --arg r "$3" '{id:$id, status:"in_progress", labels:["raro-de:ga-src","story:approved"], assignee:$a, metadata:(if $r == "" then {} else {"gc.routed_to":$r} end)}'; }
put() { printf '%s\n' "$3" > "$WORK/$1/$2.json"; }

# run '<código>' — roda o código num filho, depois das definições
run() {
  (
    set -uo pipefail
    PATH="$SANDBOX_PATH"; SELFTEST_WORK="$WORK"; export SELFTEST_WORK
    log()  { :; }
    warn() { :; }
    GC_CITY="$WORK/city"; DRY_RUN=0
    PILOT_RARO_STATE_DIR="$WORK/state"; export PILOT_RARO_STATE_DIR
    unset PILOT_RARO_CAP PILOT_RARO_CAP_DIV PILOT_TEST_RARO_IN_FLIGHT_COUNT
    # as vagas CONFIGURADAS do mini (o dado do incidente: mini 10 + nó 15 = 25)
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
CAND='{"id":"ga-cand","labels":["raro-de:ga-src","story:approved"],"metadata":{"gc.routed_to":"wa-worker"}}'
ASK='_pilot_raro_cap_full_for "$JS" wa-worker; echo "rc=$? kind=${_PRARO_KIND:-} n=${_PRARO_N:-} teto=${_PRARO_TETO:-}"'

echo "── (R1) o incidente: 25 vagas configuradas, 4 sessões ativas, 1 raro em curso → o 2º raro é segurado"; CELL=R1
reset; node_agent wa-worker-remote-mini16 15
roster wa-worker:active:3 gastown.dog:active:1 wa-worker:asleep:14 ps-worker:asleep:13
put rig-wa inprog "[$(raro_bead ga-run wa-worker-1 wa-worker)]"
r=$(JS="$CAND" run "$ASK")
case "$r" in "rc=0 kind=full "*) ok "4 ativas (14+13 dormindo não contam), 1 raro em curso: SEGURA (cheio) — $r" ;; *) bad "devia segurar (teto = max(1, 4 ativas/4) = 1; o Pilot usou as 25 vagas → teto 6): $r" ;; esac

echo "── (R2) o teto sobe com as sessões ativas"; CELL=R2
reset; node_agent wa-worker-remote-mini16 15
roster wa-worker:active:6 gastown.dog:active:2 wa-worker:asleep:14
put rig-wa inprog "[$(raro_bead ga-run wa-worker-1 wa-worker)]"
r=$(JS="$CAND" run "$ASK")
case "$r" in "rc=1 "*"teto=2") ok "8 ativas, 1 raro em curso: CABE (teto 2) — $r" ;; *) bad "8 ativas → teto 2, 1 em curso devia caber: $r" ;; esac

echo "── (R3) piso 1: com poucas sessões o raro ainda roda"; CELL=R3
reset; node_agent wa-worker-remote-mini16 15
roster wa-worker:active:2 gastown.dog:active:1
r=$(JS="$CAND" run "$ASK")
case "$r" in "rc=1 "*"teto=1") ok "3 ativas, nenhum raro em curso: CABE (piso 1) — $r" ;; *) bad "3 ativas e 0 raro devia caber com teto 1: $r" ;; esac

echo "── (R4) a conta soma todos os workers: o raro do dog (HQ) conta contra o raro do wa-worker"; CELL=R4
reset; node_agent wa-worker-remote-mini16 15
roster wa-worker:active:3 gastown.dog:active:1
put city inprog "[$(raro_bead ga-dogrun gastown.dog-1 gastown.dog)]"
r=$(JS="$CAND" run "$ASK")
case "$r" in "rc=0 kind=full "*) ok "4 ativas somando dog + wa-worker, 1 raro no dog: o raro do wa-worker é SEGURADO — $r" ;; *) bad "o raro em curso do dog devia contar (4 ativas → teto 1): $r" ;; esac

echo "── (R5) a sessão do nó conta como ativa; a faixa Kimi não"; CELL=R5
reset; node_agent wa-worker-remote-mini16 15
roster wa-worker:active:3 wa-worker-remote-mini16:active:5 kimi-worker-remote:active:6
put rig-wa inprog "[$(raro_bead ga-run wa-worker-1 wa-worker)]"
r=$(JS="$CAND" run "$ASK")
case "$r" in "rc=1 "*"teto=2") ok "3 do mini + 5 do nó = 8 ativas (6 da kimi fora): CABE com teto 2 — $r" ;; *) bad "sessões do nó devem contar (8 → teto 2) e as da kimi não (14 → teto 3): $r" ;; esac

echo "── (R6) roster que não se leu → NÃO SEI: segura, nunca solta"; CELL=R6
reset; node_agent wa-worker-remote-mini16 15
roster wa-worker:active:8; : > "$WORK/gc.fail"
r=$(JS="$CAND" run "$ASK")
case "$r" in "rc=0 kind=unread "*) ok "gc session list falhou: SEGURA como não-li (kind=unread) — $r" ;; *) bad "roster ilegível devia SEGURAR (kind=unread): $r" ;; esac

echo "── (R7) pasta do nó que não se lê → NÃO SEI: segura, nunca «só o mini»; pasta sem agent.toml não é pool do nó"; CELL=R7
ASKW='_pilot_raro_cap_full_for "$JS" wa-worker; echo "rc=$? kind=${_PRARO_KIND:-} teto=${_PRARO_TETO:-} why=[${_PRARO_WHY:-}]"'
reset; roster wa-worker:active:8; mkdir -p "$WORK/city/agents/dog-remote"; ln -s "$WORK/nao-existe/agent.toml" "$WORK/city/agents/dog-remote/agent.toml"
r=$(JS="$CAND" run "$ASKW")
case "$r" in "rc=0 kind=unread "*"agents/*-remote*"*) ok "agent.toml do nó é elo quebrado: SEGURA como não-li (e não conta «8 do mini → cabe») — $r" ;; *) bad "elo quebrado devia SEGURAR (kind=unread, motivo agents/*-remote*): $r" ;; esac
reset; roster wa-worker:active:8; mkdir -p "$WORK/city/agents/dog-remote/agent.toml"
r=$(JS="$CAND" run "$ASKW")
case "$r" in "rc=0 kind=unread "*"agents/*-remote*"*) ok "agent.toml do nó que existe e é pasta (não é arquivo legível): SEGURA como não-li — $r" ;; *) bad "agent.toml que é pasta devia SEGURAR (kind=unread): $r" ;; esac
reset; roster wa-worker:active:8; mkdir -p "$WORK/city/agents/dog-remote-mini16"
r=$(JS="$CAND" run "$ASKW")
case "$r" in "rc=1 "*"teto=2 "*) ok "pasta -remote SEM agent.toml não é pool do nó: pula, conta só o que há (8 ativas → teto 2, cabe) — $r" ;; *) bad "pasta sem agent.toml devia ser pulada (rc=1, teto 2), não segurar: $r" ;; esac

echo "── (R8) 0 sessões ativas é leitura válida → teto 1, nunca «não sei»"; CELL=R8
reset; roster wa-worker:asleep:5 gastown.dog:asleep:2
r=$(JS="$CAND" run "$ASK")
case "$r" in "rc=1 "*"teto=1") ok "0 ativas (7 dormindo) e nenhum raro em curso: CABE com teto 1 — $r" ;; *) bad "0 ativas é leitura válida (piso 1, cabe), não kind=unread: $r" ;; esac
reset; roster wa-worker:asleep:5 gastown.dog:asleep:2
put rig-wa inprog "[$(raro_bead ga-run wa-worker-1 wa-worker)]"
r=$(JS="$CAND" run "$ASK")
case "$r" in "rc=0 kind=full "*"teto=1") ok "0 ativas e 1 raro em curso: SEGURA como cheio (n 1 >= teto 1), não como não-li — $r" ;; *) bad "0 ativas + 1 raro devia dar kind=full teto=1: $r" ;; esac

echo "── (R9) o cache da varredura (active.n): a mesma varredura não relê o gc; a chave de OUTRA varredura não vale"; CELL=R9
reset; roster wa-worker:active:4
put rig-wa inprog "[$(raro_bead ga-run wa-worker-1 wa-worker)]"
r1=$(JS="$CAND" run "$ASK"); : > "$WORK/gc.fail"
r2=$(JS="$CAND" run "$ASK")
case "$r1" in "rc=0 kind=full "*) case "$r2" in "rc=0 kind=full "*"teto=1") ok "a 2ª pergunta da MESMA varredura usa o active.n (o gc já falha e ela não vira kind=unread) — $r2" ;; *) bad "a 2ª pergunta releu o gc em vez do cache da varredura: 1ª [$r1] 2ª [$r2]" ;; esac ;; *) bad "a 1ª pergunta devia segurar (4 ativas, 1 raro): $r1" ;; esac
reset; roster wa-worker:active:4; printf '999.1 50\n' > "$WORK/state/active.n"
r=$(JS="$CAND" run "$ASK")
case "$r" in "rc=1 "*"teto=1") ok "active.n de OUTRA varredura (chave 999.1, 50 ativas) é ignorado: relê o gc e dá 4 ativas → teto 1 — $r" ;; *) bad "o cache de outra varredura valeu (50 ativas → teto 12) ou a leitura quebrou: $r" ;; esac

echo "── (R10) o código morto do teto antigo saiu: as 3 funções das vagas configuradas e o botão PILOT_DOG_POOL_MAX não existem mais"; CELL=R10
# vazio (grep rc 1: nenhuma sobra) → saiu, passa; achou (rc 0) → reprova e mostra a linha; falhou/ilegível (rc 2) → reprova também, nunca «saiu»
left=$(grep -nE '^(_pilot_raro_pool_max|_pilot_raro_dog_max_from_city|_pilot_raro_node_slots)\(\)|PILOT_DOG_POOL_MAX' "$DISPATCHER" 2>&1); grc=$?
case "$grc" in
  1) ok "nenhuma das 3 funções nem PILOT_DOG_POOL_MAX sobrou no dispatcher" ;;
  0) bad "o código morto ainda está no dispatcher: $(printf '%s' "$left" | head -2 | cut -c1-120 | tr '\n' ' ')" ;;
  *) bad "não consegui ler o dispatcher para conferir a remoção (grep rc=$grc): $left" ;;
esac

echo "RESULT $FAIL falhas / $((PASS+FAIL)) casos"
[ "$FAIL" = 0 ]
