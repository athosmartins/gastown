#!/usr/bin/env bash
# pilot-dispatcher.node-breaker-review.selftest.sh — ga-h3027mt, gate-fix 1/3: os achados NÃO bloqueantes do gate (gate_run ga-9r8ccmz) e a classe deles
#
# Contents
#   O que prova · Como roda
#
# O QUE PROVA (cada item reprova no dispatcher de antes pelo sintoma):
#   A. PILOT_NODE_BREAKER=off é DESLIGADO de verdade: uma falha do nó não marca a varredura (a passada de WA pára em _PNB_SWEEP_FAILED=1) e não grava arquivo. Com o disjuntor ligado marca, como antes.
#   B. Os avisos de _pilot_node_breaker_open saem UMA vez por varredura (a função roda a cada bead candidata): arquivo ilegível e relógio que não responde — este último não ficava mudo? ficava: devolvia
#      «fechado» sem dizer nada, ao contrário de _pilot_node_breaker_fail, que avisa.
#   C. A lista de sessões do começo da varredura vem do cache (até PILOT_SESSION_CACHE_MAX_AGE s de idade): uma claim tocada depois do ponto cego da lista NÃO tem a morte do dono provada por «ausente da lista» —
#      o slot da bead em voo (_inflight_drop_dead_workers) fica contado; uma claim velha, ou a lista viva, decidem como sempre.
#   D. A memória da lista (_pilot_session_roster) conta a idade do pior caso quando a lista veio do cache (lista de 90 s não vale mais 120 s inteiros).
#   E. A espera pelo cache desconhecido tem ORÇAMENTO por varredura (PILOT_SESSION_LIST_SWEEP_WAIT_SECS): a 1ª chamada espera e grava o gasto; as seguintes tentam UMA vez, sem esperar.
# COMO RODA: as funções saem VERBATIM do dispatcher (awk) e rodam, cada caso num processo filho novo sob `set -euo pipefail`, com `gc` e `bd` FALSOS num PATH sem os reais (selftest-sandbox-path.lib.sh).
#   Sem relógio na asserção: as datas das claims são calculadas na hora com folgas de minutos; o orçamento é provado pelo arquivo de gasto e pela CONTAGEM de tentativas ao shim, não por segundos.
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
# as que JÁ existiam antes do conserto: faltar uma é FATAL
for f in gc_json_or_unknown _pilot_session_roster _pilot_session_roster_drop _pilot_node_breaker_open _pilot_node_breaker_fail _pilot_session_list_json _inflight_drop_dead_workers _session_is_live_builder _session_is_live _session_is_asleep; do
  src="$(fn_src "$f")"
  [ -n "$src" ] || { echo "FATAL: $f() not found in $DISPATCHER" >&2; exit 2; }
  FUNCS="$FUNCS
$src"
done
# as que só este conserto cria: ausentes → ficam de fora e os casos reprovam pelo sintoma
for f in _pilot_session_list_uses_cache _pilot_session_list_budget_left _pilot_session_list_budget_add _pilot_roster_note_source _pilot_roster_claim_unseen; do
  src="$(fn_src "$f")"
  [ -z "$src" ] || FUNCS="$FUNCS
$src"
done

WORK="$(mktemp -d "${TMPDIR:-/tmp}/pilot-nodebreakerreview-selftest.XXXXXX")"
trap 'chmod -R u+rwX "$WORK" 2>/dev/null; rm -rf "$WORK"' EXIT
mkdir -p "$WORK/bin" "$WORK/baddate" "$WORK/lock" "$WORK/city/scripts" "$WORK/city/.gc"
# gc FALSO: `list` imprime uma lista vazia válida
cat > "$WORK/bin/gc" <<'EOF'
#!/bin/sh
echo "gc $*" >> "${SELFTEST_WORK:?}/calls.log"
[ "$1" = "--city" ] && [ "$3" = "session" ] && [ "$4" = "list" ] && { echo '{"sessions":[]}'; exit 0; }
exit 98
EOF
# bd FALSO: `bd -C <db> show <id> --json` → a bead de sling com o dono e o updated_at de $WORK/sling.assignee e $WORK/sling.updated
cat > "$WORK/bin/bd" <<'EOF'
#!/bin/sh
W="${SELFTEST_WORK:?}"
echo "bd $*" >> "$W/calls.log"
[ "$1" = "-C" ] && [ "$3" = "show" ] || exit 99
printf '[{"id":"%s","assignee":"%s","updated_at":"%s","status":"in_progress"}]\n' "$4" "$(cat "$W/sling.assignee" 2>/dev/null)" "$(cat "$W/sling.updated" 2>/dev/null)"
EOF
# o shim do cache FALSO: conta a tentativa; imprime a lista vazia e sai com $WORK/shim.rc (padrão 0)
cat > "$WORK/city/scripts/gc-session-list-cached.sh" <<'EOF'
#!/bin/sh
W="${SELFTEST_WORK:?}"
echo "shim" >> "$W/shim.calls"
r=0; [ ! -f "$W/shim.rc" ] || r=$(cat "$W/shim.rc")
[ "$r" = 0 ] || exit "$r"
echo '{"sessions":[]}'
EOF
# `date` que não responde (o relógio quebrado): só entra no PATH do caso que o pede
printf '#!/bin/sh\nexit 1\n' > "$WORK/baddate/date"
chmod +x "$WORK/bin/gc" "$WORK/bin/bd" "$WORK/city/scripts/gc-session-list-cached.sh" "$WORK/baddate/date"
sandbox_path_init "$WORK" jq date timeout mkdir dirname cat sleep mv rm grep head tail wc tr cut || exit 2

LINES="$WORK/lines.txt"; ST="$WORK/breaker.state"; SHIMCALLS="$WORK/shim.calls"; BUDGET="$WORK/lock/session-list-wait"
reset() { rm -f "$ST" "$LINES" "$SHIMCALLS" "$BUDGET" "$WORK/shim.rc" "$WORK/sling.assignee" "$WORK/sling.updated" "$WORK/calls.log"; : > "$LINES"; : > "$SHIMCALLS"; }
nwarn() { grep -c -- "$1" "$LINES" 2>/dev/null || true; }
nshim() { wc -l < "$SHIMCALLS" | tr -d ' '; }
# run '<trecho>' — UM caso: processo filho novo sob `set -euo pipefail`, as funções carregadas; imprime a última linha do trecho. RUN_PATH troca o PATH (o `date` quebrado).
run() {
  (
    set -euo pipefail
    PATH="${RUN_PATH:-$SANDBOX_PATH}"; SELFTEST_WORK="$WORK"; export SELFTEST_WORK
    log()  { echo "LOG $*" >> "$LINES"; }
    warn() { echo "WARN $*" >> "$LINES"; }
    GC_CITY="$WORK/city"; PILOT_NODE_BREAKER_FILE="$ST"; export PILOT_NODE_BREAKER_FILE
    PILOT_BEAD_STATE_PY_OVERRIDE=/nonexistent/bead_state.py   # sem a ponte python: a checagem bash decide, igual em toda máquina
    _PSR_JSON=""; _PSR_AT=""; _PSR_OUT=""; _PSR_FRESH=0; _PNB_SWEEP_FAILED=0
    eval "$FUNCS"
    eval "$1"
  ) 2>&1 | tail -1
}
iso() { jq -nr --argjson t "$1" '$t | strftime("%Y-%m-%dT%H:%M:%SZ")'; }   # epoch → ISO-Z, como o bd grava

echo "── A. PILOT_NODE_BREAKER=off desligado de verdade"
reset
r=$(run 'PILOT_NODE_BREAKER=off; _pilot_node_breaker_fail "hetzner: aviso estourou"; if _pilot_node_breaker_open; then o=fechado; else o=tenta; fi; f=nofile; [ ! -e "$ST" ] || f=file; echo "flag=$_PNB_SWEEP_FAILED nó=$o $f"')
[ "$r" = "flag=0 nó=tenta nofile" ] && ok "off + falha do nó: a varredura NÃO fica marcada (a passada de WA segue), o nó pode ser tentado, nada gravado" || bad "off + falha do nó deu '$r' (esperava 'flag=0 nó=tenta nofile')"
reset
r=$(run '_pilot_node_breaker_fail "hetzner: aviso estourou"; echo "flag=$_PNB_SWEEP_FAILED"')
[ "$r" = "flag=1" ] && ok "controle: ligado, a mesma falha marca a varredura" || bad "controle ligado deu '$r' (esperava flag=1)"

echo "── B. avisos do disjuntor: uma vez por varredura"
reset; printf 'lixo sem formato\n' > "$ST"
run '_pilot_node_breaker_open || true; _pilot_node_breaker_open || true; _pilot_node_breaker_open || true; echo done' >/dev/null
n=$(nwarn 'não se lê')
[ "$n" = 1 ] && ok "arquivo ilegível lido 3 vezes na varredura: 1 aviso (era 1 por bead candidata)" || bad "arquivo ilegível lido 3 vezes deu $n avisos (esperava 1)"
: > "$LINES"; run '_pilot_node_breaker_open || true; echo done' >/dev/null
n=$(nwarn 'não se lê'); [ "$n" = 1 ] && ok "a varredura seguinte (processo novo) avisa de novo, uma vez" || bad "varredura seguinte deu $n avisos (esperava 1)"
reset
r=$(RUN_PATH="$WORK/baddate:$SANDBOX_PATH" run 'a=tenta; if _pilot_node_breaker_open; then a=fechado; fi; if _pilot_node_breaker_open; then a=fechado; fi; echo "nó=$a"')
n=$(nwarn 'relógio')
[ "$r" = "nó=tenta" ] && [ "$n" = 1 ] && ok "relógio que não responde: o nó pode ser tentado e AVISA, uma vez por varredura" || bad "relógio quebrado deu '$r' com $n avisos de relógio (esperava nó=tenta e 1)"
reset; printf '%s\t3\t%s\n' "$(date +%s)" "$(( $(date +%s) + 3600 ))" > "$ST"
r=$(RUN_PATH="$WORK/baddate:$SANDBOX_PATH" run 'a=tenta; if _pilot_node_breaker_open; then a=fechado; fi; echo "nó=$a"')
[ "$r" = "nó=tenta" ] && ok "relógio quebrado com o arquivo dizendo ABERTO por 1 h: sem hora para comparar, o nó pode ser tentado (não «aberto por 3600 s»)" || bad "relógio quebrado + arquivo aberto deu '$r' (esperava nó=tenta)"
reset
r=$(run 'a=tenta; if _pilot_node_breaker_open; then a=fechado; fi; echo "nó=$a"'); n=$(nwarn 'relógio')
[ "$r" = "nó=tenta" ] && [ "$n" = 0 ] && ok "controle: relógio bom, sem arquivo — nenhum aviso" || bad "controle deu '$r' com $n avisos de relógio (esperava nó=tenta e 0)"

echo "── C. lista do cache: «ausente» não prova «morto» para uma claim jovem"
now=$(date +%s)
reset
r=$(run 'PILOT_SESSION_LIST_CACHE=on; _pilot_roster_note_source; echo "$(( '"$now"' - ${_PILOT_ROSTER_BLIND_SINCE:-0} ))"')
case "$r" in ''|*[!0-9]*) bad "lista do cache: ponto cego não calculado ('$r')" ;; *) [ "$r" -ge 118 ] && [ "$r" -le 400 ] && ok "lista do cache: ponto cego = agora − 90 s (idade máxima) − 30 s de folga (deu $r s)" || bad "ponto cego a $r s de agora (esperava ~120)" ;; esac
r=$(run 'PILOT_SESSION_LIST_CACHE=off; _pilot_roster_note_source; echo "cego=[${_PILOT_ROSTER_BLIND_SINCE:-}]"')
[ "$r" = "cego=[]" ] && ok "cache desligado (lista viva): nenhum ponto cego" || bad "cache desligado deu '$r' (esperava cego=[])"
r=$(run '_PSR_FRESH=1; _pilot_roster_note_source; echo "cego=[${_PILOT_ROSTER_BLIND_SINCE:-}]"')
[ "$r" = "cego=[]" ] && ok "depois de o Pilot abrir uma sessão a leitura é viva: nenhum ponto cego" || bad "_PSR_FRESH=1 deu '$r' (esperava cego=[])"
r=$(run 'PILOT_SESSION_LIST_SHIM=/nonexistent/shim.sh; _pilot_roster_note_source; echo "cego=[${_PILOT_ROSTER_BLIND_SINCE:-}]"')
[ "$r" = "cego=[]" ] && ok "sem o shim (cidade de teste): lista viva, nenhum ponto cego" || bad "sem shim deu '$r' (esperava cego=[])"
echo "   a claim: jovem, velha, sem data, ilegível"
cu() { run '_PILOT_ROSTER_BLIND_SINCE="'"$1"'"; if _pilot_roster_claim_unseen "'"$2"'"; then echo unseen; else echo seen; fi'; }
b=$((now - 120))
r=$(cu "$b" "$(iso $((now - 20)))");   [ "$r" = unseen ] && ok "claim de 20 s atrás: o dono pode faltar na lista (não provado)" || bad "claim de 20 s deu '$r' (esperava unseen)"
r=$(cu "$b" "$(iso $((now - 3600)))"); [ "$r" = seen ]   && ok "claim de 1 h atrás: mais velha que a lista, a ausência prova" || bad "claim de 1 h deu '$r' (esperava seen)"
r=$(cu "$b" "$(iso $((now - 20))).123456Z" | head -1)
r=$(cu "$b" "$(iso $((now - 20)) | sed 's/Z$//').123456Z"); [ "$r" = unseen ] && ok "data com fração de segundo lê igual" || bad "data com fração deu '$r' (esperava unseen)"
r=$(cu "$b" "");                         [ "$r" = unseen ] && ok "sem data da claim: não provada" || bad "sem data deu '$r' (esperava unseen)"
r=$(cu "$b" "lixo");                     [ "$r" = unseen ] && ok "data ilegível: não provada" || bad "data ilegível deu '$r' (esperava unseen)"
r=$(cu "$b" "2026-12-14T10:02:32-03:00"); [ "$r" = unseen ] && ok "data com offset em vez de Z: não provada (cai no ilegível)" || bad "data com offset deu '$r' (esperava unseen)"
r=$(cu "" "$(iso $((now - 20)))");       [ "$r" = seen ]   && ok "lista viva (sem ponto cego): a ausência prova como sempre" || bad "lista viva deu '$r' (esperava seen)"
echo "   o slot da bead em voo (_inflight_drop_dead_workers)"
inflight='[{"id":"ga-x1","metadata":{"pilot.sling_bead":"ga-sling1"}}]'
drop() {  # drop <ponto-cego> <idade-da-claim-em-s> <dono-vivo 0|1> → quantas beads em voo sobram
  reset; printf '%s' "wa-worker-adhoc-77" > "$WORK/sling.assignee"; iso $((now - $2)) > "$WORK/sling.updated"
  local live='other-session'; [ "$3" = 0 ] || live=$'other-session\nwa-worker-adhoc-77'
  run '_PILOT_ROSTER_BLIND_SINCE="'"$1"'"; PILOT_DEADWORKER_CHECK=1; _DEADWORKER_OK=1; _SESSIONS_JSON="{\"sessions\":[]}"; _LIVE_SESSION_IDS="'"$live"'"; _ASLEEP_SESSION_IDS=""
       printf "%s" '"'$inflight'"' | _inflight_drop_dead_workers | jq -r "length"'
}
r=$(drop "$b" 30 0);  [ "$r" = 1 ] && ok "lista do cache + claim de 30 s + dono ausente: o slot FICA contado (o dono pode ser de depois da lista)" || bad "claim jovem com dono ausente deixou $r em voo (esperava 1 — o slot foi liberado)"
r=$(drop "$b" 3600 0); [ "$r" = 0 ] && ok "lista do cache + claim de 1 h + dono ausente: o slot é liberado (dono morto de verdade)" || bad "claim de 1 h com dono ausente deixou $r em voo (esperava 0)"
r=$(drop "" 30 0);     [ "$r" = 0 ] && ok "lista VIVA + claim de 30 s + dono ausente: libera como sempre (nada mudou para quem lê vivo)" || bad "lista viva deixou $r em voo (esperava 0)"
r=$(drop "$b" 30 1);   [ "$r" = 1 ] && ok "controle: dono presente na lista segue contado" || bad "dono vivo deixou $r em voo (esperava 1)"
echo "   o começo da varredura chama a fonte da lista"
n=$(grep -A4 '^_SESSIONS_JSON=\$(_pilot_session_list_json 0)' "$DISPATCHER" | grep -c '^_pilot_roster_note_source$' || true)
[ "$n" = 1 ] && ok "a leitura de _SESSIONS_JSON do começo da varredura chama _pilot_roster_note_source (sem a chamada a guarda seria código morto)" || bad "a leitura do começo da varredura não chama _pilot_roster_note_source (achou $n)"

echo "── D. memória da lista: a idade vale do pior caso quando veio do cache"
reset
r=$(run 'PILOT_SESSION_LIST_CACHE=on; _pilot_session_roster; echo "idade=$(( SECONDS - _PSR_AT ))"')
case "$r" in idade=*) a="${r#idade=}"; [ "$a" -ge 90 ] 2>/dev/null && ok "lista do cache: a memória já nasce com 90 s (idade $a) — vale só o que resta do TTL" || bad "lista do cache memorizada com idade $a (esperava ≥ 90)" ;; *) bad "_pilot_session_roster deu '$r'" ;; esac
r=$(run 'PILOT_SESSION_LIST_CACHE=off; _pilot_session_roster; echo "idade=$(( SECONDS - _PSR_AT ))"')
case "$r" in idade=*) a="${r#idade=}"; [ "$a" -ge 0 ] && [ "$a" -lt 60 ] 2>/dev/null && ok "lista viva: a memória conta de agora, como sempre (idade $a)" || bad "lista viva memorizada com idade $a (esperava < 60)" ;; *) bad "_pilot_session_roster (vivo) deu '$r'" ;; esac

echo "── E. espera pelo cache desconhecido: orçamento por varredura"
bl() { run 'PILOT_LOCK_DIR="'"$WORK"'/lock"; '"$1"'; _pilot_session_list_budget_left '"$2"''; }
reset; r=$(bl ':' 90);                       [ "$r" = 90 ] && ok "nada gasto: a chamada espera o prazo inteiro (90)" || bad "nada gasto deu '$r' (esperava 90)"
r=$(bl ':' 30);                              [ "$r" = 30 ] && ok "o prazo por chamada menor que o orçamento manda (30)" || bad "prazo 30 deu '$r' (esperava 30)"
echo 40 > "$BUDGET"; r=$(bl ':' 90);         [ "$r" = 50 ] && ok "40 s gastos: sobram 50" || bad "40 s gastos deu '$r' (esperava 50)"
echo 999 > "$BUDGET"; r=$(bl ':' 90);        [ "$r" = 0 ] && ok "gasto acima do orçamento: 0 (uma tentativa só)" || bad "gasto 999 deu '$r' (esperava 0)"
echo abc > "$BUDGET"; r=$(bl ':' 90);        [ "$r" = 0 ] && ok "arquivo de gasto ilegível: orçamento GASTO (na dúvida não se espera)" || bad "gasto ilegível deu '$r' (esperava 0)"
: > "$BUDGET"; r=$(bl ':' 90);               [ "$r" = 0 ] && ok "arquivo de gasto vazio: ilegível, orçamento gasto" || bad "gasto vazio deu '$r' (esperava 0)"
rm -f "$BUDGET"; r=$(run 'PILOT_LOCK_DIR=""; _pilot_session_list_budget_left 90'); [ "$r" = 90 ] && ok "sem a pasta do lock (teste): sem orçamento, o prazo por chamada de sempre" || bad "sem a pasta do lock deu '$r' (esperava 90)"
rm -f "$BUDGET"; run 'PILOT_LOCK_DIR="'"$WORK"'/lock"; _pilot_session_list_budget_add 5; _pilot_session_list_budget_add 7; _pilot_session_list_budget_add 0; echo done' >/dev/null
[ "$(cat "$BUDGET" 2>/dev/null)" = 12 ] && ok "o gasto soma (5 + 7 + 0 = 12)" || bad "gasto gravado '$(cat "$BUDGET" 2>/dev/null)' (esperava 12)"
echo "   duas leituras com o cache desconhecido na mesma varredura"
reset; echo 1 > "$WORK/shim.rc"
r1=$(run 'PILOT_LOCK_DIR="'"$WORK"'/lock"; PILOT_SESSION_LIST_CACHE_WAIT_SECS=1; PILOT_SESSION_LIST_POLL_SECS=1; PILOT_SESSION_LIST_SWEEP_WAIT_SECS=1; rc=0; _pilot_session_list_json >/dev/null || rc=$?; echo "rc=$rc"')
spent=$(cat "$BUDGET" 2>/dev/null || echo ""); n1=$(nshim)
[ "$r1" = "rc=1" ] && ok "1ª leitura (cache desconhecido): não lida, rc 1 — nunca «zero sessões»" || bad "1ª leitura deu '$r1' (esperava rc=1)"
case "$spent" in ''|*[!0-9]*) bad "a espera da 1ª leitura não foi gravada ('$spent')" ;; *) [ "$spent" -ge 1 ] && ok "a 1ª leitura gravou o que esperou ($spent s) no gasto da varredura" || bad "gasto gravado $spent (esperava ≥ 1)" ;; esac
r2=$(run 'PILOT_LOCK_DIR="'"$WORK"'/lock"; PILOT_SESSION_LIST_CACHE_WAIT_SECS=90; PILOT_SESSION_LIST_POLL_SECS=1; PILOT_SESSION_LIST_SWEEP_WAIT_SECS=1; rc=0; _pilot_session_list_json >/dev/null || rc=$?; echo "rc=$rc"')
n2=$(( $(nshim) - n1 ))
[ "$r2" = "rc=1" ] && [ "$n2" = 1 ] && ok "2ª leitura (orçamento gasto, prazo por chamada 90): UMA tentativa ao shim e rc 1, sem esperar" || bad "2ª leitura deu '$r2' com $n2 tentativas ao shim (esperava rc=1 e 1 — esperou de novo)"
rm -f "$WORK/shim.rc"
r3=$(run 'PILOT_LOCK_DIR="'"$WORK"'/lock"; PILOT_SESSION_LIST_SWEEP_WAIT_SECS=1; _pilot_session_list_json | jq -c ".sessions | length"')
[ "$r3" = 0 ] && ok "orçamento gasto mas o cache publicou: a tentativa única LÊ (lista vazia legítima = 0 sessões)" || bad "cache publicado com orçamento gasto deu '$r3' (esperava 0)"

echo
echo "RESULT: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
