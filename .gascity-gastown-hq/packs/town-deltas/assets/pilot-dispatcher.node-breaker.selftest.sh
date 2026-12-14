#!/usr/bin/env bash
# pilot-dispatcher.node-breaker.selftest.sh — ga-h3027mt (P0): o Pilot despachava 0–1 bead por varredura com 11 vagas livres e 47 na fila
#
# Contents
#   O que prova · Como roda
#
# O QUE PROVA (o que o log de 14/12 00:25–01:41 mostrou, cada item com o número que o reproduz):
#   1. UMA tentativa lenta ao nó por varredura. Uma tentativa ao nó que estoura (aviso rc=124) custa ~230 s (sessão 150 + aviso 60 + fechar 20) e o orçamento «uma sessão lenta por varredura» não a
#      via (só `session new` era cronometrado). Resultado medido: o 16 e DEPOIS o Hetzner para a MESMA bead, e a bead seguinte tentava de novo — 17–27 min de varredura, 0 de 17 tentativas levadas.
#      Aqui: depois de UMA falha do nó nesta varredura, nem o Hetzner (nem o oráculo dele) nem a bead seguinte tocam o nó.
#   2. Um nó que leva 0 não é tentado a cada varredura: DISJUNTOR entre varreduras (PILOT_NODE_BREAKER_FAILS falhas seguidas abrem por PILOT_NODE_BREAKER_OPEN_SECS; depois deixa UMA tentativa
#      passar; sucesso zera). Estado ilegível NUNCA fecha o nó para sempre (a tentativa passa e a falha seguinte reescreve o arquivo).
#   3. O gancho da WA no nó (_pilot_node_remote_open) conta a falha do nó no MESMO disjuntor.
#   4. A lista de sessões do despacho lê pelo cache em voo único (gc-session-list-cached.sh, como os vigias, ga-7vhjr3m) em vez de um `gc session list` vivo de 30 s que a caixa carregada (35–79 s)
#      nunca cumpre: cache legível → a contagem lê; cache vencido/desconhecido → NÃO LIDA (nunca «zero sessões»); depois de o Pilot abrir uma sessão a leitura volta a ser VIVA (a sessão nova tem de aparecer).
# COMO RODA: as funções saem VERBATIM do dispatcher (awk) e rodam, cada «varredura» num processo filho novo sob `set -euo pipefail`, com `gc`, `bd` e o oráculo FALSOS num PATH sem os reais
#   (selftest-sandbox-path.lib.sh). As funções que só o conserto cria são extraídas se existirem; contra o dispatcher de antes o arquivo roda e reprova pelo SINTOMA (tentativas a mais, leitura não lida).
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
# as que JÁ existem antes do conserto: faltar uma é FATAL (o arquivo não testa um dispatcher que não tem o nó primeiro)
for f in gc_json_or_unknown _pilot_slow_spawn_budget_spent _pilot_note_spawn_timing _pilot_session_roster _pilot_session_roster_drop _pilot_node_pick_alias _pilot_node_first_rollback _pilot_node_host_state \
         _pilot_node_first_dispatch _pilot_node_first_hetzner_retry _pilot_node_remote_rollback _pilot_node_remote_open; do
  src="$(fn_src "$f")"
  [ -n "$src" ] || { echo "FATAL: $f() not found in $DISPATCHER" >&2; exit 2; }
  FUNCS="$FUNCS
$src"
done
# as que só o conserto cria: ausentes → ficam de fora e os casos reprovam pelo sintoma
for f in _pilot_node_breaker_open _pilot_node_breaker_fail _pilot_node_breaker_ok _pilot_session_list_uses_cache _pilot_session_list_budget_left _pilot_session_list_budget_add _pilot_session_list_json; do
  src="$(fn_src "$f")"
  [ -z "$src" ] || FUNCS="$FUNCS
$src"
done

WORK="$(mktemp -d "${TMPDIR:-/tmp}/pilot-nodebreaker-selftest.XXXXXX")"
trap 'chmod -R u+rwX "$WORK" 2>/dev/null; rm -rf "$WORK"' EXIT
mkdir -p "$WORK/bin" "$WORK/city/scripts" "$WORK/city/.gc"
# gc FALSO: `gc --city C session <sub> ...`. rc de cada subcomando em $WORK/gc.<sub>.rc (padrão 0); `list` imprime $WORK/sessions.json; `new --json` imprime um session_id.
cat > "$WORK/bin/gc" <<'EOF'
#!/bin/sh
W="${SELFTEST_WORK:?}"
echo "gc $*" >> "$W/calls.log"
[ "$1" = "--city" ] && [ "$3" = "session" ] || exit 99
rc() { if [ -f "$W/gc.$1.rc" ]; then cat "$W/gc.$1.rc"; else echo 0; fi; }
case "$4" in
  list) r=$(rc list); [ "$r" = 0 ] || exit "$r"; if [ -f "$W/sessions.json" ]; then cat "$W/sessions.json"; else echo '{"sessions":[]}'; fi; exit 0 ;;
  new) r=$(rc new); [ "$r" = 0 ] || exit "$r"; case " $* " in *" --json "*) echo '{"session_id":"s-fake1"}' ;; esac; exit 0 ;;
  wake|nudge|close) exit "$(rc "$4")" ;;
esac
exit 98
EOF
# bd FALSO: um repositório de UMA bead (assignee/status em arquivo). Honra --if-assignee (exit 13 se o dono não é o esperado).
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
# oráculo de capacidade FALSO (o do Hetzner): registra a chamada e diz «node, effective 3»
cat > "$WORK/oracle.py" <<'EOF'
import os, sys
open(os.path.join(os.environ["SELFTEST_WORK"], "calls.log"), "a").write("oracle " + " ".join(sys.argv[1:]) + "\n")
print('{"verdict":"node","effective":3}')
EOF
# o shim do cache em voo único, FALSO: registra a chamada; imprime $WORK/shim.json e sai com $WORK/shim.rc (padrão 0)
cat > "$WORK/city/scripts/gc-session-list-cached.sh" <<'EOF'
#!/bin/sh
W="${SELFTEST_WORK:?}"
echo "shim ttl=${GC_SESSION_CACHE_TTL:-} maxage=${GC_SESSION_CACHE_MAX_AGE:-}" >> "$W/calls.log"
r=0; [ ! -f "$W/shim.rc" ] || r=$(cat "$W/shim.rc")
[ "$r" = 0 ] || exit "$r"
if [ -f "$W/shim.json" ]; then cat "$W/shim.json"; else echo '{"sessions":[]}'; fi
EOF
chmod +x "$WORK/bin/gc" "$WORK/bin/bd" "$WORK/city/scripts/gc-session-list-cached.sh"
sandbox_path_init "$WORK" jq date timeout mkdir dirname cat sleep python3 mv rm grep head tail wc tr cut || exit 2

CALLS="$WORK/calls.log"; LINES="$WORK/lines.txt"
host_up() { local h; for h in hetzner mini16; do mkdir -p "$WORK/ssh-state/$h/lr"; printf 'g' > "$WORK/ssh-state/$h/lr/gen"; jq -n --argjson t "$(jq -n 'now - 1')" '{gen:"g", ts:$t, live:[]}' > "$WORK/ssh-state/$h/lr/cache.json"; done; }
reset() { host_up; rm -f "$WORK"/gc.*.rc "$WORK"/bead.assignee "$WORK"/bead.status "$WORK"/sessions.json "$WORK"/shim.json "$WORK"/shim.rc "$WORK"/breaker.state "$CALLS" "$LINES"; echo open > "$WORK/bead.status"; : > "$CALLS"; : > "$LINES"; }
clear_calls() { : > "$CALLS"; : > "$LINES"; }
setrc() { echo "$2" > "$WORK/$1"; }
ncalls() { grep -c -- "$1" "$CALLS" 2>/dev/null || true; }
# sweep '<trecho>' — UMA varredura: processo filho novo, `set -euo pipefail`, as funções carregadas; imprime a última linha do trecho. O estado entre varreduras mora SÓ no arquivo do disjuntor.
sweep() {
  (
    set -euo pipefail
    PATH="$SANDBOX_PATH"; SELFTEST_WORK="$WORK"; export SELFTEST_WORK
    log()  { echo "LOG $*" >> "$LINES"; }
    warn() { echo "WARN $*" >> "$LINES"; }
    GC_CITY="$WORK/city"; PILOT_SPAWN_TIMEOUT_SECS=20; PILOT_NODE_SSH_STATE_DIR="$WORK/ssh-state"; PILOT_NODE_CAPACITY_BIN="$WORK/oracle.py"
    PILOT_NODE_BREAKER_FILE="$WORK/breaker.state"; PILOT_NODE_BREAKER_FAILS=2; PILOT_NODE_BREAKER_OPEN_SECS="${BK_OPEN:-1800}"
    PILOT_SESSION_LIST_CACHE_WAIT_SECS=1; PILOT_SESSION_LIST_POLL_SECS=1
    export PILOT_NODE_SSH_STATE_DIR PILOT_NODE_CAPACITY_BIN PILOT_NODE_BREAKER_FILE PILOT_NODE_BREAKER_FAILS PILOT_NODE_BREAKER_OPEN_SECS
    _PILOT_SLOW_SPAWN_SEEN=0; _PSR_JSON=""; _PSR_AT=""; _PSR_OUT=""; _PSR_FRESH=0; _PNF_HOST=""; _PNF_RESULT=""; _PNF_ALIAS=""
    eval "$FUNCS"
    eval "$1"
  ) 2>&1 | tail -1
}
DSP='_pilot_node_first_dispatch story-1 "$WORK/city" "Título" 3; echo "res=$_PNF_RESULT"'

echo "── 1. uma tentativa lenta ao nó por varredura (o 16 → o Hetzner → a bead seguinte, medido 14/12)"
reset; setrc gc.nudge.rc 124
r=$(sweep '_PNF_HOST=mini16; _pilot_node_first_dispatch story-1 "$WORK/city" "T1" 3; a=$_PNF_RESULT
           _pilot_node_first_hetzner_retry story-1 "$WORK/city" "T1"; b=$_PNF_RESULT
           _PNF_HOST=""; _pilot_node_first_dispatch story-2 "$WORK/city" "T2" 3; echo "r1=$a r2=$b r3=$_PNF_RESULT"')
n_new=$(ncalls 'session new'); n_orc=$(ncalls '^oracle')
[ "$r" = "r1=mini r2=mini r3=mini" ] && ok "toda bead segue no mini (nada fica presa no nó)" || bad "resultados '$r' (esperava r1=mini r2=mini r3=mini)"
[ "$n_new" = 1 ] && ok "UM \`session new\` na varredura inteira" || bad "$n_new \`session new\` na mesma varredura (o 16, o Hetzner e a bead seguinte pagaram ~230 s cada — esperava 1)"
[ "$n_orc" = 0 ] && ok "o oráculo do Hetzner nem é perguntado depois da falha do nó" || bad "o oráculo do Hetzner foi perguntado $n_orc vez(es) depois de o nó já ter estourado (esperava 0)"

echo "── 2. o disjuntor entre varreduras: 2 falhas seguidas abrem; passado o prazo UMA tentativa; sucesso zera"
reset; setrc gc.nudge.rc 124
sweep "$DSP" >/dev/null; n1=$(ncalls 'session new'); clear_calls
sweep "$DSP" >/dev/null; n2=$(ncalls 'session new'); clear_calls
[ "$n1" = 1 ] && [ "$n2" = 1 ] && ok "varreduras 1 e 2: o nó é tentado (o disjuntor ainda está fechado)" || bad "varreduras 1 e 2 tentaram $n1 e $n2 vez(es) (esperava 1 e 1)"
r=$(sweep "$DSP"); n3=$(ncalls 'session new'); w3=$(ncalls 'nudge')
[ "$r" = "res=mini" ] && [ "$n3" = 0 ] && [ "$w3" = 0 ] && ok "varredura 3: disjuntor ABERTO — a bead segue no mini sem tocar no nó (0 sessões, 0 avisos)" || bad "varredura 3 deu '$r' com $n3 \`session new\` e $w3 aviso(s) — o nó que leva 0 foi tentado de novo"
grep -q 'disjuntor' "$LINES" && ok "e o log diz por quê (disjuntor)" || bad "o log não menciona o disjuntor: $(tr '\n' '|' < "$LINES" | cut -c1-200)"
clear_calls; setrc gc.nudge.rc 0
r=$(BK_OPEN=1800 sweep "$DSP"); n4=$(ncalls 'session new')
[ "$n4" = 0 ] && ok "varredura 4 (ainda dentro do prazo, nó já bom): continua sem tentar — o prazo manda" || bad "varredura 4 tentou o nó dentro do prazo do disjuntor ($n4)"
# prazo: o RELÓGIO fica fora do teste (gate 14/12, ga-h3027mt: com load 83-92 uma varredura leva ~9 s e um prazo de 2 s vencia antes da leitura seguinte). O estado entra pelo arquivo, com o
# aberto-até EXPLÍCITO — uma hora à frente (aberto) e um minuto atrás (vencido) —, e as margens são de minutos, muito além de qualquer varredura lenta.
now=$(date +%s)
reset; setrc gc.nudge.rc 124; printf '%s\t2\t%s\n' "$((now - 120))" "$((now + 3600))" > "$WORK/breaker.state"
r=$(sweep "$DSP"); n=$(ncalls 'session new')
[ "$r" = "res=mini" ] && [ "$n" = 0 ] && ok "aberto por mais 1 h (estado escrito): a varredura não tenta o nó" || bad "aberto por mais 1 h mas a varredura deu '$r' com $n \`session new\` (esperava res=mini e 0)"
# meia-abertura: o aberto-até já passou e as 2 falhas seguidas estão gravadas → deixa UMA tentativa passar
reset; setrc gc.nudge.rc 0; printf '%s\t2\t%s\n' "$((now - 3600))" "$((now - 60))" > "$WORK/breaker.state"
r=$(sweep "$DSP"); n=$(ncalls 'session new')
[ "$r" = "res=node" ] && [ "$n" = 1 ] && ok "aberto-até vencido há 1 min: UMA tentativa (meia-abertura) e ela vai ao nó" || bad "depois do prazo deu '$r' com $n \`session new\` (esperava res=node e 1)"
[ ! -e "$WORK/breaker.state" ] && ok "o sucesso da meia-abertura zerou o estado (arquivo tirado)" || bad "o sucesso da meia-abertura deixou o arquivo do disjuntor: $(head -c 80 "$WORK/breaker.state" | tr '\t\n' '  ')"
# a falha da meia-abertura REABRE na hora (a contagem ainda é a das falhas seguidas): tenta uma vez e a varredura seguinte não toca o nó
reset; setrc gc.nudge.rc 124; printf '%s\t2\t%s\n' "$((now - 3600))" "$((now - 60))" > "$WORK/breaker.state"
sweep "$DSP" >/dev/null; n=$(ncalls 'session new'); clear_calls
r=$(sweep "$DSP"); n2=$(ncalls 'session new')
[ "$n" = 1 ] && [ "$r" = "res=mini" ] && [ "$n2" = 0 ] && ok "a falha da meia-abertura reabre o disjuntor: tentou 1 vez e a varredura seguinte não toca o nó" || bad "meia-abertura que falha: tentativas $n e $n2, depois '$r' (esperava 1, res=mini e 0)"
# 1 falha seguida (< 2) não abre; e o sucesso zera a contagem (o estado de 1 falha some, a próxima falha volta a ser a 1ª)
reset; setrc gc.nudge.rc 124
sweep "$DSP" >/dev/null; n=$(ncalls 'session new'); clear_calls
sweep "$DSP" >/dev/null; n2=$(ncalls 'session new')
[ "$n" = 1 ] && [ "$n2" = 1 ] && ok "1 falha seguida (< 2) não abre o disjuntor: a varredura seguinte ainda tenta" || bad "depois de 1 falha: tentativas $n e $n2 (esperava 1 e 1)"
reset; setrc gc.nudge.rc 0; printf '%s\t1\t0\n' "$now" > "$WORK/breaker.state"
sweep "$DSP" >/dev/null; [ ! -e "$WORK/breaker.state" ] && ok "o sucesso ZEROU a contagem (1 falha gravada → arquivo tirado)" || bad "o sucesso não zerou a contagem de 1 falha"
setrc gc.nudge.rc 124; clear_calls; sweep "$DSP" >/dev/null; n=$(ncalls 'session new'); clear_calls
sweep "$DSP" >/dev/null; n2=$(ncalls 'session new')
[ "$n" = 1 ] && [ "$n2" = 1 ] && ok "depois do sucesso uma falha nova é a 1ª: o disjuntor continua fechado (1 < 2)" || bad "depois do sucesso: tentativas $n e $n2 (esperava 1 e 1)"
echo "   estado ilegível não fecha o nó para sempre"
reset; printf 'lixo sem formato\n' > "$WORK/breaker.state"; setrc gc.nudge.rc 0
r=$(sweep "$DSP"); n=$(ncalls 'session new')
[ "$r" = "res=node" ] && [ "$n" = 1 ] && ok "arquivo do disjuntor ilegível: a tentativa passa (o disjuntor só tira custo, nunca o nó)" || bad "arquivo ilegível deu '$r' com $n \`session new\`"
reset; printf '9999999999\t7\t9999999999\n' > "$WORK/breaker.state"; setrc gc.nudge.rc 0
r=$(sweep "$DSP"); [ "$r" = "res=mini" ] && ok "estado legível e aberto vale (controle: o arquivo é lido)" || bad "estado aberto no arquivo mas a tentativa passou: '$r'"
reset; setrc gc.nudge.rc 124; printf 'lixo\n' > "$WORK/breaker.state"; sweep "$DSP" >/dev/null
f=$(head -c 200 "$WORK/breaker.state" 2>/dev/null | tr '\t\n' '  ')
case "$f" in *lixo*|'') bad "a falha seguinte não reescreveu o arquivo ilegível: '$f'" ;; *) ok "a falha seguinte reescreve o arquivo ilegível (auto-conserto)" ;; esac

echo "── 3. o gancho da WA no nó conta a falha no mesmo disjuntor"
reset; setrc gc.nudge.rc 124
RO='echo "wa-worker-remote-1" > "$WORK/bead.assignee"; echo in_progress > "$WORK/bead.status"
    _pilot_node_remote_open wa-worker-remote wa-worker-remote-1 wa-1 "$WORK/city" "Título" pilot.wa_node_alias "" whatsapp_automation || true
    echo "done"'
sweep "$RO" >/dev/null; sweep "$RO" >/dev/null
r=$(sweep 'if declare -F _pilot_node_breaker_open >/dev/null 2>&1; then if _pilot_node_breaker_open; then echo breaker=open; else echo breaker=closed; fi; else echo breaker=ausente; fi')
[ "$r" = "breaker=open" ] && ok "2 aberturas da WA com o aviso estourando → disjuntor ABERTO" || bad "depois de 2 falhas do gancho da WA o disjuntor está '$r' (esperava breaker=open)"
reset; setrc gc.nudge.rc 124
sweep "$RO" >/dev/null; setrc gc.nudge.rc 0; sweep "$RO" >/dev/null
r=$(sweep 'if declare -F _pilot_node_breaker_open >/dev/null 2>&1; then if _pilot_node_breaker_open; then echo breaker=open; else echo breaker=closed; fi; else echo breaker=ausente; fi')
[ "$r" = "breaker=closed" ] && ok "falha + sucesso da WA: o sucesso zera, o disjuntor segue fechado" || bad "falha+sucesso deixou o disjuntor '$r' (esperava breaker=closed)"

echo "── 4. a lista de sessões do despacho lê pelo cache em voo único"
RS='if _pilot_session_roster; then echo "rc=0 n=$(printf "%s" "$_PSR_OUT" | jq ".sessions|length")"; else echo "rc=1 n=${_PSR_OUT:-vazio}"; fi'
two='{"sessions":[{"id":"a","template":"wa-worker","state":"active"},{"id":"b","template":"wa-worker","state":"active"}]}'
one='{"sessions":[{"id":"z","template":"wa-worker","state":"active"}]}'
reset; setrc gc.list.rc 124; printf '%s\n' "$two" > "$WORK/shim.json"
r=$(sweep "$RS")
[ "$r" = "rc=0 n=2" ] && ok "o \`gc session list\` vivo estoura (caixa carregada) mas o cache tem a lista: a contagem LÊ" || bad "com o cache legível e o vivo estourando a lista ficou '$r' (esperava rc=0 n=2) — o despacho trava em «não consigo ler a contagem»"
reset; printf '%s\n' "$two" > "$WORK/shim.json"; sweep "$RS" >/dev/null
[ "$(ncalls 'session list')" = 0 ] && ok "servida pelo cache: NENHUM \`gc session list\` vivo a mais na caixa" || bad "leu pelo cache mas ainda chamou o \`gc session list\` vivo $(ncalls 'session list') vez(es)"
reset; setrc gc.list.rc 124; setrc shim.rc 1
r=$(sweep "$RS")
[ "$r" = "rc=1 n=vazio" ] && ok "cache vencido/desconhecido + vivo estourando: NÃO LIDA (rc 1), nunca «zero sessões»" || bad "com tudo ilegível deu '$r' (esperava rc=1 n=vazio)"
reset; printf '%s\n' "$two" > "$WORK/shim.json"; printf '%s\n' "$one" > "$WORK/sessions.json"
r=$(sweep '_pilot_note_spawn_timing 0 "$SECONDS"; '"$RS")
[ "$r" = "rc=0 n=1" ] && ok "depois de o Pilot abrir uma sessão a leitura é VIVA (vê a sessão nova), não a do cache" || bad "depois de um spawn a contagem veio '$r' (esperava a lista viva: rc=0 n=1)"

echo
echo "RESULT: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
