#!/usr/bin/env bash
# pilot-dispatcher.node-breaker-hook.selftest.sh — ga-h3027mt: o gancho que abre sessão no nó respeita o disjuntor, seja qual for o chamador
#
# Contents
#   O que prova · Como roda
#
# O QUE PROVA: _pilot_node_remote_open (o único ponto por onde o Hetzner, o PS, o MBP e o 16 abrem sessão e avisam) com o nó FECHADO — disjuntor aberto no arquivo, ou uma falha do nó já nesta varredura — não abre
#   sessão, não acorda, não avisa e não lê a lista de sessões; desfaz a escrita do apply (bead livre, aberta) e devolve 1 («desfeito e CONFIRMADO: segue no mini»). Fechado por decisão NÃO conta como falha nova do nó
#   (o arquivo não anda). Com o nó aberto (sem arquivo, ou PILOT_NODE_BREAKER=off) ele abre e avisa como sempre. Complementa pilot-dispatcher.node-breaker.selftest.sh (que prova a contagem e o dog do nó primeiro).
# COMO RODA: a função sai VERBATIM do dispatcher (awk) e roda num filho sob `set -euo pipefail`, com `gc` e `bd` FALSOS num PATH sem os reais (selftest-sandbox-path.lib.sh).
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
for f in gc_json_or_unknown _pilot_slow_spawn_budget_spent _pilot_note_spawn_timing _pilot_session_roster_drop _pilot_node_remote_rollback _pilot_node_remote_open; do
  src="$(fn_src "$f")"
  [ -n "$src" ] || { echo "FATAL: $f() not found in $DISPATCHER" >&2; exit 2; }
  FUNCS="$FUNCS
$src"
done
for f in _pilot_node_breaker_open _pilot_node_breaker_fail _pilot_node_breaker_ok; do   # só o conserto cria: ausentes → os casos reprovam pelo sintoma
  src="$(fn_src "$f")"
  [ -z "$src" ] || FUNCS="$FUNCS
$src"
done

WORK="$(mktemp -d "${TMPDIR:-/tmp}/pilot-nodebreakerhook-selftest.XXXXXX")"
trap 'chmod -R u+rwX "$WORK" 2>/dev/null; rm -rf "$WORK"' EXIT
mkdir -p "$WORK/bin" "$WORK/city/.gc"
cat > "$WORK/bin/gc" <<'EOF'
#!/bin/sh
W="${SELFTEST_WORK:?}"
echo "gc $*" >> "$W/calls.log"
[ "$1" = "--city" ] && [ "$3" = "session" ] || exit 99
rc() { if [ -f "$W/gc.$1.rc" ]; then cat "$W/gc.$1.rc"; else echo 0; fi; }
case "$4" in
  list) echo '{"sessions":[]}'; exit 0 ;;
  new) r=$(rc new); [ "$r" = 0 ] || exit "$r"; case " $* " in *" --json "*) echo '{"session_id":"s-fake1"}' ;; esac; exit 0 ;;
  wake|nudge|close) exit "$(rc "$4")" ;;
esac
exit 98
EOF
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
        --set-metadata|--unset-metadata) shift 2 ;;
        *) shift ;;
      esac
    done
    if [ "$have_ifa" = 1 ] && [ "$(cur)" != "$ifa" ]; then exit 13; fi
    if [ "$have_a" = 1 ]; then printf '%s' "$a_new" > "$W/bead.assignee"; if [ -n "$st" ]; then printf '%s' "$st" > "$W/bead.status"; fi; fi
    exit 0 ;;
  show) s=open; [ ! -f "$W/bead.status" ] || s=$(cat "$W/bead.status")
        printf '[{"id":"%s","assignee":"%s","status":"%s"}]\n' "$4" "$(cur)" "$s"; exit 0 ;;
esac
exit 0
EOF
chmod +x "$WORK/bin/gc" "$WORK/bin/bd"
sandbox_path_init "$WORK" jq date timeout mkdir dirname cat sleep mv rm grep head tail wc tr cut || exit 2

CALLS="$WORK/calls.log"; LINES="$WORK/lines.txt"; ST="$WORK/breaker.state"
reset() { rm -f "$WORK"/gc.*.rc "$WORK"/bead.assignee "$WORK"/bead.status "$ST"; : > "$CALLS"; : > "$LINES"; }
ncalls() { grep -c -- "$1" "$CALLS" 2>/dev/null || true; }
# open_hook <template> [pré-trecho] — o apply já escreveu (dono = alias, in_progress); roda o gancho e imprime "rc=<n>"
open_hook() {
  local tpl="$1" pre="${2:-:}"
  (
    set -euo pipefail
    PATH="$SANDBOX_PATH"; SELFTEST_WORK="$WORK"; export SELFTEST_WORK
    log()  { echo "LOG $*" >> "$LINES"; }
    warn() { echo "WARN $*" >> "$LINES"; }
    GC_CITY="$WORK/city"; PILOT_SPAWN_TIMEOUT_SECS=20; PILOT_NODE_BREAKER_FILE="$ST"; PILOT_NODE_BREAKER_FAILS=2; PILOT_NODE_BREAKER_OPEN_SECS=1800
    export PILOT_NODE_BREAKER_FILE PILOT_NODE_BREAKER_FAILS PILOT_NODE_BREAKER_OPEN_SECS
    _PILOT_SLOW_SPAWN_SEEN=0; _PSR_JSON=""; _PSR_AT=""; _PSR_FRESH=0; _PNB_SWEEP_FAILED=0
    eval "$FUNCS"
    eval "$pre"
    echo "wa-worker-remote-1" > "$WORK/bead.assignee"; echo in_progress > "$WORK/bead.status"
    rc=0; _pilot_node_remote_open "$tpl" wa-worker-remote-1 wa-1 "$WORK/city" "Título" pilot.wa_node_alias "" whatsapp_automation || rc=$?
    echo "rc=$rc"
  ) 2>&1 | tail -1
}
bead_state() { printf '%s|%s' "$(cat "$WORK/bead.assignee" 2>/dev/null)" "$(cat "$WORK/bead.status" 2>/dev/null)"; }

echo "── nó fechado: nenhuma sessão, nenhum aviso, escrita desfeita"
reset; printf '9999999999\t9\t9999999999\n' > "$ST"; before=$(cat "$ST")
r=$(open_hook wa-worker-remote)
[ "$r" = "rc=1" ] && ok "disjuntor aberto: o gancho devolve 1 (desfeito e confirmado — a bead segue no mini)" || bad "disjuntor aberto: o gancho devolveu '$r' (esperava rc=1)"
n_new=$(ncalls 'session new'); n_wk=$(ncalls 'session wake'); n_nd=$(ncalls 'session nudge'); n_ls=$(ncalls 'session list')
[ "$n_new" = 0 ] && [ "$n_wk" = 0 ] && [ "$n_nd" = 0 ] && ok "nenhum \`session new\`, \`wake\` nem \`nudge\` (era ~230 s por tentativa)" || bad "tocou no nó com o disjuntor aberto: new=$n_new wake=$n_wk nudge=$n_nd"
[ "$n_ls" = 0 ] && ok "nem lê a lista de sessões" || bad "leu a lista de sessões $n_ls vez(es) com o nó fechado"
[ "$(bead_state)" = "|open" ] && ok "a escrita do apply foi desfeita: bead sem dono e aberta" || bad "estado da bead depois do desfazer: '$(bead_state)' (esperava '|open')"
[ "$(cat "$ST")" = "$before" ] && ok "fechado por decisão não é falha nova do nó: o arquivo do disjuntor não anda" || bad "o arquivo do disjuntor mudou: '$(cat "$ST")' (era '$before')"
grep -q 'fechado' "$LINES" && ok "o log diz que o nó está fechado" || bad "o log não diz por quê: $(tr '\n' '|' < "$LINES" | cut -c1-200)"

echo "── uma falha do nó já nesta varredura fecha o gancho (sem arquivo)"
reset
r=$(open_hook wa-worker-remote '_PNB_SWEEP_FAILED=1')
n_new=$(ncalls 'session new')
[ "$r" = "rc=1" ] && [ "$n_new" = 0 ] && ok "varredura já marcada: devolve 1 e não abre sessão" || bad "varredura marcada deu '$r' com $n_new \`session new\`"

echo "── qualquer chamador: o PS, o MBP e o 16 passam pelo mesmo gancho"
for tpl in ps-worker-remote wa-worker-remote-mbp wa-worker-remote-mini16; do
  reset; printf '9999999999\t9\t9999999999\n' > "$ST"
  r=$(open_hook "$tpl"); n_new=$(ncalls 'session new')
  [ "$r" = "rc=1" ] && [ "$n_new" = 0 ] && ok "$tpl: fechado → rc=1, 0 sessões" || bad "$tpl com o disjuntor aberto deu '$r' com $n_new \`session new\`"
done

echo "── nó aberto (controle): o gancho abre e avisa como sempre"
reset
r=$(open_hook wa-worker-remote); n_new=$(ncalls 'session new'); n_nd=$(ncalls 'session nudge')
[ "$r" = "rc=0" ] && [ "$n_new" = 1 ] && [ "$n_nd" = 1 ] && ok "sem estado: rc=0, 1 sessão, 1 aviso" || bad "sem estado deu '$r' com new=$n_new nudge=$n_nd (esperava rc=0 e 1/1)"
reset; printf '9999999999\t9\t9999999999\n' > "$ST"
r=$(open_hook wa-worker-remote 'PILOT_NODE_BREAKER=off; export PILOT_NODE_BREAKER'); n_new=$(ncalls 'session new')
[ "$r" = "rc=0" ] && [ "$n_new" = 1 ] && ok "PILOT_NODE_BREAKER=off ignora o arquivo aberto (chave de volta ao de antes)" || bad "com PILOT_NODE_BREAKER=off deu '$r' com $n_new \`session new\`"

echo
echo "RESULT: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
