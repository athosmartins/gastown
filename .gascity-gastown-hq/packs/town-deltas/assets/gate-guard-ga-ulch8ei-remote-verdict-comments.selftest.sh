#!/usr/bin/env bash
# gate-guard-ga-ulch8ei-remote-verdict-comments.selftest.sh — gate-fix 1 de ga-ulch8ei: o veredito entregue SÓ POR COMENTÁRIO
# (revisor remoto) também é "entregue", e o slot extra E5 nunca decide se a rodada é zumbi.
#
# O bloqueante do gate (run ga-hi3qd5t, 4eb3b1689, erro-vs-vazio): verdicts_delivered_from_query só olhava o rótulo
# verdict:PASS|FAIL e respondia "no" para bead fechada sem ele, lendo "o revisor morreu antes de julgar". Mas o revisor REMOTO
# não escreve rótulo (bd label add/remove voltam rc 77 de propósito, docs/runbooks/gate-reviewer-remote.md): entrega por
# `bd comment "VERDICT: PASS|FAIL …"` + `bd close` e a bead fecha com verdict:pending; o Phase C resgata pelo comentário
# (ga-86l90a8 PASS, ga-w7pm55 FAIL). Com o "no" o guard fechava como zumbi e reenfileirava justamente a revisão remota já
# entregue, o desfecho de ga-qmyeuiw que o conserto queria eliminar. O mesmo vale para o extra E5 aposentado
# (gate_e5_abandon_bead: fechado, com e5-extra + e5-extra-abandoned e sem veredito), que o Phase C nunca conta.
#
# Seções: 1 leitura do comentário (3 estados) · 2 quais beads pedem leitura · 3 o redutor da rodada (com E5) ·
# 4 o helper de I/O EXECUTADO com o bd falso (os testes anteriores nunca o executavam) · 5 as regexes do Phase C e a fiação
# do laço (só por texto: o laço vive na seção viva do guard e não roda isolado, então ordem, argumentos e rótulos do case são
# conferidos por grep, não por execução). O arquivo gate-guard-ga-ulch8ei-delivered-verdicts.selftest.sh cobre a base
# (rótulos, ação final).
set -euo pipefail

SELF_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
GUARD="$SELF_DIR/quality-gate-guard.sh"
DISPATCHER="$SELF_DIR/quality-gate-dispatcher.sh"

PASS=0
FAIL=0
ok()  { echo "  ✓ $*"; PASS=$((PASS+1)); }
bad() { echo "  ✗ $*"; FAIL=$((FAIL+1)); }
eq()  { if [ "$2" = "$3" ]; then ok "$1 (=$2)"; else bad "$1: expected [$3], got [$2]"; fi; }
# call <fn> <args…>: a função ausente vira a resposta UNDEFINED (uma asserção vermelha), não uma queda do arquivo inteiro.
call() { local f="$1"; shift; if type "$f" >/dev/null 2>&1; then "$f" "$@"; else echo UNDEFINED; fi; }

GATE_GUARD_LIB_ONLY=1 source "$GUARD" \
  || { echo "FATAL: could not source guard in lib-only mode"; exit 1; }

extract_block() { sed -n "/# SELFTEST-EXTRACT $2: BEGIN/,/# SELFTEST-EXTRACT $2: END/p" "$1" | sed '1d;$d'; }
# O helper de I/O mora abaixo do corte lib-only: o texto REAL dele (entre os marcadores) é avaliado aqui.
eval "$(extract_block "$GUARD" gate-run-verdicts-delivered-fn)"

# ── Fixtures: o formato de `bd list --json --all -l type:quality-gate-verdict -l gate-run:<id>` ──
P_PASS='{"id":"p1","status":"closed","labels":["type:quality-gate-verdict","verdict:PASS"]}'
R_PEND='{"id":"r1","status":"closed","labels":["type:quality-gate-verdict","gate-run:ga-run1","reviewer-index:1","verdict:pending"]}'
R_BARE='{"id":"r2","status":"closed"}'
O_OPEN='{"id":"o1","status":"in_progress","labels":["type:quality-gate-verdict","verdict:pending"]}'
X_DONE='{"id":"x1","status":"closed","labels":["type:quality-gate-verdict","e5-extra","e5-extra-abandoned"]}'
X_OPEN='{"id":"x2","status":"open","labels":["type:quality-gate-verdict","e5-extra","verdict:pending"]}'
X_FAIL='{"id":"x3","status":"closed","labels":["type:quality-gate-verdict","e5-extra","verdict:FAIL"]}'
X_BARE='{"id":"x4","status":"closed","labels":["type:quality-gate-verdict","e5-extra","verdict:pending"]}'
C_PASS='[{"id":"c1","text":"VERDICT: PASS — nada a corrigir"}]'
C_FAIL='[{"id":"c1","text":"VERDICT: FAIL — o laço engole a exceção"}]'
arr() { local IFS=,; echo "[$*]"; }

echo "== 1. verdict_comment_state_from_query: yes / no / unknown (a regra do Phase C, 3 estados) =="
st() { call verdict_comment_state_from_query "$@"; }
eq "comentário VERDICT: PASS"                          "$(st 0 "$C_PASS")"                                            "yes"
eq "comentário VERDICT: FAIL (rejeição também é entrega)" "$(st 0 "$C_FAIL")"                                        "yes"
eq "minúsculas e espaço à frente"                      "$(st 0 '[{"text":"  verdict: pass"}]')"                       "yes"
eq "a chave .body (esquema antigo) vale como .text"    "$(st 0 '[{"body":"VERDICT: FAIL x"}]')"                       "yes"
eq "o veredito é o ÚLTIMO de vários comentários"      "$(st 0 '[{"text":"começando"},{"text":"VERDICT: PASS"}]')"    "yes"
eq "VERDICT na 2ª linha do texto NÃO é ancorado"       "$(st 0 '[{"text":"Resumo\nVERDICT: PASS"}]')"                 "no"
eq "menção no meio da frase não é veredito"            "$(st 0 '[{"text":"a regra VERDICT: PASS vale"}]')"            "no"
eq "PASSED não é PASS (palavra inteira)"               "$(st 0 '[{"text":"VERDICT: PASSED"}]')"                       "no"
eq "lista lida e sem veredito (comentário qualquer)"   "$(st 0 '[{"text":"E5: extra abandonado"}]')"                  "no"
eq "lista vazia lida → no (morreu antes de julgar)"    "$(st 0 '[]')"                                                 "no"
eq "null com rc 0 (lista nula) → no; a falha de leitura é o rc, não o corpo" "$(st 0 'null')"                         "no"
eq "bd falhou (rc≠0), mesmo com corpo de PASS → unknown" "$(st 1 "$C_PASS")"                                          "unknown"
eq "rc ausente → unknown"                              "$(st '' "$C_PASS")"                                           "unknown"
eq "corpo vazio → unknown"                             "$(st 0 '')"                                                   "unknown"
eq "corpo ilegível → unknown"                          "$(st 0 'not json')"                                           "unknown"
eq "objeto em vez de lista → unknown"                  "$(st 0 '{"text":"VERDICT: PASS"}')"                           "unknown"
eq "elementos que não são objetos → unknown"           "$(st 0 '["VERDICT: PASS"]')"                                  "unknown"
eq "texto que não é string → unknown"                  "$(st 0 '[{"text":5}]')"                                       "unknown"

echo "== 2. verdict_ids_needing_comment_read_from_json: só o que a lista sozinha não decide =="
ids() { call verdict_ids_needing_comment_read_from_json "$1" | tr '\n' ' '; }
eq "fechada com verdict:pending (forma do revisor remoto)" "$(ids "$(arr "$R_PEND")")"                 "r1 "
eq "fechada sem a chave labels"                        "$(ids "$(arr "$R_BARE")")"                                    "r2 "
eq "fechada com verdict:PASS → nada a ler"             "$(ids "$(arr "$P_PASS")")"                                    ""
eq "aberta → nada a ler (a lista já diz no)"           "$(ids "$(arr "$O_OPEN")")"                                    ""
eq "extra E5 aposentado → nunca perguntado"            "$(ids "$(arr "$X_DONE")")"                                    ""
eq "extra E5 fechado sem veredito → nunca perguntado"  "$(ids "$(arr "$X_BARE")")"                                    ""
eq "mistura: só as primárias fechadas sem rótulo"      "$(ids "$(arr "$P_PASS" "$R_PEND" "$O_OPEN" "$X_BARE" "$R_BARE")")" "r1 r2 "
eq "corpo que não é lista → nada"                      "$(ids 'not json')"                                            ""

echo "== 3. verdicts_delivered_from_query (com o estado dos comentários) e o slot extra E5 =="
dv() { call verdicts_delivered_from_query "$@"; }
eq "a sonda do revisor: remota, verdict:pending, PASS no comentário" "$(dv 0 "$(arr "$R_PEND")" '{"r1":"yes"}')"  "yes"
eq "remota sem veredito nos comentários → no"          "$(dv 0 "$(arr "$R_PEND")" '{"r1":"no"}')"                     "no"
eq "comentários ilegíveis → unknown, não no"           "$(dv 0 "$(arr "$R_PEND")" '{"r1":"unknown"}')"                "unknown"
eq "sem leitura nenhuma (forma de 2 argumentos) → unknown" "$(dv 0 "$(arr "$R_PEND")")"                               "unknown"
eq "estado ausente para essa bead → unknown"           "$(dv 0 "$(arr "$R_PEND")" '{}')"                              "unknown"
eq "local (rótulo PASS) + remota (comentário PASS) → yes" "$(dv 0 "$(arr "$P_PASS" "$R_PEND")" '{"r1":"yes"}')"       "yes"
eq "local PASS + remota sem veredito → no"             "$(dv 0 "$(arr "$P_PASS" "$R_PEND")" '{"r1":"no"}')"           "no"
eq "um 'no' firme vence um 'unknown' (aberta + ilegível)" "$(dv 0 "$(arr "$O_OPEN" "$R_PEND")" '{"r1":"unknown"}')"  "no"
eq "E5: primária entregue + extra aposentado → yes"    "$(dv 0 "$(arr "$P_PASS" "$X_DONE")")"                         "yes"
eq "E5: primária entregue + extra ainda aberto → yes"  "$(dv 0 "$(arr "$P_PASS" "$X_OPEN")")"                         "yes"
eq "E5: primária entregue + extra fechado sem veredito → yes" "$(dv 0 "$(arr "$P_PASS" "$X_BARE")")"                  "yes"
eq "E5: remota entregue por comentário + extra aposentado → yes" "$(dv 0 "$(arr "$R_PEND" "$X_DONE")" '{"r1":"yes"}')" "yes"
eq "E5: só extras, nenhuma primária → no"              "$(dv 0 "$(arr "$X_DONE" "$X_FAIL")")"                         "no"
eq "E5: o extra entregue NÃO salva primária sem veredito" "$(dv 0 "$(arr "$R_PEND" "$X_FAIL")" '{"r1":"no"}')"        "no"
eq "lista vazia confirmada → no"                       "$(dv 0 '[]')"                                                 "no"
eq "bd falhou (rc≠0) → unknown"                        "$(dv 1 "$(arr "$P_PASS")")"                                   "unknown"
eq "corpo ilegível → unknown"                          "$(dv 0 'not json')"                                           "unknown"
eq "labels que não é lista → unknown"                  "$(dv 0 '[{"id":"v1","status":"closed","labels":"verdict:PASS"}]')" "unknown"
eq "estados que não são objeto JSON → unknown"         "$(dv 0 "$(arr "$R_PEND")" 'not json')"                        "unknown"
eq "estados em lista em vez de objeto → unknown"       "$(dv 0 "$(arr "$R_PEND")" '[]')"                              "unknown"

echo "== 4. gate_run_verdicts_delivered: o helper REAL, só a fronteira bd falsa =="
HF="$(mktemp -d)"
trap 'rm -rf "$HF"' EXIT
# mkfix <list_json>: pasta de caso; <id>.json = corpo de `bd comments <id> --json`, <id>.fail = esse bd imprime o corpo e SAI com rc 1
# (o rc tem de ganhar do corpo), list.fail idem para o list.
mkfix() { local d; d="$(mktemp -d "$HF/case.XXXXXX")"; printf '%s\n' "$1" > "$d/list.json"; echo "$d"; }
# run_helper <dir> <gate_run_id>: "<resposta> rc=<rc>" — sob set -euo pipefail, como o guard roda; todo bd registrado em <dir>/bd.log.
run_helper() {
  local dir="$1" gr="$2" out rc=0
  : > "$dir/bd.log"
  out=$( set -euo pipefail
         GC_CITY=/fake/city
         bd() {
           local a prev="" id=""
           echo "$*" >> "$dir/bd.log"
           for a in "$@"; do [ "$prev" = comments ] && id="$a"; prev="$a"; done
           case " $* " in
             (*" list "*)     cat "$dir/list.json"; [ -f "$dir/list.fail" ] && return 1; return 0 ;;
             (*" comments "*) cat "$dir/$id.json"; [ -f "$dir/$id.fail" ] && return 1; return 0 ;;
           esac
           return 99
         }
         call gate_run_verdicts_delivered "$gr" ) || rc=$?
  echo "$out rc=$rc"
}
calls_of() { grep -c " comments " "$1/bd.log" || true; }

D="$(mkfix "$(arr "$R_PEND")")"; printf '%s\n' "$C_PASS" > "$D/r1.json"
eq "remota entregue por comentário PASS → yes (sem abortar o set -e)" "$(run_helper "$D" ga-run1)" "yes rc=0"
grep -q -- 'list --json --all --limit 0 -l type:quality-gate-verdict -l gate-run:ga-run1' "$D/bd.log" \
  && ok "o list leva --all --limit 0 e os dois rótulos da rodada (nunca o limite padrão de 50)" || bad "argumentos do list: $(head -1 "$D/bd.log")"
grep -q -- 'comments r1 --json' "$D/bd.log" && ok "os comentários são lidos com --json, da bead certa" || bad "chamada de comments: $(tail -1 "$D/bd.log")"
D="$(mkfix "$(arr "$R_PEND")")"; printf '%s\n' "$C_FAIL" > "$D/r1.json"
eq "remota entregue por comentário FAIL → yes"         "$(run_helper "$D" ga-run1)"  "yes rc=0"
D="$(mkfix "$(arr "$R_PEND")")"; printf '%s\n' "$C_PASS" > "$D/r1.json"; : > "$D/r1.fail"
eq "bd comments imprime um PASS mas sai com rc 1 → unknown (o rc ganha do corpo)" "$(run_helper "$D" ga-run1)" "unknown rc=0"
D="$(mkfix "$(arr "$R_PEND")")"; printf '%s\n' 'not json' > "$D/r1.json"
eq "comentários ilegíveis → unknown"                   "$(run_helper "$D" ga-run1)"  "unknown rc=0"
D="$(mkfix "$(arr "$R_PEND")")"; printf '%s\n' '[]' > "$D/r1.json"
eq "comentários lidos e vazios → no (morreu antes de julgar)" "$(run_helper "$D" ga-run1)" "no rc=0"
D="$(mkfix "$(arr "$P_PASS")")"; : > "$D/list.fail"
eq "bd list imprime uma lista toda entregue mas sai com rc 1 → unknown" "$(run_helper "$D" ga-run1)" "unknown rc=0"
D="$(mkfix "$(arr "$R_PEND")")"; : > "$D/list.fail"
eq "…e nenhum comments é tentado sem lista confirmada"  "$(run_helper "$D" ga-run1 >/dev/null; calls_of "$D")" "0"
D="$(mkfix 'not json')"
eq "corpo do list ilegível → unknown"                  "$(run_helper "$D" ga-run1)"  "unknown rc=0"
D="$(mkfix "$(arr "$P_PASS")")"
eq "tudo rotulado → yes"                               "$(run_helper "$D" ga-run1)"  "yes rc=0"
eq "…sem nenhuma leitura de comentário (custo)"        "$(calls_of "$D")"            "0"
D="$(mkfix "$(arr "$P_PASS" "$R_PEND")")"; printf '%s\n' "$C_PASS" > "$D/r1.json"
eq "mista: local rotulada + remota por comentário → yes" "$(run_helper "$D" ga-run1)" "yes rc=0"
eq "…comentários lidos só da que não tem rótulo"       "$(calls_of "$D")"            "1"
D="$(mkfix "$(arr "$R_PEND" "$R_BARE")")"; printf '%s\n' "$C_PASS" > "$D/r1.json"; printf '%s\n' "$C_FAIL" > "$D/r2.json"
eq "duas remotas, PASS e FAIL por comentário → yes (os estados de todas se acumulam)" "$(run_helper "$D" ga-run1)" "yes rc=0"
eq "…e os comentários das duas foram lidos"            "$(calls_of "$D")"            "2"
D="$(mkfix "$(arr "$P_PASS" "$X_DONE")")"
eq "E5: primária entregue + extra aposentado → yes"    "$(run_helper "$D" ga-run1)"  "yes rc=0"
eq "…o extra nunca tem os comentários lidos"           "$(calls_of "$D")"            "0"
D="$(mkfix "$(arr "$O_OPEN" "$R_PEND")")"; printf '%s\n' "$C_PASS" > "$D/r1.json"
eq "uma primária aberta → no, mesmo com a outra entregue" "$(run_helper "$D" ga-run1)" "no rc=0"
D="$(mkfix "$(arr "$R_PEND" "$R_BARE")")"; printf '%s\n' "$C_PASS" > "$D/r1.json"; : > "$D/r2.fail"
eq "uma remota entregue + outra ilegível → unknown"    "$(run_helper "$D" ga-run1)"  "unknown rc=0"
D="$(mkfix '[]')"
eq "rodada sem beads de veredito → no"                 "$(run_helper "$D" ga-run1)"  "no rc=0"
D="$(mkfix "$(arr "$R_PEND")")"
eq "id da rodada vazio → unknown"                      "$(run_helper "$D" '')"       "unknown rc=0"
[ ! -s "$D/bd.log" ] && ok "…e nenhum bd é chamado" || bad "id vazio chamou o bd: $(head -1 "$D/bd.log")"

echo "== 5. as regexes do Phase C e a fiação do laço =="
# A regra mora em dois arquivos; este espelho falha se um deles for editado sozinho.
for rx in '^\\s*VERDICT:\\s*PASS\\b' '^\\s*VERDICT:\\s*FAIL\\b'; do
  if grep -qF -- "$rx" "$DISPATCHER" && grep -qF -- "$rx" "$GUARD"; then ok "a regex $rx é a mesma no despachante e no guard"
  else bad "a regex $rx não está nos dois arquivos (despachante e guard)"; fi
done
# Os dois tokens têm de existir como RÓTULO do case do laço (uma linha que é só o rótulo), não só como texto de um log: sem o
# rótulo a ação cairia em silêncio, sem log e sem efeito.
for tok in skip:verdicts-delivered skip:verdicts-unreadable; do
  case "$(grep -c "^      $tok)\$" "$GUARD" || true)" in
    1) ok "o case do laço tem o rótulo $tok) exatamente uma vez" ;;
    *) bad "o case do laço não tem o rótulo $tok) exatamente uma vez" ;;
  esac
done
# O laço tem de passar a idade e o teto: sem eles o teto de abort:age nunca vale e uma rodada entregue (ou ilegível) que ninguém
# recolhe ficaria running para sempre (reconcile_gaterun_action responde supersede:dead-reviewers antes de chegar em abort:age).
if grep -qF 'gaterun_action_after_delivery_check "$ACTION" "$GR_DELIVERED" "$GR_AGE" "$GR_TTL"' "$GUARD"; then
  ok "o laço passa a idade e o TTL da rodada ao teto de abort:age"
else
  bad "o laço não passa \$GR_AGE e \$GR_TTL a gaterun_action_after_delivery_check: o teto de TTL não vale"
fi
if grep -qF 'GR_DELIVERED=$(gate_run_verdicts_delivered "$GR_ID")' "$GUARD"; then
  ok "o helper lê a rodada pelo id dela (\$GR_ID)"
else
  bad "o laço não chama gate_run_verdicts_delivered \"\$GR_ID\" (id vazio devolve unknown e a rodada nunca é julgada)"
fi
# A releitura de ga-7dl5vp (gaterun_fresh_state) roda antes da ação destrutiva; skip e skip:verdicts-* não têm ação destrutiva.
# (Há outra releitura no topo do laço, para o snapshot velho: o que vale aqui é a que vem logo depois da condição do bypass.)
BYPASS='if [ "$ACTION" != "skip" ] && [ "$ACTION" != "skip:verdicts-delivered" ] && [ "$ACTION" != "skip:verdicts-unreadable" ]; then'
if grep -A2 -F "$BYPASS" "$GUARD" | grep -q 'GR_FRESH=\$(gaterun_fresh_state '; then
  ok "o laço pula a releitura para skip e os dois skip:verdicts-*; só o resto a faz antes de confirmar a ação destrutiva"
else
  bad "não achei, logo antes do gaterun_fresh_state, a condição que pula a releitura de skip:verdicts-*"
fi
case "$(grep -c -F "$BYPASS" "$GUARD" || true)" in
  1) ok "…e há uma só condição dessas no guard" ;;
  *) bad "a condição que pula a releitura de skip:verdicts-* não aparece exatamente uma vez" ;;
esac

echo
echo "PASS=$PASS FAIL=$FAIL"
[ "$FAIL" -eq 0 ]
