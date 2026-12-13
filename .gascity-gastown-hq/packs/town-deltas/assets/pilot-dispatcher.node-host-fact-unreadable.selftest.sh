#!/usr/bin/env bash
# pilot-dispatcher.node-host-fact-unreadable.selftest.sh — ga-kruo90e (RARO do gate em ga-l5rikzn: o fato do provider que EXISTE e não se lê)
#
# O defeito: `_pilot_node_host_state` lia o `lr/down.json` do provider com `cat … || _hs_d=""`. Um down.json que existe e não abre (sem permissão, pasta, link quebrado) valia como "nenhum 'fora' visto":
# com uma resposta recente no cache.json o estado saía "de pé" e `_pilot_node_first_dispatch` atribuía a bead ao alias do nó — o desfecho do 12/12 (ga-iup6ppx a um host fora), agora com o "fora" ESCONDIDO
# atrás de um arquivo que não se lê. O provider pode tratar o ilegível como "sem fato" porque, nesse caso, PERGUNTA ao host por ssh (`lr_down_read` devolve None = pergunte ao host); o Pilot não faz ssh, então
# para ele "existe e não abre" é "não sei", e "não sei" é local: nenhuma escrita. Mesma classe, no mesmo leitor: o `[ -e ]` do `lr/gen` é falso para um link quebrado, que passava por "sem lr/gen".
#
# Contents
#   O que prova · Como roda · Variáveis
#
# O QUE PROVA (o consumidor, `_pilot_node_first_dispatch`): com o fato do provider que existe e não se lê — down.json sem permissão de leitura (guardando um "fora" FRESCO), down.json que é uma pasta, down.json
#   que é um link quebrado, lr/gen que é um link quebrado — a bead FICA no mini sem uma única escrita (res=mini; nem `bd update`, nem sessão, nem aviso). Os CONTROLES já valiam antes e não podem mudar: sem
#   down.json a resposta recente leva ao nó · "fora" legível e fresco fica no mini · "fora" legível e velho não prende o host · link que RESOLVE para um down.json legível vale pelo conteúdo · down.json legível e
#   vazio é ignorado (é conteúdo, não leitura) · sem lr/gen e cache de geração vazia segue valendo.
# COMO RODA: como o pilot-dispatcher.node-host-down.selftest.sh (o teste travado da ga-l5rikzn): as funções do despacho são extraídas VERBATIM do dispatcher (awk) e rodam num shell filho sob o `set -euo pipefail`
#   dele, com `gc` e `bd` FALSOS num PATH sem os reais (selftest-sandbox-path.lib.sh) e os fatos do provider num diretório de estado de mentira. A célula do chmod 000 é pulada (e a saída diz) quando quem roda
#   lê arquivo sem permissão (root): D2 e D3 exercitam a mesma leitura que falha.
# Variáveis: PILOT_DISPATCHER_PATH
set -uo pipefail
SELF_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
DISPATCHER="${PILOT_DISPATCHER_PATH:-$SELF_DIR/pilot-dispatcher.sh}"
PASS=0; FAIL=0; BADIDS=""
ok()  { PASS=$((PASS+1)); echo "  ✓ $1 — $2"; }
bad() { FAIL=$((FAIL+1)); BADIDS="${BADIDS:+$BADIDS,}$1"; echo "  ✗ $1 — $2"; }
[ -f "$DISPATCHER" ] || { echo "FATAL: dispatcher not found at $DISPATCHER" >&2; exit 2; }
. "$SELF_DIR/selftest-sandbox-path.lib.sh" || { echo "FATAL: cannot source $SELF_DIR/selftest-sandbox-path.lib.sh" >&2; exit 2; }

fn_src() { awk -v n="$1" '$0 ~ "^"n"\\(\\) *\\{"{f=1} f{print} f&&/^}$/{exit}' "$DISPATCHER"; }
FUNCS=""
for f in gc_json_or_unknown _pilot_slow_spawn_budget_spent _pilot_note_spawn_timing _pilot_node_pick_alias _pilot_node_first_rollback _pilot_node_first_dispatch _pilot_node_host_state; do
  src="$(fn_src "$f")"
  [ -n "$src" ] || { echo "FATAL: $f() not found in $DISPATCHER" >&2; exit 2; }
  FUNCS="$FUNCS
$src"
done

WORK="$(mktemp -d "${TMPDIR:-/tmp}/pilot-nodehostfact-selftest.XXXXXX")"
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
reset() { chmod -R u+rwX "$STATE" 2>/dev/null; rm -rf "$STATE"; rm -f "$WORK"/sessions.json "$WORK"/bead.assignee "$WORK"/bead.status "$CALLS" "$LINES"; echo open > "$WORK/bead.status"; echo '{"sessions":[]}' > "$WORK/sessions.json"; : > "$CALLS"; }
assignee() { cat "$WORK/bead.assignee" 2>/dev/null; }
bstatus() { cat "$WORK/bead.status" 2>/dev/null; }
writes() { grep -v 'session list' "$CALLS" | grep -vc '^bd .* show ' || true; }   # chamadas que MUDAM algo (nem lista de sessões nem leitura da bead)
now_minus() { jq -n --argjson a "$1" 'now - $a'; }                                  # carimbo de há $1 s (negativo = do futuro)
# fatos do provider, no formato do gc-session-ssh (lr/gen, cache.json, lr_down_write); o 3º argumento "" vale: geração vazia
lr()       { echo "$STATE/$1/lr"; }
put_gen()  { mkdir -p "$(lr "$1")"; printf '%s' "${2-$GEN}" > "$(lr "$1")/gen"; }
put_up()   { put_gen "$1" "${3-$GEN}"; jq -n --arg g "${3-$GEN}" --argjson t "$(now_minus "${2:-2}")" '{gen:$g, ts:$t, live:[]}' > "$(lr "$1")/cache.json"; }
put_down() { mkdir -p "$(lr "$1")"; jq -n --arg g "${3-$GEN}" --argjson t "$(now_minus "${2:-2}")" '{gen:$g, ts:$t, msg:"ssh: connect to host port 22: Operation timed out"}' > "$(lr "$1")/down.json"; }

# run_nd — uma chamada de _pilot_node_first_dispatch num filho sob `set -euo pipefail`; imprime "res=<node|mini|stuck> alias=<..>".
run_nd() {
  (
    set -euo pipefail
    PATH="$SANDBOX_PATH"; SELFTEST_WORK="$WORK"; export SELFTEST_WORK
    log()  { echo "LOG $*" >> "$LINES"; }
    warn() { echo "WARN $*" >> "$LINES"; }
    GC_CITY="$WORK/city"; PILOT_SPAWN_TIMEOUT_SECS=20
    _PILOT_SLOW_SPAWN_SEEN=0
    export PILOT_NODE_SSH_STATE_DIR="$STATE"
    _PNF_HOST=""
    eval "$FUNCS"
    # BARE: a função devolve 0 sempre; um comando que aborta sob errexit derruba este filho e o teste vê a saída sem "res=".
    _pilot_node_first_dispatch "story-1" "$WORK/city" "Título da bead" 3
    echo "res=${_PNF_RESULT-?} alias=${_PNF_ALIAS-?}"
  ) 2>&1 | tail -1
}
# stays_local <id> <rótulo> — o resultado do despacho acabou de ser lido em $r: mini, sem alias, nenhuma escrita, bead intacta
stays_local() {
  local id="$1"; shift
  if [ "$r" = "res=mini alias=" ] && [ "$(writes)" = 0 ] && [ -z "$(assignee)" ] && [ "$(bstatus)" = open ]; then ok "$id" "$* → pool local, nada escrito (bead sem dono e aberta)"
  else bad "$id" "$*: esperava res=mini sem escrita, deu '$r' writes=$(writes) assignee='$(assignee)' status=$(bstatus)"; fi
}
# goes_node <id> <rótulo> <alias esperado>
goes_node() {
  local id="$1" label="$2" want="$3"
  if [ "$r" = "res=node alias=$want" ] && [ "$(assignee)" = "$want" ] && [ "$(bstatus)" = in_progress ]; then ok "$id" "$label → nó ($want)"
  else bad "$id" "$label: esperava res=node alias=$want, deu '$r' assignee='$(assignee)' status=$(bstatus)"; fi
}

echo "── o fato que EXISTE e não se lê: não sei, e não sei é local (nada escrito)"
reset; put_up hetzner 2; put_down hetzner 2; chmod 000 "$(lr hetzner)/down.json"
if cat "$(lr hetzner)/down.json" >/dev/null 2>&1; then
  echo "  ~ D1 pulado: quem roda lê arquivo sem permissão (root); D2 e D3 exercitam a mesma leitura que falha"
else
  r=$(run_nd); stays_local D1 "down.json com um 'fora' FRESCO dentro e sem permissão de leitura, resposta recente"
fi
reset; put_up hetzner 2; mkdir "$(lr hetzner)/down.json"; r=$(run_nd); stays_local D2 "down.json é uma pasta, resposta recente"
reset; put_up hetzner 2; ln -s "$WORK/nao-existe" "$(lr hetzner)/down.json"; r=$(run_nd); stays_local D3 "down.json é um link quebrado, resposta recente"
reset; put_up hetzner 2 ""; rm -f "$(lr hetzner)/gen"; ln -s "$WORK/nao-existe" "$(lr hetzner)/gen"; r=$(run_nd); stays_local D4 "lr/gen é um link quebrado (cache de geração vazia), resposta recente"

echo "── controles: o que já valia antes e o conserto não pode mexer"
reset; put_up hetzner 2; r=$(run_nd); goes_node K1 "sem down.json, resposta de 2 s" dog-remote-1
reset; put_up hetzner 2; put_down hetzner 2; r=$(run_nd); stays_local K2 "down.json legível e fresco: o 'fora' ganha"
reset; put_up hetzner 2; put_down hetzner 45; r=$(run_nd); goes_node K3 "down.json legível e velho (45 s): o host respondeu depois" dog-remote-1
reset; put_up hetzner 2; put_down hetzner 45; mv "$(lr hetzner)/down.json" "$WORK/down.alvo"; ln -s "$WORK/down.alvo" "$(lr hetzner)/down.json"; r=$(run_nd); goes_node K4 "down.json é um link que RESOLVE para um 'fora' legível e velho: vale pelo conteúdo" dog-remote-1
reset; put_up hetzner 2; : > "$(lr hetzner)/down.json"; r=$(run_nd); goes_node K5 "down.json legível e vazio (conteúdo, não leitura): ignorado" dog-remote-1
reset; put_up hetzner 2 ""; rm -f "$(lr hetzner)/gen"; r=$(run_nd); goes_node K6 "sem lr/gen e cache de geração vazia: vale, como no provider" dog-remote-1

echo "── $PASS ok, $FAIL falhas"
echo "RESULTADO falhas=$FAIL de $((PASS+FAIL)): ${BADIDS:-nenhuma}"
[ "$FAIL" = 0 ]
