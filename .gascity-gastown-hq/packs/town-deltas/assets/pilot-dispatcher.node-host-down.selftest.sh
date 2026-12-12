#!/usr/bin/env bash
# pilot-dispatcher.node-host-down.selftest.sh — ga-l5rikzn (PILOT_NODE_FIRST=on: o nó fora não recebe a bead)
#
# O defeito (12/12): ga-iup6ppx (P0) foi despachada às 17:52Z ao alias dog-remote-2 com o nó Hetzner fora (ssh `Operation timed out`); a bead ficou 52 min sem dono que a pegasse até o
# inflight-reclaim-guard soltá-la às 18:44Z. O despacho ao nó (`_pilot_node_first_dispatch`) atribuía a bead ao alias SEM olhar se o host respondia.
# O conserto: antes de escrever qualquer coisa, o Pilot lê os FATOS do provider sobre o host — <estado>/<host>/lr/down.json ("o host não respondeu", vale 30 s) e lr/cache.json (a última resposta
# do host, a mesma janela) — e só um "de pé" PROVADO leva a bead ao nó. Três estados: de pé (resposta recente, nenhum "fora" visto depois) · fora (down.json válido e recente) · não sei (qualquer outra coisa:
# sem fato, fato velho, torto, de outra geração, do futuro, de outro host). "Fora" e "não sei" mandam a bead ao pool local (res=mini, NADA escrito); "não sei" NUNCA é "nó".
#
# Contents
#   O que prova · Como roda · Variáveis
#
# O QUE PROVA: com os fatos de um host de pé o dog vai ao nó (controle positivo: o teste não é "sempre mini") · com o down.json fresco, sem fato nenhum, com o fato velho, torto, de outra geração, com
#   carimbo do futuro ou só de OUTRO host, a bead fica no mini sem uma única escrita (nem `bd update`, nem sessão, nem aviso) · o "fora" ganha do "de pé" quando os dois são recentes · o down.json que já
#   venceu não prende o host que voltou a responder · um arquivo torto nunca inventa "fora" nem "de pé" · no 16 (_PNF_HOST=mini16) vale o fato do host mini16, não o do Hetzner · nome de host que não é nome
#   (../x) vira "não sei".
# COMO RODA: `_pilot_node_first_dispatch` e as funções de que depende são extraídas VERBATIM do dispatcher (awk) e rodam num shell filho sob o `set -euo pipefail` dele, com `gc` e `bd` FALSOS num PATH sem os
#   reais (selftest-sandbox-path.lib.sh) e os fatos do provider num diretório de estado de mentira. Nenhuma função nova é exigida na extração: o que se mede é o COMPORTAMENTO do despacho.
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
FUNCS=""
# as funções que o despacho já tinha; _pilot_node_host_state (o conserto) entra SE existir — o teste mede o comportamento, não a presença da função
for f in gc_json_or_unknown _pilot_slow_spawn_budget_spent _pilot_note_spawn_timing _pilot_node_pick_alias _pilot_node_first_rollback _pilot_node_first_dispatch _pilot_node_host_state; do
  src="$(fn_src "$f")"
  if [ -z "$src" ]; then
    [ "$f" = _pilot_node_host_state ] && continue
    echo "FATAL: $f() not found in $DISPATCHER" >&2; exit 2
  fi
  FUNCS="$FUNCS
$src"
done

WORK="$(mktemp -d "${TMPDIR:-/tmp}/pilot-nodehostdown-selftest.XXXXXX")"
trap 'chmod -R u+rwX "$WORK" 2>/dev/null; rm -rf "$WORK"' EXIT
mkdir -p "$WORK/bin" "$WORK/city"
STATE="$WORK/ssh-state"
# gc FALSO: `gc --city C session <sub> ...`. Registra a chamada; `list` imprime $WORK/sessions.json.
cat > "$WORK/bin/gc" <<'EOF'
#!/bin/sh
W="${SELFTEST_WORK:?}"
echo "gc $*" >> "$W/calls.log"
[ "$1" = "--city" ] && [ "$3" = "session" ] || exit 99
case "$4" in
  list) [ -f "$W/sessions.json" ] && cat "$W/sessions.json"; exit 0 ;;
  new|wake|nudge|close) exit 0 ;;
esac
exit 98
EOF
# bd FALSO: um repositório de UMA bead (assignee em $WORK/bead.assignee, status em $WORK/bead.status). Honra --if-assignee (exit 13 se o dono não é o esperado).
cat > "$WORK/bin/bd" <<'EOF'
#!/bin/sh
W="${SELFTEST_WORK:?}"
echo "bd $*" >> "$W/calls.log"
[ "$1" = "-C" ] || exit 99
cur() { if [ -f "$W/bead.assignee" ]; then cat "$W/bead.assignee"; fi; }
case "$3" in
  update)
    shift 4; have_a=0; a_new=""; st=""; have_ifa=0; ifa=""
    while [ $# -gt 0 ]; do
      case "$1" in
        --assignee) have_a=1; a_new="$2"; shift 2 ;;
        --status) st="$2"; shift 2 ;;
        --if-assignee) have_ifa=1; ifa="$2"; shift 2 ;;
        *) shift ;;
      esac
    done
    if [ "$have_ifa" = 1 ] && [ "$(cur)" != "$ifa" ]; then exit 13; fi
    if [ "$have_a" = 1 ]; then printf '%s' "$a_new" > "$W/bead.assignee"; [ -z "$st" ] || printf '%s' "$st" > "$W/bead.status"; fi
    exit 0 ;;
  show) s=open; [ ! -f "$W/bead.status" ] || s=$(cat "$W/bead.status")
        printf '[{"id":"%s","assignee":"%s","status":"%s"}]\n' "$4" "$(cur)" "$s"; exit 0 ;;
esac
exit 0
EOF
chmod +x "$WORK/bin/gc" "$WORK/bin/bd"
sandbox_path_init "$WORK" jq date timeout mkdir dirname cat sleep || exit 2

CALLS="$WORK/calls.log"; LINES="$WORK/lines.txt"
GEN="1234.5678.abcd"
reset() { rm -rf "$STATE"; rm -f "$WORK"/sessions.json "$WORK"/bead.assignee "$WORK"/bead.status "$CALLS" "$LINES"; echo open > "$WORK/bead.status"; echo '{"sessions":[]}' > "$WORK/sessions.json"; : > "$CALLS"; }
assignee() { cat "$WORK/bead.assignee" 2>/dev/null; }
bstatus() { cat "$WORK/bead.status" 2>/dev/null; }
writes() { grep -v 'session list' "$CALLS" | grep -vc '^bd .* show ' || true; }   # chamadas que MUDAM algo (nem lista de sessões nem leitura da bead)
now_minus() { jq -n --argjson a "$1" 'now - $a'; }                                  # carimbo de há $1 s (negativo = do futuro)
# fatos do provider, no formato do gc-session-ssh (lr_down_write / cache.json / lr/gen)
fact_gen()  { mkdir -p "$STATE/$1/lr"; printf '%s' "${2:-$GEN}" > "$STATE/$1/lr/gen"; }
fact_up()   { fact_gen "$1"; jq -n --arg g "${3:-$GEN}" --argjson t "$(now_minus "${2:-2}")" '{gen:$g, ts:$t, live:[]}' > "$STATE/$1/lr/cache.json"; }
fact_down() { fact_gen "$1"; jq -n --arg g "${3:-$GEN}" --argjson t "$(now_minus "${2:-2}")" '{gen:$g, ts:$t, msg:"ssh: connect to host port 22: Operation timed out"}' > "$STATE/$1/lr/down.json"; }

# run_nd — uma chamada de _pilot_node_first_dispatch num filho sob `set -euo pipefail`; imprime "res=<node|mini|stuck> alias=<..>".
# Env: ND_HOST (mini16 = o veredito do 16) · ND_STATE (diretório de estado; padrão $STATE; "@default" = não exporta a variável: vale o do GC_CITY) · ND_HETZNER_NAME (nome do host do Hetzner)
run_nd() {
  (
    set -euo pipefail
    PATH="$SANDBOX_PATH"; SELFTEST_WORK="$WORK"; export SELFTEST_WORK
    log()  { echo "LOG $*" >> "$LINES"; }
    warn() { echo "WARN $*" >> "$LINES"; }
    GC_CITY="$WORK/city"; PILOT_SPAWN_TIMEOUT_SECS=20
    _PILOT_SLOW_SPAWN_SEEN=0
    [ "${ND_STATE:-}" = "@default" ] || export PILOT_NODE_SSH_STATE_DIR="${ND_STATE:-$STATE}"
    [ -z "${ND_HETZNER_NAME:-}" ] || export PILOT_NODE_HOST_HETZNER="$ND_HETZNER_NAME"
    _PNF_HOST="${ND_HOST:-}"
    eval "$FUNCS"
    # BARE: a função devolve 0 sempre; um comando que aborta sob errexit derruba este filho e o teste vê a saída sem "res=".
    _pilot_node_first_dispatch "story-1" "$WORK/city" "Título da bead" 3
    echo "res=${_PNF_RESULT-?} alias=${_PNF_ALIAS-?}"
  ) 2>&1 | tail -1
}
# stays_local <rótulo> — o resultado do despacho acabou de ser lido em $r: mini, sem alias, nenhuma escrita, bead intacta
stays_local() {
  if [ "$r" = "res=mini alias=" ] && [ "$(writes)" = 0 ] && [ -z "$(assignee)" ] && [ "$(bstatus)" = open ]; then ok "$1 → pool local, nada escrito (bead sem dono e aberta)"
  else bad "$1: esperava res=mini sem escrita, deu '$r' writes=$(writes) assignee='$(assignee)' status=$(bstatus)"; fi
}
goes_node() {
  if [ "$r" = "res=node alias=$2" ] && [ "$(assignee)" = "$2" ] && [ "$(bstatus)" = in_progress ]; then ok "$1 → nó ($2)"
  else bad "$1: esperava res=node alias=$2, deu '$r' assignee='$(assignee)' status=$(bstatus)"; fi
}

echo "── o caso de 12/12: o host Hetzner fora (down.json fresco) NÃO recebe a bead"
reset; fact_down hetzner 3; r=$(run_nd); stays_local "down.json de 3 s, sem nenhuma resposta guardada"
reset; fact_down hetzner 28; r=$(run_nd); stays_local "down.json de 28 s (ainda dentro dos 30 s do provider)"
reset; fact_up hetzner 12; fact_down hetzner 3; r=$(run_nd); stays_local "a última resposta é de 12 s e o 'fora' é de 3 s (o host caiu DEPOIS de responder)"
reset; fact_up hetzner 1; fact_down hetzner 1; r=$(run_nd); stays_local "resposta e 'fora' do mesmo instante: o 'fora' ganha (na dúvida, não é nó)"

echo "── controle positivo: o host de pé recebe a bead (o teste não é 'sempre mini')"
reset; fact_up hetzner 2; r=$(run_nd); goes_node "resposta de 2 s, nenhum 'fora'" dog-remote-1
reset; fact_up hetzner 25; r=$(run_nd); goes_node "resposta de 25 s (dentro da janela de 30 s)" dog-remote-1
reset; fact_up hetzner 3; fact_down hetzner 40; r=$(run_nd); goes_node "o 'fora' de 40 s já venceu e o host respondeu depois: de pé" dog-remote-1
[ "$(writes)" -ge 3 ] && ok "de pé: atribuir + abrir a sessão + avisar acontecem (o conserto não tira o caminho feliz)" || bad "de pé: faltou escrita (writes=$(writes))"

echo "── 'não sei' é local, nunca nó"
reset; r=$(run_nd); stays_local "nenhum fato do provider (diretório de estado ausente)"
reset; mkdir -p "$STATE/hetzner/lr"; r=$(run_nd); stays_local "diretório do host sem fato nenhum"
reset; fact_up hetzner 40; r=$(run_nd); stays_local "a última resposta tem 40 s (velha: não prova que está de pé AGORA)"
reset; fact_down hetzner 40; r=$(run_nd); stays_local "só um 'fora' velho (40 s) e nenhuma resposta: não sei"
reset; fact_up hetzner 31; r=$(run_nd); stays_local "resposta de 31 s (logo depois da janela)"
reset; fact_up hetzner -100; r=$(run_nd); stays_local "carimbo da resposta no FUTURO (o relógio voltou): não prova nada"
reset; fact_up hetzner 2 "outra-geracao"; r=$(run_nd); stays_local "resposta de outra geração (houve start/stop depois: o guardado está morto)"
reset; fact_up hetzner 2; echo 'isto nao e json' > "$STATE/hetzner/lr/cache.json"; r=$(run_nd); stays_local "cache.json que não é JSON"
reset; fact_up hetzner 2; : > "$STATE/hetzner/lr/cache.json"; r=$(run_nd); stays_local "cache.json vazio"
reset; fact_up hetzner 2; echo '{"gen":"'$GEN'","ts":"agora","live":[]}' > "$STATE/hetzner/lr/cache.json"; r=$(run_nd); stays_local "ts da resposta que não é número"
reset; fact_up hetzner 2; echo '["x"]' > "$STATE/hetzner/lr/cache.json"; r=$(run_nd); stays_local "cache.json que não é objeto"
reset; fact_up hetzner 2; rm -f "$STATE/hetzner/lr/gen"; r=$(run_nd); stays_local "sem o arquivo de geração: não dá para saber se o guardado vale"
reset; fact_up hetzner 2; echo '{"gen":"'$GEN'","ts":'"$(now_minus 2)"'}' > "$STATE/hetzner/lr/cache.json"; r=$(run_nd); stays_local "cache.json sem a lista (live): resposta incompleta não é resposta"
reset; fact_up mbp 2; r=$(run_nd); stays_local "só o host mbp está de pé: o fato de OUTRO host não autoriza o Hetzner"
reset; fact_up hetzner 2; chmod 000 "$STATE/hetzner/lr/cache.json"; r=$(run_nd); chmod 600 "$STATE/hetzner/lr/cache.json"; stays_local "cache.json ilegível (sem permissão)"

echo "── um arquivo torto nunca inventa 'fora' nem 'de pé'"
reset; fact_up hetzner 2; echo 'lixo' > "$STATE/hetzner/lr/down.json"; r=$(run_nd); goes_node "down.json que não é JSON + resposta recente: sem prova de 'fora', vale a resposta" dog-remote-1
reset; fact_up hetzner 2; fact_down hetzner 2 "outra-geracao"; r=$(run_nd); goes_node "down.json de outra geração é ignorado (como o provider faz)" dog-remote-1
reset; fact_up hetzner 2; echo '{"gen":"'$GEN'","ts":'"$(now_minus 2)"',"msg":""}' > "$STATE/hetzner/lr/down.json"; r=$(run_nd); goes_node "down.json sem mensagem (forma errada) é ignorado" dog-remote-1
reset; fact_up hetzner 2; fact_down hetzner -100; r=$(run_nd); goes_node "down.json do futuro é ignorado (idade negativa não prova 'fora')" dog-remote-1
reset; fact_gen hetzner; echo 'lixo' > "$STATE/hetzner/lr/down.json"; r=$(run_nd); stays_local "down.json torto SEM resposta guardada: continua 'não sei'"

echo "── o 16 (_PNF_HOST=mini16) vale pelo fato do host mini16, não pelo do Hetzner"
reset; fact_up mini16 2; r=$(ND_HOST=mini16 run_nd); goes_node "16 de pé" dog-remote-mini16-1
reset; fact_up hetzner 2; fact_down mini16 2; r=$(ND_HOST=mini16 run_nd); stays_local "16 fora (o Hetzner de pé não o salva)"
reset; fact_up hetzner 2; r=$(ND_HOST=mini16 run_nd); stays_local "16 sem fato nenhum, Hetzner de pé: não sei do 16"
reset; fact_up mini16 2; fact_down hetzner 2; r=$(run_nd); stays_local "Hetzner fora (o 16 de pé não autoriza o dog-remote)"
reset; fact_up mini16 2; fact_up hetzner 2; fact_down hetzner 2; r=$(ND_HOST=mini16 run_nd); goes_node "o Hetzner fora não impede o 16 de pé" dog-remote-mini16-1

echo "── de onde vêm os fatos e o nome do host"
reset; r=$(ND_STATE=@default run_nd); stays_local "sem PILOT_NODE_SSH_STATE_DIR e sem fato em \$GC_CITY/.gc/runtime/session-ssh"
reset; mkdir -p "$WORK/city/.gc/runtime"; STATE_SAVE="$STATE"; STATE="$WORK/city/.gc/runtime/session-ssh"; fact_up hetzner 2; r=$(ND_STATE=@default run_nd); STATE="$STATE_SAVE"
goes_node "padrão: <cidade>/.gc/runtime/session-ssh/<host>/lr (sem variável nenhuma)" dog-remote-1
reset; STATE_SAVE="$STATE"; STATE="$WORK/city/.gc/runtime/session-ssh"; fact_down hetzner 2; r=$(ND_STATE=@default run_nd); STATE="$STATE_SAVE"; rm -rf "$WORK/city/.gc"
stays_local "padrão: o down.json do estado da cidade vale"
reset; fact_up meu-no 2; r=$(ND_HETZNER_NAME=meu-no run_nd); goes_node "PILOT_NODE_HOST_HETZNER troca o nome do host lido" dog-remote-1
reset; fact_up hetzner 2; r=$(ND_HETZNER_NAME=meu-no run_nd); stays_local "com o nome trocado, o fato do 'hetzner' deixa de valer"
reset; fact_up hetzner 2; mkdir -p "$STATE/x"; r=$(ND_HETZNER_NAME='../hetzner' run_nd); stays_local "nome de host com '..' (não é nome): não sei, nunca sai da pasta de estado"
reset; fact_up hetzner 2; r=$(ND_HETZNER_NAME='a/b' run_nd); stays_local "nome de host com '/' : não sei"

echo "── $PASS ok, $FAIL falhas"
[ "$FAIL" = 0 ]
