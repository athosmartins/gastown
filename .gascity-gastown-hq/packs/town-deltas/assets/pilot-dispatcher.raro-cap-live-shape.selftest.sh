#!/usr/bin/env bash
# pilot-dispatcher.raro-cap-live-shape.selftest.sh — ga-dnap4dj.1, conserto do gate (gate_run ga-i5qszi6, SHA revisado afba57d34)
#
# O gate reprovou a 1ª entrega por duas razões: (1) a contagem de raro em curso lia a rota só na PRÓPRIA bead raro, e no HQ→dog real a rota mora na bead SLING (pilot.sling_bead):
# contagem cega, lida como «0 em curso» (error-vs-empty); (2) os fixtures do selftest travado montavam à mão a bead que o código procurava (assignee E gc.routed_to na mesma bead), não a de produção
# (test-misses-bug). O selftest travado não pode mudar (repro-lock): os casos com a forma REAL vivem aqui.
#
# Contents
#   Formas reais · O que prova · Como roda · Controle negativo
#
# FORMAS REAIS (medidas em 11/12 com `bd show`, ids no relato do gate): story raro ga-fuxjvbl = open, assignee null, SEM gc.routed_to, rótulos story:in-flight (+ gate:queued depois do gate-done), metadata
# pilot.sling_bead=<sling>; sling ga-5fa140f = task, gc.routed_to=gastown.dog, assignee gastown.dog-N, pilot.sling_for=<story>, FECHADA pelo /gate-done do dog (a story fica em gate:queued segurando
# story:in-flight, sem ocupar vaga). Nenhuma sling estava viva na hora da medida: o fixture «sling em andamento» é a real com status trocado e sem closed_at/close_reason; ids, sessões e caminhos neutros. `bd list --id a,b,c` devolve só as NÃO
# fechadas (medido: a viva veio, as duas fechadas não) — o fake abaixo faz o mesmo, e com --all devolve também as fechadas (o código passa --all: ga-0nwdkb9, ver raro-cap-absent-vs-unread). Forma do nó (ga-dnap4dj.1 em dog-remote-1): assignee dog-remote-N, sem rota, pilot.sling_bead = a própria bead.
# O QUE PROVA: (A) story+sling reais: sling viva conta, fechada não, na fila do worker conta, de outro pool não, a do nó nem lê a sling, uma leitura só · (B) NÃO SEI segura (sling que não se leu, sling
# viva sem rota nem dono, lista de rigs sem .rigs, store que não é diretório) e NUNCA é cacheado como 0 · (C) a varredura seguinte vê a raro que a anterior despachou (o teto limita o que está EM CURSO,
# não o que cabe por varredura) · (D) o que já valia continua: rota/dono na própria bead (rig-native e a devolvida pelo gate), e raro no gate (gate:queued/reviewing/passed) não ocupa vaga ·
# (E) contabilidade: «não li» não cai no balde queued_pool_cap (precedente ga-oa004t) · (F) rótulo ilegível avisa no log.
# COMO RODA: as funções saem VERBATIM do dispatcher (awk) e rodam num shell filho; `bd` é um executável falso num PATH sem o de verdade. Contra o dispatcher da 1ª entrega (afba57d34) este arquivo
# reprova (RED honesto). CONTROLE NEGATIVO: cada guarda desligada numa cópia do dispatcher tem que reprovar este arquivo (RSHAPE_NO_MUTANTS=1 pula).
# Variáveis: PILOT_DISPATCHER_PATH · RSHAPE_NO_MUTANTS=1
set -uo pipefail
SELF_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
DISPATCHER="${PILOT_DISPATCHER_PATH:-$SELF_DIR/pilot-dispatcher.sh}"
PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); [ -n "${RSHAPE_MUTANT:-}" ] || echo "  ✓ $*"; }
bad() { FAIL=$((FAIL+1)); echo "  ✗ $*"; [ -z "${RSHAPE_MUTANT:-}" ] || { echo "RESULT $FAIL/$((PASS+FAIL))"; exit 1; }; }
[ -f "$DISPATCHER" ] || { echo "FATAL: dispatcher not found at $DISPATCHER" >&2; exit 2; }
. "$SELF_DIR/selftest-sandbox-path.lib.sh" || { echo "FATAL: cannot source $SELF_DIR/selftest-sandbox-path.lib.sh" >&2; exit 2; }

fn_src() { awk -v n="$1" '$0 ~ "^"n"\\(\\) *\\{"{f=1} f{print} f&&/^}$/{exit}' "$DISPATCHER"; }
need_fn() { local s; s="$(fn_src "$1")"; [ -n "$s" ] || { echo "FATAL: $1() not found in $DISPATCHER (ga-dnap4dj.1 not applied: o teto de raro nao existe)" >&2; exit 2; }; printf '%s' "$s"; }

WORK="$(mktemp -d "${TMPDIR:-/tmp}/pilot-raro-shape.XXXXXX")"
trap 'chmod -R u+rwX "$WORK" 2>/dev/null; rm -rf "$WORK"' EXIT
mkdir -p "$WORK/bin" "$WORK/city" "$WORK/rig-wa" "$WORK/rig-ps" "$WORK/state"
sandbox_path_init "$WORK" jq timeout mkdir dirname cat date grep sed mv rm wc tr head || exit 2

FUNC_LABEL="$(need_fn _pilot_raro_label_state)"; FUNC_TETO="$(need_fn _pilot_raro_teto)"; FUNC_PMAX="$(need_fn _pilot_raro_pool_max)"; FUNC_ACT="$(need_fn _pilot_raro_active_count)"; FUNC_ACTT="$(need_fn _pilot_raro_active_templates)"
FUNC_POT="$(need_fn _pilot_raro_pool_of_target)"; FUNC_POB="$(need_fn _pilot_raro_pool_of_bead)"; FUNC_COUNT="$(need_fn _pilot_raro_in_flight_count)"
FUNC_ADMIT="$(need_fn _pilot_raro_admit)"; FUNC_FULL="$(need_fn _pilot_raro_cap_full_for)"; FUNC_SAY="$(need_fn _pilot_raro_hold_say)"
FUNC_STAGE="$(need_fn _topup_exclude_raro_capped)"; FUNC_NOTE="$(need_fn _pilot_raro_note_open)"; FUNC_EMIT="$(need_fn _pilot_sweep_emit)"
RARO_INIT="$(grep -E '^_PRARO_(T0|N|POOL|ACTIVE|TETO|WHY)=' "$DISPATCHER")"
[ "$(printf '%s\n' "$RARO_INIT" | grep -c .)" = 6 ] || { echo "FATAL: _PRARO_* initialisers not found in $DISPATCHER" >&2; exit 2; }

# bd falso (executável de verdade): lê os arquivos do próprio store. inprog.json / inflight.json = as duas listas por store; all.json = TODAS as beads do store, de qualquer status, de onde `list --id`
# tira o que o bd real devolve (sem --all só as não fechadas; com --all também as fechadas, o contrato que scripts/worktree-reaper.sh e scripts/pilot-missing-route-watchdog.sh usam em produção); bd.fail → falha; id.fail → só `list --id` falha; id.junk → lixo.
cat > "$WORK/bin/bd" <<'EOF'
#!/usr/bin/env bash
W="${SELFTEST_WORK:?}"
store=""; if [ "${1:-}" = "-C" ]; then store="$2"; shift 2; fi
echo "$store $*" >> "$W/bd.calls"
[ -f "$store/bd.fail" ] && { echo "boom" >&2; exit 1; }
case "$*" in
  "list --json --id "*)
    [ -f "$store/id.fail" ] && { echo "boom" >&2; exit 1; }
    [ -f "$store/id.junk" ] && { echo "Error: database not found"; exit 0; }
    args="$*"; ids="${args#list --json --id }"; ids="${ids%% *}"   # nunca ${*#…}: a remoção de prefixo vale para CADA parâmetro posicional, não para a string junta
    all=no; case " $args " in *" --all "*) all=yes ;; esac
    if [ -f "$store/all.json" ]; then
      jq -c --arg ids "$ids" --arg all "$all" '($ids | split(",")) as $w | [ .[] | select(.id as $i | $w | index($i)) | select($all == "yes" or .status != "closed") ]' "$store/all.json"
    else echo '[]'; fi ;;
  "list --json --status in_progress"*) if [ -f "$store/inprog.json" ]; then cat "$store/inprog.json"; else echo '[]'; fi ;;
  "list --json -l story:in-flight"*)   if [ -f "$store/inflight.json" ]; then cat "$store/inflight.json"; else echo '[]'; fi ;;
esac
exit 0
EOF
chmod +x "$WORK/bin/bd"

reset() { rm -f "$WORK"/bd.calls "$WORK"/lines.txt "$WORK"/*/inprog.json "$WORK"/*/inflight.json "$WORK"/*/all.json "$WORK"/*/*.fail "$WORK"/*/id.junk; rm -rf "$WORK/state" "$WORK/ndir"; mkdir -p "$WORK/state"; }
bdcalls() { [ -f "$WORK/bd.calls" ] && wc -l < "$WORK/bd.calls" | tr -d ' ' || echo 0; }
put() { printf '%s\n' "$3" > "$WORK/$1/$2.json"; }   # put <store> <inprog|inflight|all> '<array json>'
# story <id> <sling> [rótulos extras (array json)] [status] — a raro do HQ como ga-fuxjvbl: sem assignee, sem gc.routed_to; a rota está na sling (sling vazio = sem ponteiro, primeira vista)
story() { jq -cn --arg id "$1" --arg sl "$2" --argjson x "${3:-[]}" --arg st "${4:-open}" '{id:$id, status:$st, priority:3, issue_type:"bug",
  labels: (["ctx:ready","exec:auto","lane:small","pilot:dispatched","raro-de:ga-src","story:approved","story:in-flight"] + $x),
  metadata: ({"gc.session_name":"dog-x","gc.work_dir":"/w/gastown.dog-2","pilot.dispatched_at":"1796998332"} + (if $sl == "" then {} else {"pilot.sling_bead":$sl} end))}'; }
# sling <id> <story> <status> [assignee] [gc.routed_to] — a sling como ga-5fa140f; "" tira o campo
sling() { jq -cn --arg id "$1" --arg st "$2" --arg s "$3" --arg a "${4-gastown.dog-2}" --arg r "${5-gastown.dog}" '{id:$id, status:$s, priority:2, issue_type:"task", labels:["exec:auto"],
  metadata: ({"gc.session_name":"dog-x","gc.work_dir":"/w/gastown.dog-2","pilot.sling_for":$st} + (if $r == "" then {} else {"gc.routed_to":$r} end))}
  + (if $a == "" then {} else {assignee:$a} end) + (if $s == "closed" then {closed_at:"2026-12-11T14:41:43Z"} else {} end)'; }
# hq_put <story> <sling...> — o HQ com a story em story:in-flight e as slings no all.json (a story também, como o bd real a listaria)
hq_put() { local s="$1"; shift; put city inflight "$(jq -cn --argjson s "$s" '[$s]')"; put city all "$(printf '%s\n' "$s" "$@" | jq -cs '.')"; }

# run_rc '<código>' — roda o código num filho sob `set -uo pipefail`, depois das definições. Env do teste: RC_WA_MAX / RC_DOG_MAX · RC_RIGS_RAW='<json>' troca a lista de rigs · RC_EXTRA_RIG=<caminho> acrescenta um rig.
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
    [ "${RC_DOG_MAX+x}" = x ] && PILOT_DOG_POOL_MAX="$RC_DOG_MAX"
    PILOT_TEST_RARO_ACTIVE_SESSIONS=4; [ "${RC_DOG_MAX+x}" = x ] && PILOT_TEST_RARO_ACTIVE_SESSIONS="$RC_DOG_MAX"   # ga-dnap4dj.3: o teto vem das sessões ATIVAS (semente), não das vagas; RC_DOG_MAX segue como o número do teste
    _TOPUP_RIG_PATHS="$WORK/rig-wa
$WORK/rig-ps"
    [ -n "${RC_EXTRA_RIG:-}" ] && _TOPUP_RIG_PATHS="$_TOPUP_RIG_PATHS
$RC_EXTRA_RIG"
    _TOPUP_RIG_PATHS_JSON='{"rigs":[]}'
    [ "${RC_RIGS_RAW+x}" = x ] && _TOPUP_RIG_PATHS_JSON="$RC_RIGS_RAW"
    eval "$RARO_INIT"; _PRARO_T0=1
    eval "$FUNC_LABEL"; eval "$FUNC_TETO"; eval "$FUNC_PMAX"; eval "$FUNC_ACT"; eval "$FUNC_ACTT"; eval "$FUNC_POT"; eval "$FUNC_POB"; eval "$FUNC_COUNT"; eval "$FUNC_ADMIT"; eval "$FUNC_FULL"; eval "$FUNC_SAY"; eval "$FUNC_STAGE"; eval "$FUNC_NOTE"
    _pilot_priority_pool_bound_pre() { return 1; }
    eval "$1"
  ) 2>&1 | tail -"${RC_TAIL:-1}"
}
# o raro que o Pilot está julgando agora: de primeira vista (sem ponteiro de sling)
NEW="$(story ga-r-new '')"
DOG='_pilot_raro_cap_full_for "$JS" gastown.dog; echo "rc=$? n=$_PRARO_N teto=$_PRARO_TETO kind=${_PRARO_KIND:-}"'

echo "── (A) a forma real do HQ→dog: a rota mora na sling, não na bead raro (dog com 4 vagas → teto 1)"
reset; hq_put "$(story ga-r-live ga-s-live)" "$(sling ga-s-live ga-r-live in_progress gastown.dog-2 gastown.dog)"
r=$(JS="$NEW" RC_DOG_MAX=4 run_rc "$DOG")
[ "$r" = "rc=0 n=1 teto=1 kind=full" ] && ok "raro no HQ com a sling VIVA no dog (assignee gastown.dog-2): conta 1, segura — $r" || bad "story+sling viva não contou (a contagem cega leu 0): $r"
reset; hq_put "$(story ga-r-q ga-s-q)" "$(sling ga-s-q ga-r-q open '' gastown.dog)"
r=$(JS="$NEW" RC_DOG_MAX=4 run_rc "$DOG")
[ "$r" = "rc=0 n=1 teto=1 kind=full" ] && ok "sling na fila do dog (aberta, sem dono, gc.routed_to=gastown.dog): a vaga já está reservada, conta" || bad "sling esperando worker não contou: $r"
reset; hq_put "$(story ga-r-done ga-s-done '["gate:queued"]')" "$(sling ga-s-done ga-r-done closed gastown.dog-2 gastown.dog)"
r=$(JS="$NEW" RC_DOG_MAX=4 run_rc "$DOG")
[ "$r" = "rc=1 n=0 teto=1 kind=" ] && ok "sling FECHADA e story em gate:queued (o dog terminou, a bead espera o gate): não ocupa vaga, cabe" || bad "raro no gate segurou uma vaga: $r"
reset; hq_put "$(story ga-r-done ga-s-done)" "$(sling ga-s-done ga-r-done closed gastown.dog-2 gastown.dog)"
r=$(JS="$NEW" RC_DOG_MAX=4 run_rc "$DOG")
[ "$r" = "rc=1 n=0 teto=1 kind=" ] && ok "sling FECHADA que a story ainda aponta (o --all a devolve com status closed): o código confere o status e não a conta" || bad "sling fechada contada: $r"
reset; hq_put "$(story ga-r-x ga-s-x '["gate:queued"]')" "$(sling ga-s-x ga-r-x in_progress gastown.dog-2 gastown.dog)"
r=$(JS="$NEW" RC_DOG_MAX=4 run_rc "$DOG")
[ "$r" = "rc=1 n=0 teto=1 kind=" ] && ok "raro em gate:queued não conta nem com sling viva (já entregue ao gate)" || bad "gate:queued contou: $r"
reset
b1="$(story ga-r1 ga-s1)"; b2="$(story ga-r2 ga-s2)"; b3="$(story ga-r3 ga-s3)"
put city inflight "$(jq -cn --argjson a "$b1" --argjson b "$b2" --argjson c "$b3" '[$a,$b,$c]')"
put city all "$(printf '%s\n' "$b1" "$b2" "$b3" "$(sling ga-s1 ga-r1 in_progress gastown.dog-1 gastown.dog)" "$(sling ga-s2 ga-r2 in_progress gastown.dog-2 gastown.dog)" "$(sling ga-s3 ga-r3 closed gastown.dog-3 gastown.dog)" | jq -cs '.')"
r=$(JS="$NEW" RC_DOG_MAX=8 run_rc "$DOG"); n=$(bdcalls); ids=$(grep -c 'list --json --id ga-s1,ga-s2,ga-s3 ' "$WORK/bd.calls")
[ "$r" = "rc=0 n=2 teto=2 kind=full" ] && ok "3 raro com sling (2 vivas, 1 fechada), dog com 8 vagas: conta 2 (a fechada não), teto 2 → segura" || bad "3 raro, 2 slings vivas: $r"
[ "$n" = 7 ] && [ "$ids" = 1 ] && ok "as 3 slings se leem numa chamada só (bd list --id ga-s1,ga-s2,ga-s3): 6 listas dos stores + 1 = 7 chamadas" || bad "chamadas ao bd: $n (esperado 7), com a lista das slings: $ids"
reset; hq_put "$(story ga-r-wa ga-s-wa)" "$(sling ga-s-wa ga-r-wa in_progress wa-worker-1 wa-worker)"
r=$(JS="$NEW" RC_DOG_MAX=4 run_rc "$DOG"); w=$(JS="$(story ga-r-new2 '')" run_rc '_pilot_raro_cap_full_for "$JS" wa-worker; echo "rc=$? n=$_PRARO_N"')
[ "$r" = "rc=0 n=1 teto=1 kind=full" ] && [ "$w" = "rc=0 n=1" ] && ok "sling viva roteada ao wa-worker: a conta é uma só (ga-dnap4dj.3) — conta para o dog e para o wa-worker" || bad "atribuição da sling na conta única: dog=[$r] wa=[$w]"
reset; hq_put "$(story ga-r-kimi ga-s-kimi)" "$(sling ga-s-kimi ga-r-kimi in_progress kimi-worker-1 kimi-worker)"
r=$(JS="$NEW" RC_DOG_MAX=4 run_rc "$DOG")
[ "$r" = "rc=1 n=0 teto=1 kind=" ] && ok "sling viva roteada a quem não é worker dos 3 pools (kimi-worker): não conta" || bad "sling de fora dos 3 pools contou: $r"
reset; hq_put "$(jq -cn '{id:"ga-r-node",status:"in_progress",priority:3,issue_type:"bug",assignee:"dog-remote-1",labels:["raro-de:ga-src","story:approved","story:in-flight"],metadata:{"pilot.sling_bead":"ga-r-node","pilot.dispatched_at":"1796998332"}}')"
r=$(JS="$NEW" RC_DOG_MAX=4 run_rc "$DOG"); n=$(bdcalls)
[ "$r" = "rc=0 n=1 teto=1 kind=full" ] && [ "$n" = 6 ] && ok "raro do nó (assignee dog-remote-1, sling = ela mesma): CONTA no dog (o nó entra no teto, ga-5lb1rct) e sem ler sling nenhuma (6 chamadas)" || bad "raro do nó: $r, chamadas=$n"

echo "── (B) o terceiro estado: o que não se leu segura, e não vira «0 em curso» nem fica no cache"
reset; hq_put "$(story ga-r-live ga-s-live)" "$(sling ga-s-live ga-r-live in_progress gastown.dog-2 gastown.dog)"; : > "$WORK/city/id.fail"
r=$(JS="$NEW" RC_DOG_MAX=4 RC_TAIL=1 run_rc '_pilot_raro_cap_full_for "$JS" gastown.dog; echo "rc=$? n=[$_PRARO_N] kind=${_PRARO_KIND:-} why=[$_PRARO_WHY]"')
case "$r" in "rc=0 n=[] kind=unread why=[contagem de raro em curso"*"slings das raro em curso nao se leram"*) ok "bd list --id falhando: NÃO SEI, segura (kind=unread), n vazio, e o motivo diz que a leitura FALHOU (não «sling ausente»: o mesmo kind, outra causa) — $r" ;; *) bad "falha na leitura da sling liberou ou mentiu: $r" ;; esac
rm -f "$WORK/city/id.fail"
r=$(JS="$NEW" RC_DOG_MAX=4 run_rc "$DOG")
[ "$r" = "rc=0 n=1 teto=1 kind=full" ] && ok "a falha não foi cacheada como 0: a pergunta seguinte da MESMA varredura relê e conta 1" || bad "falha ficou no cache: $r"
reset; hq_put "$(story ga-r-live ga-s-live)" "$(sling ga-s-live ga-r-live in_progress gastown.dog-2 gastown.dog)"; : > "$WORK/city/id.junk"
r=$(JS="$NEW" RC_DOG_MAX=4 run_rc "$DOG")
[ "$r" = "rc=0 n= teto=1 kind=unread" ] && ok "bd list --id que responde algo que não é JSON: NÃO SEI, segura" || bad "lixo na leitura da sling: $r"
reset; hq_put "$(story ga-r-live ga-s-live)" "$(sling ga-s-live ga-r-live in_progress '' '')"
r=$(JS="$NEW" RC_DOG_MAX=4 run_rc '_pilot_raro_cap_full_for "$JS" gastown.dog; echo "rc=$? kind=${_PRARO_KIND:-} why=[$_PRARO_WHY]"')
case "$r" in "rc=0 kind=unread why=[contagem de raro em curso"*"sem rota"*) ok "sling VIVA sem gc.routed_to e sem dono: não dá para dizer de que pool é — segura" ;; *) bad "sling viva sem rota nem dono liberou: $r" ;; esac
reset; hq_put "$(story ga-r-live ga-s-live)" "$(sling ga-s-live ga-r-live in_progress gastown.dog-2 gastown.dog | jq -c 'del(.status)')"
r=$(JS="$NEW" RC_DOG_MAX=4 run_rc "$DOG")
[ "$r" = "rc=0 n= teto=1 kind=unread" ] && ok "sling sem o campo status: ilegível, segura (não é 'fechada')" || bad "sling sem status: $r"
for tc in '{"rigs":[]}|1' '{"ok":false,"error":"boom"}|0' '{"rigs":{}}|0' '[]|0' 'null|0' '"x"|0'; do
  js="${tc%|*}"; want="${tc##*|}"; reset
  r=$(JS="$NEW" RC_DOG_MAX=4 RC_RIGS_RAW="$js" run_rc '_pilot_raro_cap_full_for "$JS" gastown.dog; echo "rc=$?"')
  [ "$r" = "rc=$want" ] && ok "lista de rigs $js → $([ "$want" = 1 ] && echo 'lista completa (vazia é válida): cabe' || echo 'sem .rigs array: não sei, segura')" || bad "lista de rigs $js: $r"
done
reset; mkdir -p "$WORK/ndir"; : > "$WORK/ndir/arquivo"
r=$(JS="$NEW" RC_DOG_MAX=4 RC_EXTRA_RIG="$WORK/ndir/arquivo" run_rc '_pilot_raro_cap_full_for "$JS" gastown.dog; echo "rc=$? kind=${_PRARO_KIND:-} why=[$_PRARO_WHY]"')
case "$r" in "rc=0 kind=unread why=[contagem de raro em curso"*"diretorio"*) ok "rig da lista que não é diretório: o store não foi lido, segura (não é «0 nesse store»)" ;; *) bad "rig que não é diretório foi pulado em silêncio: $r" ;; esac

echo "── (C) a varredura seguinte vê o raro que a anterior despachou (o teto é de raro EM CURSO, não por varredura)"
reset
r=$(JS="$NEW" RC_DOG_MAX=4 run_rc '
  if _pilot_raro_cap_full_for "$JS" gastown.dog; then echo "varredura 1: segura"; else _pilot_raro_admit gastown.dog; read -r k n < "$PILOT_RARO_STATE_DIR/all.n"; echo "v1 admite (n=$n)"; fi')
[ "$r" = "v1 admite (n=1)" ] && ok "varredura 1: nada em curso, a primeira raro é admitida" || bad "varredura 1: $r"
# o Pilot despachou: a story ganhou story:in-flight e a sling nasceu aberta e roteada ao dog; na varredura seguinte (outra chave) a contagem começa do zero e tem de achá-la
hq_put "$(story ga-r-new ga-s-new)" "$(sling ga-s-new ga-r-new open '' gastown.dog)"
r=$(JS="$(story ga-r-other '')" RC_DOG_MAX=4 run_rc '_PRARO_T0=2; _pilot_raro_cap_full_for "$JS" gastown.dog; echo "rc=$? n=$_PRARO_N kind=${_PRARO_KIND:-}"')
[ "$r" = "rc=0 n=1 kind=full" ] && ok "varredura 2 (sem cache): a raro despachada na 1 está em curso, a segunda é segurada" || bad "a varredura 2 recomeçou do zero (o teto virou 'por varredura'): $r"

echo "── (D) o que já valia continua: rota/dono na própria bead, e raro no gate não ocupa vaga"
reset; put city inprog "$(jq -cn '[{id:"ga-r-back",status:"in_progress",priority:3,issue_type:"bug",assignee:"gastown.dog-3",labels:["raro-de:ga-src","gate:needs-fix"],metadata:{"gc.routed_to":"gastown.dog"}}]')"
r=$(JS="$NEW" RC_DOG_MAX=4 run_rc "$DOG")
[ "$r" = "rc=0 n=1 teto=1 kind=full" ] && ok "raro devolvida pelo gate e pega pelo dog (a própria bead roteada ao dog e com dono gastown.dog-3): conta" || bad "forma devolvida pelo gate: $r"
reset; put rig-wa inflight "$(jq -cn '[{id:"wa-r1",status:"open",priority:3,issue_type:"bug",assignee:"wa-worker-1",labels:["raro-de:wa-src","story:in-flight"],metadata:{"gc.routed_to":"wa-worker","pilot.sling_bead":"wa-r1"}}]')"
r=$(JS="$(story wa-r-new '')" run_rc '_pilot_raro_cap_full_for "$JS" wa-worker; echo "rc=$? n=$_PRARO_N"')
[ "$r" = "rc=0 n=1" ] && ok "rig-native (rota e dono na própria bead, sling = ela mesma): conta, sem ler sling" || bad "rig-native: $r"
for gl in gate:queued gate:reviewing gate:passed; do
  reset; put rig-wa inflight "$(jq -cn --arg g "$gl" '[{id:"wa-r1",status:"open",priority:3,issue_type:"bug",labels:["raro-de:wa-src","story:in-flight",$g],metadata:{"gc.routed_to":"wa-worker","pilot.sling_bead":"wa-r1"}}]')"
  r=$(JS="$(story wa-r-new '')" run_rc '_pilot_raro_cap_full_for "$JS" wa-worker; echo "rc=$? n=$_PRARO_N"')
  [ "$r" = "rc=1 n=0" ] && ok "rig-native com $gl (o worker já entregou ao gate): não ocupa vaga, cabe" || bad "$gl contou como vaga: $r"
done
reset; b="$(story ga-r-dup ga-s-dup)"; put city inprog "$(jq -cn --argjson b "$b" '[$b | .status = "in_progress"]')"; put city inflight "$(jq -cn --argjson b "$b" '[$b]')"
put city all "$(printf '%s\n' "$b" "$(sling ga-s-dup ga-r-dup in_progress gastown.dog-2 gastown.dog)" | jq -cs '.')"
r=$(JS="$NEW" RC_DOG_MAX=8 run_rc "$DOG")
[ "$r" = "rc=1 n=1 teto=2 kind=" ] && ok "a mesma raro nas duas listas (in_progress e story:in-flight) conta UMA vez: 8 vagas → teto 2, 1 em curso, cabe" || bad "raro duplicada nas duas listas: $r"
reset; hq_put "$(story ga-feat ga-s-feat | jq -c '.labels |= map(select(startswith("raro-de:") | not))')" "$(sling ga-s-feat ga-feat in_progress gastown.dog-2 gastown.dog)"
r=$(JS="$NEW" RC_DOG_MAX=4 run_rc "$DOG")
[ "$r" = "rc=1 n=0 teto=1 kind=" ] && ok "feature com sling viva no dog não é raro: não conta" || bad "feature contada como raro: $r"

echo "── (E) contabilidade: «não li» não é fila de capacidade (precedente ga-oa004t: 'a dead session list is not a busy pool')"
reset
r=$(JS="$NEW" RC_DOG_MAX=abc run_rc '_pilot_raro_cap_full_for "$JS" gastown.dog; echo "rc=$? kind=${_PRARO_KIND:-}"')
[ "$r" = "rc=0 kind=unread" ] && ok "vagas ilegíveis: kind=unread" || bad "vagas ilegíveis: $r"
reset
emit() { # emit '<resultado>' — roda o evento pilot_sweep com uma bead que terminou assim e imprime «queued_pool_cap failed_other»
  : > "$WORK/pilot.log"
  ( set -uo pipefail; PATH="$SANDBOX_PATH"; warn() { :; }; DRY_RUN=0; PILOT_LOG="$WORK/pilot.log"; SMALL_SLOTS=1; BIG_SLOTS=0; _pool_saturated_sweep=0; _PILOT_HALT=""; _PY_SCANNED=0; _PY_BLIND=""
    SWEEP_OUTCOMES="ga-x"$'\t'"1"$'\t'"$1"$'\n'; eval "$FUNC_EMIT"; _pilot_sweep_emit ) >/dev/null 2>&1
  jq -r '"\(.queued_pool_cap) \(.failed_other)"' "$WORK/pilot.log" 2>/dev/null || echo erro; }
[ "$(emit raro_cap_queued)" = "1 0" ] && ok "pilot_sweep: raro_cap_queued (teto cheio) = queued_pool_cap" || bad "pilot_sweep raro_cap_queued: $(emit raro_cap_queued)"
[ "$(emit raro_cap_unread)" = "0 1" ] && ok "pilot_sweep: raro_cap_unread (não li) = failed_other, fora de queued_pool_cap" || bad "pilot_sweep raro_cap_unread: $(emit raro_cap_unread)"
DO="$(fn_src dispatch_one)"; DL="$(fn_src dispatch_lane)"
ln_of() { awk -v pat="$1" 'index($0, pat) { print NR; exit }' <<<"$2"; }   # here-string, não pipe: com pipefail, `printf | grep -q` numa função de 300 KB morre de SIGPIPE e dá falso negativo
RB="$(awk '/_pilot_raro_cap_full_for "\$STORY" "\$_raro_pool"/ { f = 1 } f { print } f && /^    fi$/ { exit }' <<<"$DO")"
k=$(ln_of '"${_PRARO_KIND:-}" = "unread"' "$RB"); rc=$(ln_of '_pilot_release_count_unreadable "$STORY_ID" "$STORY_BEAD_CITY" "$BUILDER_TARGET"' "$RB"); ur=$(ln_of 'DISPATCH_RESULT="raro_cap_unread"' "$RB")
dq=$(ln_of '_pilot_capacity_queued "$STORY_ID"' "$RB"); qq=$(ln_of 'DISPATCH_RESULT="raro_cap_queued"' "$RB"); rq=$(ln_of '_pilot_release_pool_cap_queued "$STORY_ID" "$STORY_BEAD_CITY" "$BUILDER_TARGET"' "$RB")
{ [ -n "$k" ] && [ -n "$rc" ] && [ -n "$ur" ] && [ -n "$dq" ] && [ -n "$qq" ] && [ -n "$rq" ] && [ "$k" -lt "$rc" ] && [ "$rc" -lt "$ur" ] && [ "$ur" -lt "$dq" ] && [ "$dq" -lt "$qq" ] && [ "$qq" -lt "$rq" ]; } \
  && ok "dispatch_one: teto que não se leu (condição na linha $k) solta a claim como a contagem de sessões ilegível (linha $rc) e diz raro_cap_unread (linha $ur); só depois vêm a fila do DRY_RUN do teto cheio (_pilot_capacity_queued, linha $dq; resultado, linha $qq) e a soltura de fila (linha $rq)" \
  || bad "dispatch_one: ramo raro_cap_unread fora de ordem ou ausente (condição=$k release=$rc resultado=$ur dry-fila=$dq dry-resultado=$qq solta-fila=$rq)"
LB="$(printf '%s\n' "$DL" | awk '/_pilot_raro_cap_full_for "\$pick"/ { f = 1 } f { print } f && /^    fi$/ { exit }')"
k=$(ln_of '"${_PRARO_KIND:-}" = "unread"' "$LB"); u=$(ln_of '"raro_cap_unread"' "$LB"); nq=$(ln_of 'NONQUEUE_FAILS=$((NONQUEUE_FAILS + 1))' "$LB"); q=$(ln_of '_pilot_note_pool_cap_queued "$pick_id"' "$LB")
{ [ -n "$k" ] && [ -n "$u" ] && [ -n "$nq" ] && [ -n "$q" ] && [ "$k" -lt "$u" ] && [ "$u" -lt "$q" ] && [ "$nq" -lt "$q" ]; } \
  && ok "dispatch_lane: no pulo pré-claim, raro cujo teto não se leu (condição na linha $k) é anotada raro_cap_unread (linha $u) e conta em NONQUEUE_FAILS (linha $nq) ANTES de qualquer _pilot_note_pool_cap_queued (linha $q): o Step 5 vê a varredura que não despachou por falta de leitura" \
  || bad "dispatch_lane: o ramo raro_cap_unread do pulo pré-claim não existe como deve (kind=$k unread=$u NONQUEUE=$nq fila=$q)"

echo "── (F) rótulo ilegível não segura e não passa calado"
reset
r=$(JS='{"id":"ga-x","labels":null}' run_rc '_pilot_raro_cap_full_for "$JS" wa-worker; echo "rc=$?"'); l=$(grep -c 'ga-dnap4dj.1: ga-x .*rotulos' "$WORK/lines.txt" 2>/dev/null || echo 0)
[ "$r" = "rc=1" ] && [ "$l" = 1 ] && ok "labels null: segue (rc 1, como o work-order.sh) e a linha do log diz que o rótulo não se leu" || bad "rótulo ilegível: rc=[$r] linhas de log=$l"

echo
echo "RESULT $FAIL/$((PASS+FAIL)) falhas"

# ── CONTROLE NEGATIVO: cada guarda desligada numa cópia do dispatcher tem que reprovar este arquivo (rc 1 = uma asserção falhou; rc 2 = o mutante quebrou o bloco: não vale) ──────────────────
# A tabela vive num python embutido (âncoras multilinha em aspas de bash são um convite ao erro): cada trecho tem de aparecer EXATAMENTE 1 vez, a cópia tem de passar `bash -n` (mutante que quebra a
# sintaxe reprova por acidente) e roda com o MESMO bash deste teste. A linha impressa é o ✗ que o matou: dá para conferir que foi o cenário projetado e não outro.
if [ -z "${RSHAPE_MUTANT:-}" ] && [ -z "${RSHAPE_NO_MUTANTS:-}" ] && [ "$FAIL" = 0 ]; then
  cat > "$WORK/mutants.py" <<'PY'
import os, subprocess, sys
dispatcher, test, work, bash = sys.argv[1:5]
M = [
    ("sling-ignorada", 'elif $sl[$c.sling] == null then "ausente"', 'elif true then "no"'),
    ("sling-que-falha-liberava", '|| { _PRARO_UNREAD="slings das raro em curso nao se leram"; return 1; }', '|| _sl="[]"'),
    ("sling-fechada-contada", 'elif ($sl[$c.sling].status == "closed") or ($sl[$c.sling].status == "done") then "no"', 'elif false then "no"'),
    ("sling-sem-rota-liberava", 'if ($sr == "") and ($so == "") then "sem-rota"', 'if false then "sem-rota"'),
    ("gate-queued-contado", '. == "gate:queued" or ', ''),
    ("gate-reviewing-contado", ' or . == "gate:reviewing"', ''),
    ("gate-passed-contado", ' or . == "gate:passed"', ''),
    ("lista-de-rigs-sem-array", "jq -e '(.rigs | type) == \"array\"'", "jq -e 'true'"),
    ("store-ausente-pulado", '[ -d "$_st" ] || { _PRARO_UNREAD="store $_st nao e diretorio"; return 1; }', '[ -d "$_st" ] || continue'),
    ("pool-da-sling-ignorado", 'elif mine($sr; $so) then "yes"', 'elif true then "yes"'),
    ("rota-da-propria-bead-perdida", 'if mine($c.routed; $c.assignee) then "yes"', 'if false then "yes"'),
    ("sem-unique-por-id", '[ .[] | select(.v == "yes") | .id ] | unique | length', '[ .[] | select(.v == "yes") | .id ] | length'),
    ("sling-sem-status-nao-e-ilegivel", '((.status | type) != "string")', 'false'),
    ("kind-ativas-vira-full", 'if ! _pilot_raro_active_count; then\n    _PRARO_KIND="unread"', 'if ! _pilot_raro_active_count; then\n    _PRARO_KIND="full"'),
    ("kind-contagem-vira-full", 'if ! _pilot_raro_in_flight_count; then\n    _PRARO_KIND="unread"', 'if ! _pilot_raro_in_flight_count; then\n    _PRARO_KIND="full"'),
    ("lane-unread-vira-fila", 'if [ "${_PRARO_KIND:-}" = "unread" ]; then\n        _pilot_raro_hold_say "$pick_id"', 'if false; then\n        _pilot_raro_hold_say "$pick_id"'),
    ("one-unread-vira-fila", 'if [ "${_PRARO_KIND:-}" = "unread" ]; then\n        if [ "$DRY_RUN" = "1" ]; then', 'if false; then\n        if [ "$DRY_RUN" = "1" ]; then'),
    ("rotulo-ilegivel-calado", 'log "ga-dnap4dj.1: ${_bid:-?} tem rotulos', ': "ga-dnap4dj.1: ${_bid:-?} tem rotulos'),
    ("dry-run-sem-fila", '_pilot_capacity_queued "$STORY_ID"\n        DISPATCH_RESULT="raro_cap_queued"', 'DISPATCH_RESULT="raro_cap_queued"'),
    ("so-a-primeira-sling", '--id "$_sids" --all -n 0', '--id "${_sids%%,*}" --all -n 0'),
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
    r = subprocess.run([bash, test], capture_output=True, text=True, timeout=300, env=dict(os.environ, RSHAPE_MUTANT="1", PILOT_DISPATCHER_PATH=copy))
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
