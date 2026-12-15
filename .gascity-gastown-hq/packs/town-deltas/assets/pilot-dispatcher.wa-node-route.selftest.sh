#!/usr/bin/env bash
# pilot-dispatcher.wa-node-route.selftest.sh — testes do gancho _pilot_wa_node_decide (ga-2hd02v.1.10).
#
# O gancho manda uma bead WA "código + teste sem banco real" ao nó Hetzner (wa-worker-remote) em vez do pool do mini. Regra do Athos
# (18/10): nenhum dado de lead/cliente no nó. O gancho nasce DESLIGADO (PILOT_WA_NODE_ROUTE=off|shadow|label|auto, padrão off) e só
# chama scripts/wa-node-dispatch.sh; quem classifica e escreve é esse script (selftest próprio).
#
# O que este arquivo prova:
#   A. comportamento da função extraída (palavra por palavra) do pilot-dispatcher.sh, contra um wa-node-dispatch.sh falso e um bd falso:
#      off (e qualquer valor que não seja um dos 4 modos) não chama nada · shadow só chama `check` e nunca devolve 0 ·
#      label/auto chamam `apply` com a base certa · só rc 0 vira "atribuída ao nó" · rc 13/124/137/143 e qualquer rc >= 128 (morto por sinal) = resultado desconhecido (2) ·
#      alvo que não é wa-worker, id que não é wa-*, script ausente, dry-run → nada escrito, e o log "WOULD route" só para o rc 0 ·
#      (gate-fix 1, ga-9636op) a função LÊ a bead antes do script, em três estados: bead que já é do nó (dono ou rota wa-worker-remote*) = 2, ilegível = 2, lida e não é do nó = segue; qualquer rc do script.
#      (gate-fix 1, ga-31u0zl7) o veto de rótulo (PILOT_NODE_FIRST_VETO_LABELS, o node:never que o worker do nó põe ao devolver a bead) vale no gancho: rótulo de veto = 1 sem rodar o script; rótulos que não se leem = 1; token inteiro; lista do ambiente.
#   B. a fiação no despacho (grep no fonte): o ponto de chamada fica depois do guarda de posse e antes de "deixar sem dono"; o braço
#      `wa-worker-remote)` do spawn vem antes de `wa-worker*)` e não faz `gc session new` nem carimba gc.routed_to=wa-worker; o rc 2 solta a
#      claim e não despacha; a função só é chamada num lugar.
#   C. mutantes: cada quebra abaixo tem de derrubar este selftest (35, a leitura da bead, o modo pool e o veto de rótulo entre eles). Cada um roda o arquivo inteiro e para no 1º FAIL;
#      rodam em paralelo (--jobs N, padrão 4; o mbp-run.sh repassa argumento, não ambiente).
#   O MODO `pilot` do gancho (PILOT_WA_NODE_SPAWN=pilot: N slots, abrir/acordar a sessão, desfazer, orçamento de spawn) é provado em pilot-dispatcher.wa-node-spawn.selftest.sh;
#   aqui só se prova que o padrão (`pool`) é o da 1.10 e que o gancho repassa o modo ao script.
#
# Run:  bash packs/town-deltas/assets/pilot-dispatcher.wa-node-route.selftest.sh [--jobs N]
# Exit 0 iff tudo passa. Saída: linhas ok/FAIL, "N/N ok", "SELFTEST OK".

set -uo pipefail

if [ "${1:-}" = "--jobs" ]; then WA_NODE_ROUTE_ST_JOBS="${2:-4}"; fi
case "${WA_NODE_ROUTE_ST_JOBS:-4}" in [1-9]|[1-9][0-9]) ;; *) echo "FATAL: --jobs quer um número de 1 a 99 (veio '${WA_NODE_ROUTE_ST_JOBS}')" >&2; exit 2 ;; esac

SELF="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/$(basename "${BASH_SOURCE[0]}")"
SELF_DIR="$(dirname "$SELF")"
DISPATCHER="${WA_NODE_ROUTE_SELFTEST_FILE:-$SELF_DIR/pilot-dispatcher.sh}"

PASS=0
FAIL=0
ok()   { echo "  ok   $*"; PASS=$((PASS+1)); }
# Rodando como mutante (WA_NODE_ROUTE_SELFTEST_FILE) o primeiro FAIL já diz "morto": sai na hora. O selftest inteiro roda uma vez por mutante e, sem isto, estourava o teto de 120 s do revisor do gate.
fail() { echo "  FAIL $*"; FAIL=$((FAIL+1)); [ -z "${WA_NODE_ROUTE_SELFTEST_FILE:-}" ] || exit 1; }
check() { # check <descrição> <comando…>  — passa se o comando sai 0
  local d="$1"; shift
  if "$@" >/dev/null 2>&1; then ok "$d"; else fail "$d"; fi
}

[ -f "$DISPATCHER" ] || { echo "FATAL: $DISPATCHER não existe" >&2; exit 2; }
fn_of() { awk -v n="$1" '$0 ~ "^"n"\\(\\)"{f=1} f{print} f&&/^}$/{exit}' "$DISPATCHER"; }
FN="$(fn_of _pilot_wa_node_decide)"
[ -n "$FN" ] || { echo "FATAL: _pilot_wa_node_decide() não está em $DISPATCHER" >&2; exit 2; }
# o gancho chama o modo (pool|pilot), a releitura, a abertura da sessão, o desfazer e o orçamento de spawn lento: as REAIS, extraídas do mesmo arquivo (nada de dublê do código sob teste)
FNS="$FN"
for _f in _pilot_wa_node_spawn_mode _pilot_wa_node_read _pilot_wa_node_open _pilot_wa_node_settle _pilot_node_remote_open _pilot_node_remote_rollback _pilot_slow_spawn_budget_spent _pilot_note_spawn_timing gc_json_or_unknown _pilot_node_first_veto; do
  _b="$(fn_of "$_f")"
  [ -n "$_b" ] || { echo "FATAL: $_f() não está em $DISPATCHER" >&2; exit 2; }
  FNS="$FNS"$'\n'"$_b"
done

T="$(mktemp -d "${TMPDIR:-/tmp}/wa-node-route.XXXXXX")" || exit 2
trap 'rm -rf "$T"' EXIT
mkdir -p "$T/scripts" "$T/city"

# wa-node-dispatch.sh falso: anota os argumentos, devolve FAKE_RC e FAKE_OUT.
cat > "$T/scripts/wa-node-dispatch.sh" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$FAKE_LOG"
echo "${FAKE_OUT:-fake}"
exit "${FAKE_RC:-0}"
EOF
chmod +x "$T/scripts/wa-node-dispatch.sh"

PRELUDE='warn(){ echo "WARN $*" >&2; }
log(){ echo "LOG $*" >&2; }
timeout(){ shift; "$@"; }'
# ga-31u0zl7 (gate-fix 1): o gancho lê o veto de rótulo; a lista é a do dispatcher (a linha de configuração REAL, que respeita PILOT_NODE_FIRST_VETO_LABELS do ambiente), não uma cópia
VETO_LINE="$(grep -E '^PILOT_NODE_FIRST_VETO_LABELS="' "$DISPATCHER" | head -1)"
[ -n "$VETO_LINE" ] || { echo "FATAL: a linha PILOT_NODE_FIRST_VETO_LABELS não está em $DISPATCHER" >&2; exit 2; }
PRELUDE="$PRELUDE"$'\n'"$VETO_LINE"

# bd falso do gancho (ga-9636op, gate-fix 1): só entende `bd -C <loja> show <id> --json`; anota a chamada em $FAKE_BD_LOG e devolve o conteúdo de
# $FAKE_BEAD, ou falha com $FAKE_BD_RC. Qualquer outro verbo é um erro do teste: o gancho só LÊ a bead.
mkdir -p "$T/bin"
cat > "$T/bin/bd" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "${FAKE_BD_LOG:-/dev/null}"
[ "${FAKE_BD_RC:-0}" = 0 ] || exit "$FAKE_BD_RC"
[ "$3" = show ] || { echo "bd falso: verbo inesperado '$3' (o gancho só lê)" >&2; exit 64; }
[ -n "${FAKE_BEAD:-}" ] && [ -f "$FAKE_BEAD" ] && cat "$FAKE_BEAD"
exit 0
EOF
chmod +x "$T/bin/bd"
cat > "$T/bin/gc" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "${FAKE_GC_LOG:-/dev/null}"
echo "gc falso: o modo pool não chama o gc" >&2
exit 64
EOF
chmod +x "$T/bin/gc"
export PATH="$T/bin:$PATH" FAKE_BD_LOG="$T/bdcalls" FAKE_GC_LOG="$T/gccalls"
# bead <arquivo> <status> <assignee> <rota> [id] — grava o JSON da bead falsa (o formato de `bd show --json`: um array com um objeto)
bead() {
  jq -cn --arg id "${5:-$ID}" --arg s "$2" --arg a "$3" --arg r "$4" '[{id:$id,status:$s,assignee:$a,metadata:(if $r=="" then {} else {"gc.routed_to":$r} end)}]' > "$1"
}
# beadl <arquivo> <rótulos em JSON | OMIT> [status] [dono] — ga-31u0zl7: a bead sem rota com o campo labels como o caso o quer (OMIT = a chave nem existe: o bd a omite quando não há rótulo)
beadl() {
  jq -cn --arg id "$ID" --arg s "${3:-open}" --arg a "${4:-}" --arg l "$2" '[{id:$id,status:$s,assignee:$a,metadata:{}} + (if $l == "OMIT" then {} else {labels: ($l | fromjson)} end)]' > "$1"
}
ID=wa-abc12
bead "$T/bead.free.json" open "" ""
export FAKE_BEAD="$T/bead.free.json"     # padrão: bead livre (nada do nó); os casos da bead do nó trocam FAKE_BEAD

# decide <modo|-> <id> <store> <alvo> [rc] [dry]  → imprime o rc da função; deixa FAKE_LOG, FAKE_BD_LOG e o jsonl em $T
decide() {
  local mode="$1" id="$2" store="$3" tgt="$4" rc="${5:-0}" dry="${6:-0}"
  : > "$T/calls"; : > "$T/bdcalls"; : > "$T/gccalls"; : > "$T/err"; rm -f "$T/city/.gc/wa-node-route.jsonl"
  if [ "$mode" = "-" ]; then
    env -u PILOT_WA_NODE_ROUTE GC_CITY="$T/city" PILOT_WA_NODE_SCRIPTS="${SCRIPTS_DIR:-$T/scripts}" FAKE_LOG="$T/calls" FAKE_RC="$rc" DRY_RUN="$dry" \
      bash -c "$PRELUDE"$'\n'"$FNS"$'\n''_pilot_wa_node_decide "$@"; echo "rc=$?"' _ "$id" "$store" "$tgt" 2>"$T/err" | tail -1
  else
    PILOT_WA_NODE_ROUTE="$mode" GC_CITY="$T/city" PILOT_WA_NODE_SCRIPTS="${SCRIPTS_DIR:-$T/scripts}" FAKE_LOG="$T/calls" FAKE_RC="$rc" DRY_RUN="$dry" \
      bash -c "$PRELUDE"$'\n'"$FNS"$'\n''_pilot_wa_node_decide "$@"; echo "rc=$?"' _ "$id" "$store" "$tgt" 2>"$T/err" | tail -1
  fi
}
calls() { cat "$T/calls"; }
ncalls() { wc -l < "$T/calls" | tr -d ' '; }

ID=wa-abc12
ST=/x/whatsapp_automation

echo "pilot-dispatcher.wa-node-route.selftest — ga-2hd02v.1.10"
echo
echo "=== A. a função ==="

# --- desligado: nada roda ---
r=$(decide - $ID $ST wa-worker 0); [ "$r" = "rc=1" ] && [ "$(ncalls)" = 0 ] && [ ! -e "$T/city/.gc/wa-node-route.jsonl" ] \
  && ok "variável ausente (padrão off): rc 1, o script não é chamado, nada é gravado" || fail "variável ausente: $r calls=$(ncalls)"
for m in off OFF Auto AUTO on 1 true "" " auto" "auto " label2 shadow2; do
  r=$(decide "$m" $ID $ST wa-worker 0)
  [ "$r" = "rc=1" ] && [ "$(ncalls)" = 0 ] && ok "valor '$m' não é um dos 4 modos: rc 1, não chama nada" || fail "valor '$m': $r calls=$(ncalls)"
done

# --- shadow ---
r=$(decide shadow $ID $ST wa-worker 0)
[ "$r" = "rc=1" ] && ok "shadow com o script dizendo 0: a função devolve 1 (não muda o despacho)" || fail "shadow rc=0 → $r"
[ "$(ncalls)" = 1 ] && calls | grep -q "^check $ID --store $ST\$" && ok "shadow chama só 'check <id> --store <loja>'" || fail "shadow args: $(calls)"
calls | grep -q 'apply' && fail "shadow chamou apply" || ok "shadow nunca chama apply"
check "shadow grava uma linha de sombra com modo e rc" bash -c "jq -e 'select(.event==\"pilot-node-route\" and .bead==\"$ID\" and .mode==\"shadow\" and .rc==0 and (.ts|length>0))' '$T/city/.gc/wa-node-route.jsonl'"
for c in 10 11 12 13 124; do r=$(decide shadow $ID $ST wa-worker $c); [ "$r" = "rc=1" ] && ok "shadow com rc $c do script: ainda rc 1 (sombra não bloqueia o despacho nem pede para esperar)" || fail "shadow rc=$c → $r"; done

# --- label / auto: a base ---
r=$(decide label $ID $ST wa-worker 0)
[ "$r" = "rc=0" ] && ok "label com rc 0 do script: a bead foi para o nó (rc 0)" || fail "label rc=0 → $r"
[ "$(ncalls)" = 1 ] && calls | grep -q "^apply $ID --store $ST --basis label\$" && ok "label chama 'apply … --basis label'" || fail "label args: $(calls)"
r=$(decide auto $ID $ST wa-worker 0)
[ "$r" = "rc=0" ] && ok "auto com rc 0: foi para o nó" || fail "auto rc=0 → $r"
calls | grep -q "^apply $ID --store $ST --basis any\$" && ok "auto chama 'apply … --basis any'" || fail "auto args: $(calls)"
check "a linha gravada tem modo auto, rc 0 e a saída do script" bash -c "jq -e 'select(.mode==\"auto\" and .rc==0 and .out==\"fake\")' '$T/city/.gc/wa-node-route.jsonl'"
check "a linha gravada diz o modo de abrir a sessão (pool) e 1 slot" bash -c "jq -e 'select(.spawn==\"pool\" and .slots==1)' '$T/city/.gc/wa-node-route.jsonl'"
[ ! -s "$T/gccalls" ] && ok "modo pool: o gancho não chama o gc (quem abre a sessão é o pool)" || fail "modo pool chamou o gc: $(cat "$T/gccalls")"

# --- só o rc 0 é "foi para o nó"; escrita incerta é 2 ---
for m in label auto; do
  for c in 10 11 12 2 1 3 99 125 126 127; do
    r=$(decide $m $ID $ST wa-worker $c); [ "$r" = "rc=1" ] && ok "$m: rc $c do script → 1 (fica no mini; nada foi escrito)" || fail "$m rc=$c → $r"
  done
  for c in 13 124 137 143; do
    r=$(decide $m $ID $ST wa-worker $c); [ "$r" = "rc=2" ] && ok "$m: rc $c do script → 2 (a escrita pode ter acontecido: não despacha)" || fail "$m rc=$c → $r"
  done
  # morto por outro sinal (128+n) depois da escrita não pode parecer "nada foi escrito": a bead ficaria nas duas filas
  for c in 128 129 130 131 134 139 141 255; do
    r=$(decide $m $ID $ST wa-worker $c); [ "$r" = "rc=2" ] && ok "$m: rc $c do script (morto por sinal) → 2 (a escrita pode ter acontecido: não despacha)" || fail "$m rc=$c → $r"
  done
done

# --- o que nunca é do nó ---
for t in ps-worker wa-worker-remote gastown.dog mila-wa "" wa-worker-1; do
  r=$(decide auto $ID $ST "$t" 0); [ "$r" = "rc=1" ] && [ "$(ncalls)" = 0 ] && ok "alvo '$t' não é o pool wa-worker: rc 1, não chama" || fail "alvo '$t' → $r calls=$(ncalls)"
done
for i in ga-abc12 gt-1 ps-9 abc "" "wa"; do
  r=$(decide auto "$i" $ST wa-worker 0); [ "$r" = "rc=1" ] && [ "$(ncalls)" = 0 ] && ok "id '$i' não é bead wa-*: rc 1, não chama" || fail "id '$i' → $r calls=$(ncalls)"
done

# --- script ausente / sem permissão ---
# (sem $(...) em volta de decide para o $T/err sobreviver: r vem de um arquivo)
SCRIPTS_DIR="$T/nada"; decide auto $ID $ST wa-worker 0 > "$T/r"; r=$(cat "$T/r")
[ "$r" = "rc=1" ] && grep -q 'não está executável' "$T/err" && ok "script ausente: rc 1 (fica no mini) e o aviso diz por quê" || fail "script ausente → $r / $(cat "$T/err")"
mkdir -p "$T/semx"; cp "$T/scripts/wa-node-dispatch.sh" "$T/semx/"; chmod -x "$T/semx/wa-node-dispatch.sh"
SCRIPTS_DIR="$T/semx"; decide auto $ID $ST wa-worker 0 > "$T/r"; r=$(cat "$T/r")
[ "$r" = "rc=1" ] && grep -q 'não está executável' "$T/err" && ok "script sem permissão de execução: rc 1 e o aviso" || fail "script sem x → $r / $(cat "$T/err")"
SCRIPTS_DIR=""

# --- ga-9636op (gate-fix 1): bead que JÁ é do nó nunca segue o caminho do pool do mini ---
# O apply sai 12 ("não está livre") para a bead que já é do nó, e 12 lido como "nada escrito" fazia o despacho carimbar gc.routed_to=wa-worker por cima da rota do nó e
# criar sessão do mini: a bead nas duas filas, uma varredura depois. O gancho lê a bead ele mesmo (três estados) ANTES de chamar o script, qualquer que seja o rc dele:
# do nó → 2 (segura); não consegui ler → 2; lida e não é do nó → segue como antes. Em shadow e off nada muda.
bead "$T/bead.node-both.json"  in_progress wa-worker-remote-1 wa-worker-remote
bead "$T/bead.node-asg.json"   in_progress wa-worker-remote-1 ""
bead "$T/bead.node-asg-open.json" open wa-worker-remote-1 ""
bead "$T/bead.node-route.json" open "" wa-worker-remote
bead "$T/bead.pool-route.json" open "" wa-worker
bead "$T/bead.crew.json"       in_progress mila-wa ""
bead "$T/bead.pool-sess.json"  in_progress wa-worker-1 wa-worker
bead "$T/bead.outro-id.json"   open "" "" wa-zzzzz   # livre e de OUTRO id: sem a conferência do id o gancho a leria como "lida e não é do nó" (1), e o certo é 2 (não é a bead pedida)
: > "$T/bead.vazio.json"; echo 'isto não é json' > "$T/bead.lixo.json"; echo '[]' > "$T/bead.lista-vazia.json"; echo 'null' > "$T/bead.null.json"
for m in label auto; do
  for f in node-both node-asg node-asg-open node-route; do
    export FAKE_BEAD="$T/bead.$f.json"
    for c in 12 0 1 10 11 13 126 127; do
      r=$(decide $m $ID $ST wa-worker $c)
      [ "$r" = "rc=2" ] && [ "$(ncalls)" = 0 ] && ok "$m: bead $f (já é do nó), rc $c do script → 2 (segura) e o script nem roda" || fail "$m bead $f rc=$c → $r calls=$(ncalls)"
    done
    grep -q 'já é do nó' "$T/err" && ok "$m: bead $f: o aviso diz que a bead já é do nó" || fail "$m bead $f: aviso: $(cat "$T/err")"
  done
  # não consegui ler = não sei se é do nó = segura (2); nunca "livre"
  export FAKE_BD_RC=1; r=$(decide $m $ID $ST wa-worker 12); unset FAKE_BD_RC
  [ "$r" = "rc=2" ] && [ "$(ncalls)" = 0 ] && grep -q 'não consegui reler' "$T/err" && ok "$m: bd falhou na leitura → 2 (segura), o script não roda e o aviso diz por quê" || fail "$m bd falha → $r calls=$(ncalls) err=$(cat "$T/err")"
  for f in vazio lixo lista-vazia null outro-id; do
    export FAKE_BEAD="$T/bead.$f.json"; r=$(decide $m $ID $ST wa-worker 12)
    [ "$r" = "rc=2" ] && [ "$(ncalls)" = 0 ] && ok "$m: leitura '$f' não é a bead pedida → 2 (segura), nunca 'livre'" || fail "$m leitura $f → $r calls=$(ncalls)"
  done
  # lida e que NÃO é do nó: o caminho de sempre (o script roda e o rc dele manda); inclui as parecidas que não podem ser tomadas por do nó
  for f in free pool-route crew pool-sess; do
    export FAKE_BEAD="$T/bead.$f.json"
    r=$(decide $m $ID $ST wa-worker 12); [ "$r" = "rc=1" ] && [ "$(ncalls)" = 1 ] && ok "$m: bead $f (não é do nó), rc 12 do script → 1 (fica no mini) e o script rodou" || fail "$m bead $f rc=12 → $r calls=$(ncalls)"
    r=$(decide $m $ID $ST wa-worker 0);  [ "$r" = "rc=0" ] && ok "$m: bead $f (não é do nó), rc 0 do script → 0 (foi para o nó)" || fail "$m bead $f rc=0 → $r"
    r=$(decide $m $ID $ST wa-worker 13); [ "$r" = "rc=2" ] && ok "$m: bead $f (não é do nó), rc 13 do script → 2 (escrita incerta)" || fail "$m bead $f rc=13 → $r"
  done
  export FAKE_BEAD="$T/bead.free.json"
  decide $m $ID $ST wa-worker 0 >/dev/null
  grep -q "^-C $ST show $ID --json\$" "$T/bdcalls" && [ "$(wc -l < "$T/bdcalls" | tr -d ' ')" = 1 ] && ok "$m: o gancho lê a bead UMA vez, na loja certa" || fail "$m: leituras: $(cat "$T/bdcalls")"
done
# shadow nunca muda o despacho, nem para a bead do nó; off não lê nada
export FAKE_BEAD="$T/bead.node-both.json"
r=$(decide shadow $ID $ST wa-worker 12); [ "$r" = "rc=1" ] && [ "$(ncalls)" = 1 ] && calls | grep -q '^check ' && ok "shadow com bead do nó: ainda rc 1 e só 'check' (a sombra não segura nada)" || fail "shadow bead do nó → $r / $(calls)"
r=$(decide - $ID $ST wa-worker 12); [ "$r" = "rc=1" ] && [ "$(ncalls)" = 0 ] && [ ! -s "$T/bdcalls" ] && ok "off com bead do nó: rc 1, nada chamado e nenhuma leitura" || fail "off bead do nó → $r calls=$(ncalls) bd=$(cat "$T/bdcalls")"
export FAKE_BEAD="$T/bead.free.json"
# script ausente + bead do nó: a bead do nó é segurada MESMO assim (o script ausente dizia 1 = mini)
export FAKE_BEAD="$T/bead.node-both.json"; SCRIPTS_DIR="$T/nada"; decide auto $ID $ST wa-worker 0 > "$T/r"; r=$(cat "$T/r"); SCRIPTS_DIR=""
[ "$r" = "rc=2" ] && ok "script ausente + bead do nó: 2 (segura), não 1 (o caminho do pool carimbaria o mini por cima)" || fail "script ausente + bead do nó → $r"
export FAKE_BEAD="$T/bead.free.json"

# --- ga-31u0zl7 (gate-fix 1): o veto de rótulo (PILOT_NODE_FIRST_VETO_LABELS) vale no GANCHO, não só na passada de WA ---
# O worker do nó devolve a PRÓPRIA bead com `node:never` (open, sem dono; a marca pilot.wa_node_alias fica). Só a passada de WA lia o veto: nas pistas normais o gancho chamava o `apply` de novo (o apply só confere
# status, dono e rota, e o classificador não lê node:never) e a bead voltava ao nó a cada varredura. O gancho lê os rótulos da bead que ele já relê: rótulo de veto → 1 (segue no mini), o script NEM roda e nada é gravado;
# rótulos que não se leem → 1 também (na dúvida a bead fica onde estava); sem rótulo ou só com outros → o caminho de sempre. A bead que JÁ é do nó segue 2 (a leitura do dono vem antes). shadow não muda; off nem lê.
for m in label auto; do
  for lab in node:never needs:engine-window exec:manual; do
    for lj in "[\"$lab\"]" "[\"story:approved\",\"$lab\",\"lane:small\"]"; do
      beadl "$T/bead.veto.json" "$lj"; export FAKE_BEAD="$T/bead.veto.json"
      for c in 0 12 13; do
        r=$(decide $m $ID $ST wa-worker $c)
        [ "$r" = "rc=1" ] && [ "$(ncalls)" = 0 ] && [ ! -e "$T/city/.gc/wa-node-route.jsonl" ] && ok "$m: rótulo de veto $lab em $lj, rc $c do script → 1 (fica no mini), o script nem roda e nada é gravado" || fail "$m veto $lab $lj rc=$c → $r calls=$(ncalls)"
      done
      grep -q "rótulo de veto $lab" "$T/err" && ok "$m: $lab em $lj: o log diz qual rótulo de veto segurou a bead" || fail "$m $lab $lj: log: $(cat "$T/err")"
    done
  done
  beadl "$T/bead.veto.json" '["node:never"]'; export FAKE_BEAD="$T/bead.veto.json"
  decide $m $ID $ST wa-worker 0 >/dev/null
  grep -q "^-C $ST show $ID --json\$" "$T/bdcalls" && [ "$(wc -l < "$T/bdcalls" | tr -d ' ')" = 1 ] && ok "$m: a bead vetada é lida UMA vez (a releitura do dono é a mesma que traz os rótulos)" || fail "$m: leituras: $(cat "$T/bdcalls")"
  # token inteiro (node:never-ever não é node:never), outros rótulos, lista vazia e chave ausente: não há veto, o caminho de sempre (o script roda e o rc dele manda)
  for lj in '["node:never-ever"]' '["story:approved","node:ok"]' '[]' null OMIT; do
    beadl "$T/bead.nolabel.json" "$lj"; export FAKE_BEAD="$T/bead.nolabel.json"
    r=$(decide $m $ID $ST wa-worker 0); [ "$r" = "rc=0" ] && [ "$(ncalls)" = 1 ] && ok "$m: rótulos $lj (nenhum é veto) → o gancho segue: o script roda e rc 0 leva ao nó" || fail "$m rótulos $lj → $r calls=$(ncalls)"
  done
  # rótulos que NÃO se leem (não é lista de textos): não sei se há veto → 1, o script nem roda, o aviso diz por quê; nunca «sem veto»
  for lj in '"node:never"' 7 '{"node:never":"x"}' '[3,4]' '["story:approved",null]'; do
    beadl "$T/bead.badlabel.json" "$lj"; export FAKE_BEAD="$T/bead.badlabel.json"
    r=$(decide $m $ID $ST wa-worker 0)
    [ "$r" = "rc=1" ] && [ "$(ncalls)" = 0 ] && grep -q 'não consegui ler os rótulos' "$T/err" && ok "$m: labels $lj não é lista de textos → 1, o script nem roda e o aviso diz por quê" || fail "$m labels $lj → $r calls=$(ncalls) err=$(cat "$T/err")"
  done
  # a bead que JÁ é do nó e traz o veto: a leitura do dono vem primeiro (2, segura), o veto não a solta para o mini
  beadl "$T/bead.vetonode.json" '["node:never"]' in_progress wa-worker-remote-1; export FAKE_BEAD="$T/bead.vetonode.json"
  r=$(decide $m $ID $ST wa-worker 0); [ "$r" = "rc=2" ] && [ "$(ncalls)" = 0 ] && ok "$m: bead já do nó COM node:never → 2 (segura), como sem o rótulo" || fail "$m bead do nó + veto → $r calls=$(ncalls)"
  # a lista é a do ambiente (uma só fonte): com outra lista node:never deixa de segurar e o rótulo novo segura
  beadl "$T/bead.veto.json" '["node:never"]'; export FAKE_BEAD="$T/bead.veto.json"
  r=$(PILOT_NODE_FIRST_VETO_LABELS="foo:bar" decide $m $ID $ST wa-worker 0); [ "$r" = "rc=0" ] && [ "$(ncalls)" = 1 ] && ok "$m: PILOT_NODE_FIRST_VETO_LABELS=foo:bar → node:never não é mais veto (o gancho lê a lista do ambiente)" || fail "$m lista do ambiente (node:never) → $r calls=$(ncalls)"
  beadl "$T/bead.veto.json" '["foo:bar"]'
  r=$(PILOT_NODE_FIRST_VETO_LABELS="foo:bar" decide $m $ID $ST wa-worker 0); [ "$r" = "rc=1" ] && [ "$(ncalls)" = 0 ] && ok "$m: PILOT_NODE_FIRST_VETO_LABELS=foo:bar → foo:bar segura a bead" || fail "$m lista do ambiente (foo:bar) → $r calls=$(ncalls)"
  # DRY_RUN=1: o plano não promete o que a escrita não faria — nenhum `apply --dry-run`, rc 1
  beadl "$T/bead.veto.json" '["node:never"]'
  r=$(decide $m $ID $ST wa-worker 0 1); [ "$r" = "rc=1" ] && [ "$(ncalls)" = 0 ] && ! grep -q 'WOULD route' "$T/err" && ok "$m + DRY_RUN=1 com veto: rc 1, nem o apply --dry-run roda e o log não promete rota" || fail "$m dry + veto → $r calls=$(ncalls) err=$(cat "$T/err")"
done
# shadow só observa (o veto não muda o que ele grava); off nem lê a bead
beadl "$T/bead.veto.json" '["node:never"]'; export FAKE_BEAD="$T/bead.veto.json"
r=$(decide shadow $ID $ST wa-worker 0); [ "$r" = "rc=1" ] && [ "$(ncalls)" = 1 ] && calls | grep -q '^check ' && ok "shadow com veto: ainda só 'check' (a sombra registra o veredito do classificador, não o veto)" || fail "shadow + veto → $r / $(calls)"
r=$(decide - $ID $ST wa-worker 0); [ "$r" = "rc=1" ] && [ "$(ncalls)" = 0 ] && [ ! -s "$T/bdcalls" ] && ok "off com veto: nada chamado e nenhuma leitura" || fail "off + veto → $r calls=$(ncalls)"
export FAKE_BEAD="$T/bead.free.json"

# --- dry-run: nunca escreve ---
r=$(decide auto $ID $ST wa-worker 0 1)
[ "$r" = "rc=1" ] && calls | grep -q "^apply $ID --store $ST --basis any --dry-run\$" && ok "DRY_RUN=1: 'apply … --dry-run' e rc 1 (nada vai ao nó)" || fail "dry-run: $r / $(calls)"
r=$(decide shadow $ID $ST wa-worker 0 1); [ "$r" = "rc=1" ] && calls | grep -q '^check ' && ok "DRY_RUN=1 em shadow: ainda só 'check'" || fail "dry shadow: $r / $(calls)"
# o log "WOULD route" é só do rc 0 do `apply --dry-run` (o gate achou que ele saía também para 10/11/12, onde o script disse "não iria")
for m in label auto; do
  r=$(decide $m $ID $ST wa-worker 0 1)
  [ "$r" = "rc=1" ] && grep -q "WOULD route $ID to the node" "$T/err" && ok "$m + DRY_RUN=1, rc 0 do apply --dry-run: o log diz WOULD route e nada vai ao nó (rc 1)" || fail "$m dry rc=0: $r / $(cat "$T/err")"
  for c in 10 11 12 13 2 1 99; do
    r=$(decide $m $ID $ST wa-worker $c 1)
    [ "$r" = "rc=1" ] && ! grep -q 'WOULD route' "$T/err" && grep -q "would NOT go to the node (wa-node-dispatch.sh rc=$c;" "$T/err" && ok "$m + DRY_RUN=1, rc $c: o log NÃO diz WOULD route e diz o rc" || fail "$m dry rc=$c: $r / $(cat "$T/err")"
  done
done

echo
echo "=== B. a fiação no despacho ==="

ln_of() { grep -n -m1 -- "$1" "$DISPATCHER" | cut -d: -f1; }
CALLSITE=$(grep -n '_pilot_wa_node_decide "\$STORY_ID"' "$DISPATCHER" | cut -d: -f1 | head -1)
POOL_ARM=$(grep -n '^      wa-worker\*|ps-worker\*)' "$DISPATCHER" | cut -d: -f1 | head -1)
GUARD=$(awk -v a="${POOL_ARM:-0}" 'NR>a && /_ownership_guard_should_refuse "\$STORY_ID"/ {print NR; exit}' "$DISPATCHER")
LEAVE=$(ln_of ': # pool: leave UNASSIGNED + open so RoutedPoolQuery')
ARM_REMOTE=$(grep -n '^      wa-worker-remote)' "$DISPATCHER" | cut -d: -f1 | head -1)
ARM_WA=$(grep -n '^      wa-worker\*)' "$DISPATCHER" | cut -d: -f1 | head -1)
CASE_SPAWN=$(grep -n 'case "\$_SLING_TARGET" in' "$DISPATCHER" | awk -F: -v a="${ARM_REMOTE:-0}" '$1<a{l=$1} END{print l}')

# ga-r3jqo3p: dois pontos de chamada, e só dois — o gancho do despacho (dispatch_one, que lê $STORY_ID: é o que CALLSITE e as janelas abaixo medem) e a pergunta do top-up (_topup_node_first_try), que leva ao nó a bead enfileirada no teto do pool antes de o mini abrir sessão.
TOPUP_CALLS=$(awk '/^_topup_node_first_try\(\) *\{/{f=1} f&&/_pilot_wa_node_decide "/{c++} f&&/^}$/{exit} END{print c+0}' "$DISPATCHER")
[ "$(grep -c '_pilot_wa_node_decide "\$STORY_ID"' "$DISPATCHER")" = 1 ] && [ "$TOPUP_CALLS" = 1 ] && [ "$(grep -c '_pilot_wa_node_decide "' "$DISPATCHER")" = 2 ] && ok "a função é chamada em dois lugares só: o despacho (dispatch_one) e a pergunta do top-up" || fail "chamadas: $(grep -c '_pilot_wa_node_decide "' "$DISPATCHER") (despacho=$(grep -c '_pilot_wa_node_decide "\$STORY_ID"' "$DISPATCHER") top-up=$TOPUP_CALLS)"
[ -n "$CALLSITE" ] && [ -n "$POOL_ARM" ] && [ -n "$GUARD" ] && [ -n "$LEAVE" ] && [ "$POOL_ARM" -lt "$GUARD" ] && [ "$GUARD" -lt "$CALLSITE" ] && [ "$CALLSITE" -lt "$LEAVE" ] \
  && ok "o ponto de chamada vem depois do guarda de posse e antes de deixar a bead sem dono" || fail "ordem braço=$POOL_ARM guarda=$GUARD chamada=$CALLSITE deixar=$LEAVE"
[ -n "$ARM_REMOTE" ] && [ -n "$ARM_WA" ] && [ "$ARM_REMOTE" -lt "$ARM_WA" ] && [ -n "$CASE_SPAWN" ] \
  && ok "o braço wa-worker-remote) do spawn vem antes de wa-worker*) (senão o glob o engoliria)" || fail "braços remote=$ARM_REMOTE wa=$ARM_WA"
ARM_TEXT=$(awk -v s="${ARM_REMOTE:-0}" 'NR>=s{print} NR>s&&/^        ;;/{exit}' "$DISPATCHER")
printf '%s' "$ARM_TEXT" | grep -v '^ *#' | grep -q 'gc.*session new' && fail "o braço do nó faz gc session new (duas sessões; o dedup mata uma)" || ok "o braço do nó não cria sessão (o pool a cria)"
printf '%s' "$ARM_TEXT" | grep -v '^ *#' | grep -q 'gc.routed_to' && fail "o braço do nó mexe em gc.routed_to (já está certo; carimbar wa-worker põe a bead nas duas filas)" || ok "o braço do nó não carimba gc.routed_to"
SITE_TEXT=$(sed -n "${CALLSITE:-1},$((${CALLSITE:-1}+14))p" "$DISPATCHER")
printf '%s' "$SITE_TEXT" | grep -q '_SLING_TARGET="wa-worker-remote"' && ok "rc 0 troca o alvo para wa-worker-remote" || fail "troca de alvo ausente"
printf '%s' "$SITE_TEXT" | grep -q 'elif \[ "\$_RP_NODE_RC" = 2 \]; then' && printf '%s' "$SITE_TEXT" | grep -q 'label remove "\$STORY_ID" "pilot:dispatching"' && printf '%s' "$SITE_TEXT" | grep -q 'DISPATCH_RESULT="wa_node_unknown"' && printf '%s' "$SITE_TEXT" | grep -q 'return 1' \
  && ok "rc 2 solta a claim do Pilot e não despacha" || fail "rc 2: solta/DISPATCH_RESULT/return ausentes"
printf '%s' "$FN" | grep -q 'PILOT_WA_NODE_ROUTE:-off' && ok "o padrão da função é off" || fail "padrão não é off"
bash -n "$DISPATCHER" && ok "bash -n do pilot-dispatcher.sh" || fail "bash -n do pilot-dispatcher.sh"

# --- mutantes (só quando rodando o arquivo de verdade, para não recursar) ---
if [ -z "${WA_NODE_ROUTE_SELFTEST_FILE:-}" ]; then
  echo
  echo "=== C. mutantes (cada um tem de derrubar o selftest) ==="
  JOBS="${WA_NODE_ROUTE_ST_JOBS:-4}"; MUT_NAMES=""
  mutate() { # mutate <nome> <python: s = ...> — aplica na hora, roda em segundo plano (no máximo $JOBS juntos); o veredito sai no fim, em ordem
    local n="$1" code="$2"
    cp "$DISPATCHER" "$T/mut.$n.sh"
    MUT_FILE="$T/mut.$n.sh" python3 -I -c '
import os
p = os.environ["MUT_FILE"]
s = open(p, encoding="utf-8").read()
o = s
'"$code"'
assert s != o, "mutante não mudou nada"
open(p, "w", encoding="utf-8").write(s)
' || { fail "mutante $n: não consegui aplicar"; return; }
    while [ "$(jobs -r | wc -l | tr -d ' ')" -ge "$JOBS" ]; do sleep 0.2; done
    ( if WA_NODE_ROUTE_SELFTEST_FILE="$T/mut.$n.sh" bash "$SELF" >/dev/null 2>&1; then echo SOBREVIVEU; else echo morto; fi > "$T/res.$n" ) &
    MUT_NAMES="$MUT_NAMES $n"
  }
  mutate padrao-auto      's = s.replace("PILOT_WA_NODE_ROUTE:-off", "PILOT_WA_NODE_ROUTE:-auto", 1)'
  mutate modo-livre       's = s.replace("case \"$_mode\" in shadow|label|auto) ;; *) return 1 ;; esac", "case \"$_mode\" in shadow|label|auto) ;; *) ;; esac", 1)'
  mutate shadow-devolve-0 's = s.replace("[ \"$_mode\" = shadow ] && return 1", "[ \"$_mode\" = shadow ] && return 0", 1)'
  mutate shadow-aplica    's = s.replace("\"$_dir/wa-node-dispatch.sh\" check \"$_id\"", "\"$_dir/wa-node-dispatch.sh\" apply \"$_id\" --basis any", 1)'
  mutate rc13-vira-mini   's = s.replace("13|124|137|143)", "124|137|143)", 1)'
  mutate timeout-vira-mini 's = s.replace("13|124|137|143)", "13)", 1)'
  mutate sinal-vira-mini  's = s.replace("12[89]|1[3-9][0-9]|2[0-4][0-9]|25[0-5])", "99999)", 1)'
  mutate sinal-largo-demais 's = s.replace("12[89]|1[3-9][0-9]|", "12[5-9]|1[3-9][0-9]|", 1)'
  mutate qualquer-rc-vale 's = s.replace("    *) return 1 ;;\n  esac\n  if [ \"$_PWN_SPAWN\" = pilot ]; then", "    *) ;;\n  esac\n  if [ \"$_PWN_SPAWN\" = pilot ]; then", 1)'
  mutate sem-filtro-alvo  's = s.replace("  [ \"$_tgt\" = \"wa-worker\" ] || return 1\n", "", 1)'
  mutate sem-filtro-id    's = s.replace("  case \"$_id\" in wa-*) ;; *) return 1 ;; esac\n", "", 1)'
  mutate label-vira-any   's = s.replace("  [ \"$_mode\" = label ] && _basis=label\n", "", 1)'
  mutate dry-escreve      's = s.replace("wa-node-dispatch.sh\" apply \"$_id\" --store \"$_store\" --basis \"$_basis\" --dry-run", "wa-node-dispatch.sh\" apply \"$_id\" --store \"$_store\" --basis \"$_basis\"", 1)'
  mutate dry-devolve-0    's = s.replace("nothing written)\"; fi\n    return 1\n  fi\n  case", "nothing written)\"; fi\n    return 0\n  fi\n  case", 1)'
  mutate would-route-sempre 's = s.replace("if [ \"$_rc\" = 0 ]; then log \"  ga-2hd02v.1.10: WOULD route", "if true; then log \"  ga-2hd02v.1.10: WOULD route", 1)'
  # a leitura da bead ANTES do script (gate-fix 1, ga-9636op): cada peça dela tem de ser necessária
  mutate sem-leitura      's = s.replace("  if [ \"$_mode\" != shadow ]; then\n    # três estados", "  if false; then\n    # três estados", 1)'
  mutate shadow-tambem-segura 's = s.replace("  if [ \"$_mode\" != shadow ]; then\n    # três estados", "  if true; then\n    # três estados", 1)'
  mutate no-vira-other    's = s.replace("then \"node\" else \"other\" end", "then \"other\" else \"other\" end", 1)'
  mutate ilegivel-vira-livre 's = s.replace("a próxima varredura relê\"; return 2 ;;\n    esac", "a próxima varredura relê\" ;;\n    esac", 1)'
  mutate so-dono          's = s.replace("or ((.metadata[\"gc.routed_to\"] // \"\") | startswith(\"wa-worker-remote\"))", "or false", 1)'
  mutate so-rota          's = s.replace("(((.assignee // \"\") | startswith(\"wa-worker-remote\")) or", "(false or", 1)'
  mutate prefixo-largo    's = s.replace("startswith(\"wa-worker-remote\")) or ((.metadata", "startswith(\"wa-worker\")) or ((.metadata", 1); s = s.replace("| startswith(\"wa-worker-remote\"))) then \"node\"", "| startswith(\"wa-worker\"))) then \"node\"", 1)'
  mutate outro-id-vale    's = s.replace("select(type==\"object\" and .id == $id)", "select(type==\"object\")", 1)'
  mutate sem-script       's = s.replace("  if [ ! -x \"$_dir/wa-node-dispatch.sh\" ]; then", "  if false; then", 1)'
  mutate braco-fora-de-ordem 's = s.replace("      wa-worker-remote)\n", "      wa-worker-remoteX)\n", 1)'
  mutate braco-cria-sessao 's = s.replace("the hook already opened it)\"\n", "the hook already opened it)\"\n        gc --city \"$GC_CITY\" session new wa-worker-remote --no-attach\n", 1)'
  mutate braco-carimba-rota 's = s.replace("the hook already opened it)\"\n", "the hook already opened it)\"\n        bd -C \"$STORY_BEAD_CITY\" update \"$STORY_ID\" --set-metadata \"gc.routed_to=wa-worker\" -q\n", 1)'
  # o modo pool tem de ser o do script de sempre: sem a sessão do gancho e sem desfazer (o arquivo irmão ...wa-node-spawn.selftest.sh prova o modo pilot)
  mutate pool-abre-sessao 's = s.replace("  if [ \"$_PWN_SPAWN\" = pilot ]; then\n    # o apply só escreveu", "  if true; then\n    # o apply só escreveu", 1)'
  mutate rc2-nao-solta    's = s.replace("elif [ \"$_RP_NODE_RC\" = 2 ]; then", "elif false; then", 1)'
  mutate chamada-antes-do-guarda 'a = s.index("        # ── ga-2hd02v.1.10: Hetzner node, DEFAULT OFF"); b = s.index("        : # pool: leave UNASSIGNED"); blk = s[a:b]; s = s[:a] + s[b:]; k = s.index("        if [ \"${PILOT_OWNERSHIP_GUARD:-1}\" = \"1\" ]; then", s.index("      wa-worker*|ps-worker*)")); s = s[:k] + blk + s[k:]'
  # ga-31u0zl7 (gate-fix 1): o veto de rótulo no gancho — cada peça tem de ser necessária (as âncoras só existem dentro do gancho: o pré-filtro só-nó, acima no arquivo, tem outro jq de rótulos)
  mutate veto-ignorado          's = s.replace("    if [ -n \"$_bv\" ]; then\n      log \"  ga-31u0zl7:", "    if false; then\n      log \"  ga-31u0zl7:", 1)'
  mutate veto-ilegivel-vira-livre 's = s.replace("fica no mini, nada escrito\"; return 1 ;;\n    esac", "fica no mini, nada escrito\" ;;\n    esac", 1)'
  mutate veto-lista-fixa        's = s.replace("_bv=$(_pilot_node_first_veto \"${_bl#L:}\")", "_bv=$(case \",${_bl#L:},\" in *,node:never,*) echo node:never ;; esac)", 1)'
  mutate veto-sem-validar-itens 's = s.replace("\"L:\" + ((.labels // []) | if type == \"array\" and all(.[]; type == \"string\") then", "\"L:\" + ((.labels // []) | if type == \"array\" then", 1)'
  mutate veto-separador         's = s.replace("\"L:\" + ((.labels // []) | if type == \"array\" and all(.[]; type == \"string\") then join(\",\")", "\"L:\" + ((.labels // []) | if type == \"array\" and all(.[]; type == \"string\") then join(\" \")", 1)'
  wait
  for n in $MUT_NAMES; do
    if [ "$(cat "$T/res.$n" 2>/dev/null)" = morto ]; then ok "mutante $n morto"; else fail "mutante $n SOBREVIVEU"; fi
  done
  echo "  ($(echo $MUT_NAMES | wc -w | tr -d ' ') mutantes)"
fi

echo
TOTAL=$((PASS+FAIL))
echo "$PASS/$TOTAL ok"
if [ "$FAIL" = 0 ]; then echo "SELFTEST OK"; exit 0; fi
echo "SELFTEST FAIL ($FAIL)"
exit 1
