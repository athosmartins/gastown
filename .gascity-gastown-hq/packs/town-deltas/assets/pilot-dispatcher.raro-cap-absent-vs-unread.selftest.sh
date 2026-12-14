#!/usr/bin/env bash
# pilot-dispatcher.raro-cap-absent-vs-unread.selftest.sh — ga-0nwdkb9: os 2 achados RARO que o gate deixou em ga-dnap4dj.1 (run do gate ga-09tn2dw)
#
# Os dois são o mesmo erro em dois lugares, e o resultado errado é sempre o que LIBERA o raro: uma leitura que pode voltar vazia e uma que pode falhar saem com o mesmo valor.
#   (1) _pilot_raro_in_flight_count lia as slings com `bd list --id` sem --all. O bd só devolve as NÃO fechadas, então «a sling fechada» e «a sling que o store não tem» (store cego que responde []
#       com rc 0, sling noutro store, sling apagada) somavam o mesmo 0, e esse 0 ia para o cache da varredura. Com --all a fechada volta (status closed: libera a vaga) e a que não volta é NÃO SEI.
#   (2) _pilot_raro_pool_max gastown.dog cai no teto do motor quando _pilot_raro_dog_max_from_city não imprime nada, e o leitor não imprimia nada para «sem bloco do dog» E para «dois valores
#       diferentes», «city.toml que não se lê» e «valor que não é número»: o NÃO SEI virava «sem bloco» e o teto do motor entrava no lugar, calado. Agora o leitor sai 1 nesses casos e o teto segura.
#
# Contents
#   O que prova · Como roda
#
# O QUE PROVA: S1-S7 a leitura das slings (ausente segura; fechada continua liberando; a rota da própria bead vale antes de ler a sling; o NÃO SEI não vai ao cache; o id no motivo sai saneado) · C1-C7 o leitor do city.toml
#   e o que o teto do dog faz com ele (ambíguo, ilegível e valor que não é número seguram) · C8-C14 controles: sem city.toml, sem bloco do dog, bloco sem a chave, mesmo valor em dois blocos, o botão
#   PILOT_DOG_POOL_MAX, o max de OUTRO agente e a chave antes do name seguem como eram.
# COMO RODA: as funções saem VERBATIM do dispatcher (awk) e rodam num shell filho; `bd` é um executável falso num PATH sem o de verdade. Ele imita o bd REAL: sem --all só devolve as não fechadas (medido
#   no atalho do nó em 11/12: a viva veio, a fechada e a inexistente não); com --all devolve todas, e esta metade NÃO foi medida ao vivo (o atalho do nó recusa --all): vem do uso em produção de
#   scripts/worktree-reaper.sh e de scripts/pilot-missing-route-watchdog.sh (_bead_recheck_status separa «closed» de «gone» pelo `list --id --all`). A última linha é `RESULTADO falhas=N de M: <ids>`. Contra o dispatcher de antes do conserto S1 S2 S3 S6 S7 C1-C7 reprovam;
#   o resto são controles que o conserto errado (liberar tudo, ou segurar tudo) quebra.
# Variáveis: PILOT_DISPATCHER_PATH · ABS_MUTANT=1 (para no 1º ✗: a bancada de mutantes)
set -uo pipefail
SELF_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
DISPATCHER="${PILOT_DISPATCHER_PATH:-$SELF_DIR/pilot-dispatcher.sh}"
PASS=0; FAIL=0; FAILED=""
ok()  { PASS=$((PASS+1)); [ -n "${ABS_MUTANT:-}" ] || echo "  ✓ $1 $2"; }
bad() { FAIL=$((FAIL+1)); FAILED="${FAILED:+$FAILED,}$1"; echo "  ✗ $1 $2"; [ -z "${ABS_MUTANT:-}" ] || { echo "RESULTADO falhas=$FAIL de $((PASS+FAIL)): $FAILED"; exit 1; }; }
[ -f "$DISPATCHER" ] || { echo "FATAL: dispatcher not found at $DISPATCHER" >&2; exit 2; }
. "$SELF_DIR/selftest-sandbox-path.lib.sh" || { echo "FATAL: cannot source $SELF_DIR/selftest-sandbox-path.lib.sh" >&2; exit 2; }

fn_src() { awk -v n="$1" '$0 ~ "^"n"\\(\\) *\\{"{f=1} f{print} f&&/^}$/{exit}' "$DISPATCHER"; }
need_fn() { local s; s="$(fn_src "$1")"; [ -n "$s" ] || { echo "FATAL: $1() not found in $DISPATCHER (ga-dnap4dj.1 not applied: o teto de raro nao existe)" >&2; exit 2; }; printf '%s' "$s"; }
# has_all <texto> <trecho>... — todos os trechos aparecem no texto
has_all() { local h="$1" p; shift; for p in "$@"; do case "$h" in *"$p"*) ;; *) return 1 ;; esac; done; return 0; }

WORK="$(mktemp -d "${TMPDIR:-/tmp}/pilot-raro-absent.XXXXXX")"
trap 'chmod -R u+rwX "$WORK" 2>/dev/null; rm -rf "$WORK"' EXIT
mkdir -p "$WORK/bin" "$WORK/city" "$WORK/rig-wa" "$WORK/state"
sandbox_path_init "$WORK" jq timeout mkdir dirname cat date grep sed mv rm wc tr head awk || exit 2

FUNC_LABEL="$(need_fn _pilot_raro_label_state)"; FUNC_TETO="$(need_fn _pilot_raro_teto)"; FUNC_PMAX="$(need_fn _pilot_raro_pool_max)"; FUNC_ACT="$(need_fn _pilot_raro_active_count)"; FUNC_ACTT="$(need_fn _pilot_raro_active_templates)"; FUNC_READER="$(need_fn _pilot_raro_dog_max_from_city)"
FUNC_POT="$(need_fn _pilot_raro_pool_of_target)"; FUNC_POB="$(need_fn _pilot_raro_pool_of_bead)"; FUNC_COUNT="$(need_fn _pilot_raro_in_flight_count)"
FUNC_ADMIT="$(need_fn _pilot_raro_admit)"; FUNC_FULL="$(need_fn _pilot_raro_cap_full_for)"; FUNC_SAY="$(need_fn _pilot_raro_hold_say)"
RARO_INIT="$(grep -E '^_PRARO_(T0|N|POOL|ACTIVE|TETO|WHY)=' "$DISPATCHER")"
[ "$(printf '%s\n' "$RARO_INIT" | grep -c .)" = 6 ] || { echo "FATAL: _PRARO_* initialisers not found in $DISPATCHER" >&2; exit 2; }

# bd falso (executável de verdade) que imita o bd REAL: `list --id` só devolve as NÃO fechadas, e com --all devolve também as fechadas. all.json = todas as beads do store, de qualquer status;
# id.blind = o store responde [] com rc 0 a qualquer `list --id` (cego ou atrasado); bd.fail = falha; inprog.json / inflight.json = as duas listas por store.
cat > "$WORK/bin/bd" <<'EOF'
#!/usr/bin/env bash
W="${SELFTEST_WORK:?}"
store=""; if [ "${1:-}" = "-C" ]; then store="$2"; shift 2; fi
echo "$store $*" >> "$W/bd.calls"
[ -f "$store/bd.fail" ] && { echo "boom" >&2; exit 1; }
args="$*"
case "$args" in
  "list --json --id "*)
    [ -f "$store/id.blind" ] && { echo '[]'; exit 0; }
    ids="${args#list --json --id }"; ids="${ids%% *}"   # nunca ${*#…}: a remoção de prefixo vale para CADA parâmetro posicional, não para a string junta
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

reset() { rm -f "$WORK"/bd.calls "$WORK"/lines.txt "$WORK"/*/inprog.json "$WORK"/*/inflight.json "$WORK"/*/all.json "$WORK"/*/id.blind "$WORK"/*/bd.fail; rm -rf "$WORK/state"; mkdir -p "$WORK/state"; }
put() { printf '%s\n' "$3" > "$WORK/$1/$2.json"; }   # put <store> <inprog|inflight|all> '<array json>'
# story <id> <sling> [rótulos extras (array json)] — a raro do HQ como ga-fuxjvbl: sem assignee, sem gc.routed_to, em curso; a rota está na sling (sling vazio = sem ponteiro)
story() { jq -cn --arg id "$1" --arg sl "$2" --argjson x "${3:-[]}" '{id:$id, status:"open", priority:3, issue_type:"bug",
  labels: (["ctx:ready","exec:auto","lane:small","pilot:dispatched","raro-de:ga-src","story:approved","story:in-flight"] + $x),
  metadata: ({"gc.session_name":"dog-x","gc.work_dir":"/w/gastown.dog-2","pilot.dispatched_at":"1796998332"} + (if $sl == "" then {} else {"pilot.sling_bead":$sl} end))}'; }
# sling <id> <story> <status> [assignee] [gc.routed_to] — a sling como ga-5fa140f; "" tira o campo
sling() { jq -cn --arg id "$1" --arg st "$2" --arg s "$3" --arg a "${4-gastown.dog-2}" --arg r "${5-gastown.dog}" '{id:$id, status:$s, priority:2, issue_type:"task", labels:["exec:auto"],
  metadata: ({"gc.session_name":"dog-x","gc.work_dir":"/w/gastown.dog-2","pilot.sling_for":$st} + (if $r == "" then {} else {"gc.routed_to":$r} end))}
  + (if $a == "" then {} else {assignee:$a} end) + (if $s == "closed" then {closed_at:"2026-12-11T14:41:43Z"} else {} end)'; }
# hq_put <story...> — o HQ com as stories em story:in-flight e, em all.json, as stories e as slings que o teste puser (hq_all depois)
hq_inflight() { put city inflight "$(printf '%s\n' "$@" | jq -cs '.')"; }
hq_all()      { put city all "$(printf '%s\n' "$@" | jq -cs '.')"; }

# run_rc '<código>' — roda o código num filho sob `set -uo pipefail`, depois das definições. Env do teste: RC_DOG_MAX (o botão PILOT_DOG_POOL_MAX) · RC_ENGINE (o teto efetivo do motor, que o teste põe numa função)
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
    [ "${RC_DOG_MAX+x}" = x ] && PILOT_DOG_POOL_MAX="$RC_DOG_MAX"
    PILOT_TEST_RARO_ACTIVE_SESSIONS=4; [ "${RC_DOG_MAX+x}" = x ] && PILOT_TEST_RARO_ACTIVE_SESSIONS="$RC_DOG_MAX"   # ga-dnap4dj.3: o teto vem das sessões ATIVAS (semente), não das vagas; RC_DOG_MAX segue como o número do teste
    [ "${RC_ENGINE+x}" = x ] && pool_ceiling_engine_cap() { printf '%s' "$RC_ENGINE"; }
    _TOPUP_RIG_PATHS="$WORK/rig-wa"; _TOPUP_RIG_PATHS_JSON='{"rigs":[]}'
    eval "$RARO_INIT"; _PRARO_T0=1
    eval "$FUNC_LABEL"; eval "$FUNC_TETO"; eval "$FUNC_PMAX"; eval "$FUNC_ACT"; eval "$FUNC_ACTT"; eval "$FUNC_READER"; eval "$FUNC_POT"; eval "$FUNC_POB"; eval "$FUNC_COUNT"; eval "$FUNC_ADMIT"; eval "$FUNC_FULL"; eval "$FUNC_SAY"
    _pilot_priority_pool_bound_pre() { return 1; }
    eval "$1"
  ) 2>&1 | tail -1
}
NEW="$(story ga-r-new '')"   # o raro que o Pilot está julgando agora: de primeira vista (sem ponteiro de sling)
DOG='_pilot_raro_cap_full_for "$JS" gastown.dog; echo "rc=$? n=[$_PRARO_N] teto=$_PRARO_TETO kind=${_PRARO_KIND:-} why=[$_PRARO_WHY]"'
LIVE='"gastown.dog-2" "gastown.dog"'

echo "── (S) a sling que a story aponta: fechada libera a vaga; ausente do store é NÃO SEI e segura (dog com 4 vagas → teto 1)"
reset; s="$(story ga-r-gone ga-s-gone)"; hq_inflight "$s"; hq_all "$s"
r=$(JS="$NEW" RC_DOG_MAX=4 run_rc "$DOG")
has_all "$r" "rc=0 n=[]" "kind=unread" "ga-s-gone" "ga-r-gone" "ausente" && ok S1 "sling que o store não tem (nem viva, nem fechada): NÃO SEI, segura e nomeia a sling e a raro — $r" || bad S1 "sling ausente do store liberou o raro (somou 0): $r"
reset; s="$(story ga-r-live ga-s-live)"; hq_inflight "$s"; hq_all "$s" "$(sling ga-s-live ga-r-live in_progress gastown.dog-2 gastown.dog)"; : > "$WORK/city/id.blind"
r=$(JS="$NEW" RC_DOG_MAX=4 run_rc "$DOG")
has_all "$r" "rc=0 n=[]" "kind=unread" "ga-s-live" "ausente" && ok S2 "store cego (list --id responde [] com rc 0) sobre uma sling que existe e está viva: NÃO SEI, segura — $r" || bad S2 "store cego liberou o raro (a sling viva sumiu da conta): $r"
reset; a="$(story ga-r-a ga-s-a)"; b="$(story ga-r-b ga-s-b)"; hq_inflight "$a" "$b"; hq_all "$a" "$b" "$(sling ga-s-a ga-r-a in_progress gastown.dog-1 gastown.dog)"
r=$(JS="$NEW" RC_DOG_MAX=8 run_rc "$DOG")
has_all "$r" "rc=0 n=[]" "kind=unread" "ga-s-b" && ok S3 "uma raro com sling viva (conta 1) e outra com sling ausente: a que não se leu pode ser do dog, então o total é NÃO SEI (8 vagas → teto 2; sem isto cabia) — $r" || bad S3 "a sling ausente de uma raro não mexeu na conta (teto 2, contou o que leu): $r"
reset; s="$(story ga-r-done ga-s-done)"; hq_inflight "$s"; hq_all "$s" "$(sling ga-s-done ga-r-done closed gastown.dog-2 gastown.dog)"
r=$(JS="$NEW" RC_DOG_MAX=4 run_rc "$DOG")
[ "$r" = "rc=1 n=[0] teto=1 kind= why=[]" ] && ok S4 "sling FECHADA (volta com status closed, pelo --all): não ocupa vaga, cabe" || bad S4 "sling fechada segurou ou sumiu da conta: $r"
reset; s="$(story ga-r-own ga-s-gone | jq -c '.assignee = "gastown.dog-2" | .metadata["gc.routed_to"] = "gastown.dog"')"; hq_inflight "$s"; hq_all "$s"
r=$(JS="$NEW" RC_DOG_MAX=4 run_rc "$DOG")
has_all "$r" "rc=0 n=[1]" "kind=full" && ok S5 "a rota e o dono da PRÓPRIA bead valem antes de ler a sling: sling ausente não atrapalha a que já se sabe do dog (conta 1) — $r" || bad S5 "rota própria perdeu para a sling ausente: $r"
reset; s="$(story ga-r-live ga-s-live)"; hq_inflight "$s"; hq_all "$s" "$(sling ga-s-live ga-r-live in_progress gastown.dog-2 gastown.dog)"; : > "$WORK/city/id.blind"
r1=$(JS="$NEW" RC_DOG_MAX=4 run_rc "$DOG"); rm -f "$WORK/city/id.blind"
r2=$(JS="$NEW" RC_DOG_MAX=4 run_rc "$DOG")
has_all "$r1" "kind=unread" && has_all "$r2" "rc=0 n=[1]" "kind=full" && ok S6 "o NÃO SEI não vai ao cache da varredura: o store volta e a pergunta seguinte da MESMA varredura relê e conta 1 — $r2" || bad S6 "o 0 de uma leitura que não respondeu ficou no cache: 1ª [$r1] 2ª [$r2]"
reset; s="$(story ga-r-odd 'ga-s bad'$'\n''id')"; hq_inflight "$s"; hq_all "$s"
r=$(JS="$NEW" RC_DOG_MAX=4 run_rc "$DOG")
has_all "$r" "kind=unread" "sling ga-s?bad?id apontada pela raro ga-r-odd" && ok S7 "o id da sling vem de metadado de bead e vai para uma linha de log: espaço e quebra de linha saem saneados (ga-s?bad?id), não forjam outra linha — $r" || bad S7 "id de sling com espaço e quebra de linha foi para o motivo sem sanear: $r"

echo "── (C) o city.toml do dog: ambíguo, ilegível e valor que não é número são NÃO SEI (rc 1, nada impresso) e o teto não cai no do motor; ausente continua caindo"
RD='o=$(_pilot_raro_dog_max_from_city); rc=$?; echo "[$o] rc=$rc"'
PM='o=$(_pilot_raro_pool_max gastown.dog); echo "[$o]"'
toml()   { rm -rf "$WORK/city/city.toml"; cat > "$WORK/city/city.toml"; }
notoml() { rm -rf "$WORK/city/city.toml"; }
toml <<'EOF'
[[patches.agent]]
name = "gastown.dog"
max_active_sessions = 3

[[patches.agent]]
name = "gastown.dog"
max_active_sessions = 6
EOF
r=$(run_rc "$RD"); [ "$r" = "[] rc=1" ] && ok C1 "dois valores DIFERENTES em blocos do dog: o leitor diz NÃO SEI (rc 1, nada impresso), não «sem bloco»" || bad C1 "valores divergentes: $r"
notoml; mkdir "$WORK/city/city.toml"
r=$(run_rc "$RD"); [ "$r" = "[] rc=1" ] && ok C2 "city.toml que existe mas não é arquivo (pasta): não se lê, rc 1" || bad C2 "city.toml que não é arquivo: $r"
if [ "$(id -u)" = 0 ]; then ok C3 "(pulado: como root o chmod 000 não impede a leitura)"; else
  toml <<'EOF'
[[patches.agent]]
name = "gastown.dog"
max_active_sessions = 3
EOF
  chmod 000 "$WORK/city/city.toml"
  r=$(run_rc "$RD"); [ "$r" = "[] rc=1" ] && ok C3 "city.toml sem permissão de leitura: não se lê, rc 1 (não é «sem bloco»)" || bad C3 "city.toml sem permissão: $r"
fi
toml <<'EOF'
[[patches.agent]]
name = "gastown.dog"
max_active_sessions = "4"
EOF
r=$(run_rc "$RD"); [ "$r" = "[] rc=1" ] && ok C4 "a chave do dog está lá mas o valor não é número (\"4\"): não se lê, rc 1 (não é «sem a chave»)" || bad C4 "valor que não é número: $r"
toml <<'EOF'
[[patches.agent]]
name = "gastown.dog"
max_active_sessions = 3

[[patches.agent]]
name = "gastown.dog"
max_active_sessions = 6
EOF
r=$(RC_ENGINE=8 run_rc "$PM"); [ "$r" = "[]" ] && ok C5 "teto do dog com city.toml ambíguo: nada impresso (as vagas ilegíveis seguram), NÃO o 8 do motor" || bad C5 "city.toml ambíguo caiu no teto do motor: $r"
notoml; mkdir "$WORK/city/city.toml"
r=$(RC_ENGINE=8 run_rc "$PM"); [ "$r" = "[]" ] && ok C6 "teto do dog com city.toml que não se lê: nada impresso, NÃO o 8 do motor" || bad C6 "city.toml ilegível caiu no teto do motor: $r"
# C7 saiu (ga-dnap4dj.3): o teto não lê mais as vagas do dog no city.toml; o «não li» das sessões ATIVAS é o R6 de pilot-dispatcher.raro-cap-active.selftest.sh

echo "── (C) controles: o que NÃO é «não sei» continua como era"
notoml
r=$(RC_ENGINE=8 run_rc "$PM"); [ "$r" = "[8]" ] && ok C8 "sem city.toml: o teto do motor (como o dogmax trava)" || bad C8 "sem city.toml: $r"
toml <<'EOF'
[[patches.agent]]
name = "wa-worker"
max_active_sessions = 8
EOF
r=$(run_rc "$RD"); r2=$(RC_ENGINE=8 run_rc "$PM"); [ "$r" = "[] rc=0" ] && [ "$r2" = "[8]" ] && ok C9 "só o max de OUTRO agente (sem bloco do dog): vazio de verdade, rc 0 e o teto do motor" || bad C9 "sem bloco do dog: leitor [$r] teto [$r2]"
toml <<'EOF'
[[patches.agent]]
name = "gastown.dog"
provider = "claude-headless"
EOF
r=$(run_rc "$RD"); r2=$(RC_ENGINE=8 run_rc "$PM"); [ "$r" = "[] rc=0" ] && [ "$r2" = "[8]" ] && ok C10 "bloco do dog sem a chave: vazio de verdade, rc 0 e o teto do motor" || bad C10 "bloco sem a chave: leitor [$r] teto [$r2]"
toml <<'EOF'
[[patches.agent]]
name = "gastown.dog"
max_active_sessions = 3

[[patches.agent]]
name = "gastown.dog"
max_active_sessions = 3   # janela normal
EOF
r=$(run_rc "$RD"); [ "$r" = "[3] rc=0" ] && ok C11 "o mesmo valor em dois blocos: 3, rc 0 (não é ambíguo)" || bad C11 "mesmo valor: $r"
toml <<'EOF'
[[patches.agent]]
name = "gastown.dog"
max_active_sessions = 3

[[patches.agent]]
name = "gastown.dog"
max_active_sessions = 6
EOF
r=$(RC_DOG_MAX=5 RC_ENGINE=8 run_rc "$PM"); [ "$r" = "[5]" ] && ok C12 "o botão PILOT_DOG_POOL_MAX vale antes do city.toml, ambíguo ou não" || bad C12 "botão: $r"
toml <<'EOF'
[[patches.agent]]
name = "wa-worker"
max_active_sessions = "x"

[[patches.agent]]
name = "gastown.dog"
max_active_sessions = 3
EOF
r=$(run_rc "$RD"); [ "$r" = "[3] rc=0" ] && ok C13 "valor que não é número no bloco de OUTRO agente não segura o dog: 3, rc 0" || bad C13 "chave torta de outro agente: $r"
toml <<'EOF'
[[patches.agent]]
max_active_sessions = 3
name = "gastown.dog"
EOF
r=$(run_rc "$RD"); [ "$r" = "[3] rc=0" ] && ok C14 "a chave antes do name, no mesmo bloco, também vale: 3, rc 0" || bad C14 "chave antes do name: $r"

echo
echo "RESULTADO falhas=$FAIL de $((PASS+FAIL)): ${FAILED:-nenhuma}"
[ "$FAIL" = 0 ] || exit 1
