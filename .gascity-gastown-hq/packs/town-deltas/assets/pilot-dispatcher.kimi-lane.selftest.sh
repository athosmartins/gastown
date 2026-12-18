#!/usr/bin/env bash
# pilot-dispatcher.kimi-lane.selftest.sh — ga-do1ixn.3/.6.1 (a faixa Kimi: ga- vai SÓ ao kimi-worker-remote e wa- elegível ao nó SÓ ao kimi-worker-wa-remote; cada template só recebe lane:kimi)
#
# Contents
#   O que prova · Como roda · Controle negativo
#
# O QUE PROVA: (passada) toda bead lane:kimi sai das duas pistas antes do laço normal, com a faixa aberta ou fechada — a pista normal nunca a vê; a que não tem o rótulo fica onde estava e a
#   passada nunca a entrega a dispatch_one; pista ilegível fica vazia; as beads ga-/wa- ganham gc.routed_to=kimi-lane NA PRÓPRIA LOJA (só se ainda não o têm; nunca no DRY_RUN); sem a bandeira .gc/kimi-lane.on, ou
#   com o nó desligado, nada é despachado (fechada:off / fechada:node-off); aberta, UMA bead ga-/wa- vai a dispatch_one com _PILOT_KIMI_PASS=1; sem vaga a passada para.
#   WA lane:kimi exige o classificador real via `check` na loja WA e veredito `node`: mini, unknown, timeout, saída inválida, classificador ausente/ilegível e descoberta de loja com erro ficam de fora;
#   WA sem lane:kimi fica na pista normal e nunca vai ao Kimi nem ao classificador. O carimbo/rebaixamento WA acontece na loja WA, restaurando wa-worker; um prefixo ps- continua fora do escopo.
#   (despacho) os aliases são kimi-worker-remote-1 e kimi-worker-wa-remote-1; UMA vaga é compartilhada: sessão ativa de qualquer template = sem vaga, sem escrita; sessões do dog-remote não ocupam a vaga;
#   dormindo = acorda só o alias do rig; lista ilegível = sem vaga; sessão que não abre ou aviso que falha desfazem a atribuição. (dispatch_one, leitura do código) na faixa o nó primeiro não é consultado;
#   o bloco do Kimi vem depois do nó primeiro e antes do despacho do mini, e o que não foi ao template Kimi do rig sai com kimi_lane_wait — nunca segue para o mini. (gate) o FAIL devolve lane:kimi a kimi-lane.
#   (triagem, unidade) _pilot_kimi_screen: ok · veto:<rótulo> (node:never, needs:engine-window, exec:manual; token inteiro) · sem-texto · ilegivel. Desde a decisão do Athos de 09/11,
#   TODO texto que antes casava um termo da lista antiga responde ok, inclusive no título, nas notas e em metadata story.*; os campos continuam validados e o que não tem o tipo esperado segue ilegivel.
#   (triagem, passada) só o veto por rótulo REBAIXA (tira lane:kimi; gc.routed_to kimi-lane → gastown.dog/wa-worker, na loja da bead) e não despacha, com a faixa aberta ou fechada, e nada se escreve no DRY_RUN;
#   texto antes barrado vai a dispatch_one; sem-texto/ilegível espera (carimbada, sem despachar); rebaixamento que não grava deixa a bead esperando; prefixo fora de ga/wa não é triado.
#   (comentários) nenhum comentário é lido ou muda o veredito: conteúdo antes barrado e falha de `bd comments` não impedem o despacho.
#   (gate, rodada 1) o bloco do FAIL que decide a rota roda VERBATIM (marcadores SELFTEST-EXTRACT): rótulos em cache, cache vazio com releitura sem cache, e leitura que não rende (bd que falha, saída vazia, lixo, sem rótulo,
#   rótulo que não é texto) = a rota fica, com aviso e nota no comentário — nunca "sem lane:kimi" calado. (pilot_sweep) o que dispatch_one devolve sem despachar entra na contagem pelo nome. (pilot_sweep, ga-k5gl8hd) TODA lane:kimi que a passada tira das pistas é candidata da varredura, chegue ou não a dispatch_one: 1 esperando = candidates=1 e refused_by_guard.kimi_lane_wait=1 (o _pilot_sweep_emit REAL roda sobre as notas); faixa fechada, sem-texto, WA inelegível/prefixo não suportado, tentativas gastas, DRY_RUN e a que ficou atrás da despachada = espera; rebaixada = kimi_lane_demoted; rebaixamento, carimbo ou triagem que falharam = failed_other, nunca espera. (soltas) kimi_lane_released não gasta
#   as 3 tentativas, mas tem teto de 10. (carimbo) a lista dos que precisam do carimbo que não se lê é dita (NÃO LI), nunca "carimbada=0". (texto) nada afirma "nenhuma vai a pool Claude".
#   (rodada 2, bloqueante) ESPERA DE PROPÓSITO NÃO É PARADA: o predicado de saturação e o Step 5 (a sequência do "Pilot estagnado") rodam VERBATIM (marcadores SELFTEST-EXTRACT): uma lane:kimi esperando e mais nada =
#   saturado, streak zerado, nenhum toque; o controle (candidato comum que não despachou) segue contando e tocando; espera + falha no mesmo sweep NÃO isenta; contador ilegível/ausente/com zero à esquerda; o marcador
#   POOL-SATURATED nomeia a espera e sai byte a byte igual sem ela. A passada deixa KIMI_LANE_WAITING (esperas) e soma as FALHAS (rebaixamento, carimbo, lista do carimbo, triagem ilegível, nó que falhou, retorno sem nome)
#   em NONQUEUE_FAILS. kimi_lane_failed (lista de sessões que não se leu, ou atribuição, sessão ou aviso que falhou: _PKL_FAULT) é um nome à parte de kimi_lane_wait (vaga ocupada, orçamento de spawn). (não bloqueante) a validação lê também metadata story.criterios/estrela_guia/equilibrios; o
#   FAIL do gate de uma bead lane:kimi acrescenta a nota de que kimi-lane não é um pool.
#   (ga-9o328cr.1, teto de 2 reprovações) GATE: gate_kimi_lane_capped (rótulo exato, tentativa que não é inteiro, números que dão a volta em 64 bits, teto por variável); o bloco do FAIL VERBATIM (a 1ª reprovação volta à
#   faixa; a 2ª tira lane:kimi ANTES da rota e restaura o pool Claude do rig, WA incluso; sem lane:kimi, rótulos não lidos ou tentativa ilegível nada é removido; remoção que falha não muda a decisão); a observação depois
#   da escrita, num 2º comentário depois do do FAIL (removido / AINDA presente / UNVERIFIED — nunca afirma sem ler; o comentário do FAIL fica colado no fim da releitura, como os selftests vizinhos exigem); o alvo do cutucão (o FAIL não cutuca o slot Kimi, cuja bead acabou de ser solta; dog, crew e o resto seguem iguais; NOTIFY_AUTHOR é restaurado).
#   PILOT (rede de segurança): _pilot_kimi_fix_attempts (maior N, :0 explícito vence, lixo ignorado) e o veredito teto:<N> da triagem (depois do veto, antes do texto; contador que não rende inteiro = ilegivel); a passada
#   rebaixa como no veto (faixa aberta ou fechada, DRY_RUN sem escrita, WA na loja WA, escrita que falha = falha e nunca despacho). Os dois tetos (gate e Pilot) têm de ser o mesmo número.
# COMO RODA: as funções são extraídas VERBATIM dos dispatchers (awk) e rodam num shell filho sob `set -euo pipefail`, com `gc` e `bd` FALSOS num PATH sem os reais; dispatch_one é um falso que
#   registra o que recebeu. Contra um dispatcher sem as funções o arquivo se recusa a começar.
# CONTROLE NEGATIVO: cada mutante (pista que não separa as do Kimi, bandeira ignorada, prefixo fora de ga/wa aceito, WA que dispensa o classificador, vaga que conta todo template, bloco do Kimi que cai no mini, gate que restaura dog,
#   veto ignorado, sem-texto/ilegível que passa, rebaixamento que não tira o rótulo/a rota/escreve no DRY_RUN, gate que não relê/não avisa/não anota, passada que não nota o resultado, passada que não nota a espera, a rebaixada ou cada uma das falhas (ga-k5gl8hd), evento que não classifica kimi_lane_demoted, solta que gasta
#   tentativa ou sem teto, lista do carimbo que falha sem dizer; rodada 2: predicado que ignora a espera, que isenta com falha ou com despacho, contador ilegível que isenta, passada que não conta a espera ou não soma
#   cada uma das falhas, kimi_lane_failed que vira espera ou não para a passada, metadata story.* fora da validação, nota do gate fora do lugar; ga-9o328cr.1: -ge vira -gt, rótulo ignorado, tentativa ilegível que corta,
#   guarda de 64 bits (gate e Pilot), teto 0 que desliga, rota do pool/rótulo/marca de saída que faltam, nota sem o porquê, observação que afirma sem ler, cutucão ao slot Kimi (ou NOTIFY_AUTHOR não restaurado), contador que
#   vale o menor/não aceita o zero/aceita lixo/ilegível que vira zero, passada que não trata o teto como o veto, frase de retorno e número fora do comentário) é aplicado numa cópia e a bateria tem de reprovar.
#   Um mutante EQUIVALENTE (que nenhuma entrada distingue) não entra: o `*` à frente de `gate:fix-attempt:*` no contador do Pilot é inofensivo porque o `${_l#gate:fix-attempt:}` e a checagem de dígitos já o neutralizam.
# Variáveis: PILOT_DISPATCHER_PATH · GATE_DISPATCHER_PATH · KL_NO_MUTANTS=1 · KL_ONLY=<trecho do nome do mutante> (roda só os que o contêm) · KL_SHARD=<k>/<n> (roda só a fatia k de n da bateria; vazio = todos)
set -uo pipefail
SELF_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
DISPATCHER="${PILOT_DISPATCHER_PATH:-$SELF_DIR/pilot-dispatcher.sh}"
GATE="${GATE_DISPATCHER_PATH:-$SELF_DIR/quality-gate-dispatcher.sh}"
PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); [ -n "${KL_MUTANT:-}" ] || echo "  ✓ $*"; }
bad() { FAIL=$((FAIL+1)); echo "  ✗ $*"; }
[ -f "$DISPATCHER" ] && [ -f "$GATE" ] || { echo "FATAL: dispatcher not found ($DISPATCHER / $GATE)" >&2; exit 2; }
. "$SELF_DIR/selftest-sandbox-path.lib.sh" || { echo "FATAL: cannot source selftest-sandbox-path.lib.sh" >&2; exit 2; }

fn_src() { awk -v n="$1" '$0 ~ "^"n"\\(\\) *\\{"{f=1} f{print} f&&/^}$/{exit}' "$2"; }
FUNCS=""
for f in gc_json_or_unknown rig_root_path _pilot_slow_spawn_budget_spent _pilot_note_spawn_timing _pilot_node_first_rollback _pilot_node_first_veto _pilot_wa_node_pass_check _pilot_kimi_lane_closed _pilot_kimi_pick_alias _pilot_kimi_dispatch _pilot_kimi_screen _pilot_kimi_demote _pilot_kimi_lane_pass _pilot_sweep_note _pilot_sweep_emit; do
  src="$(fn_src "$f" "$DISPATCHER")"
  [ -n "$src" ] || { echo "FATAL: $f() not found in $DISPATCHER (ga-do1ixn.3 not applied)" >&2; exit 2; }
  FUNCS="$FUNCS
$src"
done
GFUNC=""
for f in gate_kimi_lane_route gate_lane_labels_from_show gate_fail_lane_labels; do
  src="$(fn_src "$f" "$GATE")"
  [ -n "$src" ] || { echo "FATAL: $f() not found in $GATE" >&2; exit 2; }
  GFUNC="$GFUNC
$src"
done
# a página adiada do Mayor (settle) roda NO FIM do FAIL, fora de $(...): fica fora do GFUNC, cuja checagem exige que nenhuma função dele chame warn/log
GSETTLE="$(fn_src gate_fail_settle_deferred_mayor_wake "$GATE")"
[ -n "$GSETTLE" ] || { echo "FATAL: gate_fail_settle_deferred_mayor_wake() not found in $GATE" >&2; exit 2; }
# o bloco do FAIL que decide a rota da bead lane:kimi, entre os marcadores SELFTEST-EXTRACT (roda VERBATIM nos testes do gate)
GBLOCK="$(awk '/# SELFTEST-EXTRACT gate-fail-kimi-lane: BEGIN/{f=1;next} /# SELFTEST-EXTRACT gate-fail-kimi-lane: END/{f=0} f' "$GATE")"
[ -n "$GBLOCK" ] || { echo "FATAL: bloco SELFTEST-EXTRACT gate-fail-kimi-lane vazio ou ausente em $GATE" >&2; exit 2; }
# o predicado de saturação e o Step 5 (a sequência "Pilot estagnado"), entre os marcadores SELFTEST-EXTRACT: rodam VERBATIM nos testes da espera de propósito (rodada 2)
PRED_BLOCK="$(awk '/# SELFTEST-EXTRACT pilot-saturation-predicate: BEGIN/{f=1;next} /# SELFTEST-EXTRACT pilot-saturation-predicate: END/{f=0} f' "$DISPATCHER")"
STEP5_BLOCK="$(awk '/# SELFTEST-EXTRACT pilot-stall-step5: BEGIN/{f=1;next} /# SELFTEST-EXTRACT pilot-stall-step5: END/{f=0} f' "$DISPATCHER")"
[ -n "$PRED_BLOCK" ] && [ -n "$STEP5_BLOCK" ] || { echo "FATAL: bloco SELFTEST-EXTRACT pilot-saturation-predicate/pilot-stall-step5 vazio ou ausente em $DISPATCHER" >&2; exit 2; }
# ga-9o328cr.1 (teto de 2 reprovações da faixa Kimi; o gate não cutuca o slot Kimi sem bead; o Pilot não despacha a bead que já bateu no teto): as peças NOVAS entram com carga MOLE — função ou bloco
# ausente vira ✗ legível ("não existe", e cada teste que dela depende reprova), em vez de FATAL: é assim que o teste mostra a falta contra um gate/Pilot sem o teto. As peças antigas seguem com FATAL acima.
GMISSING=""
for f in gate_kimi_lane_capped gate_fail_lane_label_state gate_fail_nudge_target; do
  src="$(fn_src "$f" "$GATE")"
  if [ -n "$src" ]; then GFUNC="$GFUNC
$src"; else GMISSING="$GMISSING $f"; fi
done
PMISSING=""
for f in _pilot_kimi_fix_attempts; do
  src="$(fn_src "$f" "$DISPATCHER")"
  if [ -n "$src" ]; then FUNCS="$FUNCS
$src"; else PMISSING="$PMISSING $f"; fi
done
# a leitura do rótulo depois da escrita (observação do FAIL que tirou lane:kimi) e o cutucão do autor (o slot Kimi não é cutucado), entre marcadores SELFTEST-EXTRACT: rodam VERBATIM
GOBS_BLOCK="$(awk '/# SELFTEST-EXTRACT gate-fail-kimi-exit-obs: BEGIN/{f=1;next} /# SELFTEST-EXTRACT gate-fail-kimi-exit-obs: END/{f=0} f' "$GATE")"
GNUDGE_BLOCK="$(awk '/# SELFTEST-EXTRACT gate-fail-kimi-nudge: BEGIN/{f=1;next} /# SELFTEST-EXTRACT gate-fail-kimi-nudge: END/{f=0} f' "$GATE")"
GCLR_BLOCK="$(awk '/# SELFTEST-EXTRACT gate-fail-kimi-clear-obs: BEGIN/{f=1;next} /# SELFTEST-EXTRACT gate-fail-kimi-clear-obs: END/{f=0} f' "$GATE")"

WORK="$(mktemp -d "${TMPDIR:-/tmp}/pilot-kimilane-selftest.XXXXXX")"
trap 'chmod -R u+rwX "$WORK" 2>/dev/null; rm -rf "$WORK"' EXIT
mkdir -p "$WORK/bin" "$WORK/city/.gc"
# gc FALSO: `gc --city C session <sub>` e `gc --city C rig list --json`. rc de cada subcomando de sessão em $WORK/gc.<sub>.rc (padrão 0); `session list` imprime $WORK/sessions.json.
cat > "$WORK/bin/gc" <<'EOF'
#!/bin/sh
W="${SELFTEST_WORK:?}"
echo "gc $*" >> "$W/calls.log"
[ "$1" = "--city" ] || exit 99
if [ "$3" = "rig" ] && [ "$4" = "list" ] && [ "$5" = "--json" ]; then
  case "${SELFTEST_WA_STORE:-ok}" in
    error) exit 1 ;;
    malformed) printf 'não-json\n'; exit 0 ;;
    absent) printf '{"rigs":[{"name":"gascity","path":"%s/city"}]}\n' "$W"; exit 0 ;;
    *) printf '{"rigs":[{"name":"gascity","path":"%s/city"},{"name":"whatsapp_automation","path":"%s/rigs/whatsapp_automation"}]}\n' "$W" "$W"; exit 0 ;;
  esac
fi
[ "$3" = "session" ] || exit 99
rc() { if [ -f "$W/gc.$1.rc" ]; then cat "$W/gc.$1.rc"; else echo 0; fi; }
case "$4" in
  list) r=$(rc list); [ "$r" = 0 ] || exit "$r"; [ -f "$W/sessions.json" ] && cat "$W/sessions.json"; exit 0 ;;
  new|wake|nudge|close) exit "$(rc "$4")" ;;
esac
exit 98
EOF
# bd FALSO: uma bead (assignee/status em arquivo; honra --if-assignee) e os comentários de cada id. Registra toda chamada.
cat > "$WORK/bin/bd" <<'EOF'
#!/bin/sh
W="${SELFTEST_WORK:?}"
echo "bd $*" >> "$W/calls.log"
[ "$1" = "-C" ] || exit 99
# $W/bd.fail.on: texto que, se aparece na linha de comando, faz a chamada falhar (rc 1)
if [ -f "$W/bd.fail.on" ]; then case " $* " in *"$(cat "$W/bd.fail.on")"*) exit 1 ;; esac; fi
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
    if [ "$have_a" = 1 ]; then printf '%s' "$a_new" > "$W/bead.assignee"; [ -z "$st" ] || printf '%s' "$st" > "$W/bead.status"; fi
    exit 0 ;;
  show) # $W/bd.show.raw: o que o `show` imprime, byte a byte (vazio = rc 0 sem saída); $W/bead.labels: a lista JSON de rótulos que entra no objeto
        if [ -f "$W/bd.show.raw" ]; then cat "$W/bd.show.raw"; exit 0; fi
        s=open; [ ! -f "$W/bead.status" ] || s=$(cat "$W/bead.status")
        lab=""; [ ! -f "$W/bead.labels" ] || lab=",\"labels\":$(cat "$W/bead.labels")"
        printf '[{"id":"%s","assignee":"%s","status":"%s"%s}]\n' "$4" "$(cur)" "$s" "$lab"; exit 0 ;;
  comments) # `bd -C C comments <id> --json`: imprime $W/comments.<id> (arquivo vazio = rc 0 sem saída); sem arquivo = bead sem comentários
        if [ -f "$W/comments.$4" ]; then cat "$W/comments.$4"; else echo '[]'; fi; exit 0 ;;
esac
exit 0
EOF
chmod +x "$WORK/bin/gc" "$WORK/bin/bd"
mkdir -p "$WORK/scripts" "$WORK/rigs/whatsapp_automation"
# O classificador WA falso registra a operação e devolve os mesmos estados/rc do real. O teste nunca executa `apply`.
cat > "$WORK/scripts/wa-node-dispatch.sh" <<'EOF'
#!/bin/sh
W="${SELFTEST_WORK:?}"
printf '%s\n' "$*" >> "$W/wa-check.log"
case "${SELFTEST_WA_MODE:-node}" in
  node) printf '{"verdict":"node","basis":"small"}\n'; exit 0 ;;
  mini) printf '{"verdict":"mini","basis":"db"}\n'; exit 10 ;;
  unknown) printf '{"verdict":"unknown","basis":"unreadable"}\n'; exit 11 ;;
  malformed) printf 'não-json\n'; exit 0 ;;
  timeout) exit 124 ;;
  unreadable) exit 2 ;;
  *) exit 2 ;;
esac
EOF
chmod +x "$WORK/scripts/wa-node-dispatch.sh"
sandbox_path_init "$WORK" jq date timeout mkdir dirname cat sleep head || exit 2

CALLS="$WORK/calls.log"; LINES="$WORK/lines.txt"; DCALLS="$WORK/dispatch.log"; NOTES="$WORK/notes.log"; EV="$WORK/pilot.jsonl"
reset() { rm -f "$WORK"/gc.*.rc "$WORK"/sessions.json "$WORK"/bead.assignee "$WORK"/bead.status "$WORK"/bead.labels "$WORK"/bd.show.raw "$WORK"/bd.fail.on "$WORK"/comments.* "$WORK/wa-check.log" "$CALLS" "$LINES" "$DCALLS" "$NOTES" "$EV" "$WORK/pass.counters" "$WORK/kd.fault" "$WORK/gate.kimi.note" "$WORK"/city/.gc/*.on; echo open > "$WORK/bead.status"; }
sess() { # sess alias:state[:template] ... → sessions.json
  local a j='[]' al st tp
  for a in "$@"; do
    IFS=: read -r al st tp <<<"$a"
    j=$(jq -c --arg al "$al" --arg st "$st" --arg tp "${tp:-kimi-worker-remote}" '. + [{id:("ga-" + $al), name:$al, alias:$al, template:$tp, state:$st, closed:false}]' <<<"$j")
  done
  printf '{"sessions":%s}\n' "$j" > "$WORK/sessions.json"
}
on()  { : > "$WORK/city/.gc/kimi-lane.on"; : > "$WORK/city/.gc/hetzner-node.on"; }
writes() { grep -v 'session list' "$CALLS" 2>/dev/null | grep -v '^bd .* comments ' | grep -vc '^bd .* show ' || true; }
b() { # b id labels_csv [route] [descrição] → um objeto de candidata (descrição limpa por padrão; "" = vazia)
  jq -cn --arg id "$1" --arg l "$2" --arg r "${3:-}" --arg d "${4-Mexe só no script do gate e no selftest.}" '{id:$id, title:("t " + $id), description:$d, priority:2, labels:($l | split(",") | map(select(length > 0))), metadata:(if $r == "" then {} else {"gc.routed_to":$r} end)}'
}

# run_pass SMALL_JSON BIG_JSON — a passada num filho; imprime "small=<ids> big=<ids> dispatched=<n>". KL_DRC = rc do dispatch_one falso; KL_DRES = o DISPATCH_RESULT dele (definida e vazia = dispatch_one sem nome);
# KL_REL = ids ("ga-r1 ga-r2") para os quais ele devolve rc 1 com kimi_lane_released (solta antes de gastar a vaga). _pilot_sweep_note e _pilot_sweep_emit são os REAIS (extraídos como o resto): depois da passada
# $NOTES recebe cada nota na ordem ("<id> <rc> <nome>", uma por linha: o evento guarda só a ÚLTIMA de cada bead) e a linha do pilot_sweep vai para $EV.
# KL_JQFAIL=1 troca o jq do filho por um que falha só na leitura de "quais beads precisam do carimbo" (a que usa startswith("ga-")).
run_pass() {
  (
    set -euo pipefail
    PATH="$SANDBOX_PATH"; SELFTEST_WORK="$WORK"; SELFTEST_WA_MODE="${KL_WA:-node}"; SELFTEST_WA_STORE="${KL_WA_STORE:-ok}"; export SELFTEST_WORK SELFTEST_WA_MODE SELFTEST_WA_STORE
    log()  { echo "LOG $*" >> "$LINES"; }
    warn() { echo "WARN $*" >> "$LINES"; }
    _top_candidate() { printf '%s' "$1" | jq -c '.[0] // empty'; }
    _bead_tier() { echo story; }
    _dolt_saturated() { return 1; }
    dispatch_one() {
      local _di_id; _di_id=$(printf '%s' "$1" | jq -r .id)
      echo "$_di_id lane=$2 kimi=${_PILOT_KIMI_PASS:-0}" >> "$DCALLS"
      case " ${KL_REL:-} " in *" $_di_id "*) DISPATCH_RESULT=kimi_lane_released; return 1 ;; esac
      DISPATCH_RESULT="${KL_DRES-node_ok}"; return "${KL_DRC:-0}"
    }
    if [ "${KL_JQFAIL:-0}" = 1 ]; then jq() { case "$*" in *'startswith("ga-")'*) return 5 ;; esac; command jq "$@"; }; fi
    GC_CITY="$WORK/city"; PILOT_KIMI_LANE_FLAG="$GC_CITY/.gc/kimi-lane.on"; PILOT_KIMI_NODE_FLAG="$GC_CITY/.gc/hetzner-node.on"
    PILOT_WA_NODE_SCRIPTS="$WORK/scripts"; PILOT_WA_NODE_PASS_CHECK_TIMEOUT=2; PILOT_RIG_PATHS_JSON=""
    [ "${KL_WA:-node}" != missing ] || PILOT_WA_NODE_SCRIPTS="$WORK/no-scripts"
    PILOT_KIMI_TEMPLATE="kimi-worker-remote"; PILOT_KIMI_WA_TEMPLATE="kimi-worker-wa-remote"; PILOT_KIMI_ROUTE="kimi-lane"; DRY_RUN="${KL_DRY:-0}"; DISPATCHED=0
    PILOT_NODE_FIRST_VETO_LABELS="node:never needs:engine-window exec:manual"
    SMALL_CANDIDATES="$1"; BIG_CANDIDATES="$2"; SMALL_COUNT=0; BIG_COUNT=0
    NONQUEUE_FAILS=0; KIMI_LANE_WAITING=0   # o dispatcher os declara no topo, junto de POOL_CAP_QUEUED
    SWEEP_OUTCOMES=""; PILOT_LOG="$EV"; SMALL_SLOTS=3; BIG_SLOTS=3
    eval "$FUNCS"
    _pilot_kimi_lane_pass
    _pilot_sweep_emit
    [ -z "$SWEEP_OUTCOMES" ] || printf '%s' "${SWEEP_OUTCOMES//$'\t'/ }" > "$NOTES"
    echo "waiting=${KIMI_LANE_WAITING-?} nqf=${NONQUEUE_FAILS-?}" > "$WORK/pass.counters"
    echo "small=$(printf '%s' "$SMALL_CANDIDATES" | jq -r '[.[].id] | join(",")' 2>/dev/null) big=$(printf '%s' "$BIG_CANDIDATES" | jq -r '[.[].id] | join(",")' 2>/dev/null) n=$SMALL_COUNT/$BIG_COUNT dispatched=$DISPATCHED"
  ) 2>&1 | tail -1
}
# run_kd — _pilot_kimi_dispatch num filho; imprime "res=<..> alias=<..>"
run_kd() {
  (
    set -euo pipefail
    PATH="$SANDBOX_PATH"; SELFTEST_WORK="$WORK"; export SELFTEST_WORK
    log()  { echo "LOG $*" >> "$LINES"; }
    warn() { echo "WARN $*" >> "$LINES"; }
    GC_CITY="$WORK/city"; PILOT_SPAWN_TIMEOUT_SECS=20; PILOT_KIMI_TEMPLATE="kimi-worker-remote"; PILOT_KIMI_WA_TEMPLATE="kimi-worker-wa-remote"; _PILOT_SLOW_SPAWN_SEEN=0
    # KD_JQFAIL=1: o jq que escolhe a vaga (o que declara $occ) morre; os outros jq seguem
    if [ "${KD_JQFAIL:-0}" = 1 ]; then jq() { case "$*" in *'$occ'*) return 5 ;; esac; command jq "$@"; }; fi
    eval "$FUNCS"
    _pilot_kimi_dispatch "${1:-ga-k1}" "$WORK/city" "Título"
    echo "fault=${_PKL_FAULT-?}" > "$WORK/kd.fault"
    echo "res=${_PNF_RESULT-?} alias=${_PNF_ALIAS-?}"
  ) 2>&1 | tail -1
}

# run_step5 INICIAL [VAR=valor ...] — o predicado de saturação e o Step 5 VERBATIM num filho (notify/log/warn falsos; sem bd nem gc). INICIAL = o valor que o arquivo do streak já tem (none = sem arquivo).
# Imprime "sat=<0|1> estado=<n|none> notify=<n>": o predicado, o streak depois do sweep e quantas vezes o "Pilot estagnado" tocou.
run_step5() {
  local init="$1" sat st nt; shift
  rm -f "$WORK/city/.gc/pilot-dispatcher-stall.count" "$WORK/notify.log" "$WORK/step5.log"
  [ "$init" = none ] || printf '%s\n' "$init" > "$WORK/city/.gc/pilot-dispatcher-stall.count"
  sat=$(
    set -euo pipefail
    log() { echo "$*" >> "$WORK/step5.log"; }; warn() { :; }
    notify() { echo "$*" >> "$WORK/notify.log"; }
    GC_CITY="$WORK/city"; DRY_RUN=0; DISPATCHED=0; SMALL_SLOTS=3; BIG_SLOTS=3; POOL_CAP_QUEUED=0; PRIORITY_YIELDED=0; NONQUEUE_FAILS=0; KIMI_LANE_WAITING=0
    for kv in "$@"; do eval "$kv"; done
    eval "$PRED_BLOCK"
    eval "$STEP5_BLOCK"
    echo "$_pool_saturated_sweep"
  ) || sat="rc$?"
  st=none; [ ! -f "$WORK/city/.gc/pilot-dispatcher-stall.count" ] || st=$(cat "$WORK/city/.gc/pilot-dispatcher-stall.count")
  nt=0; [ ! -f "$WORK/notify.log" ] || nt=$(grep -c 'Pilot estagnado' "$WORK/notify.log" || true)
  echo "sat=$sat estado=$st notify=$nt"
}
# run_kd_seq — DUAS chamadas de _pilot_kimi_dispatch no mesmo shell, como as tentativas de uma varredura: a 1ª com a lista de sessões que falha, a 2ª com a lista lida e a vaga ocupada. Imprime "first=<_PKL_FAULT> second=<_PKL_FAULT>".
# A marca da 1ª não pode vazar para a 2ª: vaga ocupada é espera de propósito, e um resto de "não li" a leria como falha.
run_kd_seq() {
  (
    set -euo pipefail
    PATH="$SANDBOX_PATH"; SELFTEST_WORK="$WORK"; export SELFTEST_WORK
    log()  { echo "LOG $*" >> "$LINES"; }
    warn() { echo "WARN $*" >> "$LINES"; }
    GC_CITY="$WORK/city"; PILOT_SPAWN_TIMEOUT_SECS=20; PILOT_KIMI_TEMPLATE="kimi-worker-remote"; PILOT_KIMI_WA_TEMPLATE="kimi-worker-wa-remote"; _PILOT_SLOW_SPAWN_SEEN=0
    eval "$FUNCS"
    echo 1 > "$WORK/gc.list.rc"
    _pilot_kimi_dispatch "ga-k1" "$WORK/city" "Título"; first="${_PKL_FAULT-?}"
    rm -f "$WORK/gc.list.rc"; sess kimi-worker-remote-1:active
    _pilot_kimi_dispatch "ga-k1" "$WORK/city" "Título"
    echo "first=$first second=${_PKL_FAULT-?}"
  ) 2>&1 | tail -1
}
# evs — a linha do pilot_sweep que a passada acabou de emitir (a do _pilot_sweep_emit REAL), resumida: c=candidates d=dispatched g=refused_by_guard f=failed_other u=unclassified
cnt() { cat "$WORK/pass.counters" 2>/dev/null || echo "sem-arquivo"; }
evs() { [ -s "$EV" ] || { echo "sem-evento"; return 0; }; tail -1 "$EV" | jq -c '{c:.candidates, d:.dispatched, g:.refused_by_guard, f:.failed_other, u:.unclassified}' 2>/dev/null || echo "evento-ilegivel"; }
cset() { printf '%s\n' "$2" > "$WORK/comments.$1"; }   # cset <id> <json>: o que `bd comments <id> --json` imprime para esse id
cj() { jq -cn --arg t "$1" '[{author:"mayor", created_at:"2026-10-28T12:00:00Z", id:"c1", issue_id:"ga-x", text:$t}]'; }   # UM comentário, no formato do bd
K1=$(b ga-k1 "lane:kimi,story:approved"); K2=$(b ga-k2 "lane:kimi" kimi-lane); KW=$(b wa-k3 "lane:kimi" wa-worker); NW=$(b wa-n4 "story:approved" wa-worker); OP=$(b ps-p8 "lane:kimi" ps-worker-remote); N1=$(b ga-n1 "story:approved"); N2=$(b ga-n2 "lane:kimi-not")
echo "── passada: as beads lane:kimi saem das pistas, abertas ou fechadas"
reset; r=$(run_pass "[$K1,$N1,$KW]" "[$N2,$K2]")
[ "$r" = "small=ga-n1 big=ga-n2 n=1/1 dispatched=0" ] && ok "faixa fechada: as 3 lane:kimi saem das pistas; ga-n1 e ga-n2 (lane:kimi-not) ficam; COUNT recontado ($r)" || bad "pistas depois da passada fechada: '$r'"
[ ! -s "$DCALLS" ] && grep -q 'fechada:off' "$LINES" && ok "sem .gc/kimi-lane.on: nenhuma vai a dispatch_one e o log diz fechada:off" || bad "faixa sem bandeira despachou ou não disse: $(cat "$DCALLS" 2>/dev/null) / $(grep -h 'faixa Kimi' "$LINES" 2>/dev/null)"
grep -q 'update ga-k1 --set-metadata gc.routed_to=kimi-lane' "$CALLS" && ok "a bead do HQ sem a rota de espera ganha gc.routed_to=kimi-lane" || bad "ga-k1 não foi carimbada: $(cat "$CALLS" 2>/dev/null)"
grep -q "^bd -C $WORK/rigs/whatsapp_automation update wa-k3 --set-metadata gc.routed_to=kimi-lane -q$" "$CALLS" && ok "a bead WA sem a rota é carimbada na loja do whatsapp_automation, não no HQ" || bad "carimbo WA na loja errada/ausente: $(cat "$CALLS" 2>/dev/null)"
! grep -q 'update ga-k2 ' "$CALLS" && ! grep -q 'update ga-n' "$CALLS" && ok "nada é escrito na que já tem kimi-lane nem nas que não são lane:kimi" || bad "escritas indevidas: $(cat "$CALLS")"
reset; : > "$WORK/city/.gc/kimi-lane.on"; r=$(run_pass "[$K1]" "[]")
[ ! -s "$DCALLS" ] && grep -q 'fechada:node-off' "$LINES" && [ "$r" = "small= big= n=0/0 dispatched=0" ] && ok "bandeira ligada mas o nó desligado: espera (fechada:node-off), e a bead continua fora da pista" || bad "nó desligado: '$r' $(cat "$DCALLS" 2>/dev/null)"
echo "── passada aberta: WA lane:kimi elegível ao nó vai ao Kimi; sem a lane nunca vai"
reset; on; r=$(run_pass "[$KW,$N1]" "[$K1,$K2]")
[ "$(cat "$DCALLS" 2>/dev/null)" = "wa-k3 lane=small kimi=1" ] && [ "$r" = "small=ga-n1 big= n=1/0 dispatched=1" ] && ok "ACEITE: wa-k3 lane:kimi + veredito node vai a dispatch_one com _PILOT_KIMI_PASS=1; ga-n1 fica na pista" || bad "WA elegível não despachou: '$r' / $(cat "$DCALLS" 2>/dev/null)"
grep -q "^check wa-k3 --store $WORK/rigs/whatsapp_automation$" "$WORK/wa-check.log" && ! grep -q apply "$WORK/wa-check.log" && ok "a elegibilidade usa o classificador real via check, na loja WA — nunca apply" || bad "classificador WA: $(cat "$WORK/wa-check.log" 2>/dev/null)"
reset; on; r=$(run_pass "[$NW]" "[]")
[ "$r" = "small=wa-n4 big= n=1/0 dispatched=0" ] && [ ! -s "$DCALLS" ] && [ ! -e "$WORK/wa-check.log" ] && ok "CONTROLE nos dois lados: bead WA sem lane:kimi fica na pista normal e nunca chega ao Kimi nem ao classificador" || bad "WA sem lane:kimi: '$r' / $(cat "$DCALLS" "$WORK/wa-check.log" 2>/dev/null)"
for wv in mini unknown; do
  reset; on; r=$(KL_WA="$wv" run_pass "[$KW]" "[]")
  [ ! -s "$DCALLS" ] && grep -q "wa-k3 espera.*$wv" "$LINES" && [ "$(evs)" = '{"c":1,"d":0,"g":{"kimi_lane_wait":1},"f":0,"u":0}' ] && [ "$(cnt)" = "waiting=1 nqf=0" ] && ok "WA $wv (resposta do classificador): não vai ao Kimi; espera de propósito, sem falha" || bad "WA $wv: '$r' evs=$(evs) cnt=$(cnt) / $(cat "$DCALLS" "$LINES" 2>/dev/null)"
done
# gate-fix 3: classificador SEM resposta (timeout/erro/ausente/ilegível) não é espera calma: falha visível (failed_other + NONQUEUE_FAILS) e WARN
for wv in timeout malformed missing unreadable; do
  reset; on; r=$(KL_WA="$wv" run_pass "[$KW]" "[]"); want="$wv"; case "$wv" in malformed|unreadable) want=error ;; esac
  [ ! -s "$DCALLS" ] && grep -q "^WARN .*wa-k3 não avaliada.*$want" "$LINES" && [ "$(evs)" = '{"c":1,"d":0,"g":{},"f":1,"u":0}' ] && [ "$(cnt)" = "waiting=1 nqf=1" ] && ok "WA $wv (classificador sem resposta): não vai ao Kimi e conta como FALHA (f:1, nqf=1), com WARN" || bad "WA $wv: '$r' evs=$(evs) cnt=$(cnt) / $(cat "$DCALLS" "$LINES" 2>/dev/null)"
done
reset; on; r=$(KL_WA=mini run_pass "[$KW]" "[]")
grep -q 'só node vai ao kimi-worker-wa-remote' "$LINES" &&
  ! grep -q 'só node vai ao kimi-worker-remote;' "$LINES" &&
  ok "o aviso de elegibilidade WA nomeia o template WA, não o GA" ||
  bad "aviso WA com template errado: $(cat "$LINES")"
for ws in error malformed absent; do
  reset; on; r=$(KL_WA_STORE="$ws" run_pass "[$KW]" "[]")
  [ ! -s "$DCALLS" ] && grep -q '^WARN .*wa-k3' "$LINES" && [ "$(evs)" = '{"c":1,"d":0,"g":{},"f":1,"u":0}' ] && case "$(cnt)" in "waiting=1 nqf=0"|*nqf=-*|*nqf=\?) false ;; *nqf=*) true ;; *) false ;; esac && ok "loja WA $ws: falha fechada, sem classificador e sem Kimi, e conta como FALHA (f:1, nqf>=1, WARN)" || bad "loja WA $ws: '$r' evs=$(evs) cnt=$(cnt) / $(cat "$DCALLS" "$LINES" 2>/dev/null)"
done
reset; on; r=$(run_pass "[$OP]" "[]")
[ ! -s "$DCALLS" ] && grep -q 'ps-p8 espera' "$LINES" && ok "controle de escopo: prefixo fora de ga/wa continua fora da faixa Kimi" || bad "prefixo não permitido: $(cat "$DCALLS" "$LINES" 2>/dev/null)"
reset; on; r=$(KL_DRC=1 KL_DRES=kimi_lane_wait run_pass "[$K1,$K2]" "[]")
[ "$(grep -c . "$DCALLS")" = 1 ] && [ "$r" = "small= big= n=0/0 dispatched=0" ] && ok "sem vaga (kimi_lane_wait): para na 1ª, não tenta a 2ª, e nenhuma volta à pista" || bad "sem vaga: '$r' / $(cat "$DCALLS" 2>/dev/null)"
reset; on; r=$(KL_DRY=1 run_pass "[$K1]" "[]")
[ ! -s "$DCALLS" ] && [ "$(writes)" = 0 ] && grep -q 'dry-run' "$LINES" && ok "DRY_RUN: nem carimbo nem despacho" || bad "DRY_RUN escreveu ou despachou: $(cat "$CALLS" "$DCALLS" 2>/dev/null)"
reset; on; r=$(run_pass 'isto-nao-e-json' "[$N1]")
[ "$r" = "small= big=ga-n1 n=0/1 dispatched=0" ] && grep -q 'WARN ga-do1ixn.3: a pista small' "$LINES" && ok "pista ilegível fica vazia nesta varredura (com aviso); a outra segue" || bad "pista ilegível: '$r'"
reset; on; r=$(run_pass "[$N1]" "[]")
[ "$r" = "small=ga-n1 big= n=1/0 dispatched=0" ] && [ ! -s "$DCALLS" ] && [ ! -s "$LINES" ] && ok "sem lane:kimi: a passada não muda nada nem fala" || bad "sem lane:kimi: '$r' / $(cat "$LINES" 2>/dev/null)"

echo "── passada: o que dispatch_one devolve entra na contagem da varredura (pilot_sweep) pelo NOME (rodada 1, bloqueante 1)"
reset; on; r=$(run_pass "[$K1]" "[]")
[ "$(tail -1 "$NOTES" 2>/dev/null)" = "ga-k1 0 node_ok" ] && [ "$(evs)" = '{"c":1,"d":1,"g":{},"f":0,"u":0}' ] && ok "despachada: a última nota é ga-k1 0 node_ok e o evento conta 1 candidata, 1 despachada (a espera da triagem foi sobrescrita)" || bad "nota da despachada: '$(cat "$NOTES" 2>/dev/null)' evento=$(evs)"
reset; on; r=$(KL_DRC=1 KL_DRES=kimi_lane_wait run_pass "[$K1,$K2]" "[]")
[ "$(tail -1 "$NOTES" 2>/dev/null)" = "ga-k1 1 kimi_lane_wait" ] && [ "$(grep -c . "$DCALLS")" = 1 ] && [ "$(evs)" = '{"c":2,"d":0,"g":{"kimi_lane_wait":2},"f":0,"u":0}' ] && ok "sem vaga: a nota leva o NOME kimi_lane_wait (uma tentativa só: a passada para) e as 2 contam como espera" || bad "nota do kimi_lane_wait: '$(cat "$NOTES" 2>/dev/null)' evento=$(evs)"
reset; on; r=$(KL_DRC=1 KL_DRES=node_rollback_unconfirmed run_pass "[$K1,$K2]" "[]")
[ "$(tail -1 "$NOTES" 2>/dev/null)" = "ga-k1 1 node_rollback_unconfirmed" ] && [ "$(grep -c . "$DCALLS")" = 1 ] && [ "$(evs)" = '{"c":2,"d":0,"g":{"kimi_lane_wait":1},"f":1,"u":0}' ] && ok "desfazer sem confirmar: a nota leva o nome (failed_other no evento, a que nem tentou segue espera) e a passada para" || bad "nota do node_rollback_unconfirmed: '$(cat "$NOTES" 2>/dev/null)' tentativas=$(grep -c . "$DCALLS") evento=$(evs)"
reset; on; r=$(KL_DRC=1 KL_DRES= run_pass "[$K1,$K2]" "[]")
[ "$(grep -c '^ga-k1 1 $' "$NOTES" 2>/dev/null)" = 1 ] && [ "$(grep -c . "$DCALLS")" = 2 ] && [ "$(evs)" = '{"c":2,"d":0,"g":{},"f":0,"u":2}' ] && ok "dispatch_one que falha sem nome: a nota vai sem nome (unclassified, nunca sumida, nunca espera) e a passada tenta a próxima" || bad "nota sem nome: '$(cat "$NOTES" 2>/dev/null)' tentativas=$(grep -c . "$DCALLS") evento=$(evs)"

echo "── passada: soltas (kimi_lane_released) não gastam as 3 tentativas, mas têm teto próprio (rodada 1, não bloqueante)"
R1=$(b ga-r1 lane:kimi); R2=$(b ga-r2 lane:kimi); R3=$(b ga-r3 lane:kimi); R4=$(b ga-r4 lane:kimi)
reset; on; r=$(KL_REL="ga-r1 ga-r2 ga-r3 ga-r4" run_pass "[$R1,$R2,$R3,$R4,$K1]" "[]")
[ "$(tail -1 "$DCALLS")" = "ga-k1 lane=small kimi=1" ] && [ "$(grep -c . "$DCALLS")" = 5 ] && echo "$r" | grep -q 'dispatched=1' && ok "4 soltas à frente: a limpa de trás (ga-k1) ainda tem a vez e é despachada (a cabeça da fila não trava a faixa)" || bad "soltas à frente: '$r' / $(cat "$DCALLS" 2>/dev/null)"
grep -q 'soltas=4' "$LINES" && [ "$(grep -c 'ga-r. 1 kimi_lane_released' "$NOTES")" = 4 ] && ok "o resumo conta soltas=4 e cada uma entra na contagem da varredura com o nome" || bad "soltas no resumo/notas: $(grep -h 'faixa Kimi:' "$LINES" | tail -1) / $(cat "$NOTES" 2>/dev/null)"
RS=""; RIDS=""; for i in 1 2 3 4 5 6 7 8 9 10 11 12; do RS="$RS$(b ga-s$i lane:kimi),"; RIDS="$RIDS ga-s$i"; done
reset; on; r=$(KL_REL="$RIDS" run_pass "[${RS}$K1]" "[]")
[ "$(grep -c . "$DCALLS")" = 10 ] && ! grep -q 'ga-k1' "$DCALLS" && grep -q ' · soltas · ' "$LINES" && grep -q 'soltas=10' "$LINES" && echo "$r" | grep -q 'dispatched=0' && ok "12 soltas à frente: a passada para no teto de 10 (cada solta custa uma claim e uma solta no HQ) e diz o motivo 'soltas'" || bad "teto de soltas: $(grep -c . "$DCALLS") tentativas / $(grep -h 'faixa Kimi:' "$LINES" | tail -1)"

echo "── passada: lista dos que precisam do carimbo que não se lê ≠ nada a carimbar (rodada 1, não bloqueante)"
reset; on; r=$(run_pass "[$K1]" "[]")
grep -q 'rota carimbada=1 (falhas 0)' "$LINES" && ! grep -q '^WARN' "$LINES" && ok "controle: lista lida, UMA carimbada, sem aviso" || bad "controle do carimbo: $(cat "$LINES" 2>/dev/null)"
reset; on; r=$(KL_JQFAIL=1 run_pass "[$K1]" "[]")
grep -q '^WARN ga-do1ixn.3: faixa Kimi: não consegui ler quais beads precisam do carimbo' "$LINES" && grep -q 'rota carimbada=NÃO LI a lista (nada carimbado)' "$LINES" && ! grep -q 'routed_to=kimi-lane' "$CALLS" && ok "extração que falha: aviso e o resumo diz NÃO LI (nunca 'carimbada=0'); nada é carimbado" || bad "extração que falha: $(cat "$LINES" 2>/dev/null) / $(grep routed_to "$CALLS" 2>/dev/null)"

echo "── passada: o texto não promete o que a sondagem dos dogs desmente (rodada 1, não bloqueante)"
reset; on; r=$(run_pass "[$K1]" "[]")
grep -q 'uma rota de pool posta por fora vale até o carimbo desta passada' "$LINES" && ! grep -q 'nenhuma vai a pool Claude' "$LINES" && ok "o log da passada diz que o Pilot não despacha a pool Claude e que uma rota de pool posta por fora vale até o carimbo" || bad "texto do log: $(grep -h 'faixa Kimi:' "$LINES" | tail -1)"
RUNBOOK="$SELF_DIR/../../../docs/runbooks/gc-session-ssh.md"
if [ -f "$RUNBOOK" ]; then
  { ! grep -q 'nenhuma vai a pool Claude' "$DISPATCHER" "$RUNBOOK"; } && ok "nem o dispatcher nem o runbook afirmam 'nenhuma vai a pool Claude'" || bad "o absoluto 'nenhuma vai a pool Claude' voltou: $(grep -ln 'nenhuma vai a pool Claude' "$DISPATCHER" "$RUNBOOK")"
else echo "  SKIP runbook gc-session-ssh.md não está em $RUNBOOK (checagem de redação só do dispatcher)"; { ! grep -q 'nenhuma vai a pool Claude' "$DISPATCHER"; } && ok "o dispatcher não afirma 'nenhuma vai a pool Claude'" || bad "o absoluto voltou no dispatcher"; fi

echo "── despacho: o alias Kimi do rig, ou espera"
reset; sess; r=$(run_kd)
[ "$r" = "res=node alias=kimi-worker-remote-1" ] && grep -q 'session new kimi-worker-remote --alias kimi-worker-remote-1 --no-attach' "$CALLS" && [ "$(cat "$WORK/bead.assignee")" = kimi-worker-remote-1 ] && ok "sem sessão: atribui a kimi-worker-remote-1 e abre o template do Kimi" || bad "sem sessão: '$r' $(cat "$CALLS")"
# ga-do1ixn.6.1: o engine nomeia a sessão pela bead ga-wisp, não pela story. O template, não a cauda, carrega o rig.
reset; sess; r=$(run_kd wa-k1)
[ "$r" = "res=node alias=kimi-worker-wa-remote-1" ] && grep -q 'session new kimi-worker-wa-remote --alias kimi-worker-wa-remote-1 --no-attach' "$CALLS" && [ "$(cat "$WORK/bead.assignee")" = kimi-worker-wa-remote-1 ] && ok "WA lane:kimi: abre o template e o alias PRÓPRIOS do WA" || bad "WA caiu no template/alias GA: '$r' $(cat "$CALLS")"
[ -f "$SELF_DIR/../../../agents/kimi-worker-wa-remote/agent.toml" ] && [ -f "$SELF_DIR/../../../agents/kimi-worker-wa-remote/prompt.template.md" ] && ok "WA lane:kimi: o template que o Pilot abre existe de verdade (agent.toml + prompt)" || bad "WA lane:kimi: o Pilot apontaria para um template inexistente"
grep -q 'bd -C whatsapp_automation list --status in_progress --assignee' "$CALLS" && ok "WA lane:kimi: o aviso manda ler a atribuição na loja WA" || bad "WA lane:kimi: o aviso aponta para a loja errada: $(cat "$CALLS")"
reset; sess kimi-worker-wa-remote-1:active:kimi-worker-wa-remote; r=$(run_kd)
[ "$r" = "res=mini alias=" ] && [ "$(writes)" = 0 ] && ok "vaga única: Kimi WA ativo também bloqueia uma bead GA" || bad "Kimi WA ativo não ocupou a vaga GA: '$r' writes=$(writes)"
reset; sess kimi-worker-remote-1:active; r=$(run_kd wa-k1)
[ "$r" = "res=mini alias=" ] && [ "$(writes)" = 0 ] && ok "vaga única: Kimi GA ativo também bloqueia uma bead WA" || bad "Kimi GA ativo não ocupou a vaga WA: '$r' writes=$(writes)"
reset; sess kimi-worker-remote-1:asleep; r=$(run_kd wa-k1)
[ "$r" = "res=node alias=kimi-worker-wa-remote-1" ] && grep -q 'session new kimi-worker-wa-remote ' "$CALLS" && ! grep -q 'session wake kimi-worker-remote-1' "$CALLS" && ok "GA dormindo não é acordado para WA: abre só o alias WA" || bad "WA acordou o alias GA: '$r' $(cat "$CALLS")"
reset; sess kimi-worker-wa-remote-1:asleep:kimi-worker-wa-remote; r=$(run_kd wa-k1)
[ "$r" = "res=node alias=kimi-worker-wa-remote-1" ] && grep -q 'session wake kimi-worker-wa-remote-1' "$CALLS" && ! grep -q 'session new' "$CALLS" && ok "WA dormindo: acorda o alias WA, não abre o GA" || bad "WA dormindo escolheu outro papel: '$r' $(cat "$CALLS")"
reset; sess dog-remote-1:active:dog-remote dog-remote-2:active:dog-remote; r=$(run_kd)
[ "$r" = "res=node alias=kimi-worker-remote-1" ] && ok "sessões do dog-remote não ocupam a vaga do Kimi" || bad "dog-remote ocupou a vaga: '$r'"
reset; sess kimi-worker-remote-1:active; r=$(run_kd)
[ "$r" = "res=mini alias=" ] && [ "$(writes)" = 0 ] && ok "kimi ativo: sem vaga, nada escrito" || bad "kimi ativo: '$r' writes=$(writes)"
reset; sess ":active"; r=$(run_kd)
[ "$r" = "res=mini alias=" ] && [ "$(writes)" = 0 ] && ok "sessão do template do Kimi sem alias também ocupa a vaga" || bad "sessão sem alias: '$r'"
reset; sess kimi-worker-remote-1:asleep; r=$(run_kd)
[ "$r" = "res=node alias=kimi-worker-remote-1" ] && grep -q 'session wake kimi-worker-remote-1' "$CALLS" && ! grep -q 'session new' "$CALLS" && ok "kimi dormindo: acorda em vez de abrir outra" || bad "dormindo: '$r'"
reset; echo 1 > "$WORK/gc.list.rc"; r=$(run_kd)
[ "$r" = "res=mini alias=" ] && [ "$(writes)" = 0 ] && ok "lista de sessões ilegível: sem vaga (nunca 'livre'), nada escrito" || bad "lista ilegível: '$r'"
reset; sess; echo 1 > "$WORK/gc.new.rc"; r=$(run_kd)
[ "$r" = "res=mini alias=" ] && [ -z "$(cat "$WORK/bead.assignee" 2>/dev/null)" ] && [ "$(cat "$WORK/bead.status")" = open ] && ok "sessão que não abre: a atribuição é desfeita (sem dono, open)" || bad "sessão falhou: '$r' assignee=$(cat "$WORK/bead.assignee" 2>/dev/null)"
reset; sess; echo 1 > "$WORK/gc.nudge.rc"; r=$(run_kd)
[ "$r" = "res=mini alias=" ] && grep -q 'session close kimi-worker-remote-1' "$CALLS" && [ -z "$(cat "$WORK/bead.assignee" 2>/dev/null)" ] && ok "aviso que falha: fecha a sessão aberta e desfaz a atribuição" || bad "aviso falhou: '$r'"

echo "── dispatch_one e a varredura (leitura do código)"
D1="$(awk '/^dispatch_one\(\)/{f=1} f{print} f&&/^}$/{exit}' "$DISPATCHER")"
lno() { printf '%s\n' "$D1" | grep -nF -- "$1" | head -1 | cut -d: -f1; }
SH="$(awk '/^_pilot_node_first_shadow\(\)/{f=1} f{print} f&&/^}$/{exit}' "$DISPATCHER")"
l_sh=$(printf '%s\n' "$SH" | grep -nF '[ "${_PILOT_KIMI_PASS:-0}" != "1" ] || return 0' | head -1 | cut -d: -f1); l_sc=$(printf '%s\n' "$SH" | grep -n 'timeout 40 python3 -I "\$PILOT_NODE_CAPACITY_BIN"' | head -1 | cut -d: -f1); l_nf=$(lno '_pilot_node_first_dispatch "$STORY_ID"'); l_kd=$(lno '_pilot_kimi_dispatch "$STORY_ID" "$STORY_BEAD_CITY" "$STORY_TITLE"')
l_wait=$(lno 'DISPATCH_RESULT="kimi_lane_wait"'); l_mini=$(lno '# ── Dispatch via gc sling (HQ beads) or bd assign (rig-native beads)'); l_node=$(lno 'elif [ "${_PNF_RESULT:-}" = "node" ]; then')
KY="$(awk '/^  elif \[ "\$\{_PILOT_KIMI_PASS:-0\}" = "1" \]; then/{f=1} f&&seen++&&/^  elif /{exit} f{print}' "$DISPATCHER")"
[ -n "$KY" ] && printf '%s\n' "$KY" | grep -qF 'if { [ "$_PYS_NATIVE" = "0" ] && [ "$_PYS_TARGET" = "gastown.dog" ]; } || { [ "$_PYS_NATIVE" = "1" ] && [ "$_PYS_TARGET" = "wa-worker" ]; }; then' && ok "dispatch_one: a cessão por prioridade aceita também o alvo rig-native wa-worker (sem abrir outros rigs)" || bad "dispatch_one ainda limita a cessão Kimi ao gastown.dog do HQ"
printf '%s\n' "$KY" | grep -qF 'a vaga Kimi compartilhada, no nó' &&
  ! printf '%s\n' "$KY" | grep -qF 'a vaga é a do kimi-worker-remote' &&
  ok "o log da cessão por prioridade descreve a vaga compartilhada GA/WA" ||
  bad "o log da cessão por prioridade ainda nomeia só o template GA"
{ [ -n "$l_sh" ] && [ -n "$l_sc" ] && [ "$l_sh" -lt "$l_sc" ] && [ "$l_sh" -le 5 ]; } && ok "na faixa o nó primeiro não é consultado: a sombra volta logo no começo, antes de chamar o oráculo" || bad "o nó primeiro roda na faixa Kimi (volta=$l_sh oráculo=$l_sc)"
{ [ -n "$l_kd" ] && [ -n "$l_wait" ] && [ -n "$l_mini" ] && [ -n "$l_node" ] && [ "$l_nf" -lt "$l_kd" ] && [ "$l_kd" -lt "$l_wait" ] && [ "$l_wait" -lt "$l_mini" ] && [ "$l_mini" -lt "$l_node" ]; } \
  && ok "o bloco do Kimi vem depois do nó primeiro e ANTES do despacho do mini; o que não ficou no template Kimi do rig sai com kimi_lane_wait" || bad "ordem do bloco do Kimi (nf=$l_nf kd=$l_kd wait=$l_wait mini=$l_mini node=$l_node)"
printf '%s\n' "$D1" | sed -n "${l_kd},${l_wait}p" | grep -qF 'if [ "$_PNF_RESULT" != "node" ]; then' && [ "$(printf '%s\n' "$D1" | sed -n "$((l_wait + 1))p")" = "      return 1" ] && ok "o ramo de espera devolve 1 (não segue para o mini)" || bad "o ramo de espera não devolve 1"
lp=$(grep -n '^_pilot_kimi_lane_pass || true$' "$DISPATCHER" | cut -d: -f1); lw=$(grep -n '^_pilot_wa_node_pass || true$' "$DISPATCHER" | cut -d: -f1); ll=$(grep -n '^  dispatch_lane "small"' "$DISPATCHER" | head -1 | cut -d: -f1)
{ [ -n "$lp" ] && [ -n "$lw" ] && [ -n "$ll" ] && [ "$lp" -lt "$lw" ] && [ "$lw" -lt "$ll" ]; } && ok "a passada da faixa roda antes da passada de WA e das pistas" || bad "ordem da varredura (kimi=$lp wa=$lw lane=$ll)"

echo "── gate: o FAIL devolve a bead lane:kimi para a faixa"
gk() { ( eval "$GFUNC"; gate_kimi_lane_route "$1" "$2" ); }
[ "$(gk 'story:approved lane:kimi gate:needs-fix' gastown.dog)" = kimi-lane ] && ok "lane:kimi → kimi-lane (não gastown.dog)" || bad "lane:kimi restaurou '$(gk 'story:approved lane:kimi' gastown.dog)'"
[ "$(gk 'story:approved lane:small' gastown.dog)" = gastown.dog ] && [ "$(gk '' wa-worker)" = wa-worker ] && [ "$(gk 'lane:kimi-not' gastown.dog)" = gastown.dog ] && ok "sem o rótulo exato (ou rótulos ilegíveis) a rota que veio fica" || bad "rota mudou sem lane:kimi"
lr=$(grep -n '_GFAIL_ROUTE=$(gate_kimi_lane_route "$_GFAIL_LANE_LABELS" "$_GFAIL_ROUTE")' "$GATE" | cut -d: -f1); lwr=$(grep -n 'update "$BEAD_ID" --set-metadata "gc.routed_to=$_GFAIL_ROUTE"' "$GATE" | head -1 | cut -d: -f1); l0=$(grep -n '_GFAIL_ROUTE=$(gate_fail_restore_route' "$GATE" | cut -d: -f1)
{ [ -n "$lr" ] && [ -n "$lwr" ] && [ -n "$l0" ] && [ "$l0" -lt "$lr" ] && [ "$lr" -lt "$lwr" ]; } && ok "o FAIL aplica a faixa Kimi depois de calcular a rota e antes de gravá-la" || bad "ordem no FAIL (rota=$l0 kimi=$lr escrita=$lwr)"
echo "── gate: rótulos que o FAIL não leu (rodada 1, bloqueante 2) — o bloco do FAIL roda VERBATIM, com bd falso"
# run_gblock <SRC_LABELS (a leitura em cache do começo do FAIL)> <rota restaurada> — imprime "route=<..> note=<0|1>"; warn do gate grava "WARN ..." em $LINES
run_gblock() {
  (
    set -euo pipefail
    PATH="$SANDBOX_PATH"; SELFTEST_WORK="$WORK"; export SELFTEST_WORK
    warn() { echo "WARN $*" >> "$LINES"; }
    BEAD_CITY="$WORK/city"; BEAD_ID=ga-g1; SRC_LABELS="$1"; _GFAIL_ROUTE="$2"
    eval "$GFUNC"
    eval "$GBLOCK"
    printf '%s' "${_GFAIL_KIMI_NOTE-?}" > "$WORK/gate.kimi.note"
    echo "route=$_GFAIL_ROUTE note=$([ -n "$_GFAIL_LANE_NOTE" ] && echo 1 || echo 0)"
  ) 2>&1 | tail -1
}
nshow() { local n; n=$(grep -c '^bd .* show ga-g1 ' "$CALLS" 2>/dev/null) || n=0; echo "${n:-0}"; }   # arquivo ausente (nenhuma chamada) = 0
nwarn() { local n; n=$(grep -c '^WARN ' "$LINES" 2>/dev/null) || n=0; echo "${n:-0}"; }
reset; r=$(run_gblock "story:approved lane:kimi gate:needs-fix" gastown.dog)
[ "$r" = "route=kimi-lane note=0" ] && [ "$(nshow)" = 0 ] && [ "$(nwarn)" = 0 ] && ok "rótulos em cache com lane:kimi: kimi-lane, sem reler e sem aviso" || bad "cache com lane:kimi: '$r' shows=$(nshow) warns=$(nwarn)"
reset; r=$(run_gblock "story:approved gate:needs-fix" gastown.dog)
[ "$r" = "route=gastown.dog note=0" ] && [ "$(nshow)" = 0 ] && [ "$(nwarn)" = 0 ] && ok "rótulos em cache sem lane:kimi: a rota que veio fica, sem reler e sem aviso" || bad "cache sem lane:kimi: '$r' shows=$(nshow) warns=$(nwarn)"
reset; printf '%s' '["gate:needs-fix","lane:kimi"]' > "$WORK/bead.labels"; r=$(run_gblock "" gastown.dog)
[ "$r" = "route=kimi-lane note=0" ] && [ "$(nshow)" = 1 ] && [ "$(nwarn)" = 0 ] && ok "cache vazio: relê UMA vez sem cache, acha lane:kimi e devolve kimi-lane, sem aviso" || bad "cache vazio + lane:kimi na releitura: '$r' shows=$(nshow) warns=$(nwarn)"
reset; printf '%s' '["gate:needs-fix","story:approved"]' > "$WORK/bead.labels"; r=$(run_gblock "" gastown.dog)
[ "$r" = "route=gastown.dog note=0" ] && [ "$(nshow)" = 1 ] && [ "$(nwarn)" = 0 ] && ok "cache vazio, releitura sem lane:kimi: leu de verdade, a rota fica, sem aviso (não é falha)" || bad "cache vazio + sem lane:kimi na releitura: '$r' shows=$(nshow) warns=$(nwarn)"
reset; printf '%s' 'show ga-g1' > "$WORK/bd.fail.on"; r=$(run_gblock "" gastown.dog)
[ "$r" = "route=gastown.dog note=1" ] && [ "$(nwarn)" = 1 ] && grep -q '^WARN .*ga-g1' "$LINES" && ok "cache vazio e releitura que falha: a rota fica (nunca sem rota), com UM aviso que nomeia a bead e a nota para o comentário do FAIL" || bad "releitura que falha: '$r' warns=$(nwarn) $(cat "$LINES" 2>/dev/null)"
reset; printf '%s' 'show ga-g1' > "$WORK/bd.fail.on"; r=$(run_gblock "" wa-worker)
[ "$r" = "route=wa-worker note=1" ] && ok "a rota restaurada de outro rig (wa-worker) também fica quando os rótulos não foram lidos" || bad "wa-worker sem rótulos: '$r'"
for rawcase in 'vazia (rc 0 sem saída)|' 'lixo|isto-nao-e-json' 'lista vazia|[]' 'sem rótulos|[{"id":"ga-g1"}]' 'rótulos que não são texto|[{"id":"ga-g1","labels":[1]}]' 'rótulos nulos|[{"id":"ga-g1","labels":null}]'; do
  reset; printf '%s' "${rawcase#*|}" > "$WORK/bd.show.raw"; r=$(run_gblock "" gastown.dog)
  [ "$r" = "route=gastown.dog note=1" ] && [ "$(nwarn)" = 1 ] && ok "releitura ${rawcase%%|*}: não li — a rota fica, com aviso e nota (bead no gate sempre tem rótulo; nenhum rótulo é leitura que não rendeu)" || bad "releitura ${rawcase%%|*}: '$r' warns=$(nwarn)"
done
# a rota kimi-lane não é um pool: a frase do comentário ("so pool workers can self-serve this bead") não vale para ela, e a nota diz o que vale (rodada 2, não bloqueante)
reset; r=$(run_gblock "story:approved lane:kimi gate:needs-fix" gastown.dog); kn=$(cat "$WORK/gate.kimi.note" 2>/dev/null)
case "$kn" in *lane:kimi*"não é um pool"*"passada da faixa Kimi"*) ok "FAIL de bead lane:kimi: o comentário ganha a nota 'a rota kimi-lane não é um pool; quem a leva de volta é a passada da faixa Kimi'" ;; *) bad "nota da rota kimi-lane: '$kn'" ;; esac
reset; r=$(run_gblock "story:approved gate:needs-fix" gastown.dog); kn=$(cat "$WORK/gate.kimi.note" 2>/dev/null)
[ -z "$kn" ] && [ -f "$WORK/gate.kimi.note" ] && ok "FAIL de bead comum: SEM nota da faixa (a frase do pool vale) — o arquivo existe e está vazio, não ausente" || bad "bead comum com nota da faixa ou sem o bloco: '$kn'"
reset; printf '%s' 'show ga-g1' > "$WORK/bd.fail.on"; r=$(run_gblock "" gastown.dog); kn=$(cat "$WORK/gate.kimi.note" 2>/dev/null)
[ -z "$kn" ] && [ -f "$WORK/gate.kimi.note" ] && ok "rótulos que não li: a rota ficou gastown.dog, então a nota da faixa NÃO sai (só a nota dos rótulos não lidos, que já existe)" || bad "nota da faixa com rótulos não lidos: '$kn'"
n=$(grep -c '\$_GFAIL_LANE_NOTE\$_GFAIL_KIMI_NOTE The Pilot will also re-dispatch' "$GATE" || true); [ "$n" = 1 ] && ok "o comentário do FAIL leva a nota da faixa Kimi UMA vez, logo depois da nota dos rótulos" || bad "nota \$_GFAIL_KIMI_NOTE no comentário do FAIL: $n ocorrência(s)"
n=$(grep -c '\$_GFAIL_ROUTE_UNKNOWN_NOTE\$_GFAIL_LANE_NOTE' "$GATE" || true); [ "$n" = 1 ] && ok "o comentário do FAIL leva a nota dos rótulos não lidos (UMA vez, ao lado da nota da rota)" || bad "nota \$_GFAIL_LANE_NOTE no comentário do FAIL: $n ocorrência(s)"
{ ! printf '%s\n' "$GFUNC" | grep -Eq '(^|[^_a-z-])(warn|log) '; } && ok "as funções do gate rodam dentro de \$(...): nenhuma chama warn/log (a saída viraria rótulo)" || bad "warn/log dentro de função do gate que roda em \$(...)"

echo "── gate: teto de 2 reprovações da faixa Kimi — ao 2º FAIL a bead sai da faixa e volta ao pool Claude do rig (ga-9o328cr.1)"
[ -z "$GMISSING" ] && ok "o gate define as peças do teto (gate_kimi_lane_capped, gate_fail_lane_label_state, gate_fail_nudge_target)" || bad "o gate não define:$GMISSING (ga-9o328cr.1 não aplicada)"
gcap() { ( eval "$GFUNC"; gate_kimi_lane_capped "$@" ) 2>&1 | tail -1; }
# (unidade) gate_kimi_lane_capped <rótulos> <tentativa> imprime 1 só com lane:kimi E tentativa inteira >= teto (padrão 2); todo o resto é 0 (inclusive o que não leio: a bead segue onde estava)
[ "$(gcap 'story:approved lane:kimi gate:needs-fix' 2)" = 1 ] && [ "$(gcap 'lane:kimi' 3)" = 1 ] && [ "$(gcap 'lane:kimi' 02)" = 1 ] && ok "lane:kimi com 2, 3 e '02' reprovações: teto atingido (decimal, nunca octal)" || bad "teto atingido: $(gcap 'lane:kimi' 2)/$(gcap 'lane:kimi' 3)/$(gcap 'lane:kimi' 02)"
[ "$(gcap 'lane:kimi' 1)" = 0 ] && [ "$(gcap 'lane:kimi' 0)" = 0 ] && ok "lane:kimi com 0 ou 1 reprovação: abaixo do teto (a faixa tenta de novo)" || bad "abaixo do teto: $(gcap 'lane:kimi' 1)/$(gcap 'lane:kimi' 0)"
[ "$(gcap 'story:approved gate:needs-fix' 5)" = 0 ] && [ "$(gcap 'lane:kimi-not' 5)" = 0 ] && [ "$(gcap '' 5)" = 0 ] && ok "CONTROLE: sem o rótulo lane:kimi exato (ou sem rótulos) o teto nunca vale, nem com 5 reprovações" || bad "teto sem lane:kimi: $(gcap 'story:approved' 5)/$(gcap 'lane:kimi-not' 5)/$(gcap '' 5)"
for badn in '' x -1 1.5 '2 '; do
  r=$(gcap 'lane:kimi' "$badn")
  [ "$r" = 0 ] && ok "tentativa '$badn' (não é inteiro): não corta — estado inerte, a bead segue na faixa" || bad "tentativa '$badn': '$r' (esperado 0)"
done
[ "$(gcap 'lane:kimi' 99999999999999999999)" = 1 ] && ok "número enorme de dígitos: é >= teto (sem estouro aritmético que viraria 'abaixo do teto')" || bad "número enorme: '$(gcap 'lane:kimi' 99999999999999999999)'"
for big in 18446744073709551616 18446744073709551617 9223372036854775808; do
  [ "$(gcap 'lane:kimi' "$big")" = 1 ] && ok "tentativa $big (dá a volta em 64 bits: sem a guarda de tamanho viraria 0, 1 ou negativo): continua >= teto" || bad "tentativa $big: '$(gcap 'lane:kimi' "$big")' (esperado 1)"
done
[ "$(GATE_KIMI_FIX_CAP=3 gcap 'lane:kimi' 2)" = 0 ] && [ "$(GATE_KIMI_FIX_CAP=3 gcap 'lane:kimi' 3)" = 1 ] && ok "GATE_KIMI_FIX_CAP=3 sobe o teto (2 ainda não corta, 3 corta)" || bad "teto por env: $(GATE_KIMI_FIX_CAP=3 gcap 'lane:kimi' 2)/$(GATE_KIMI_FIX_CAP=3 gcap 'lane:kimi' 3)"
for badc in x 0 '' -1; do
  [ "$(GATE_KIMI_FIX_CAP=$badc gcap 'lane:kimi' 2)" = 1 ] && [ "$(GATE_KIMI_FIX_CAP=$badc gcap 'lane:kimi' 1)" = 0 ] || { bad "teto por env inválido '$badc' não voltou ao padrão 2"; continue; }
  ok "GATE_KIMI_FIX_CAP='$badc' (inválido): volta ao padrão 2, nunca desliga o teto"
done
# (unidade) gate_fail_lane_label_state <bd show --json> imprime gone | present | unread. Bead no gate SEMPRE tem rótulo: nenhum rótulo é leitura que não rendeu, nunca "removido".
gls() { ( eval "$GFUNC"; gate_fail_lane_label_state "$1" ) 2>&1 | tail -1; }
[ "$(gls '[{"id":"ga-g1","labels":["gate:needs-fix","lane:kimi"]}]')" = present ] && [ "$(gls '{"id":"ga-g1","labels":["gate:needs-fix","lane:kimi"]}')" = present ] && ok "releitura com lane:kimi: present (lista ou objeto)" || bad "present: $(gls '[{"labels":["lane:kimi"]}]')"
[ "$(gls '[{"id":"ga-g1","labels":["gate:needs-fix","lane:kimi-not"]}]')" = gone ] && ok "releitura sem lane:kimi (lane:kimi-not não conta): gone" || bad "gone: $(gls '[{"labels":["gate:needs-fix"]}]')"
for rawcase in 'vazia|' 'lixo|isto-nao-e-json' 'lista vazia|[]' 'sem rótulos|[{"id":"ga-g1"}]' 'rótulos vazios|[{"id":"ga-g1","labels":[]}]' 'rótulos que não são texto|[{"id":"ga-g1","labels":[1]}]' 'rótulos nulos|[{"id":"ga-g1","labels":null}]'; do
  [ "$(gls "${rawcase#*|}")" = unread ] && ok "releitura ${rawcase%%|*}: unread (não li — nunca 'removido')" || bad "releitura ${rawcase%%|*}: '$(gls "${rawcase#*|}")'"
done
# (bloco do FAIL, VERBATIM) run_gcap <SRC_LABELS> <rota restaurada> <NEW_ATTEMPT> — imprime "route=<..> exit=<0|1|?>"; a nota que vai ao comentário fica em $WORK/gate.kimi.note
run_gcap() {
  (
    set -euo pipefail
    PATH="$SANDBOX_PATH"; SELFTEST_WORK="$WORK"; export SELFTEST_WORK
    warn() { echo "WARN $*" >> "$LINES"; }
    BEAD_CITY="$WORK/city"; BEAD_ID=ga-g1; SRC_LABELS="$1"; _GFAIL_ROUTE="$2"
    if [ -n "${3-}" ]; then NEW_ATTEMPT="$3"; fi
    eval "$GFUNC"
    eval "$GBLOCK"
    printf '%s' "${_GFAIL_KIMI_NOTE-?}" > "$WORK/gate.kimi.note"
    echo "route=$_GFAIL_ROUTE exit=${_GFAIL_KIMI_EXIT-?}"
  ) 2>&1 | tail -1
}
rmcalls() { local n; n=$(grep -c '^bd .* label remove ga-g1 lane:kimi' "$CALLS" 2>/dev/null) || n=0; echo "${n:-0}"; }   # arquivo ausente (nenhuma chamada) = 0
reset; r=$(run_gcap "story:approved lane:kimi gate:needs-fix gate:fix-attempt:1" gastown.dog 1); kn=$(cat "$WORK/gate.kimi.note" 2>/dev/null)
[ "$r" = "route=kimi-lane exit=0" ] && [ "$(rmcalls)" = 0 ] && case "$kn" in *"é da faixa Kimi"*) true ;; *) false ;; esac && ok "1ª reprovação (tentativa 1): a bead lane:kimi VOLTA à faixa (kimi-lane), nada é removido, a nota é a de sempre" || bad "1ª reprovação: '$r' remove=$(rmcalls) nota='$kn'"
reset; r=$(run_gcap "story:approved lane:kimi gate:needs-fix gate:fix-attempt:2" gastown.dog 2); kn=$(cat "$WORK/gate.kimi.note" 2>/dev/null)
[ "$r" = "route=gastown.dog exit=1" ] && ok "2ª reprovação: a rota é a do pool Claude do rig (gastown.dog), não kimi-lane — a bead SAI da faixa" || bad "2ª reprovação, rota: '$r'"
grep -q "^bd -C $WORK/city label remove ga-g1 lane:kimi -q$" "$CALLS" && [ "$(rmcalls)" = 1 ] && ok "2ª reprovação: o rótulo lane:kimi é removido UMA vez, na loja da bead" || bad "2ª reprovação, remoção: $(grep -h 'label' "$CALLS" 2>/dev/null)"
case "$kn" in *"SAIU da faixa Kimi"*"2ª reprovação"*"teto"*"gate:fix-attempt:0"*"lane:kimi"*) ok "a nota do comentário diz POR QUÊ (2ª reprovação, teto da faixa) e como devolver à faixa (gate:fix-attempt:0 + lane:kimi)" ;; *) bad "nota da saída da faixa: '$kn'" ;; esac
case "$kn" in *"não é um pool"*) bad "a nota da saída ainda diz que kimi-lane não é um pool (a bead foi para um pool)" ;; *) ok "a nota da saída NÃO repete a frase 'kimi-lane não é um pool' (a rota agora é de pool)" ;; esac
reset; r=$(run_gcap "story:approved lane:kimi gate:needs-fix gate:fix-attempt:3" wa-worker 3)
[ "$r" = "route=wa-worker exit=1" ] && grep -q "^bd -C $WORK/city label remove ga-g1 lane:kimi -q$" "$CALLS" && ok "3ª tentativa (bead que voltou ao Kimi por fora) e rota WA: sai da faixa e volta a wa-worker" || bad "3ª/WA: '$r' $(grep label "$CALLS" 2>/dev/null)"
reset; r=$(run_gcap "story:approved gate:needs-fix gate:fix-attempt:5" gastown.dog 5)
[ "$r" = "route=gastown.dog exit=0" ] && [ "$(rmcalls)" = 0 ] && ok "CONTROLE: bead SEM lane:kimi com 5 reprovações: rota do pool, nada removido, exit=0 (o teto é só da faixa)" || bad "sem lane:kimi: '$r' remove=$(rmcalls)"
for na in '' x 0; do
  reset; r=$(run_gcap "story:approved lane:kimi gate:needs-fix" gastown.dog "$na")
  [ "$r" = "route=kimi-lane exit=0" ] && [ "$(rmcalls)" = 0 ] && ok "tentativa '${na:-<ausente>}' (não li / zero): a bead fica na faixa e nada é removido — nunca cortada às cegas" || bad "tentativa '${na:-<ausente>}': '$r' remove=$(rmcalls)"
done
reset; printf '%s' 'show ga-g1' > "$WORK/bd.fail.on"; r=$(run_gcap "" gastown.dog 2)
[ "$r" = "route=gastown.dog exit=0" ] && [ "$(rmcalls)" = 0 ] && ok "rótulos que não li (cache vazio e releitura falha) com 2 reprovações: NÃO sei se é lane:kimi — nada é removido, a rota fica (a nota dos rótulos não lidos já existe)" || bad "rótulos não lidos + teto: '$r' remove=$(rmcalls)"
reset; r=$(GATE_KIMI_FIX_CAP=3 run_gcap "story:approved lane:kimi gate:needs-fix" gastown.dog 2)
[ "$r" = "route=kimi-lane exit=0" ] && ok "GATE_KIMI_FIX_CAP=3: a 2ª reprovação ainda volta à faixa (a decisão lê a variável do teto, não um 2 fixo)" || bad "teto 3, tentativa 2: '$r'"
reset; printf '%s' 'label remove' > "$WORK/bd.fail.on"; r=$(run_gcap "story:approved lane:kimi gate:needs-fix" gastown.dog 2)
[ "$r" = "route=gastown.dog exit=1" ] && ok "a remoção do rótulo que FALHA não muda a decisão: a rota já é a do pool (a passada do Pilot é a rede de segurança para o rótulo que ficou)" || bad "remoção que falha: '$r'"
# (observação depois da escrita, VERBATIM) run_gobs <_GFAIL_KIMI_EXIT> <_GFAIL_FINAL_JSON> — imprime o texto do comentário que o bloco gravou na bead (vazio = nenhum comentário); o bd é o falso, que registra a chamada
run_gobs() {
  rm -f "$CALLS"
  (
    set -euo pipefail
    PATH="$SANDBOX_PATH"; SELFTEST_WORK="$WORK"; export SELFTEST_WORK
    BEAD_CITY="$WORK/city"; BEAD_ID=ga-g1; _GFAIL_KIMI_EXIT="$1"; _GFAIL_FINAL_JSON="$2"
    eval "$GFUNC"
    eval "$GOBS_BLOCK"
  ) >/dev/null 2>&1
  grep -h "^bd -C $WORK/city comment ga-g1 " "$CALLS" 2>/dev/null | tail -1 | sed "s#^bd -C $WORK/city comment ga-g1 ##" || true
}
r=$(run_gobs 1 '[{"id":"ga-g1","labels":["gate:needs-fix"]}]')
case "$r" in "ga-9o328cr.1: observado depois da escrita"*"lane:kimi removido."*) ok "releitura sem lane:kimi: o 2º comentário diz 'removido' (observado, não afirmado)" ;; *) bad "observação gone: '$r'" ;; esac
r=$(run_gobs 1 '[{"id":"ga-g1","labels":["gate:needs-fix","lane:kimi"]}]')
case "$r" in *"lane:kimi AINDA presente"*"Pilot"*) ok "releitura COM lane:kimi: o 2º comentário diz AINDA presente e quem tira (a passada do Pilot) — nunca 'removido'" ;; *) bad "observação present: '$r'" ;; esac
case "$r" in *"removido."*) bad "observação present afirma 'removido': '$r'" ;; *) ok "…e não afirma que removeu" ;; esac
for raw in '' 'isto-nao-e-json' '[]'; do
  r=$(run_gobs 1 "$raw"); case "$r" in *"lane:kimi UNVERIFIED"*"NÃO é uma afirmação"*) ok "releitura '${raw:-<vazia>}': UNVERIFIED (não li ≠ a remoção falhou ≠ removido)" ;; *) bad "observação unread '$raw': '$r'" ;; esac
done
r=$(run_gobs 0 '[{"id":"ga-g1","labels":["lane:kimi"]}]')
[ -z "$r" ] && [ ! -s "$CALLS" ] && ok "CONTROLE: FAIL que não tirou a bead da faixa (exit=0): nenhum comentário e nenhuma chamada ao bd, mesmo com lane:kimi na releitura" || bad "observação sem saída da faixa: '$r' / $(cat "$CALLS" 2>/dev/null)"
# (cutucão do autor, VERBATIM) run_gnudge <AUTHOR> <NOTIFY_AUTHOR> — imprime "notify_after=<..> nudges=<n>"; o falso registra cada chamada em $WORK/nudge.log
run_gnudge() {
  rm -f "$WORK/nudge.log"
  (
    set -euo pipefail
    PATH="$SANDBOX_PATH"; SELFTEST_WORK="$WORK"; export SELFTEST_WORK
    log()  { echo "LOG $*" >> "$LINES"; }
    warn() { echo "WARN $*" >> "$LINES"; }
    nudge_author_with_fallback() { echo "$1|$2|$3" >> "$WORK/nudge.log"; return 0; }
    gate_render_reasons() { printf 'r1\nr2\n'; }
    BEAD_ID=ga-g1; BRANCH=fix/ga-g1-x; FAIL_REASONS="r"; GATE_RUN_ID=run1; AUTHOR="$1"; NOTIFY_AUTHOR="$2"
    eval "$GFUNC"
    eval "$GNUDGE_BLOCK"
    echo "notify_after=$NOTIFY_AUTHOR nudges=$([ -f "$WORK/nudge.log" ] && grep -c . "$WORK/nudge.log" || echo 0)"
  ) 2>&1 | tail -1
}
gnt() { ( eval "$GFUNC"; gate_fail_nudge_target "$@" ) 2>&1 | tail -1; }
for k in kimi-worker-remote-1 kimi-worker-wa-remote-1 kimi-worker-remote-gawisp9x kimi-worker-remote kimi-worker-wa-remote; do
  [ -z "$(gnt "$k" "$k")" ] && ok "autor $k (slot Kimi): sem alvo de cutucão — a bead acabou de ser solta, não há bead em ação para ele" || bad "autor $k ainda é cutucado: '$(gnt "$k" "$k")'"
done
[ "$(gnt dog-remote-1 dog-remote-1)" = dog-remote-1 ] && [ "$(gnt batista batista)" = batista ] && [ "$(gnt kimi-worker-remoteX kimi-worker-remoteX)" = kimi-worker-remoteX ] && [ "$(gnt wa-worker-remote-1 wa-worker-remote-1)" = wa-worker-remote-1 ] && ok "CONTROLE: dog-remote, crew nomeada, wa-worker-remote e um nome que só PARECE Kimi (kimi-worker-remoteX): o alvo segue o mesmo" || bad "alvo de outros autores mudou: $(gnt dog-remote-1 dog-remote-1)/$(gnt batista batista)/$(gnt kimi-worker-remoteX kimi-worker-remoteX)/$(gnt wa-worker-remote-1 wa-worker-remote-1)"
[ "$(gnt kimi-worker-remote-1 batista)" = batista ] && [ "$(gnt batista kimi-worker-remote-1)" = kimi-worker-remote-1 ] && ok "branch de crew com assignee Kimi (ou o contrário): quem é de crew segue cutucado — só o slot Kimi dos DOIS lados deixa de ser" || bad "mistura crew/Kimi: $(gnt kimi-worker-remote-1 batista)/$(gnt batista kimi-worker-remote-1)"
[ -z "$(gnt '' kimi-worker-remote-1)" ] && [ -z "$(gnt '' '')" ] && ok "autor desconhecido com alvo Kimi: sem cutucão; os dois vazios: continua vazio" || bad "autor vazio: '$(gnt '' kimi-worker-remote-1)'/'$(gnt '' '')'"
reset; r=$(run_gnudge kimi-worker-remote-1 kimi-worker-remote-1)
[ "$r" = "notify_after=kimi-worker-remote-1 nudges=0" ] && grep -q 'ga-9o328cr.1' "$LINES" && ok "FAIL de autor Kimi: o cutucão NÃO sai, NOTIFY_AUTHOR é restaurado para os passos seguintes e o log diz o porquê" || bad "FAIL autor Kimi: '$r' / $(cat "$LINES" 2>/dev/null)"
reset; r=$(run_gnudge dog-remote-1 dog-remote-1)
[ "$r" = "notify_after=dog-remote-1 nudges=1" ] && [ "$(cat "$WORK/nudge.log")" = "ga-g1|dog-remote-1|dog-remote-1" ] && ok "CONTROLE: FAIL de autor dog-remote: o cutucão sai como sempre, com a mesma bead/alvo/autor" || bad "FAIL autor dog: '$r' $(cat "$WORK/nudge.log" 2>/dev/null)"
reset; r=$(run_gnudge batista batista)
[ "$r" = "notify_after=batista nudges=1" ] && ok "CONTROLE: FAIL de crew nomeada: o cutucão sai como sempre" || bad "FAIL autor crew: '$r'"
GATE_DEC_LINES="$(grep -n 'gate_fail_nudge_target "\$AUTHOR" "\$NOTIFY_AUTHOR"' "$GATE" | cut -d: -f1 | tr '\n' ' ')"; GATE_NB=$(grep -n 'SELFTEST-EXTRACT nudge-call-site-1: BEGIN' "$GATE" | cut -d: -f1); GATE_NE=$(grep -n 'SELFTEST-EXTRACT nudge-call-site-1: END' "$GATE" | cut -d: -f1)
{ [ "$(printf '%s' "$GATE_DEC_LINES" | wc -w | tr -d ' ')" = 1 ] && [ -n "$GATE_NB" ] && [ "${GATE_DEC_LINES% }" -lt "$GATE_NB" ] && [ "$GATE_NB" -lt "$GATE_NE" ]; } && ok "o alvo do cutucão é decidido UMA vez, antes do bloco nudge-call-site-1 (que os selftests vizinhos extraem: segue intocado)" || bad "decisão do alvo do cutucão (linhas '$GATE_DEC_LINES', bloco $GATE_NB-$GATE_NE)"
# (liberação depois do cutucão suprimido, VERBATIM) o cutucão sai ANTES da liberação do assignee: a premissa "o FAIL vai soltar a bead" precisa deixar rastro quando a liberação não pega (achado médio do gate, 01/12)
run_gclr() { # run_gclr <flag do cutucão suprimido> <rc da liberação> — imprime as linhas de log que o bloco escreveu
  rm -f "$LINES"
  (
    set -euo pipefail
    log() { echo "LOG $*" >> "$LINES"; }
    BEAD_ID=ga-g1; _GATE_FAIL_KIMI_NUDGE_SUPPRESSED="$1"; _GFAIL_CLEAR_RC="$2"
    eval "$GCLR_BLOCK"
  ) >/dev/null 2>&1 || echo "EXIT-NONZERO" >> "$LINES"
  cat "$LINES" 2>/dev/null || true
}
reset; r=$(run_gclr 1 1)
case "$r" in *"ga-9o328cr.1"*"suprimido"*"NÃO completou (rc=1)"*) ok "cutucão suprimido + liberação que falhou (rc=1): o log diz que o slot segue como assignee sem aviso, com o rc observado" ;; *) bad "liberação falhou: '$r'" ;; esac
reset; r=$(run_gclr 1 13); case "$r" in *"NÃO completou (rc=13)"*) ok "…também quando outro ator pegou a bead (rc=13)" ;; *) bad "rc 13: '$r'" ;; esac
reset; r=$(run_gclr 1 0); [ -z "$r" ] && ok "CONTROLE: cutucão suprimido e liberação que pegou (rc=0): nada a registrar" || bad "rc 0 com cutucão suprimido: '$r'"
reset; r=$(run_gclr 0 1); [ -z "$r" ] && ok "CONTROLE: cutucão NÃO suprimido (autor de crew/dog) e liberação que falhou: o log da faixa Kimi fica calado" || bad "sem supressão: '$r'"
reset; r=$(run_gclr "" 2); [ -z "$r" ] && ok "CONTROLE: flag vazia vale como 'não suprimido' (nunca afirma o que não aconteceu)" || bad "flag vazia: '$r'"
# (encadeado, VERBATIM os dois blocos na ordem do gate) o bloco do cutucão é quem marca a supressão que o bloco da liberação lê
run_gchain() { # run_gchain <AUTHOR> <NOTIFY_AUTHOR> <rc da liberação> — imprime as linhas de log escritas pelos dois blocos
  rm -f "$LINES" "$WORK/nudge.log"
  (
    set -euo pipefail
    log() { echo "LOG $*" >> "$LINES"; }
    nudge_author_with_fallback() { echo "$1|$2|$3" >> "$WORK/nudge.log"; return 0; }
    gate_render_reasons() { printf 'r1\n'; }
    BEAD_ID=ga-g1; BRANCH=fix/ga-g1-x; FAIL_REASONS="r"; GATE_RUN_ID=run1; AUTHOR="$1"; NOTIFY_AUTHOR="$2"; _GFAIL_CLEAR_RC="$3"
    eval "$GFUNC"
    eval "$GNUDGE_BLOCK"
    eval "$GCLR_BLOCK"
  ) >/dev/null 2>&1 || echo "EXIT-NONZERO" >> "$LINES"
  cat "$LINES" 2>/dev/null || true
}
reset; r=$(run_gchain kimi-worker-remote-1 kimi-worker-remote-1 1)
case "$r" in *"não é cutucado"*"NÃO completou (rc=1)"*) ok "ENCADEADO: autor Kimi + liberação que falhou: os dois logs saem (o cutucão suprimido e o aviso de que a liberação não pegou)" ;; *) bad "encadeado Kimi/rc=1: '$r'" ;; esac
reset; r=$(run_gchain kimi-worker-remote-1 kimi-worker-remote-1 0)
case "$r" in *"não é cutucado"*) case "$r" in *"NÃO completou"*) bad "encadeado Kimi/rc=0 avisa de liberação que pegou: '$r'" ;; *) ok "ENCADEADO: autor Kimi + liberação que pegou: só o log do cutucão suprimido" ;; esac ;; *) bad "encadeado Kimi/rc=0: '$r'" ;; esac
reset; r=$(run_gchain dog-remote-1 dog-remote-1 1)
[ -z "$r" ] && ok "ENCADEADO CONTROLE: autor dog + liberação que falhou: nenhum log da faixa Kimi (o cutucão saiu; não há o que avisar)" || bad "encadeado dog/rc=1: '$r'"
# (página adiada do Mayor, VERBATIM o bloco do cutucão + a função REAL do settle) gate-fix 2 (01/12): o cutucão que falhava era o que armava a página do Mayor (ga-aijm2v.5, regra 3). Sem cutucão, uma devolução ao pool NÃO verificada ficava sem aviso
run_gdefer() { # run_gdefer <AUTHOR> <NOTIFY_AUTHOR> <devolução verificada 0|1> <run sem avaliação 0|1> <rc do mail> [pré-armado 1] — o bloco do cutucão e depois o settle, como o FAIL; imprime os estados; mail em $WORK/mail.log, comentário em $WORK/settle.bd
  rm -f "$LINES" "$WORK/nudge.log" "$WORK/mail.log" "$WORK/settle.bd"
  (
    set -euo pipefail
    log()  { echo "LOG $*" >> "$LINES"; }
    warn() { echo "WARN $*" >> "$LINES"; }
    nudge_author_with_fallback() { echo "$1|$2|$3" >> "$WORK/nudge.log"; return 0; }
    gate_render_reasons() { printf 'r1\n'; }
    _MAILRC="$5"
    gc() { printf '%s\n' "$*" >> "$WORK/mail.log"; return "$_MAILRC"; }
    bd() { printf '%s\n' "$*" >> "$WORK/settle.bd"; return 0; }
    GC_CITY="$WORK/city"; BEAD_ID=ga-g1; BRANCH=fix/ga-g1-x; FAIL_REASONS="r"; GATE_RUN_ID=run1; AUTHOR="$1"; NOTIFY_AUTHOR="$2"
    GATE_FAIL_MAYOR_DEFERRED=0; GATE_FAIL_MAYOR_DEFER_CTX=""; GATE_FAIL_MAYOR_DEFER_CANDIDATES=""; GATE_FAIL_MAYOR_DEFER_NUDGE_SKIPPED=0
    GATE_FAIL_REDISPATCH_VERIFIED="$3"; GATE_FAIL_NO_EVAL_RUN="$4"; GATE_FAIL_CAP_ESCALATED=0; GATE_FAIL_POOL_VETO_REASONS=""
    eval "$GFUNC"
    eval "$GSETTLE"
    eval "$GNUDGE_BLOCK"
    if [ "${6:-0}" = 1 ]; then # o ramo de adiamento do nudge_author_with_fallback (nenhum candidato cutucado), como ele o arma
      GATE_FAIL_MAYOR_DEFERRED=1; GATE_FAIL_MAYOR_DEFER_CTX="Gate FAIL for ga-g1 (branch fix/ga-g1-x, gate_run run1)"; GATE_FAIL_MAYOR_DEFER_CANDIDATES="dog-remote-1 batista"
    fi
    _armed="$GATE_FAIL_MAYOR_DEFERRED"
    gate_fail_settle_deferred_mayor_wake
    echo "armed=$_armed nudges=$([ -f "$WORK/nudge.log" ] && grep -c . "$WORK/nudge.log" || echo 0) deferred_after=${GATE_FAIL_MAYOR_DEFERRED:-0} skipped_after=${GATE_FAIL_MAYOR_DEFER_NUDGE_SKIPPED:-0} mails=$([ -f "$WORK/mail.log" ] && grep -c . "$WORK/mail.log" || echo 0)"
  ) 2>&1 | tail -1
}
reset; r=$(run_gdefer kimi-worker-remote-1 kimi-worker-remote-1 0 0 0); ml=$(cat "$WORK/mail.log" 2>/dev/null || true); cm=$(cat "$WORK/settle.bd" 2>/dev/null || true)
[ "$r" = "armed=1 nudges=0 deferred_after=0 skipped_after=0 mails=1" ] && ok "FAIL de autor Kimi + devolução NÃO verificada: o bloco arma o adiamento (sem cutucão) e o settle PÁGINA o Mayor uma vez, zerando as duas bandeiras" || bad "Kimi/não verificada: '$r' / $ml"
case "$ml" in *"mail send mayor"*"Gate FAIL for ga-g1 (branch fix/ga-g1-x, gate_run run1)"*"kimi-worker-remote-1"*"deliberately NOT nudged"*"Please look at ga-g1"*) ok "a página diz a verdade: o slot Kimi foi deixado sem cutucão DE PROPÓSITO (e traz o contexto do FAIL e o slot)" ;; *) bad "texto da página Kimi: '$ml'" ;; esac
case "$ml" in *"could not nudge ANY"*|*"nudge failed"*) bad "a página do Kimi afirma um cutucão que falhou (nunca foi tentado): '$ml'" ;; *) ok "…e não afirma um cutucão que falhou (nenhum foi tentado)" ;; esac
case "$cm" in *"comment ga-g1 Mayor PAGED (ga-aijm2v.5): the author nudge was skipped on purpose (Kimi slot) and "*) ok "o comentário da bead registra a página com o motivo verdadeiro (cutucão pulado de propósito)" ;; *) bad "comentário da página Kimi: '$cm'" ;; esac
reset; r=$(run_gdefer kimi-worker-remote-1 kimi-worker-remote-1 1 0 0)
[ "$r" = "armed=1 nudges=0 deferred_after=0 skipped_after=0 mails=0" ] && grep -q 'Mayor NOT paged for ga-g1' "$LINES" && ! grep -q 'paging the Mayor after all' "$LINES" && ok "FAIL de autor Kimi + devolução VERIFICADA pela releitura: o Mayor NÃO é paginado e o slot segue sem cutucão (o log diz por quê)" || bad "Kimi/verificada: '$r' / $(cat "$LINES" 2>/dev/null)"
reset; r=$(run_gdefer kimi-worker-remote-1 kimi-worker-remote-1 0 1 0); ml=$(cat "$WORK/mail.log" 2>/dev/null || true)
[ "$r" = "armed=1 nudges=0 deferred_after=0 skipped_after=0 mails=1" ] && case "$ml" in *"reviewer TIMEOUT"*) true ;; *) false ;; esac && ok "FAIL de autor Kimi num run SEM avaliação (timeout de revisor): a página sai mesmo com a releitura boa (o teto não limita esse laço)" || bad "Kimi/sem avaliação: '$r' / $ml"
reset; r=$(run_gdefer kimi-worker-remote-1 kimi-worker-remote-1 0 0 1); cm=$(cat "$WORK/settle.bd" 2>/dev/null || true)
case "$cm" in *"Mayor page FAILED (ga-aijm2v.5): the author nudge was skipped on purpose (Kimi slot) and "*"could NOT be sent"*) ok "mail ao Mayor que falhou: o comentário diz 'page FAILED', com o motivo verdadeiro" ;; *) bad "mail do Mayor falhou: '$cm'" ;; esac
reset; r=$(run_gdefer dog-remote-1 dog-remote-1 0 0 0)
[ "$r" = "armed=0 nudges=1 deferred_after=0 skipped_after=0 mails=0" ] && ok "CONTROLE: FAIL de autor dog-remote: o bloco não arma nada (o cutucão sai; quem arma, se ele falhar, é o nudge_author_with_fallback)" || bad "dog: '$r'"
reset; r=$(run_gdefer batista batista 0 0 0)
[ "$r" = "armed=0 nudges=1 deferred_after=0 skipped_after=0 mails=0" ] && ok "CONTROLE: FAIL de crew nomeada: o bloco não arma nada" || bad "crew: '$r'"
reset; r=$(run_gdefer dog-remote-1 dog-remote-1 0 0 0 1); ml=$(cat "$WORK/mail.log" 2>/dev/null || true); cm=$(cat "$WORK/settle.bd" 2>/dev/null || true)
[ "$r" = "armed=1 nudges=1 deferred_after=0 skipped_after=0 mails=1" ] && case "$ml" in *"could not nudge ANY author candidate (dog-remote-1 batista); the author was never notified, AND "*) true ;; *) false ;; esac && case "$cm" in *"Mayor PAGED (ga-aijm2v.5): the author nudge failed (ephemeral session) and "*) true ;; *) false ;; esac && ok "CONTROLE: adiamento armado pelo cutucão que FALHOU (autor dog): o texto da página e do comentário seguem os de sempre ('could not nudge ANY…', 'nudge failed')" || bad "controle do cutucão que falhou: '$r' / $ml / $cm"
# a ordem no gate: a bandeira do cutucão pulado é zerada a cada FAIL (junto com as outras do adiamento), ANTES do bloco que a arma, e o settle roda DEPOIS dele
l_rst=$(awk 'prev ~ /^  GATE_FAIL_MAYOR_DEFER_CANDIDATES=""$/ && $0 ~ /^  GATE_FAIL_MAYOR_DEFER_NUDGE_SKIPPED=0$/ {print NR; exit} {prev=$0}' "$GATE"); l_nb=$(grep -n 'SELFTEST-EXTRACT gate-fail-kimi-nudge: BEGIN' "$GATE" | cut -d: -f1); l_ne=$(grep -n 'SELFTEST-EXTRACT gate-fail-kimi-nudge: END' "$GATE" | cut -d: -f1); l_st=$(grep -n '^        gate_fail_settle_deferred_mayor_wake || true$\|^    gate_fail_settle_deferred_mayor_wake || true$\|^  gate_fail_settle_deferred_mayor_wake || true$' "$GATE" | head -1 | cut -d: -f1)
{ [ -n "$l_rst" ] && [ -n "$l_nb" ] && [ -n "$l_ne" ] && [ -n "$l_st" ] && [ "$l_rst" -lt "$l_nb" ] && [ "$l_ne" -lt "$l_st" ]; } && ok "a bandeira do cutucão pulado é zerada por FAIL (linha $l_rst) antes do bloco (linha $l_nb) e o settle da página roda depois dele (linha $l_st)" || bad "ordem do adiamento (reset=$l_rst bloco=$l_nb..$l_ne settle=$l_st)"
l_cn=$(grep -n 'gate_clear_assignee_if_holder "\$BEAD_ID" "\$BEAD_CITY" || _GFAIL_CLEAR_RC' "$GATE" | head -1 | cut -d: -f1); l_ob2=$(grep -n 'SELFTEST-EXTRACT gate-fail-kimi-clear-obs: BEGIN' "$GATE" | cut -d: -f1); n_cl=$(grep -c 'gate_clear_assignee_if_holder "\$BEAD_ID" "\$BEAD_CITY" || _GFAIL_CLEAR_RC' "$GATE" || true)
{ [ "$n_cl" = 1 ] && [ -n "$l_cn" ] && [ -n "$l_ob2" ] && [ "$l_ob2" -gt "$l_cn" ] && [ "$l_ob2" -le "$((l_cn + 6))" ]; } && ok "a observação da liberação vem logo DEPOIS da chamada que a faz (ela lê o rc que a chamada gravou)" || bad "ordem da observação da liberação (chamadas=$n_cl liberação=$l_cn observação=$l_ob2)"
n=$(grep -c 'gate_kimi_lane_capped "\$_GFAIL_LANE_LABELS"' "$GATE" || true); l_blk=$(grep -n 'SELFTEST-EXTRACT gate-fail-kimi-lane: END' "$GATE" | cut -d: -f1); l_wr=$(grep -n 'update "$BEAD_ID" --set-metadata "gc.routed_to=$_GFAIL_ROUTE"' "$GATE" | head -1 | cut -d: -f1); l_rm=$(grep -n 'label remove "$BEAD_ID" "lane:kimi"' "$GATE" | head -1 | cut -d: -f1); l_ob=$(grep -n 'SELFTEST-EXTRACT gate-fail-kimi-exit-obs: BEGIN' "$GATE" | cut -d: -f1); l_cm=$(grep -n 'Gate FAILED (attempt ${NEW_ATTEMPT}/${GATE_FIX_CAP}) — labeled gate:needs-fix; story:in-flight + gate:reviewing' "$GATE" | head -1 | cut -d: -f1)
{ [ "$n" = 1 ] && [ -n "$l_rm" ] && [ -n "$l_wr" ] && [ "$l_rm" -lt "$l_wr" ]; } && ok "o teto é decidido numa chamada só e o rótulo sai ANTES da rota ser gravada (rótulo que fica com a rota do pool seria a pior ordem: o Pilot a levaria de volta ao Kimi)" || bad "ordem do teto (decisões=$n remoção=$l_rm rota=$l_wr)"
{ [ -n "$l_ob" ] && [ -n "$l_cm" ] && [ "$l_wr" -lt "$l_cm" ] && [ "$l_cm" -lt "$l_ob" ]; } && ok "a observação do rótulo é um 2º comentário: vem DEPOIS da escrita, da releitura e do comentário do FAIL" || bad "ordem da observação (rota=$l_wr comentário=$l_cm obs=$l_ob)"
l_fre=$(grep -n 'SELFTEST-EXTRACT gate-fail-final-reread: END' "$GATE" | cut -d: -f1)
{ [ -n "$l_fre" ] && [ -n "$l_cm" ] && [ "$l_cm" -gt "$l_fre" ] && [ "$l_cm" -le "$((l_fre + 4))" ]; } && ok "o comentário do FAIL continua a até 4 linhas do fim da releitura (o gate-fail-ephemeral-mayor-defer mede essa distância: nada de bloco novo no meio)" || bad "o comentário do FAIL se afastou da releitura (fim da releitura=$l_fre comentário=$l_cm)"
GF_CAP=$(grep -c '^    GATE_KIMI_FIX_CAP=2$' "$GATE" || true); PL_CAP=$(grep -c '^PILOT_KIMI_FIX_CAP=2$' "$DISPATCHER" || true)
{ [ "$GF_CAP" = 1 ] && [ "$PL_CAP" = 1 ]; } && ok "os dois daemons trazem o MESMO teto (2), literal nos dois: GATE_KIMI_FIX_CAP no gate e PILOT_KIMI_FIX_CAP no Pilot (não há lib comum: o selftest é o que os mantém iguais)" || bad "teto duplicado: gate=$GF_CAP pilot=$PL_CAP"

echo "── ga-hymusz3: o seletor do host da faixa Kimi (Hetzner de sempre × mini 16)"
# O bloco de constantes roda VERBATIM (do PILOT_KIMI_HOST_FLAG ao PILOT_KIMI_ROUTE) num shell filho, com GC_CITY numa cidade falsa: o que se afirma é o nome dos dois templates e a bandeira do nó em cada modo.
KH_BLK="$(awk '/^PILOT_KIMI_HOST_FLAG=/{f=1} f{print} f&&/^PILOT_KIMI_ROUTE=/{exit}' "$DISPATCHER")"
[ -n "$KH_BLK" ] && ok "o bloco do seletor de host existe no Pilot (PILOT_KIMI_HOST_FLAG até PILOT_KIMI_ROUTE)" || bad "bloco do seletor de host não achado"
kh() { ( set -euo pipefail; GC_CITY="$WORK/khcity"; unset PILOT_KIMI_NODE_FLAG PILOT_KIMI_HOST_FLAG; eval "$*"; eval "$KH_BLK"; printf '%s|%s|%s' "$PILOT_KIMI_TEMPLATE" "$PILOT_KIMI_WA_TEMPLATE" "$PILOT_KIMI_NODE_FLAG" ) 2>&1 | tail -1; }
rm -rf "$WORK/khcity"; mkdir -p "$WORK/khcity/.gc"
r=$(kh ':'); [ "$r" = "kimi-worker-remote|kimi-worker-wa-remote|$WORK/khcity/.gc/hetzner-node.on" ] && ok "sem a bandeira do host: o Hetzner de sempre (os dois templates antigos e .gc/hetzner-node.on)" || bad "sem a bandeira do host: '$r'"
: > "$WORK/khcity/.gc/kimi-host-mini16.on"
r=$(kh ':'); [ "$r" = "kimi-worker-remote-mini16|kimi-worker-wa-remote-mini16|$WORK/khcity/.gc/pilot-remote-mini16.on" ] && ok "com .gc/kimi-host-mini16.on: os templates -mini16 e a bandeira do nó é .gc/pilot-remote-mini16.on" || bad "com a bandeira do host: '$r'"
r=$(kh 'PILOT_KIMI_NODE_FLAG=/x/outra.on'); [ "$r" = "kimi-worker-remote-mini16|kimi-worker-wa-remote-mini16|/x/outra.on" ] && ok "PILOT_KIMI_NODE_FLAG do ambiente vence no modo mini 16" || bad "node flag por env (16): '$r'"
rm -f "$WORK/khcity/.gc/kimi-host-mini16.on"; ln -s "$WORK/khcity/.gc/nao-existe" "$WORK/khcity/.gc/kimi-host-mini16.on"
r=$(kh ':'); [ "$r" = "kimi-worker-remote-mini16|kimi-worker-wa-remote-mini16|$WORK/khcity/.gc/pilot-remote-mini16.on" ] && ok "link quebrado na bandeira do host conta como presente (-L): quem a pôs queria o 16" || bad "link quebrado: '$r'"
rm -f "$WORK/khcity/.gc/kimi-host-mini16.on"
r=$(kh 'PILOT_KIMI_HOST_FLAG="$WORK/khcity/.gc/outro-host.on"; : > "$PILOT_KIMI_HOST_FLAG"'); [ "$r" = "kimi-worker-remote-mini16|kimi-worker-wa-remote-mini16|$WORK/khcity/.gc/pilot-remote-mini16.on" ] && ok "PILOT_KIMI_HOST_FLAG troca o caminho da bandeira" || bad "host flag por env: '$r'"
# os agentes que o Pilot abre no modo 16 existem com o prompt (o gc session new <template> precisa deles)
for t in kimi-worker-remote-mini16 kimi-worker-wa-remote-mini16; do
  [ -f "$SELF_DIR/../../../agents/$t/agent.toml" ] && [ -f "$SELF_DIR/../../../agents/$t/prompt.template.md" ] && ok "o template $t que o Pilot abre no modo 16 existe (agent.toml + prompt.template.md)" || bad "falta agents/$t"
done
# o selftest do gate: o alias cru do modo 16 (kimi-worker-remote-mini16-1) é do slot Kimi (não é cutucado no FAIL), como o do Hetzner
[ "$(grep -c "kimi-worker-remote|kimi-worker-remote-\*|kimi-worker-wa-remote|kimi-worker-wa-remote-\*" "$GATE" || true)" -ge 2 ] && ok "o gate reconhece kimi-worker-remote-* e kimi-worker-wa-remote-* (o globo cobre kimi-worker-remote-mini16-1 e kimi-worker-wa-remote-mini16-1)" || bad "o gate perdeu os globos do slot Kimi"
case "kimi-worker-remote-mini16-1" in kimi-worker-remote-*) ok "kimi-worker-remote-mini16-1 casa kimi-worker-remote-*" ;; *) bad "globo GA" ;; esac
case "kimi-worker-wa-remote-mini16-1" in kimi-worker-wa-remote-*) ok "kimi-worker-wa-remote-mini16-1 casa kimi-worker-wa-remote-*" ;; *) bad "globo WA" ;; esac

echo "── triagem (unidade): veto, sem texto, ilegível; nenhum termo barra (decisão 09/11)"
run_screen() { ( set -euo pipefail; PATH="$SANDBOX_PATH"; PILOT_NODE_FIRST_VETO_LABELS="node:never needs:engine-window exec:manual"; eval "$FUNCS"; _pilot_kimi_screen "$1" ) 2>&1 | tail -1; }
sj() { jq -cn --arg l "$1" --arg t "$2" --arg d "$3" '{id:"ga-s", title:$t, description:$d, labels:($l | split(",") | map(select(length > 0)))}'; }
S() { run_screen "$(sj "$1" "$2" "$3")"; }
r=$(S "lane:kimi,story:approved" "Refatorar o gate" "Mexe só no script do gate e no selftest."); [ "$r" = ok ] && ok "bead limpa: ok" || bad "bead limpa: '$r'"
for v in node:never needs:engine-window exec:manual; do
  r=$(S "lane:kimi,story:approved,$v" "Refatorar o gate" "Texto limpo."); [ "$r" = "veto:$v" ] && ok "rótulo $v: veto:$v" || bad "rótulo $v: '$r'"
done
r=$(S "lane:kimi,node:never-ever" "Refatorar o gate" "Texto limpo."); [ "$r" = ok ] && ok "node:never-ever NÃO é node:never (token inteiro)" || bad "node:never-ever: '$r'"
r=$(S "lane:kimi,node:never" "Importa os leads" "tem CPF"); [ "$r" = "veto:node:never" ] && ok "o veto por rótulo continua valendo com qualquer texto (a bead devolvida pelo worker é rebaixada)" || bad "veto por rótulo: '$r'"
while IFS='|' read -r exp text; do
  [ -n "$exp" ] || continue
  r=$(S lane:kimi "Título limpo" "$text"); [ "$r" = ok ] && ok "termo antigo '$exp' agora é ok ← '$text'" || bad "'$text': esperava ok sem a triagem por termo, veio '$r'"
done <<'EOF'
cpf|o CPF do cliente
cpf|use 123.456.789-09 no teste
telefone|liga pro telefone
telefone|número do celular
telefone|manda no WhatsApp
telefone|usa o whapi
telefone|(11) 98765-4321
conversa|lê a conversa
conversa|histórico de conversas
lead|importa os leads
proprietario|PROPRIETÁRIO do lote
chip/frota|troca o chip
chip/frota|a frota de números
pipedrive|sincroniza com o Pipedrive
email|manda e-mail
email|fulano@exemplo.com.br
dado-pessoal|tem dados pessoais
shared/data|lê shared/data/x
shared/data|abre pessoas.db
numero-longo|cliente 12345678901
numero-longo|a empresa 12345678000190
numero-longo|manda pro 5531999998888
numero-longo|ligar 98765-4321
numero-longo|CNPJ 12.345.678/0001-90
numero-longo|fixo 3456-7890
numero-longo|zap 11-9876-5432
numero-longo|zap 11 98765 4321
numero-longo|zap 11.98765.4321
numero-longo|zap 011 9 8765 4321
numero-longo|zap 55 11 98765 4321
numero-longo|ligar 98765 4321
numero-longo|ligar 98765.4321
numero-longo|documento 123 456 789 09
numero-longo|documento 123.456.789 09
numero-longo|documento 123456789-09
numero-longo|documento 123.456.78909
numero-longo|documento 123-456-789-09
numero-longo|empresa 12345678/0001-90
numero-longo|empresa 12345678/000190
numero-longo|empresa 12.345.678/000190
numero-longo|empresa 12 345 678 0001 90
numero-longo|empresa 12.345.678 0001 90
telefone|(31) 9 9999-8888
telefone|(31) 9 9999 8888
telefone|+55 (31) 9 9999-8888
telefone|(31) 99999–8888
telefone|(31)99999-8888
telefone|(31) 3333-4444
telefone|+55 31 99999 8888
telefone|+5531999998888
numero-longo|9 9999-8888
numero-longo|9 9999 8888
numero-longo|3333 4444
numero-longo|3333.4444
numero-longo|zap 11 98765–4321
EOF
# Qualquer separador Unicode também é texto comum agora: não há mais normalização para casar números.
for dash in '\xe2\x80\x90' '\xe2\x80\x91' '\xe2\x80\x92' '\xe2\x80\x93' '\xe2\x80\x94' '\xe2\x80\x95' '\xe2\x88\x92' '\xef\xbc\x8d'; do
  r=$(S lane:kimi "T" "zap 11 98765$(printf "$dash")4321"); [ "$r" = ok ] && ok "separador Unicode $dash em número antes barrado: ok" || bad "separador $dash em 'zap 11 98765?4321': '$r'"
  r=$(S lane:kimi "T" "fixo 3333$(printf "$dash")4444"); [ "$r" = ok ] && ok "separador Unicode $dash em outro número antes barrado: ok" || bad "separador $dash em 'fixo 3333?4444': '$r'"
done
r=$(S lane:kimi "T" "commits d12b6923f e 6474abc8d na bead ga-do1ixn.3, 123456789 linhas, porta 1234567, dia 2026-10-28, v1.2.3"); [ "$r" = ok ] && ok "sha, id, data e versão continuam ok" || bad "texto operacional: '$r'"
for t in '2026-10-28 19:15:00' '28/10/2026 19:15' '28.10.2026' '2026-10-28 2026-10-29' 'versão 1.2.3 e 4.5.6' 'linhas 120 130 140 150' 'ip 10.0.0.1 e 172.16.0.254' '5000 MB livres, 4803 MB' 'teto 1000 linhas, 800 de produção' 'ga-do1ixn.3 e ga-do1ixn.5'; do
  r=$(S lane:kimi "T" "$t"); [ "$r" = ok ] && ok "data, hora, versão e contagem são texto comum: '$t'" || bad "texto operacional '$t': '$r'"
done
r=$(S lane:kimi "T" "zap $(printf '11\xc2\xa098765\xc2\xa04321')"); [ "$r" = ok ] && ok "espaço sem quebra em número antes barrado: ok" || bad "NBSP: '$r'"
r=$(S lane:kimi "T" "zap $(printf '\xef\xbc\x91\xef\xbc\x91\xef\xbc\x99\xef\xbc\x98\xef\xbc\x97\xef\xbc\x96\xef\xbc\x95\xef\xbc\x94\xef\xbc\x93\xef\xbc\x92\xef\xbc\x91')"); [ "$r" = ok ] && ok "dígitos de largura total antes barrados: ok" || bad "dígito largo: '$r'"
r=$(S lane:kimi "T" "$(printf 'o proprieta\xcc\x81rio do lote')"); [ "$r" = ok ] && ok "termo antigo com acento decomposto (NFD): ok" || bad "NFD: '$r'"
r=$(S lane:kimi "Importar leads" "texto limpo"); [ "$r" = ok ] && ok "termo antigo no TÍTULO: ok" || bad "título: '$r'"
r=$(run_screen '{"id":"ga-s","title":"t","description":"limpo","notes":"fala do WhatsApp"}'); [ "$r" = ok ] && ok "termo antigo nas notas: ok" || bad "notas: '$r'"
# Os campos de metadata story.* continuam validados, mas seu texto não é mais casado com termos.
for mk in story.criterios story.estrela_guia story.equilibrios; do
  r=$(run_screen "$(jq -cn --arg k "$mk" '{id:"ga-s",title:"t",description:"limpo",labels:[],metadata:{($k):"importar o CPF do cliente"}}')"); [ "$r" = ok ] && ok "termo antigo em metadata $mk: ok" || bad "metadata $mk: '$r'"
done
r=$(run_screen '{"id":"ga-s","title":"t","description":"limpo","labels":[],"metadata":{"story.criterios":"abre o painel e confere o log","story.estrela_guia":"rápido","story.equilibrios":"sem risco"}}'); [ "$r" = ok ] && ok "CONTROLE: metadata story.* limpos não barram" || bad "metadata limpo: '$r'"
r=$(run_screen '{"id":"ga-s","title":"t","description":"limpo","labels":[],"metadata":{"gc.routed_to":"kimi-lane","pilot.dispatching_at":"1793280866"}}'); [ "$r" = ok ] && ok "CONTROLE: metadata operacional (rota, carimbo de tempo) não entra na validação dos campos story.*" || bad "metadata operacional: '$r'"
r=$(run_screen '{"id":"ga-s","title":"t","description":"limpo","labels":[],"metadata":{"story.criterios":{"a":1}}}'); [ "$r" = ilegivel ] && ok "story.criterios que não é texto: ilegivel (espera; nunca ok)" || bad "story.criterios objeto: '$r'"
r=$(run_screen '{"id":"ga-s","title":"t","description":"limpo","labels":[],"metadata":{"story.estrela_guia":{"a":1}}}'); [ "$r" = ilegivel ] && ok "story.estrela_guia que não é texto: ilegivel (espera; nunca ok)" || bad "story.estrela_guia objeto: '$r'"
r=$(run_screen '{"id":"ga-s","title":"t","description":"limpo","labels":[],"metadata":{"story.equilibrios":{"a":1}}}'); [ "$r" = ilegivel ] && ok "story.equilibrios que não é texto: ilegivel (espera; nunca ok)" || bad "story.equilibrios objeto: '$r'"
r=$(run_screen '{"id":"ga-s","title":"t","description":"limpo","labels":[],"metadata":"isto-nao-e-objeto"}'); [ "$r" = ilegivel ] && ok "metadata que não é objeto: ilegivel" || bad "metadata string: '$r'"
r=$(S lane:kimi "T" "um leader, um chipset, leadership, conversão de cores, o log do gate"); [ "$r" = ok ] && ok "palavras com prefixos dos termos antigos também são ok" || bad "texto comum: '$r'"

echo "── teto de reprovações no Pilot: o contador (gate:fix-attempt:N) e o veredito teto:<N> da triagem (ga-9o328cr.1)"
[ -z "$PMISSING" ] && ok "o Pilot define _pilot_kimi_fix_attempts" || bad "o Pilot não define:$PMISSING (ga-9o328cr.1 não aplicada)"
# _pilot_kimi_fix_attempts <rótulos separados por vírgula> imprime o contador de reprovações: o MAIOR gate:fix-attempt:N; um :0 explícito é o ZERO do humano e vence (a mesma regra do gate); o que não leio é ignorado
fa() { ( set -euo pipefail; PATH="$SANDBOX_PATH"; eval "$FUNCS"; _pilot_kimi_fix_attempts "$1" ) 2>&1 | tail -1; }
[ "$(fa '')" = 0 ] && [ "$(fa 'lane:kimi,story:approved')" = 0 ] && ok "sem gate:fix-attempt: contador 0" || bad "sem contador: '$(fa '')'/'$(fa 'lane:kimi')'"
[ "$(fa 'lane:kimi,gate:fix-attempt:1')" = 1 ] && [ "$(fa 'gate:fix-attempt:2')" = 2 ] && [ "$(fa 'a,gate:fix-attempt:1,b,gate:fix-attempt:3,c')" = 3 ] && ok "lê o contador no meio da lista; com dois, vale o MAIOR (um residual {1,3} não faz o teto estagnar)" || bad "contador: '$(fa 'lane:kimi,gate:fix-attempt:1')'/'$(fa 'gate:fix-attempt:2')'/'$(fa 'a,gate:fix-attempt:1,b,gate:fix-attempt:3,c')'"
[ "$(fa 'gate:fix-attempt:2,gate:fix-attempt:0')" = 0 ] && [ "$(fa 'gate:fix-attempt:0,gate:fix-attempt:3')" = 0 ] && ok "um :0 explícito é o zero do humano: vence os outros, em qualquer ordem" || bad "zero explícito: '$(fa 'gate:fix-attempt:2,gate:fix-attempt:0')'/'$(fa 'gate:fix-attempt:0,gate:fix-attempt:3')'"
[ "$(fa 'gate:fix-attempt:02')" = 2 ] && [ "$(fa 'gate:fix-attempt:08')" = 8 ] && ok "zero à esquerda é decimal (02 e 08, nunca octal inválido)" || bad "zero à esquerda: '$(fa 'gate:fix-attempt:02')'/'$(fa 'gate:fix-attempt:08')'"
for junk in 'gate:fix-attempt:' 'gate:fix-attempt:x' 'gate:fix-attempt:-1' 'gate:fix-attempt:1.5' 'gate:fix-attempts:3' 'xgate:fix-attempt:3' 'gate:fix-attempt'; do
  [ "$(fa "lane:kimi,$junk")" = 0 ] && ok "rótulo que não é o contador ('$junk'): ignorado" || bad "rótulo '$junk' lido como contador: '$(fa "lane:kimi,$junk")'"
done
[ "$(fa 'gate:fix-attempt:99999999999999999999')" -ge 2 ] 2>/dev/null && ok "contador com dezenas de dígitos: enorme (>= teto), sem estouro que viraria 0" || bad "contador enorme: '$(fa 'gate:fix-attempt:99999999999999999999')'"
for big in 18446744073709551616 9223372036854775808; do
  [ "$(fa "gate:fix-attempt:$big")" -ge 2 ] 2>/dev/null && ok "contador $big (dá a volta em 64 bits: sem a guarda viraria 0 ou negativo): vale >= teto, nunca zero" || bad "contador $big: '$(fa "gate:fix-attempt:$big")'"
done
r=$(S "lane:kimi,gate:fix-attempt:2" "Título" "Texto limpo."); [ "$r" = "teto:2" ] && ok "triagem: lane:kimi com 2 reprovações → teto:2" || bad "triagem com 2 reprovações: '$r'"
r=$(S "lane:kimi,gate:fix-attempt:3,gate:needs-fix" "Título" "Texto limpo."); [ "$r" = "teto:3" ] && ok "triagem: com 3 reprovações → teto:3 (o número que o comentário vai dizer)" || bad "triagem com 3 reprovações: '$r'"
r=$(S "lane:kimi,gate:fix-attempt:1,gate:needs-fix" "Título" "Texto limpo."); [ "$r" = ok ] && ok "CONTROLE: com 1 reprovação a bead ainda é ok (a faixa tenta de novo)" || bad "triagem com 1 reprovação: '$r'"
r=$(S "lane:kimi,gate:fix-attempt:2,gate:fix-attempt:0" "Título" "Texto limpo."); [ "$r" = ok ] && ok "CONTROLE: contador zerado pelo humano (:0 ao lado do :2) volta a ser ok" || bad "triagem com zero explícito: '$r'"
r=$(S "lane:kimi,node:never,gate:fix-attempt:2" "Título" "Texto limpo."); [ "$r" = "veto:node:never" ] && ok "o veto por rótulo vem ANTES do teto (a bead devolvida pelo kimi-worker segue com o motivo do veto)" || bad "veto + teto: '$r'"
r=$(S "lane:kimi,gate:fix-attempt:2" "Título" ""); [ "$r" = "teto:2" ] && ok "o teto vem ANTES da leitura do texto: bead sem descrição e com 2 reprovações sai da faixa (não espera na triagem)" || bad "teto + sem texto: '$r'"
r=$(run_screen '{"id":"ga-s","title":"t","description":"limpo","labels":"lane:kimi"}'); [ "$r" = ilegivel ] && ok "CONTROLE: rótulos que não são lista continuam ilegivel (o teto não os lê às cegas)" || bad "rótulos ilegíveis com o teto: '$r'"
r=$( ( set -euo pipefail; PATH="$SANDBOX_PATH"; PILOT_NODE_FIRST_VETO_LABELS="node:never needs:engine-window exec:manual"; eval "$FUNCS"; _pilot_kimi_fix_attempts() { printf 'x'; }; _pilot_kimi_screen "$(sj "lane:kimi" "Título" "Texto limpo.")" ) 2>&1 | tail -1 )
[ "$r" = ilegivel ] && ok "leitura do contador que não devolve um inteiro: ilegivel — a bead espera, nunca é lida como 'zero reprovações' e despachada" || bad "contador ilegível: '$r'"
r=$( ( set -euo pipefail; PATH="$SANDBOX_PATH"; PILOT_NODE_FIRST_VETO_LABELS="node:never needs:engine-window exec:manual"; eval "$FUNCS"; _pilot_kimi_fix_attempts() { :; }; _pilot_kimi_screen "$(sj "lane:kimi" "Título" "Texto limpo.")" ) 2>&1 | tail -1 )
[ "$r" = ilegivel ] && ok "leitura do contador que não imprime nada: ilegivel (vazio não é zero)" || bad "contador vazio: '$r'"
r=$(run_screen '{"id":"ga-s","title":"t","labels":[]}'); [ "$r" = "sem-texto" ] && ok "sem descrição: sem-texto" || bad "sem descrição: '$r'"
r=$(S lane:kimi "T" "   "); [ "$r" = "sem-texto" ] && ok "descrição só de espaço: sem-texto" || bad "descrição em branco: '$r'"
r=$(S lane:kimi "" "texto"); [ "$r" = "sem-texto" ] && ok "título vazio: sem-texto" || bad "título vazio: '$r'"
for bj in '{"id":"ga-s","title":"t","description":{"a":1}}' '{"id":"ga-s","title":5,"description":"x"}' '{"id":"ga-s","title":"t","description":"x","labels":"lane:kimi"}' '{"id":"ga-s","title":"t","description":"x","labels":[1]}' 'isto-nao-e-json' '[1]'; do
  r=$(run_screen "$bj"); [ "$r" = "ilegivel" ] && ok "ilegivel ← $bj" || bad "$bj: esperava ilegivel, veio '$r'"
done

echo "── triagem (passada): só veto rebaixa; texto antes barrado despacha; sem texto espera"
V1=$(b ga-v1 "lane:kimi,node:never" kimi-lane); V2=$(b ga-v2 "lane:kimi,exec:manual"); V3=$(b ga-v3 "lane:kimi,node:never-ever" kimi-lane)
P1=$(b ga-p1 "lane:kimi" kimi-lane "Importa os leads do Pipedrive"); P2=$(b ga-p2 "lane:kimi" "" "Troca o chip da frota")
E1=$(b ga-e1 "lane:kimi" kimi-lane ""); X1=$(jq -cn '{id:"ga-x1",title:"t",description:{"a":1},priority:2,labels:["lane:kimi"],metadata:{}}'); WP=$(b wa-p9 "lane:kimi,node:never" kimi-lane "tem o CPF do cliente")
reset; on; r=$(run_pass "[$V1,$P1,$K1]" "[$V2,$P2]")
[ "$(cat "$DCALLS" 2>/dev/null)" = "ga-p1 lane=small kimi=1" ] && [ "$r" = "small= big= n=0/0 dispatched=1" ] && ok "aberta: depois das 2 com veto, ga-p1 (texto antes barrado) vai a dispatch_one" || bad "aberta com vetos e texto antigo: '$r' / $(cat "$DCALLS" 2>/dev/null)"
grep -q 'update ga-v1 --remove-label lane:kimi --set-metadata gc.routed_to=gastown.dog -q' "$CALLS" && ok "veto (node:never) já em kimi-lane: tira o rótulo E devolve a rota a gastown.dog, numa só chamada" || bad "rebaixamento de ga-v1: $(grep 'ga-v1' "$CALLS")"
! grep -q 'update ga-p1 --remove-label' "$CALLS" && ! grep -q 'update ga-p2 --remove-label' "$CALLS" && ok "termos antigos em ga-p1/ga-p2 NÃO rebaixam" || bad "texto antigo rebaixado: $(grep -E 'ga-(p1|p2)' "$CALLS")"
grep -q 'update ga-v2 --remove-label lane:kimi -q' "$CALLS" && ! grep -q 'update ga-v2 .*set-metadata' "$CALLS" && ok "veto sem rota de espera gravada: só o rótulo sai, a rota não é tocada" || bad "rebaixamento sem rota: $(grep -E 'ga-v2' "$CALLS")"
grep -q 'comment ga-v1 .*node:never' "$CALLS" && ! grep -q 'comment ga-p1 ' "$CALLS" && ! grep -q 'comment ga-p2 ' "$CALLS" && ok "o comentário de rebaixamento diz o rótulo de veto; nenhum fala em termo" || bad "comentários: $(grep ' comment ' "$CALLS")"
grep -q 'comment ga-v1 .*rig. Depois que o rótulo de veto sair, pôr lane:kimi de novo a devolve à faixa\.' "$CALLS" && ok "o rebaixado por VETO continua com a frase de sempre ('Depois que o rótulo de veto sair…'): o 3º argumento do rebaixamento só vale para o teto" || bad "frase de retorno do veto: $(grep 'comment ga-v1' "$CALLS")"
grep -q 'update ga-k1 --set-metadata gc.routed_to=kimi-lane' "$CALLS" && grep -q 'update ga-p2 --set-metadata gc.routed_to=kimi-lane' "$CALLS" && ! grep -E 'update ga-(v1|v2) .*routed_to=kimi-lane' "$CALLS" >/dev/null && ok "as que ficam na faixa são carimbadas; as rebaixadas por veto não" || bad "carimbos: $(grep set-metadata "$CALLS")"
grep -q 'rebaixadas=2 (falhas 0)' "$LINES" && ok "o log da passada conta só as 2 rebaixadas por veto" || bad "log da passada: $(grep -h 'faixa Kimi:' "$LINES" | tail -1)"
reset; r=$(run_pass "[$V1,$K1]" "[]")
grep -q 'update ga-v1 --remove-label lane:kimi --set-metadata gc.routed_to=gastown.dog' "$CALLS" && [ ! -s "$DCALLS" ] && grep -q 'fechada:off' "$LINES" && ok "faixa FECHADA: a devolvida pelo worker é rebaixada mesmo assim (não fica presa em kimi-lane) e nada é despachado" || bad "faixa fechada: $(cat "$CALLS" "$LINES" 2>/dev/null)"
reset; on; r=$(KL_DRY=1 run_pass "[$V1,$P1,$K1]" "[]")
[ ! -s "$DCALLS" ] && [ "$(writes)" = 0 ] && grep -q 'ga-v1 seria rebaixada (dry-run' "$LINES" && ok "DRY_RUN: diz o veto que rebaixaria, não escreve nada e não despacha" || bad "DRY_RUN: writes=$(writes) $(cat "$CALLS" "$DCALLS" 2>/dev/null)"
reset; on; printf '%s' '--remove-label' > "$WORK/bd.fail.on"; r=$(run_pass "[$V1,$K1]" "[$V2]")
[ "$(cat "$DCALLS" 2>/dev/null)" = "ga-k1 lane=small kimi=1" ] && grep -q 'não consegui rebaixar ga-v1' "$LINES" && grep -q 'rebaixadas=0 (falhas 2)' "$LINES" && ok "rebaixamento que não grava: a bead fica na faixa, sem despachar (só ga-k1 vai), e o aviso diz qual" || bad "rebaixamento que falha: '$r' / $(cat "$DCALLS" "$LINES" 2>/dev/null)"
grep -q 'update ga-v2 --set-metadata gc.routed_to=kimi-lane' "$CALLS" && ok "…e a que ficou sem rebaixar é carimbada (não cai numa pista Claude por falta de rota)" || bad "carimbo da que ficou: $(grep ga-v2 "$CALLS")"
reset; on; printf '%s' ' comment ' > "$WORK/bd.fail.on"; r=$(run_pass "[$V1]" "[]")
grep -q 'update ga-v1 --remove-label lane:kimi' "$CALLS" && grep -q 'rebaixadas=1 (falhas 0)' "$LINES" && grep -q 'o comentário com o motivo não gravou' "$LINES" && ok "comentário que não grava: a bead é rebaixada do mesmo jeito e o log guarda o motivo" || bad "comentário falhando: $(cat "$LINES" 2>/dev/null)"
reset; on; r=$(run_pass "[$E1,$X1,$K1]" "[]")
[ "$(cat "$DCALLS" 2>/dev/null)" = "ga-k1 lane=small kimi=1" ] && ! grep -q 'remove-label' "$CALLS" && grep -q 'esperando a triagem=2' "$LINES" && ok "sem descrição / campo que não se lê: espera — nada é rebaixado nem despachado, só ga-k1 vai" || bad "sem texto/ilegível: '$r' / $(cat "$DCALLS" "$CALLS" 2>/dev/null)"
grep -q 'update ga-x1 --set-metadata gc.routed_to=kimi-lane' "$CALLS" && ! grep -q 'update ga-e1 ' "$CALLS" && ok "…a que espera é carimbada se ainda não está em kimi-lane (ga-x1), e deixada quieta se já está (ga-e1)" || bad "carimbo das que esperam: $(grep set-metadata "$CALLS")"
reset; on; r=$(run_pass "[$V3]" "[]")
[ "$(cat "$DCALLS" 2>/dev/null)" = "ga-v3 lane=small kimi=1" ] && ! grep -q 'remove-label' "$CALLS" && ok "node:never-ever não é veto: a bead segue para o Kimi" || bad "node:never-ever: $(cat "$DCALLS" "$CALLS" 2>/dev/null)"
reset; on; r=$(run_pass "[$WP]" "[]")
[ ! -s "$DCALLS" ] && grep -q "^bd -C $WORK/rigs/whatsapp_automation update wa-p9 --remove-label lane:kimi --set-metadata gc.routed_to=wa-worker -q$" "$CALLS" && grep -q "^bd -C $WORK/rigs/whatsapp_automation comment wa-p9 " "$CALLS" && ok "veto numa bead WA: rebaixa e comenta na loja WA, restaurando wa-worker — nunca gastown.dog no HQ" || bad "rebaixamento WA: $(cat "$CALLS" "$LINES" 2>/dev/null)"
echo "── triagem (passada): o teto de reprovações rebaixa como o veto — a bead que bateu no teto NUNCA vai ao Kimi (ga-9o328cr.1)"
T1=$(b ga-t1 "lane:kimi,gate:needs-fix,gate:fix-attempt:1" kimi-lane); T2=$(b ga-t2 "lane:kimi,gate:needs-fix,gate:fix-attempt:2" kimi-lane); T3=$(b ga-t3 "lane:kimi,gate:needs-fix,gate:fix-attempt:3"); TR=$(b ga-tr "lane:kimi,gate:fix-attempt:2,gate:fix-attempt:0" kimi-lane); TW=$(b wa-t5 "lane:kimi,gate:fix-attempt:2" kimi-lane)
reset; on; r=$(run_pass "[$T2,$T1]" "[$T3,$TR]")
[ "$(cat "$DCALLS" 2>/dev/null)" = "ga-t1 lane=small kimi=1" ] && ok "aberta: só a bead com 1 reprovação (ga-t1) vai a dispatch_one; as de 2 e 3 reprovações (ga-t2, ga-t3) nunca chegam lá — nenhuma sessão Kimi é acordada por elas" || bad "aberta com o teto: '$r' / $(cat "$DCALLS" 2>/dev/null)"
grep -q 'update ga-t2 --remove-label lane:kimi --set-metadata gc.routed_to=gastown.dog -q' "$CALLS" && grep -q 'update ga-t3 --remove-label lane:kimi -q' "$CALLS" && ! grep -q 'update ga-t3 .*set-metadata' "$CALLS" && ok "teto: tira lane:kimi E devolve a rota kimi-lane a gastown.dog numa chamada só (ga-t2); sem rota de espera gravada (ga-t3) só o rótulo sai" || bad "rebaixamento pelo teto: $(grep -E 'ga-t[23]' "$CALLS" 2>/dev/null)"
! grep -q 'update ga-t1 --remove-label' "$CALLS" && ! grep -q 'update ga-tr --remove-label' "$CALLS" && ok "CONTROLE: a de 1 reprovação (ga-t1) e a de contador zerado pelo humano (ga-tr) NÃO são rebaixadas" || bad "rebaixada indevida: $(grep -E 'ga-t(1|r) ' "$CALLS" 2>/dev/null)"
grep -q 'comment ga-t2 .*teto de reprovações da faixa Kimi (ga-9o328cr.1): 2 reprovações contadas.*gate:fix-attempt:0' "$CALLS" && grep -q 'comment ga-t3 .*teto de reprovações da faixa Kimi (ga-9o328cr.1): 3 reprovações contadas' "$CALLS" && ok "o comentário diz POR QUÊ (o teto e quantas reprovações a bead tem) e como devolver à faixa (gate:fix-attempt:0 + lane:kimi)" || bad "comentários do teto: $(grep ' comment ga-t' "$CALLS" 2>/dev/null)"
! grep -q 'comment ga-t2 .*rótulo de veto sair' "$CALLS" && ok "…e NÃO diz 'depois que o rótulo de veto sair' (a bead não saiu por veto)" || bad "comentário do teto com a frase do veto: $(grep 'comment ga-t2' "$CALLS")"
grep -q 'rebaixadas=2 (falhas 0)' "$LINES" && [ "$(tail -1 "$EV" | jq -r '.refused_by_guard.kimi_lane_demoted')" = 2 ] && ok "o log conta as 2 rebaixadas e o evento do Pilot as nomeia kimi_lane_demoted (não espera, não falha)" || bad "contagem do teto: $(grep -h 'faixa Kimi:' "$LINES" | tail -1) evento=$(evs)"
reset; r=$(run_pass "[$T2]" "[]")
grep -q 'update ga-t2 --remove-label lane:kimi --set-metadata gc.routed_to=gastown.dog' "$CALLS" && [ ! -s "$DCALLS" ] && grep -q 'fechada:off' "$LINES" && ok "faixa FECHADA: a que bateu no teto é rebaixada mesmo assim (não fica presa em kimi-lane) e nada é despachado" || bad "teto com a faixa fechada: $(cat "$CALLS" "$LINES" 2>/dev/null)"
reset; on; r=$(KL_DRY=1 run_pass "[$T2,$T1]" "[]")
[ ! -s "$DCALLS" ] && [ "$(writes)" = 0 ] && grep -q 'ga-t2 seria rebaixada (dry-run' "$LINES" && ok "DRY_RUN: diz que o teto rebaixaria, não escreve nada e não despacha" || bad "DRY_RUN do teto: writes=$(writes) $(cat "$CALLS" "$DCALLS" 2>/dev/null)"
reset; on; printf '%s' '--remove-label' > "$WORK/bd.fail.on"; r=$(run_pass "[$T2]" "[]")
[ ! -s "$DCALLS" ] && grep -q 'não consegui rebaixar ga-t2' "$LINES" && [ "$(evs)" = '{"c":1,"d":0,"g":{},"f":1,"u":0}' ] && ok "rebaixamento pelo teto que não grava: a bead NÃO é despachada ao Kimi (fica esperando, inerte) e conta como FALHA (failed_other), nunca espera calma" || bad "teto com a escrita falhando: $(cat "$DCALLS" "$LINES" 2>/dev/null) evento=$(evs)"
reset; on; r=$(run_pass "[$TW]" "[]")
[ ! -s "$DCALLS" ] && grep -q "^bd -C $WORK/rigs/whatsapp_automation update wa-t5 --remove-label lane:kimi --set-metadata gc.routed_to=wa-worker -q$" "$CALLS" && grep -q "^bd -C $WORK/rigs/whatsapp_automation comment wa-t5 .*teto de reprovações" "$CALLS" && ok "teto numa bead WA: rebaixa e comenta na loja WA, devolvendo wa-worker — nunca gastown.dog no HQ" || bad "teto numa bead WA: $(cat "$CALLS" 2>/dev/null)"

echo "── comentários: a passada não lê nenhum; conteúdo ou falha de leitura não muda o despacho"
C1=$(b ga-c1 "lane:kimi" kimi-lane); C2=$(b ga-c2 "lane:kimi"); C3=$(b ga-c3 "lane:kimi")
reset; on; cset ga-c1 "$(cj 'texto com CPF e WhatsApp antes barrado')"; r=$(run_pass "[$C1,$C2]" "[]")
[ "$(cat "$DCALLS" 2>/dev/null)" = "ga-c1 lane=small kimi=1" ] && ! grep -q ' comments ' "$CALLS" && ! grep -q 'remove-label' "$CALLS" && ok "termo antigo num COMENTÁRIO: nenhuma leitura, nenhum rebaixamento; ga-c1 despacha" || bad "comentário com termo antigo: '$r' / $(cat "$DCALLS" "$CALLS" 2>/dev/null)"
reset; on; cset ga-c3 "$(cj 'ok')"; printf '%s' 'comments ga-c3' > "$WORK/bd.fail.on"; r=$(run_pass "[$C3]" "[]")
[ "$(cat "$DCALLS" 2>/dev/null)" = "ga-c3 lane=small kimi=1" ] && ! grep -q ' comments ' "$CALLS" && ok "bd comments configurado para falhar: não é chamado e não segura a bead" || bad "falha de comentários: '$r' / $(cat "$DCALLS" "$CALLS" 2>/dev/null)"
PASSFN="$(fn_src _pilot_kimi_lane_pass "$DISPATCHER")"
pl() { printf '%s\n' "$PASSFN" | grep -nF -- "$1" | head -1 | cut -d: -f1; }
l_sc=$(pl '_kl_verdict=$(_pilot_kimi_screen "$_kl_bead")'); l_st=$(pl '--set-metadata "gc.routed_to=$PILOT_KIMI_ROUTE"'); l_dr=$(pl 'if [ "${DRY_RUN:-0}" = "1" ]; then'); l_dm=$(pl 'elif _pilot_kimi_demote "$_kl_bead" "$_kl_why" "$_kl_tail"; then'); l_dp=$(pl 'dispatch_one "$_kl_pick"')
{ [ -n "$l_sc" ] && [ -n "$l_st" ] && [ -n "$l_dp" ] && [ "$l_sc" -lt "$l_st" ] && [ "$l_st" -lt "$l_dp" ]; } && ok "a triagem do JSON roda antes do carimbo e do despacho" || bad "ordem da passada (triagem=$l_sc carimbo=$l_st despacho=$l_dp)"
{ [ -n "$l_dr" ] && [ -n "$l_dm" ] && [ "$l_dr" -lt "$l_dm" ]; } && ok "o teste do DRY_RUN vem antes do rebaixamento" || bad "DRY_RUN depois do rebaixamento (dry=$l_dr rebaixa=$l_dm)"

echo "── espera de propósito não é parada (rodada 2, bloqueante 1): o predicado de saturação e o Step 5 REAIS"
# O que o gate achou: a bead lane:kimi que espera de propósito (faixa fechada, vaga ocupada, triagem, outro rig) tirava a pool do "sem candidatos" mas nada a contava como espera; com dispatched=0 e vaga livre o
# Step 5 somava um sweep parado e, a cada 3º, mandava o p4 "Pilot estagnado" (15 min) — e o imparavel-check, que só se cala com o marcador POOL-SATURATED, a leria como fila parada.
# Aqui roda o predicado e o Step 5 VERBATIM, com o estado do streak já em 2 (o próximo sweep seria o 3º, o que toca).
r=$(run_step5 2 KIMI_LANE_WAITING=1)
[ "$r" = "sat=1 estado=none notify=0" ] && ok "UMA lane:kimi esperando e mais nada: saturado (espera, não parada) — o streak zera e o 'Pilot estagnado' NÃO toca" || bad "lane:kimi esperando, streak 2: '$r' (esperado 'sat=1 estado=none notify=0')"
r=$(run_step5 5 KIMI_LANE_WAITING=4)
[ "$r" = "sat=1 estado=none notify=0" ] && ok "…também no 6º sweep seguido, com 4 esperando (o toque de 15 em 15 min não volta)" || bad "4 esperando, streak 5: '$r'"
r=$(run_step5 2 NONQUEUE_FAILS=1)
[ "$r" = "sat=0 estado=3 notify=1" ] && ok "CONTROLE: um candidato comum que não despachou (NONQUEUE_FAILS) continua somando o streak e tocando no 3º — o gate do Step 5 foi mesmo alcançado" || bad "controle sem espera: '$r' (esperado 'sat=0 estado=3 notify=1')"
r=$(run_step5 2 KIMI_LANE_WAITING=1 NONQUEUE_FAILS=1)
[ "$r" = "sat=0 estado=3 notify=1" ] && ok "espera + uma falha de verdade no mesmo sweep: NÃO é saturado — a falha segue contada e o alarme toca (a espera não a esconde)" || bad "espera + falha: '$r'"
r=$(run_step5 2 KIMI_LANE_WAITING=1 DISPATCHED=1)
[ "$r" = "sat=0 estado=none notify=0" ] && ok "espera + um despacho: não é saturado e o streak zera pelo caminho de sempre (despachou)" || bad "espera + despacho: '$r'"
r=$(run_step5 2 KIMI_LANE_WAITING=x)
[ "$r" = "sat=0 estado=3 notify=1" ] && ok "contador que não é número: NÃO isenta o sweep (uma conta que não li nunca vira 'espera de propósito')" || bad "contador ilegível: '$r'"
r=$(run_step5 2 KIMI_LANE_WAITING=08)
[ "$r" = "sat=1 estado=none notify=0" ] && ok "contador com zero à esquerda (08) é lido como decimal, não como octal inválido" || bad "contador 08: '$r'"
r=$(run_step5 2 'unset KIMI_LANE_WAITING')
[ "$r" = "sat=0 estado=3 notify=1" ] && ok "contador ausente: vale 0 (sem erro com set -u) e o sweep parado conta como antes" || bad "contador ausente: '$r'"
r=$(run_step5 2 POOL_CAP_QUEUED=2)
[ "$r" = "sat=1 estado=none notify=0" ] && ok "CONTROLE: fila de teto de pool (ga-in9ebr) segue saturada como antes" || bad "controle teto de pool: '$r'"
r=$(run_step5 2 PRIORITY_YIELDED=1)
[ "$r" = "sat=1 estado=none notify=0" ] && ok "CONTROLE: cessão a P0/P1 (ga-5fn5p3) segue saturada como antes" || bad "controle cessão: '$r'"
# o marcador que o imparavel-check lê ("ga-in9ebr: POOL-SATURATED sweep") sai igual quando a causa é a fila de teto, e nomeia a espera da faixa Kimi quando ela é parte da causa
run_step5 2 KIMI_LANE_WAITING=3 >/dev/null; m=$(grep 'ga-in9ebr: POOL-SATURATED sweep' "$WORK/step5.log" 2>/dev/null)
case "$m" in "ga-in9ebr: POOL-SATURATED sweep — dispatched=0 only because 0 candidate(s) are queued behind full worker capacity and 3 lane:kimi bead(s) wait on purpose in the Kimi lane"*"(backpressure, not a stall).") ok "o marcador POOL-SATURATED (o que o imparavel-check lê) sai com o mesmo prefixo e nomeia as 3 lane:kimi que esperam" ;; *) bad "marcador com espera da faixa: '$m'" ;; esac
run_step5 2 POOL_CAP_QUEUED=2 >/dev/null; m=$(grep 'ga-in9ebr: POOL-SATURATED sweep' "$WORK/step5.log" 2>/dev/null)
[ "$m" = "ga-in9ebr: POOL-SATURATED sweep — dispatched=0 only because 2 candidate(s) are queued behind full worker capacity (backpressure, not a stall)." ] && ok "CONTROLE: sem lane:kimi esperando o marcador sai BYTE A BYTE como antes (o que o imparavel-check e os outros selftests leem não muda)" || bad "marcador sem a faixa Kimi mudou: '$m'"
run_step5 2 NONQUEUE_FAILS=1 >/dev/null; ! grep -q 'POOL-SATURATED' "$WORK/step5.log" 2>/dev/null && ok "CONTROLE: sweep que não é saturado não escreve o marcador" || bad "marcador escrito num sweep não saturado: $(cat "$WORK/step5.log")"

echo "── passada: o que a passada deixa para o predicado — espera (KIMI_LANE_WAITING) e falha (NONQUEUE_FAILS) separadas"
cnt() { cat "$WORK/pass.counters" 2>/dev/null || echo "sem-arquivo"; }
reset; r=$(run_pass "[$K1]" "[]"); c=$(cnt)
[ "$c" = "waiting=1 nqf=0" ] && ok "faixa FECHADA com uma bead limpa: 1 espera, 0 falhas" || bad "fechada: '$c'"
reset; on; r=$(run_pass "[$K1]" "[]"); c=$(cnt)
[ "$c" = "waiting=0 nqf=0" ] && ok "aberta e despachada: nada esperando, nenhuma falha" || bad "despachada: '$c'"
reset; on; r=$(KL_DRC=1 KL_DRES=kimi_lane_wait run_pass "[$K1,$K2]" "[]"); c=$(cnt)
[ "$c" = "waiting=2 nqf=0" ] && ok "vaga ocupada (kimi_lane_wait): as 2 esperam (a que tentou e a que nem tentou), 0 falhas" || bad "vaga ocupada: '$c'"
reset; on; r=$(KL_DRC=1 KL_DRES=kimi_lane_released run_pass "[$K1]" "[]"); c=$(cnt)
[ "$c" = "waiting=1 nqf=0" ] && ok "solta (kimi_lane_released): espera, 0 falhas" || bad "solta: '$c'"
reset; on; r=$(KL_WA=mini run_pass "[$KW]" "[]"); c=$(cnt)
[ "$c" = "waiting=1 nqf=0" ] && ok "bead WA que exige a base viva (veredito mini): espera no Kimi, 0 falhas" || bad "WA mini: '$c'"
reset; on; r=$(run_pass "[$E1]" "[]"); c=$(cnt)
[ "$c" = "waiting=1 nqf=0" ] && ok "sem texto (descrição vazia): espera na triagem, 0 falhas" || bad "sem-texto: '$c'"
reset; on; r=$(run_pass "[$N1]" "[]"); c=$(cnt)
[ "$c" = "waiting=0 nqf=0" ] && ok "sem lane:kimi: nada esperando, nenhuma falha" || bad "sem lane:kimi: '$c'"
echo "   …e o que é FALHA do nó ou da passada não vira espera: soma em NONQUEUE_FAILS, que desliga a isenção"
reset; on; r=$(KL_DRC=1 KL_DRES=kimi_lane_failed run_pass "[$K1,$K2]" "[]"); c=$(cnt)
[ "$c" = "waiting=2 nqf=1" ] && [ "$(grep -c . "$DCALLS")" = 1 ] && ok "kimi_lane_failed (atribuição, sessão ou aviso falhou): 1 falha e a passada para" || bad "kimi_lane_failed: '$c' tentativas=$(grep -c . "$DCALLS" 2>/dev/null)"
reset; on; r=$(KL_DRC=1 KL_DRES=node_rollback_unconfirmed run_pass "[$K1]" "[]"); c=$(cnt)
[ "$c" = "waiting=1 nqf=1" ] && ok "desfazer sem confirmar (node_rollback_unconfirmed): 1 falha" || bad "node_rollback_unconfirmed: '$c'"
reset; on; r=$(KL_DRC=1 KL_DRES= run_pass "[$K1]" "[]"); c=$(cnt)
[ "$c" = "waiting=1 nqf=1" ] && ok "dispatch_one que falha SEM nome: é falha, não espera (o que não sei dizer não é isento)" || bad "falha sem nome: '$c'"
reset; on; r=$(run_pass "[$X1]" "[]"); c=$(cnt)
[ "$c" = "waiting=1 nqf=1" ] && ok "triagem ilegível (campo da bead que não é texto): 1 falha — não parece espera calma" || bad "ilegível: '$c'"
reset; on; printf '%s' '--remove-label' > "$WORK/bd.fail.on"; r=$(run_pass "[$V1]" "[]"); c=$(cnt)
[ "$c" = "waiting=1 nqf=1" ] && ok "rebaixamento que não gravou: 1 falha" || bad "rebaixamento que falha: '$c'"
reset; printf '%s' 'gc.routed_to=kimi-lane' > "$WORK/bd.fail.on"; r=$(run_pass "[$K1]" "[]"); c=$(cnt)
[ "$c" = "waiting=1 nqf=1" ] && ok "carimbo que não gravou: 1 falha" || bad "carimbo que falha: '$c'"
reset; r=$(KL_JQFAIL=1 run_pass "[$K1]" "[]"); c=$(cnt)
[ "$c" = "waiting=1 nqf=1" ] && ok "lista do carimbo que não se leu: 1 falha" || bad "lista do carimbo: '$c'"

echo "── pilot_sweep: TODA lane:kimi que a passada tira das pistas é candidata da varredura, tenha ou não chegado a dispatch_one (ga-k5gl8hd)"
# Antes: só a bead que a passada entregava a dispatch_one entrava em candidates/results. Faixa fechada, triagem sem-texto, outro rig, rebaixada, tentativas gastas ou a que ficou atrás da despachada
# sumiam da contagem: o evento dizia 0 candidatas com N esperando. Aqui roda o _pilot_sweep_emit REAL sobre as notas da passada (a última nota de cada bead vence).
reset; r=$(run_pass "[$K1]" "[]")
[ "$(evs)" = '{"c":1,"d":0,"g":{"kimi_lane_wait":1},"f":0,"u":0}' ] && [ "$(tail -1 "$EV" | jq -c .results)" = '{"kimi_lane_wait":1}' ] && ok "ACEITE: UMA lane:kimi esperando (faixa fechada) → candidates=1 e refused_by_guard.kimi_lane_wait=1 (results.kimi_lane_wait=1)" || bad "uma esperando: $(evs) $(tail -1 "$EV" 2>/dev/null | jq -c .results 2>/dev/null)"
reset; r=$(run_pass "[$K1,$KW]" "[$E1]")
[ "$(evs)" = '{"c":3,"d":0,"g":{"kimi_lane_wait":3},"f":0,"u":0}' ] && ok "faixa fechada, 3 beads (HQ, outro rig, sem texto): as 3 contam como espera, 0 falhas" || bad "3 esperando: $(evs)"
reset; on; r=$(run_pass "[$K1,$K2]" "[]")
[ "$(cat "$DCALLS")" = "ga-k1 lane=small kimi=1" ] && [ "$(evs)" = '{"c":2,"d":1,"g":{"kimi_lane_wait":1},"f":0,"u":0}' ] && ok "aberta, a 1ª despachada e a de trás nem tentada: 2 candidatas, 1 despachada, a que ficou atrás conta como espera" || bad "despachada + a de trás: $(evs) / $(cat "$DCALLS")"
reset; on; r=$(KL_WA=mini run_pass "[$KW]" "[]")
[ ! -s "$DCALLS" ] && [ "$(evs)" = '{"c":1,"d":0,"g":{"kimi_lane_wait":1},"f":0,"u":0}' ] && ok "aberta, só uma bead WA mini: não vai a dispatch_one, e conta como espera" || bad "WA mini: $(evs) / $(cat "$DCALLS" 2>/dev/null)"
reset; on; r=$(run_pass "[$E1]" "[]")
[ ! -s "$DCALLS" ] && [ "$(evs)" = '{"c":1,"d":0,"g":{"kimi_lane_wait":1},"f":0,"u":0}' ] && ok "triagem sem-texto (descrição vazia): espera DE PROPÓSITO — kimi_lane_wait, 0 falhas" || bad "sem-texto: $(evs)"
R5=$(b ga-r5 lane:kimi)
reset; on; r=$(KL_DRC=1 KL_DRES=assign_failed run_pass "[$R1,$R2,$R3,$R4,$R5]" "[]")
[ "$(grep -c . "$DCALLS")" = 3 ] && grep -q ' · tentativas · ' "$LINES" && [ "$(evs)" = '{"c":5,"d":0,"g":{"kimi_lane_wait":2},"f":3,"u":0}' ] && ok "tentativas gastas (3 falhas, a passada para): as 3 tentadas são falha (failed_other), as 2 que nem tentou seguem espera" || bad "tentativas gastas: $(evs) tentativas=$(grep -c . "$DCALLS") / $(grep -h 'faixa Kimi:' "$LINES" | tail -1)"
reset; on; r=$(KL_DRY=1 run_pass "[$K1,$V1]" "[]")
[ ! -s "$DCALLS" ] && [ "$(writes)" = 0 ] && [ "$(evs)" = '{"c":2,"d":0,"g":{"kimi_lane_wait":2},"f":0,"u":0}' ] && ok "DRY_RUN (nada escrito, nada despachado): a limpa e a que SERIA rebaixada contam como espera" || bad "dry-run: $(evs) writes=$(writes)"
echo "   …a rebaixada saiu da faixa: não é espera, e o nome diz isso; a que não rebaixou ou não li é FALHA (failed_other), nunca espera"
reset; r=$(run_pass "[$V1]" "[]")
[ "$(evs)" = '{"c":1,"d":0,"g":{"kimi_lane_demoted":1},"f":0,"u":0}' ] && [ "$(tail -1 "$EV" | jq -c .results)" = '{"kimi_lane_demoted":1}' ] && ok "rebaixada (veto, faixa fechada): candidates=1 com o nome kimi_lane_demoted em refused_by_guard — não kimi_lane_wait" || bad "rebaixada: $(evs)"
reset; on; r=$(run_pass "[$V1,$K1]" "[]")
[ "$(cat "$DCALLS")" = "ga-k1 lane=small kimi=1" ] && [ "$(evs)" = '{"c":2,"d":1,"g":{"kimi_lane_demoted":1},"f":0,"u":0}' ] && ok "aberta: a rebaixada conta como kimi_lane_demoted e a limpa é despachada" || bad "rebaixada + despachada: $(evs)"
reset; printf '%s' '--remove-label' > "$WORK/bd.fail.on"; r=$(run_pass "[$V1]" "[]")
[ "$(evs)" = '{"c":1,"d":0,"g":{},"f":1,"u":0}' ] && [ "$(tail -1 "$EV" | jq -c .results)" = '{"kimi_lane_failed":1}' ] && ok "rebaixamento que não gravou: failed_other (kimi_lane_failed), nunca espera — igual ao NONQUEUE_FAILS da passada" || bad "rebaixamento que falha: $(evs)"
reset; r=$(run_pass "[$X1]" "[]")
[ "$(evs)" = '{"c":1,"d":0,"g":{},"f":1,"u":0}' ] && ok "triagem que não consegui ler (campo da bead): failed_other, nunca espera" || bad "triagem ilegível: $(evs)"
reset; printf '%s' 'gc.routed_to=kimi-lane' > "$WORK/bd.fail.on"; r=$(run_pass "[$K1]" "[]")
[ "$(evs)" = '{"c":1,"d":0,"g":{},"f":1,"u":0}' ] && ok "carimbo da rota de espera que não gravou: failed_other, nunca espera (a mesma bead, com o carimbo gravado, é a 1ª linha desta seção: espera)" || bad "carimbo que falha: $(evs)"
reset; on; printf '%s' 'gc.routed_to=kimi-lane' > "$WORK/bd.fail.on"; r=$(run_pass "[$K1]" "[]")
[ "$(evs)" = '{"c":1,"d":1,"g":{},"f":0,"u":0}' ] && ok "…mas a bead que o carimbo falhou e que FOI despachada conta como despachada (a última nota da bead vence; a falha do carimbo segue em NONQUEUE_FAILS)" || bad "carimbo que falha e despacho: $(evs)"
reset; r=$(run_pass "[$N1,$N2,$NW]" "[]")
[ ! -s "$NOTES" ] && [ "$(evs)" = '{"c":0,"d":0,"g":{},"f":0,"u":0}' ] && ok "CONTROLE: sem lane:kimi a passada não nota nada (0 candidatas vindas dela)" || bad "sem lane:kimi: $(evs) / $(cat "$NOTES" 2>/dev/null)"
reset; on; r=$(run_pass "[$K1]" "[]")
[ "$(grep -c '^ga-k1 ' "$NOTES")" = 2 ] && [ "$(sed -n 1p "$NOTES")" = "ga-k1 1 kimi_lane_wait" ] && [ "$(sed -n 2p "$NOTES")" = "ga-k1 0 node_ok" ] && ok "a espera é a PRIMEIRA nota (antes da tentativa): a do despacho vem depois e vence — a ordem que o evento usa" || bad "ordem das notas: $(cat "$NOTES")"

echo "── kimi_lane_failed: falha do nó ≠ espera de propósito (rodada 2, não bloqueante: o mesmo nome cobria os dois)"
reset; sess; echo 1 > "$WORK/gc.new.rc"; r=$(run_kd); f=$(cat "$WORK/kd.fault" 2>/dev/null)
[ "$r" = "res=mini alias=" ] && [ "$f" = "fault=1" ] && ok "a sessão não abriu: nada ficou escrito (mini) e a falha é marcada (fault=1)" || bad "sessão que não abre: '$r' '$f'"
reset; sess; echo 1 > "$WORK/gc.nudge.rc"; r=$(run_kd); f=$(cat "$WORK/kd.fault" 2>/dev/null)
[ "$r" = "res=mini alias=" ] && [ "$f" = "fault=1" ] && ok "o aviso falhou: falha marcada" || bad "aviso que falha: '$r' '$f'"
reset; sess; printf '%s' 'update ga-k1 --assignee' > "$WORK/bd.fail.on"; r=$(run_kd); f=$(cat "$WORK/kd.fault" 2>/dev/null)
[ "$r" = "res=mini alias=" ] && [ "$f" = "fault=1" ] && ok "a atribuição falhou: falha marcada" || bad "atribuição que falha: '$r' '$f'"
reset; sess kimi-worker-remote-1:active; r=$(run_kd); f=$(cat "$WORK/kd.fault" 2>/dev/null)
[ "$r" = "res=mini alias=" ] && [ "$f" = "fault=0" ] && ok "vaga ocupada: espera de propósito, SEM falha" || bad "vaga ocupada: '$r' '$f'"
reset; echo 1 > "$WORK/gc.list.rc"; r=$(run_kd); f=$(cat "$WORK/kd.fault" 2>/dev/null)
[ "$r" = "res=mini alias=" ] && [ "$f" = "fault=1" ] && ok "lista de sessões que não se leu (gc session list falhou): sem vaga e nada escrito, mas é FALHA — 'não consegui ler' não é 'a vaga está ocupada'" || bad "lista ilegível: '$r' '$f'"
reset; printf '%s\n' '{"sessions":"nao-e-lista"}' > "$WORK/sessions.json"; r=$(run_kd); f=$(cat "$WORK/kd.fault" 2>/dev/null)
[ "$r" = "res=mini alias=" ] && [ "$f" = "fault=1" ] && ok "lista de sessões que não é uma lista: sem vaga e FALHA (mesma família)" || bad "lista que não é lista: '$r' '$f'"
reset; r=$(run_kd_seq)
[ "$r" = "first=1 second=0" ] && ok "duas chamadas seguidas: a lista que falhou na 1ª (fault=1) NÃO vaza para a 2ª, que é vaga ocupada (fault=0) — a marca de leitura zera na entrada de cada escolha de vaga" || bad "marca que vaza entre chamadas: '$r'"
reset; sess; r=$(KD_JQFAIL=1 run_kd); f=$(cat "$WORK/kd.fault" 2>/dev/null)
[ "$r" = "res=mini alias=" ] && [ "$f" = "fault=1" ] && ok "a escolha da vaga que não rende (jq morreu): sem vaga e FALHA (mesma família)" || bad "jq da vaga que falha: '$r' '$f'"
reset; sess kimi-worker-remote-1:active; r=$(run_kd); f=$(cat "$WORK/kd.fault" 2>/dev/null)
[ "$r" = "res=mini alias=" ] && [ "$f" = "fault=0" ] && ok "CONTROLE: lista lida e vaga ocupada continua espera de propósito (fault=0)" || bad "controle vaga ocupada: '$r' '$f'"
reset; sess; r=$(run_kd); f=$(cat "$WORK/kd.fault" 2>/dev/null)
[ "$r" = "res=node alias=kimi-worker-remote-1" ] && [ "$f" = "fault=0" ] && ok "despacho que deu certo: sem falha" || bad "despacho certo: '$r' '$f'"
KB="$(awk '/^  if \[ "\$\{_PILOT_KIMI_PASS:-0\}" = "1" \]; then/{f=1} f{print} f&&/^  fi$/{exit}' "$DISPATCHER")"
printf '%s\n' "$KB" | grep -qF 'if [ "${_PKL_FAULT:-0}" = "1" ]; then DISPATCH_RESULT="kimi_lane_failed"; else DISPATCH_RESULT="kimi_lane_wait"; fi' && ok "dispatch_one: o bloco da faixa devolve kimi_lane_failed quando _PKL_FAULT=1 e kimi_lane_wait quando não" || bad "bloco da faixa em dispatch_one sem os dois nomes: $(printf '%s\n' "$KB" | cut -c1-160)"
printf '%s\n' "$KB" | grep -qF 'ficou entre o template Kimi do rig e a espera' &&
  ! printf '%s\n' "$KB" | grep -qF 'ficou entre o kimi-worker-remote e a espera' &&
  ok "o aviso de rollback não atribui toda falha ao template GA" ||
  bad "o aviso de rollback ainda nomeia só o template GA"

if [ -z "${KL_MUTANT:-}" ] && [ "${KL_NO_MUTANTS:-0}" != "1" ]; then
  echo "── controle negativo: cada mutante tem que reprovar a bateria"
  mutant() {  # mutant DESCRIÇÃO ARQUIVO(pilot|gate) ANTES DEPOIS
    # KL_ONLY=<trecho do nome>: roda só os mutantes cujo nome contém o trecho (para iterar num mutante novo sem repetir a bateria inteira); vazio = todos
    # KL_SHARD=<k>/<n>: roda só os mutantes cujo número de ordem (contado de 1, em TODA chamada) deixa resto k na divisão por n — reparte a bateria inteira entre n processos; vazio = todos
    KL_MUT_N=$((${KL_MUT_N:-0} + 1))
    case "${KL_SHARD:-}" in [0-9]*/[0-9]*) [ $((KL_MUT_N % ${KL_SHARD#*/})) -eq "${KL_SHARD%/*}" ] || return 0 ;; esac
    case "$1" in *"${KL_ONLY:-}"*) ;; *) return 0 ;; esac
    local d="$WORK/mut.$RANDOM" src dst r
    mkdir -p "$d"; cp "$DISPATCHER" "$d/pilot-dispatcher.sh"; cp "$GATE" "$d/quality-gate-dispatcher.sh"
    case "$2" in pilot) dst="$d/pilot-dispatcher.sh" ;; gate) dst="$d/quality-gate-dispatcher.sh" ;; esac
    python3 - "$dst" "$3" "$4" <<'PY' || { bad "mutante '$1': a âncora não casa exatamente 1 vez"; return; }
import sys
p, a, b = sys.argv[1:]
s = open(p).read()
if s.count(a) != 1: sys.exit(3)
open(p, 'w').write(s.replace(a, b))
PY
    r=$(KL_MUTANT=1 KL_NO_MUTANTS=1 PILOT_DISPATCHER_PATH="$d/pilot-dispatcher.sh" GATE_DISPATCHER_PATH="$d/quality-gate-dispatcher.sh" bash "$0" 2>&1 | tail -1)
    case "$r" in "RESULT 0/"*) bad "mutante '$1' NÃO foi pego ($r)" ;; "RESULT "*) ok "mutante '$1' pego ($r)" ;; *) bad "mutante '$1': sem resultado ($r)" ;; esac
  }
  mutant "a pista normal fica com as do Kimi" pilot 'small) SMALL_CANDIDATES="$_kl_rest"; SMALL_COUNT' 'small) SMALL_CANDIDATES="$_kl_pool"; SMALL_COUNT'
  mutant "bandeira da faixa ignorada" pilot "  [ -e \"\$PILOT_KIMI_LANE_FLAG\" ] || { printf 'off'; return 0; }" ':'
  mutant "host: a bandeira do mini 16 é ignorada (volta ao Hetzner)" pilot 'if [ -e "$PILOT_KIMI_HOST_FLAG" ] || [ -L "$PILOT_KIMI_HOST_FLAG" ]; then' 'if false; then'
  mutant "host: o link quebrado não conta como bandeira" pilot 'if [ -e "$PILOT_KIMI_HOST_FLAG" ] || [ -L "$PILOT_KIMI_HOST_FLAG" ]; then' 'if [ -e "$PILOT_KIMI_HOST_FLAG" ]; then'
  mutant "host: o modo 16 fica na bandeira do Hetzner" pilot '  PILOT_KIMI_NODE_FLAG="${PILOT_KIMI_NODE_FLAG:-$GC_CITY/.gc/pilot-remote-mini16.on}"' '  PILOT_KIMI_NODE_FLAG="${PILOT_KIMI_NODE_FLAG:-$GC_CITY/.gc/hetzner-node.on}"'
  mutant "host: o modo 16 abre o template WA do Hetzner" pilot '  PILOT_KIMI_WA_TEMPLATE="kimi-worker-wa-remote-mini16"' '  PILOT_KIMI_WA_TEMPLATE="kimi-worker-wa-remote"'
  mutant "nó desligado ignorado" pilot "  [ -e \"\$PILOT_KIMI_NODE_FLAG\" ] || { printf 'node-off'; return 0; }" ':'
  mutant "prefixo fora de ga/wa aceito" pilot '*) _kl_other=$((_kl_other + 1)); log "  faixa Kimi: $_kl_id espera — lane:kimi vale somente para ga-/wa- neste papel"; continue ;;' '*) ;;'
  mutant "WA sem o classificador" pilot '            _pilot_wa_node_pass_check "$_kl_id" "$_kl_city"' '            :'
  mutant "a vaga conta todo template" pilot '([$live[] | select((.template == $kt or .template == $kw) and .state != "asleep")] | length) as $occ' '([$live[] | select(.state != "asleep")] | length) as $occ'
  mutant "sessão sem alias não ocupa" pilot '([$live[] | select((.template == $kt or .template == $kw) and .state != "asleep")] | length) as $occ' '([$live[] | select((.alias == ($kt + "-1") or .alias == ($kw + "-1")) and .state != "asleep")] | length) as $occ'
  mutant "vaga compartilhada ignora o Kimi WA" pilot '(.template == $kt or .template == $kw)' '.template == $kt'
  mutant "WA abre o template GA" pilot 'wa-*) _kd_template="$PILOT_KIMI_WA_TEMPLATE";' 'wa-*) _kd_template="$PILOT_KIMI_TEMPLATE";'
  mutant "aviso WA lê a loja GA" pilot "_kd_list='bd -C whatsapp_automation list" "_kd_list='bd list"
  mutant "sem vaga e segue tentando" pilot 'kimi_lane_wait|kimi_lane_failed|node_rollback_unconfirmed) _kl_stop=' 'nunca) _kl_stop='
  mutant "carimbo no DRY_RUN" pilot '  # (2) a rota de espera: só nas que ainda não a têm; o DRY_RUN não escreve
  if [ "${DRY_RUN:-0}" != "1" ]; then' '  # (2)
  if true; then'
  mutant "sessão que falha não desfaz" pilot '    if _pilot_node_first_rollback "$_kd_id" "$_kd_city" "$_kd_alias" "$_kd_sess"; then' '    if true; then'
  mutant "bloco do Kimi cai no mini" pilot 'else DISPATCH_RESULT="kimi_lane_wait"; fi
      return 1' 'else DISPATCH_RESULT="kimi_lane_wait"; fi'
  mutant "nó primeiro consultado na faixa" pilot '  [ "${_PILOT_KIMI_PASS:-0}" != "1" ] || return 0' '  :'
  mutant "gate restaura dog para lane:kimi" gate "    *\" lane:kimi \"*) printf 'kimi-lane' ;;" "    *\" lane:kimi \"*) printf '%s' \"\${2:-}\" ;;"
  mutant "veto ignorado" pilot '_ks_veto=$(_pilot_node_first_veto "$_ks_labels")' '_ks_veto=""'
  mutant "sem-texto passa" pilot 'then "sem-texto"' 'then "ok"'
  mutant "ilegível passa (campo)" pilot "ok|sem-texto) printf '%s' \"\$_ks_out\" ;; *) printf 'ilegivel' ;; esac" "ok|sem-texto) printf '%s' \"\$_ks_out\" ;; *) printf 'ok' ;; esac"
  mutant "ilegível passa (rótulos)" pilot "else error(\"labels\") end' 2>/dev/null) || { printf 'ilegivel'; return 0; }" "else error(\"labels\") end' 2>/dev/null) || { printf 'ok'; return 0; }"
  mutant "a triagem não roda" pilot '_kl_verdict=$(_pilot_kimi_screen "$_kl_bead")' '_kl_verdict=ok'
  mutant "sem texto é despachada" pilot '        ok|fora-do-hq)' '        ok|fora-do-hq|sem-texto|ilegivel)'
  mutant "rebaixamento sem tirar o rótulo" pilot '_dm_args=(--remove-label lane:kimi)' '_dm_args=(-q)'
  mutant "rebaixamento sem devolver a rota" pilot 'if [ "$_dm_route" = "$PILOT_KIMI_ROUTE" ]; then _dm_args+=' 'if false; then _dm_args+='
  mutant "rebaixamento escreve no DRY_RUN" pilot '          if [ "${DRY_RUN:-0}" = "1" ]; then
            log "  faixa Kimi: $_kl_id seria rebaixada' '          if false; then
            log "  faixa Kimi: $_kl_id seria rebaixada'
  mutant "rebaixamento que falha conta como feito" pilot 'elif _pilot_kimi_demote "$_kl_bead" "$_kl_why" "$_kl_tail"; then' 'elif true; then'
  mutant "as que esperam não são carimbadas" pilot "printf '%s\\n%s\\n%s' \"\$_kl_small\" \"\$_kl_big\" \"\$_kl_held\"" "printf '%s\\n%s\\n%s' \"\$_kl_small\" \"\$_kl_big\" '[]'"
  mutant "gate não aplica a faixa no FAIL" gate '        _GFAIL_ROUTE=$(gate_kimi_lane_route "$_GFAIL_LANE_LABELS" "$_GFAIL_ROUTE")' '        :'
  mutant "gate: cache vazio não relê" gate '  [ -n "$_gl" ] || _gl=$(gate_lane_labels_from_show "$(bd -C "${1:-}" show "${2:-}" --json 2>/dev/null || true)")' '  :'
  mutant "gate: rótulo que não se leu conta como lido" gate '  [ -n "$_gl" ] || return 1' '  :'
  mutant "gate: sem aviso quando não leu os rótulos" gate 'warn "  ga-do1ixn.3: não consegui ler os rótulos de $BEAD_ID' ': "  ga-do1ixn.3: não consegui ler os rótulos de $BEAD_ID'
  mutant "gate: sem nota de rótulos não lidos" gate '_GFAIL_LANE_NOTE=" NOTE: os rótulos da bead não foram lidos' '_GFAIL_LANE_NOTE_X=" NOTE: os rótulos da bead não foram lidos'
  mutant "gate: comentário do FAIL sem a nota" gate '$_GFAIL_ROUTE_UNKNOWN_NOTE$_GFAIL_LANE_NOTE' '$_GFAIL_ROUTE_UNKNOWN_NOTE'
  mutant "gate: rótulos que não são texto passam" gate 'if all(.[]; type=="string") then join(" ") else empty end' 'join(" ")'
  mutant "gate: Kimi sem cutucão não arma a página do Mayor" gate '    GATE_FAIL_MAYOR_DEFERRED=1
    GATE_FAIL_MAYOR_DEFER_CTX="Gate FAIL for $BEAD_ID' '    :
    GATE_FAIL_MAYOR_DEFER_CTX="Gate FAIL for $BEAD_ID'
  mutant "gate: página do Kimi diz que o cutucão falhou" gate '    _what="the author nudge was skipped on purpose (Kimi slot)"' '    :'
  mutant "gate: página do Kimi sem o texto do cutucão pulado" gate '    _lead="the Kimi slot (' '    _lead_x="the Kimi slot ('
  mutant "gate: settle não zera a bandeira do cutucão pulado" gate '  GATE_FAIL_MAYOR_DEFERRED=0
  GATE_FAIL_MAYOR_DEFER_NUDGE_SKIPPED=0
  if [ "${GATE_FAIL_CAP_ESCALATED' '  GATE_FAIL_MAYOR_DEFERRED=0
  if [ "${GATE_FAIL_CAP_ESCALATED'
  mutant "gate: o FAIL não zera a bandeira do cutucão pulado" gate '  GATE_FAIL_MAYOR_DEFER_CANDIDATES=""
  GATE_FAIL_MAYOR_DEFER_NUDGE_SKIPPED=0
' '  GATE_FAIL_MAYOR_DEFER_CANDIDATES=""
'
  mutant "a passada não nota o que dispatch_one devolveu" pilot '        _pilot_sweep_note "$_kl_id" "$_kl_rc" "${DISPATCH_RESULT:-}"' '        :'
  mutant "a despachada não é notada" pilot '_pilot_sweep_note "$_kl_id" 0 "${DISPATCH_RESULT:-}"; break' 'break'
  mutant "solta gasta uma das 3 tentativas" pilot 'kimi_lane_released) _kl_tries=$((_kl_tries - 1)); _kl_rel=$((_kl_rel + 1)) ;;' 'kimi_lane_released) _kl_rel=$((_kl_rel + 1)) ;;'
  mutant "soltas sem teto" pilot '[ "$_kl_rel" -lt "$_kl_rel_max" ] || { _kl_stop="soltas"; break; }' ':'
  mutant "solta não é contada" pilot 'kimi_lane_released) _kl_tries=$((_kl_tries - 1)); _kl_rel=$((_kl_rel + 1)) ;;' 'kimi_lane_released) _kl_tries=$((_kl_tries - 1)) ;;'
  mutant "lista do carimbo que falha parece 'nada a carimbar'" pilot '_kl_ids=""; _kl_idsfail=1' '_kl_ids=""'
  mutant "lista do carimbo que falha sem aviso" pilot 'warn "ga-do1ixn.3: faixa Kimi: não consegui ler quais beads precisam do carimbo' ': "ga-do1ixn.3: faixa Kimi: não consegui ler quais beads precisam do carimbo'
  mutant "o log promete 'nenhuma vai a pool Claude'" pilot 'o Pilot não despacha nenhuma a pool Claude; uma rota de pool posta por fora vale até o carimbo desta passada' 'nenhuma vai a pool Claude'
  mutant "WA não é triada" pilot '        ga-*|wa-*) _kl_verdict=$(_pilot_kimi_screen "$_kl_bead") ;;' '        ga-*) _kl_verdict=$(_pilot_kimi_screen "$_kl_bead") ;;'
  mutant "aviso WA volta a nomear o template GA" pilot '$_PWP_V (só node vai ao kimi-worker-wa-remote)' '$_PWP_V (só node vai ao kimi-worker-remote)'
  mutant "cessão Kimi volta a nomear só a vaga GA" pilot 'a vaga Kimi compartilhada, no nó' 'a vaga é a do kimi-worker-remote, no nó'
  mutant "rollback Kimi volta a nomear só o template GA" pilot 'ficou entre o template Kimi do rig e a espera' 'ficou entre o kimi-worker-remote e a espera'
  echo "   …rodada 2 (espera de propósito não é parada)"
  mutant "predicado ignora a espera da faixa" pilot '${PRIORITY_YIELDED:-0} + _kimi_wait_n )) -gt 0 ]' '${PRIORITY_YIELDED:-0} )) -gt 0 ]'
  mutant "contador ilegível isenta o sweep" pilot "case \"\$_kimi_wait_n\" in ''|*[!0-9]*) _kimi_wait_n=0 ;;" "case \"\$_kimi_wait_n\" in ''|*[!0-9]*) _kimi_wait_n=1 ;;"
  mutant "zero à esquerda lido como octal" pilot '*) _kimi_wait_n=$((10#$_kimi_wait_n)) ;; esac' '*) : ;; esac'
  mutant "a isenção vale com falha no sweep" pilot '_kimi_wait_n )) -gt 0 ] && [ "${NONQUEUE_FAILS:-0}" -eq 0 ]; then' '_kimi_wait_n )) -gt 0 ]; then'
  mutant "a isenção vale com despacho" pilot 'if [ "$DISPATCHED" -eq "0" ] && [ $(( ${POOL_CAP_QUEUED:-0} + ${PRIORITY_YIELDED:-0} + _kimi_wait_n ))' 'if [ $(( ${POOL_CAP_QUEUED:-0} + ${PRIORITY_YIELDED:-0} + _kimi_wait_n ))'
  mutant "marcador POOL-SATURATED sem a espera da faixa" pilot '${_py_sat_note}${_kl_sat_note} (backpressure' '${_py_sat_note} (backpressure'
  mutant "a passada não conta a espera" pilot 'KIMI_LANE_WAITING=$((_kl_n - _kl_sent))' 'KIMI_LANE_WAITING=0'
  mutant "a passada não soma nenhuma falha" pilot 'NONQUEUE_FAILS=$(( ${NONQUEUE_FAILS:-0} + _kl_demfail + _kl_stampfail + _kl_idsfail + _kl_unread + _kl_dfault ))' 'NONQUEUE_FAILS=${NONQUEUE_FAILS:-0}'
  mutant "rebaixamento que falha não soma" pilot '+ _kl_demfail + _kl_stampfail' '+ _kl_stampfail'
  mutant "carimbo que falha não soma" pilot '+ _kl_stampfail + _kl_idsfail' '+ _kl_idsfail'
  mutant "lista do carimbo ilegível não soma" pilot '+ _kl_idsfail + _kl_unread' '+ _kl_unread'
  mutant "triagem ilegível não soma" pilot '+ _kl_unread + _kl_dfault ))' '+ _kl_dfault ))'
  mutant "falha do despacho não soma" pilot '+ _kl_unread + _kl_dfault ))' '+ _kl_unread ))'
  mutant "triagem ilegível conta como sem-texto" pilot '[ "$_kl_verdict" = sem-texto ] || _kl_unread=$((_kl_unread + 1))' ':'
  mutant "a lane:kimi que espera não entra no evento" pilot '      [ -z "$_kl_id" ] || _pilot_sweep_note "$_kl_id" 1 kimi_lane_wait' '      :'
  mutant "a espera é notada como sucesso" pilot '[ -z "$_kl_id" ] || _pilot_sweep_note "$_kl_id" 1 kimi_lane_wait' '[ -z "$_kl_id" ] || _pilot_sweep_note "$_kl_id" 0 kimi_lane_wait'
  mutant "a rebaixada não é notada" pilot '; _pilot_sweep_note "$_kl_id" 1 kimi_lane_demoted' ''
  mutant "a rebaixada é notada como espera" pilot '_pilot_sweep_note "$_kl_id" 1 kimi_lane_demoted' '_pilot_sweep_note "$_kl_id" 1 kimi_lane_wait'
  mutant "o evento não classifica kimi_lane_demoted" pilot '"kimi_lane_wait", "kimi_lane_demoted"]' '"kimi_lane_wait"]'
  mutant "rebaixamento que falha fica como espera" pilot '_kl_held_n=$((_kl_held_n + 1)); _pilot_sweep_note "$_kl_id" 1 kimi_lane_failed' '_kl_held_n=$((_kl_held_n + 1))'
  mutant "triagem ilegível fica como espera no evento" pilot '          [ "$_kl_verdict" = sem-texto ] || _pilot_sweep_note "$_kl_id" 1 kimi_lane_failed' '          :'
  mutant "sem-texto vira falha no evento" pilot '[ "$_kl_verdict" = sem-texto ] || _pilot_sweep_note "$_kl_id" 1 kimi_lane_failed' '_pilot_sweep_note "$_kl_id" 1 kimi_lane_failed'
  mutant "carimbo que falha fica como espera no evento" pilot '_kl_stampfail=$((_kl_stampfail + 1)); _pilot_sweep_note "$_kl_id" 1 kimi_lane_failed; warn' '_kl_stampfail=$((_kl_stampfail + 1)); warn'
  mutant "retorno sem nome conta como espera" pilot 'kimi_lane_wait|kimi_lane_released) ;; *) _kl_dfault=$((_kl_dfault + 1)) ;; esac' '*) ;; esac'
  mutant "kimi_lane_failed não para a passada" pilot 'kimi_lane_wait|kimi_lane_failed|node_rollback_unconfirmed) _kl_stop=' 'kimi_lane_wait|node_rollback_unconfirmed) _kl_stop='
  mutant "falha do nó sai com o nome da espera" pilot 'if [ "${_PKL_FAULT:-0}" = "1" ]; then DISPATCH_RESULT="kimi_lane_failed"; else' 'if false; then DISPATCH_RESULT="kimi_lane_failed"; else'
  mutant "lista de sessões ilegível conta como vaga ocupada" pilot 'if [ "${_PKL_PICK_UNREAD:-0}" = "1" ]; then
      _PKL_FAULT=1' 'if false; then
      _PKL_FAULT=1'
  mutant "gc session list que falha não marca a leitura" pilot 'session list --json) || { _PKL_PICK_UNREAD=1; return 1; }' 'session list --json) || { return 1; }'
  mutant "lista que não é lista não marca a leitura" pilot '>/dev/null 2>&1 || { _PKL_PICK_UNREAD=1; return 1; }' '>/dev/null 2>&1 || return 1'
  mutant "jq da vaga que falha não marca a leitura" pilot "2>/dev/null) || { _PKL_PICK_UNREAD=1; return 1; }" "2>/dev/null) || return 1"
  mutant "a marca de leitura não zera na entrada" pilot '_PKL_ALIAS=""; _PKL_ALIAS_STATE=""; _PKL_PICK_UNREAD=0
  # vazio/falhou' '_PKL_ALIAS=""; _PKL_ALIAS_STATE=""
  # vazio/falhou'
  mutant "falha do nó não é marcada" pilot '    _PKL_FAULT=1
    warn' '    warn'
  mutant "a marca de falha não zera na entrada" pilot '_PNF_RESULT="mini"; _PKL_FAULT=0' '_PNF_RESULT="mini"'
  mutant "metadata story.* fora da validação" pilot ', .metadata["story.criterios"], .metadata["story.estrela_guia"], .metadata["story.equilibrios"] ] | map(txt)) as $f' '] | map(txt)) as $f'
  mutant "story.criterios fora da validação" pilot ', .metadata["story.criterios"],' ','
  mutant "story.estrela_guia fora da validação" pilot ', .metadata["story.estrela_guia"],' ','
  mutant "story.equilibrios fora da validação" pilot ', .metadata["story.equilibrios"] ]' ' ]'
  mutant "gate: nota da faixa em todo FAIL" gate 'if [ "$_GFAIL_ROUTE" = "kimi-lane" ]; then
          _GFAIL_KIMI_NOTE=' 'if true; then
          _GFAIL_KIMI_NOTE='
  mutant "gate: comentário do FAIL sem a nota da faixa" gate '$_GFAIL_LANE_NOTE$_GFAIL_KIMI_NOTE The Pilot' '$_GFAIL_LANE_NOTE The Pilot'
  echo "   …teto de 2 reprovações da faixa Kimi (ga-9o328cr.1)"
  mutant "teto: o gate corta uma reprovação tarde demais (-ge vira -gt)" gate 'if [ "$((10#$_n))" -ge "$((10#$_cap))" ]; then printf '"'"'1'"'"'; else printf '"'"'0'"'"'; fi' 'if [ "$((10#$_n))" -gt "$((10#$_cap))" ]; then printf '"'"'1'"'"'; else printf '"'"'0'"'"'; fi'
  mutant "teto: o gate ignora o rótulo lane:kimi" gate "  case \" \${1:-} \" in *\" lane:kimi \"*) ;; *) printf '0'; return 0 ;; esac" '  :'
  mutant "teto: tentativa que não é número corta a bead" gate "  case \"\$_n\" in ''|*[!0-9]*) printf '0'; return 0 ;; esac" "  case \"\$_n\" in ''|*[!0-9]*) printf '1'; return 0 ;; esac"
  mutant "teto: dezenas de dígitos estouram a aritmética" gate "  [ \"\${#_n}\" -le 6 ] || { printf '1'; return 0; }" '  :'
  mutant "teto: GATE_KIMI_FIX_CAP=0 desliga o teto" gate '  [ "$((10#$_cap))" -ge 1 ] || _cap=2' '  :'
  mutant "teto: o gate não devolve a rota do pool" gate '          _GFAIL_ROUTE="$_GFAIL_POOL_ROUTE"' '          :'
  mutant "teto: o gate não tira o rótulo lane:kimi" gate '          bd -C "$BEAD_CITY" label remove "$BEAD_ID" "lane:kimi" -q 2>/dev/null || true' '          :'
  mutant "teto: o gate não marca a saída da faixa" gate '          _GFAIL_KIMI_EXIT=1' '          :'
  mutant "teto: o gate sai da faixa sem dizer por quê" gate 'esta bead SAIU da faixa Kimi (ga-9o328cr.1)' 'esta bead (ga-9o328cr.1)'
  mutant "teto: o teto do gate sobe para 3" gate '    GATE_KIMI_FIX_CAP=2' '    GATE_KIMI_FIX_CAP=3'
  mutant "teto: a observação diz removido com o rótulo ainda lá" gate '            gone)    _GFAIL_KIMI_OBS=' '            gone|present)    _GFAIL_KIMI_OBS='
  mutant "teto: a observação diz removido sem ter lido" gate '            gone)    _GFAIL_KIMI_OBS=' '            gone|*)    _GFAIL_KIMI_OBS='
  mutant "teto: o 2º comentário da observação não é gravado" gate '          bd -C "$BEAD_CITY" comment "$BEAD_ID" "ga-9o328cr.1: observado depois da escrita' '          : "ga-9o328cr.1: observado depois da escrita'
  mutant "teto: a observação roda em todo FAIL" gate '        if [ "${_GFAIL_KIMI_EXIT:-0}" = "1" ]; then
          case "$(gate_fail_lane_label_state' '        if true; then
          case "$(gate_fail_lane_label_state'
  mutant "teto: rótulos vazios na releitura contam como removido" gate 'if length > 0 and all(.[]; type=="string") then (if index("lane:kimi")' 'if all(.[]; type=="string") then (if index("lane:kimi")'
  mutant "teto: rótulo que não é texto na releitura é lido" gate 'if length > 0 and all(.[]; type=="string") then (if index("lane:kimi")' 'if length > 0 then (if index("lane:kimi")'
  mutant "nudge: o slot Kimi é cutucado no FAIL" gate "        ''|kimi-worker-remote|kimi-worker-remote-*|kimi-worker-wa-remote|kimi-worker-wa-remote-*) return 0 ;;" "        ''|kimi-worker-remote|kimi-worker-remote-*|kimi-worker-wa-remote|kimi-worker-wa-remote-*) : ;;"
  mutant "nudge: crew com assignee Kimi deixa de ser cutucada" gate "        ''|kimi-worker-remote|kimi-worker-remote-*|kimi-worker-wa-remote|kimi-worker-wa-remote-*) return 0 ;;" '        *) return 0 ;;'
  mutant "nudge: o slot Kimi WA é cutucado" gate '    kimi-worker-remote|kimi-worker-remote-*|kimi-worker-wa-remote|kimi-worker-wa-remote-*)
      case "$_au" in' '    kimi-worker-remote|kimi-worker-remote-*)
      case "$_au" in'
  mutant "nudge: NOTIFY_AUTHOR não é restaurado depois do bloco" gate '  NOTIFY_AUTHOR="$_GATE_FAIL_NOTIFY_KEPT"' '  :'
  mutant "nudge: o alvo do cutucão não é decidido" gate '  NOTIFY_AUTHOR=$(gate_fail_nudge_target "$AUTHOR" "$NOTIFY_AUTHOR")' '  :'
  mutant "liberação: o log sai mesmo com a liberação que pegou (rc=0)" gate ' = "1" ] && [ "$_GFAIL_CLEAR_RC" != "0" ]; then' ' = "1" ]; then'
  mutant "liberação: o log sai sem cutucão suprimido" gate 'if [ "${_GATE_FAIL_KIMI_NUDGE_SUPPRESSED:-0}" = "1" ] &&' 'if [ "${_GATE_FAIL_KIMI_NUDGE_SUPPRESSED:-0}" != "x" ] &&'
  mutant "liberação: o bloco do cutucão não marca a supressão" gate '    _GATE_FAIL_KIMI_NUDGE_SUPPRESSED=1' '    _GATE_FAIL_KIMI_NUDGE_SUPPRESSED=0'
  mutant "teto no Pilot: o teto sobe para 3" pilot '
PILOT_KIMI_FIX_CAP=2
' '
PILOT_KIMI_FIX_CAP=3
'
  mutant "teto no Pilot: -ge vira -gt" pilot "  if [ \"\$((10#\$_ks_att))\" -ge \"\$((10#\$_ks_cap))\" ]; then printf 'teto:%s' \"\$_ks_att\"; return 0; fi" "  if [ \"\$((10#\$_ks_att))\" -gt \"\$((10#\$_ks_cap))\" ]; then printf 'teto:%s' \"\$_ks_att\"; return 0; fi"
  mutant "teto no Pilot: a triagem não lê o contador" pilot '  _ks_att=$(_pilot_kimi_fix_attempts "$_ks_labels")' '  _ks_att=0'
  mutant "teto no Pilot: contador que não rende inteiro vira zero" pilot "  case \"\$_ks_att\" in ''|*[!0-9]*) printf 'ilegivel'; return 0 ;; esac" '  _ks_att="${_ks_att:-0}"'
  mutant "teto no Pilot: o contador vale o MENOR" pilot 'elif [ "$((10#$_n))" -gt "$_max" ]; then _max=$((10#$_n)); fi ;;' 'elif [ "$((10#$_n))" -lt "$_max" ]; then _max=$((10#$_n)); fi ;;'
  mutant "teto no Pilot: o zero explícito não vence" pilot "  if [ \"\$_zero\" = \"1\" ]; then printf '0'; else printf '%s' \"\$_max\"; fi" "  printf '%s' \"\$_max\""
  mutant "teto no Pilot: contador sem dígitos não é ignorado" pilot "        case \"\$_n\" in ''|*[!0-9]*) continue ;; esac" '        :'
  mutant "teto no Pilot: dezenas de dígitos estouram" pilot '        [ "${#_n}" -le 6 ] || _n=999999' '        :'
  mutant "teto no Pilot: a passada não trata o teto como o veto" pilot '        veto:*|teto:*)' '        veto:*)'
  mutant "teto no Pilot: o rebaixado pelo teto leva a frase do veto" pilot '              _kl_tail=" Para devolvê-la à faixa: zere o contador (gate:fix-attempt:0) e ponha lane:kimi de novo." ;;' '              _kl_tail="" ;;'
  mutant "teto no Pilot: o comentário não diz quantas reprovações" pilot 'teto de reprovações da faixa Kimi (ga-9o328cr.1): ${_kl_verdict#teto:} reprovações contadas' 'teto de reprovações da faixa Kimi (ga-9o328cr.1): ? reprovações contadas'
  mutant "teto no Pilot: o veto perde a frase de retorno" pilot '  [ -n "$_dm_tail" ] || _dm_tail=" Depois que o rótulo de veto sair, pôr lane:kimi de novo a devolve à faixa."' '  :'
  mutant "teto no Pilot: o rebaixamento ignora a frase final" pilot 'Ela segue como bead normal para o pool original do rig.${_dm_tail}"' 'Ela segue como bead normal para o pool original do rig. Depois que o rótulo de veto sair, pôr lane:kimi de novo a devolve à faixa."'
fi
echo "pilot-dispatcher.kimi-lane selftest: $PASS passed, $FAIL failed"
echo "RESULT $FAIL/$((PASS+FAIL))"
[ "$FAIL" = 0 ]
