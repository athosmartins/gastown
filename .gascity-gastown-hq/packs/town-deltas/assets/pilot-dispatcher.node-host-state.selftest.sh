#!/usr/bin/env bash
# pilot-dispatcher.node-host-state.selftest.sh — ga-l5rikzn (o host do nó está de pé? up | down | unknown)
#
# Prova `_pilot_node_host_state` sozinha (o que ela lê, o que devolve e o texto do porquê) e faz o CONTROLE NEGATIVO do conserto inteiro: cada mutante do dispatcher tem que reprovar esta bateria
# OU a do despacho (pilot-dispatcher.node-host-down.selftest.sh, o teste travado do bug).
#
# Contents
#   O que prova · Como roda · Controle negativo · Variáveis
#
# O QUE PROVA: de pé = resposta completa (objeto, geração igual, ts numérico, `live` lista) de há menos de 30 s e nenhum "fora" mais novo · fora = down.json válido de há menos de 30 s (ganha da resposta) ·
#   não sei = o resto (sem fato, velho, torto, vazio, de outra geração, do futuro, sem `live`, sem msg, sem lr/gen legível quando a geração do fato não é a vazia, de outro host, lr/gen ou down.json que EXISTE e não se lê: sem permissão, pasta, link quebrado) · PILOT_NODE_HOST_FACT_TTL_S só
#   ENCURTA a janela (vazio, lixo, 0 e valor acima de 30 valem 30) · o nome do host que não é nome (`..`, `a/b`, vazio, com espaço) é "não sei" e NUNCA lê fora da pasta de estado (o fato de verdade está
#   posto onde o nome torto o acharia) · o porquê diz a idade e o host · a função devolve 0 e não aborta sob `set -euo pipefail`.
# COMO RODA: a função é extraída VERBATIM do dispatcher (awk) e roda num shell filho sob o `set -euo pipefail` dele, num PATH só com jq/cat (nenhum ssh, nenhum gc-session-ssh: ela só LÊ arquivos).
# CONTROLE NEGATIVO: sem a guarda do despacho · "não sei" lido como de pé · "fora" que não ganha · janela de 300 s · geração ignorada · carimbo do futuro aceito · resposta sem `live` aceita · nome do host sem
#   validação · host do 16 trocado pelo do Hetzner · cada um aplicado numa cópia do dispatcher e medido pelas duas baterias.
# Variáveis: PILOT_DISPATCHER_PATH · NS_NO_MUTANTS=1
set -uo pipefail
SELF_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
DISPATCHER="${PILOT_DISPATCHER_PATH:-$SELF_DIR/pilot-dispatcher.sh}"
DOWN_TEST="$SELF_DIR/pilot-dispatcher.node-host-down.selftest.sh"
PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); [ -n "${NS_MUTANT:-}" ] || echo "  ✓ $*"; }
bad() { FAIL=$((FAIL+1)); echo "  ✗ $*"; [ -z "${NS_MUTANT:-}" ] || { echo "RESULT $FAIL/$((PASS+FAIL))"; exit 1; }; }
[ -f "$DISPATCHER" ] || { echo "FATAL: dispatcher not found at $DISPATCHER" >&2; exit 2; }
. "$SELF_DIR/selftest-sandbox-path.lib.sh" || { echo "FATAL: cannot source $SELF_DIR/selftest-sandbox-path.lib.sh" >&2; exit 2; }

fn_src() { awk -v n="$1" '$0 ~ "^"n"\\(\\) *\\{"{f=1} f{print} f&&/^}$/{exit}' "$DISPATCHER"; }
FUNC="$(fn_src _pilot_node_host_state)"
[ -n "$FUNC" ] || { echo "FATAL: _pilot_node_host_state() not found in $DISPATCHER (ga-l5rikzn not applied)" >&2; exit 2; }

WORK="$(mktemp -d "${TMPDIR:-/tmp}/pilot-nodehoststate-selftest.XXXXXX")"
trap 'chmod -R u+rwX "$WORK" 2>/dev/null; rm -rf "$WORK"' EXIT
mkdir -p "$WORK/bin" "$WORK/city"
sandbox_path_init "$WORK" jq cat || exit 2
STATE="$WORK/ssh-state"; GEN="7.8.abc"
now_minus() { jq -n --argjson a "$1" 'now - $a'; }
fact_gen()  { mkdir -p "$STATE/$1/lr"; printf '%s' "${2-$GEN}" > "$STATE/$1/lr/gen"; }
fact_up()   { fact_gen "$1" "${3-$GEN}"; jq -n --arg g "${3-$GEN}" --argjson t "$(now_minus "${2:-2}")" '{gen:$g, ts:$t, live:["s1"]}' > "$STATE/$1/lr/cache.json"; }
fact_down() { fact_gen "$1"; jq -n --arg g "${3:-$GEN}" --argjson t "$(now_minus "${2:-2}")" '{gen:$g, ts:$t, msg:"ssh: connect to host h port 22: Operation timed out"}' > "$STATE/$1/lr/down.json"; }
reset() { chmod -R u+rwX "$STATE" 2>/dev/null; rm -rf "$STATE"; }
# hs <host> [VAR=valor…] — uma chamada num filho sob `set -euo pipefail`; imprime "<estado>|<porquê>" (rc da função ao fim)
hs() {
  local h="$1"; shift
  ( set -euo pipefail
    PATH="$SANDBOX_PATH"; GC_CITY="$WORK/city"; PILOT_NODE_SSH_STATE_DIR="$STATE"; export PILOT_NODE_SSH_STATE_DIR
    for kv in "$@"; do export "$kv"; done
    eval "$FUNC"
    _pilot_node_host_state "$h"
    echo "${_PNF_HOST_STATE-?}|${_PNF_HOST_WHY-?}"
  ) 2>&1 | tail -1
}
state_is() { local want="$1" label="$2" got="$3"; if [ "${got%%|*}" = "$want" ]; then ok "$label → $want"; else bad "$label: esperava '$want', deu '$got'"; fi; }

echo "── de pé · fora · não sei"
reset; fact_up hetzner 2; state_is up "resposta de 2 s" "$(hs hetzner)"
reset; fact_up hetzner 29; state_is up "resposta de 29 s" "$(hs hetzner)"
reset; fact_up hetzner 31; state_is unknown "resposta de 31 s" "$(hs hetzner)"
reset; fact_down hetzner 2; state_is down "down.json de 2 s" "$(hs hetzner)"
reset; fact_down hetzner 29; state_is down "down.json de 29 s" "$(hs hetzner)"
reset; fact_down hetzner 31; state_is unknown "só down.json de 31 s" "$(hs hetzner)"
reset; fact_up hetzner 10; fact_down hetzner 2; state_is down "o 'fora' mais novo que a resposta" "$(hs hetzner)"
reset; fact_down hetzner 20; fact_up hetzner 2; state_is down "o 'fora' fresco ganha MESMO com a resposta mais nova (o provider apaga o fato quando o host volta; até lá, na dúvida, não é nó)" "$(hs hetzner)"
reset; fact_down hetzner 45; fact_up hetzner 2; state_is up "o 'fora' venceu e o host respondeu depois" "$(hs hetzner)"
reset; state_is unknown "sem a pasta de estado" "$(hs hetzner)"
reset; fact_up hetzner 2; : > "$STATE/hetzner/lr/down.json"; state_is up "down.json vazio é ignorado" "$(hs hetzner)"
reset; fact_up hetzner 2; echo '[]' > "$STATE/hetzner/lr/down.json"; state_is up "down.json que é lista é ignorado" "$(hs hetzner)"
reset; fact_up hetzner 2; echo '{"gen":"'$GEN'","ts":"x","msg":"m"}' > "$STATE/hetzner/lr/down.json"; state_is up "down.json com ts texto é ignorado" "$(hs hetzner)"
reset; fact_up hetzner 2; echo '{"gen":"'$GEN'","ts":'"$(now_minus 2)"'}' > "$STATE/hetzner/lr/down.json"; state_is up "down.json sem msg é ignorado" "$(hs hetzner)"
reset; fact_gen hetzner; echo '{"gen":"'$GEN'","ts":'"$(now_minus 2)"'}' > "$STATE/hetzner/lr/down.json"; state_is unknown "só down.json sem msg: não sei (nem fora, nem de pé)" "$(hs hetzner)"
reset; fact_up hetzner 2; echo '{"gen":"'$GEN'","ts":'"$(now_minus 2)"',"msg":""}' > "$STATE/hetzner/lr/down.json"; state_is up "down.json com msg vazia é ignorado" "$(hs hetzner)"
reset; fact_up hetzner 2; fact_down hetzner 2 "outra"; state_is up "down.json de outra geração é ignorado" "$(hs hetzner)"
reset; fact_up hetzner 2; echo '{"gen":"'$GEN'","ts":'"$(now_minus 2)"',"live":"x"}' > "$STATE/hetzner/lr/cache.json"; state_is unknown "live que não é lista" "$(hs hetzner)"
reset; fact_up hetzner 2; echo '{"gen":"'$GEN'","ts":'"$(now_minus 2)"'}' > "$STATE/hetzner/lr/cache.json"; state_is unknown "sem live" "$(hs hetzner)"
reset; fact_up hetzner -50; state_is unknown "carimbo da resposta do futuro" "$(hs hetzner)"
reset; fact_up hetzner 2 ""; : > "$STATE/hetzner/lr/gen"; state_is up "geração vazia nos dois lados (nunca houve start/stop): vale, como no provider" "$(hs hetzner)"
reset; fact_up hetzner 2 ""; rm -f "$STATE/hetzner/lr/gen"; state_is up "sem lr/gen e cache.json de geração vazia: vale, como no provider" "$(hs hetzner)"
reset; fact_up hetzner 2 ""; mkdir -p "$STATE/hetzner/lr/gen.d"; rm -f "$STATE/hetzner/lr/gen"; ln -s "$STATE/hetzner/lr/gen.d" "$STATE/hetzner/lr/gen"; state_is unknown "lr/gen que existe e não se lê (é uma pasta): não sei, nunca 'geração vazia'" "$(hs hetzner)"
reset; fact_up hetzner 2; chmod 000 "$STATE/hetzner/lr/cache.json"; state_is unknown "cache.json sem permissão de leitura" "$(hs hetzner)"; chmod 600 "$STATE/hetzner/lr/cache.json"
reset; fact_up hetzner 2; fact_down hetzner 2; chmod 000 "$STATE/hetzner/lr/down.json"; state_is unknown "down.json sem permissão de leitura (guarda um 'fora' fresco): não sei, a resposta recente não o desmente" "$(hs hetzner)"; chmod 600 "$STATE/hetzner/lr/down.json"
reset; fact_up hetzner 2; mkdir "$STATE/hetzner/lr/down.json"; state_is unknown "down.json que é uma pasta: existe e não se lê, não sei" "$(hs hetzner)"
reset; fact_up hetzner 2; ln -s "$WORK/nao-existe" "$STATE/hetzner/lr/down.json"; state_is unknown "down.json que é um link quebrado: existe e não se lê, não sei" "$(hs hetzner)"
reset; fact_up hetzner 2; fact_down hetzner 45; mv "$STATE/hetzner/lr/down.json" "$WORK/down.alvo"; ln -s "$WORK/down.alvo" "$STATE/hetzner/lr/down.json"; state_is up "down.json que é um link que RESOLVE (para um 'fora' velho): vale pelo conteúdo" "$(hs hetzner)"
reset; fact_up hetzner 2 ""; rm -f "$STATE/hetzner/lr/gen"; ln -s "$WORK/nao-existe" "$STATE/hetzner/lr/gen"; state_is unknown "lr/gen que é um link quebrado: existe e não se lê, não sei (nunca 'geração vazia')" "$(hs hetzner)"
reset; fact_up hetzner 2 ""; chmod 000 "$STATE/hetzner/lr/gen"; state_is unknown "lr/gen sem permissão de leitura (cache de geração vazia): não sei, nunca 'geração vazia'" "$(hs hetzner)"; chmod 600 "$STATE/hetzner/lr/gen"
reset; fact_up mini16 2; fact_down hetzner 2; state_is up "host mini16 independente do hetzner" "$(hs mini16)"
reset; fact_up hetzner 2; state_is unknown "o fato do hetzner não vale para o mini16" "$(hs mini16)"

echo "── o porquê"
reset; fact_up hetzner 7; r="$(hs hetzner)"; case "$r" in "up|"*"há 7s"*) ok "de pé diz a idade da resposta ($r)";; *) bad "porquê do de pé: '$r'";; esac
reset; fact_down hetzner 5; r="$(hs hetzner)"; case "$r" in "down|"*"há 5s"*"Operation timed out"*) ok "fora diz a idade e a mensagem do provider ($r)";; *) bad "porquê do fora: '$r'";; esac
reset; r="$(hs hetzner)"; case "$r" in "unknown|"*"30s"*) ok "não sei diz a janela ($r)";; *) bad "porquê do não sei: '$r'";; esac
reset; fact_up hetzner 2; mkdir "$STATE/hetzner/lr/down.json"; r="$(hs hetzner)"; case "$r" in "unknown|"*"down.json"*) ok "o fato que não se lê diz qual arquivo ($r)";; *) bad "porquê do down.json que não se lê: '$r'";; esac
reset; long=$(printf 'x%.0s' $(seq 1 300)); fact_up hetzner 2; fact_gen hetzner; jq -n --arg g "$GEN" --arg m "$long" --argjson t "$(now_minus 1)" '{gen:$g, ts:$t, msg:$m}' > "$STATE/hetzner/lr/down.json"; r="$(hs hetzner)"
[ "${#r}" -lt 220 ] && ok "a mensagem do provider é cortada no log (${#r} caracteres)" || bad "porquê sem corte: ${#r} caracteres"

echo "── PILOT_NODE_HOST_FACT_TTL_S só ENCURTA a janela"
reset; fact_up hetzner 10; state_is unknown "TTL=5: resposta de 10 s é velha" "$(hs hetzner PILOT_NODE_HOST_FACT_TTL_S=5)"
reset; fact_up hetzner 3; state_is up "TTL=5: resposta de 3 s vale" "$(hs hetzner PILOT_NODE_HOST_FACT_TTL_S=5)"
reset; fact_down hetzner 10; fact_up hetzner 50; state_is unknown "TTL=5: 'fora' de 10 s já venceu e a resposta é velha" "$(hs hetzner PILOT_NODE_HOST_FACT_TTL_S=5)"
for v in 300 999 abc 0 05 -3 '' '3 4'; do reset; fact_up hetzner 40; state_is unknown "TTL='$v': nunca passa de 30 s (resposta de 40 s segue velha)" "$(hs hetzner PILOT_NODE_HOST_FACT_TTL_S="$v")"; done
for v in abc 0 '' 999; do reset; fact_up hetzner 25; state_is up "TTL='$v': vale 30 (resposta de 25 s vale)" "$(hs hetzner PILOT_NODE_HOST_FACT_TTL_S="$v")"; done

echo "── o nome do host nunca sai da pasta de estado"
# o fato de VERDADE (de pé) está posto onde o nome torto o acharia: se a função não validasse o nome, leria "up" daqui
reset; mkdir -p "$STATE/a/b/lr"; printf '%s' "$GEN" > "$STATE/a/b/lr/gen"; jq -n --arg g "$GEN" --argjson t "$(now_minus 2)" '{gen:$g, ts:$t, live:[]}' > "$STATE/a/b/lr/cache.json"
state_is unknown "nome 'a/b' (o fato de pé está em $STATE/a/b/lr)" "$(hs 'a/b')"
reset; mkdir -p "$WORK/escape/lr"; printf '%s' "$GEN" > "$WORK/escape/lr/gen"; jq -n --arg g "$GEN" --argjson t "$(now_minus 2)" '{gen:$g, ts:$t, live:[]}' > "$WORK/escape/lr/cache.json"; mkdir -p "$STATE"
state_is unknown "nome '../escape' (o fato de pé está em \$WORK/escape/lr, fora do estado)" "$(hs '../escape')"
reset; mkdir -p "$STATE/lr"; printf '%s' "$GEN" > "$STATE/lr/gen"; jq -n --arg g "$GEN" --argjson t "$(now_minus 2)" '{gen:$g, ts:$t, live:[]}' > "$STATE/lr/cache.json"
state_is unknown "nome '.' (o fato de pé está em \$STATE/lr)" "$(hs '.')"
reset; mkdir -p "$WORK/lr"; printf '%s' "$GEN" > "$WORK/lr/gen"; jq -n --arg g "$GEN" --argjson t "$(now_minus 2)" '{gen:$g, ts:$t, live:[]}' > "$WORK/lr/cache.json"; mkdir -p "$STATE"
state_is unknown "nome '..' (o fato de pé está em \$WORK/lr, um nível acima do estado)" "$(hs '..')"
reset; state_is unknown "nome vazio" "$(hs '')"
reset; fact_up "x y" 2 2>/dev/null; state_is unknown "nome com espaço" "$(hs 'x y')"
reset; state_is unknown "nome com ';'" "$(hs 'h;ls')"
reset; fact_up "meu-no.1_a" 2; state_is up "nome com . _ - e dígitos é aceito" "$(hs 'meu-no.1_a')"
r="$(hs '../escape')"; case "$r" in "unknown|nome de host inválido"*) ok "o porquê do nome torto diz 'nome de host inválido'";; *) bad "porquê do nome torto: '$r'";; esac

echo "── a função devolve 0 sob set -euo pipefail, com o PATH sem ssh"
( set -euo pipefail; PATH="$SANDBOX_PATH"; GC_CITY="$WORK/city"; PILOT_NODE_SSH_STATE_DIR="$STATE"; eval "$FUNC"; reset 2>/dev/null || true; _pilot_node_host_state hetzner; echo rc=$? ) 2>&1 | tail -1 | grep -q '^rc=0$' && ok "devolve 0 mesmo sem nenhum fato (não aborta o dispatch_one)" || bad "a função abortou ou devolveu ≠ 0 sem fatos"
grep -qE '(^|[^_[:alnum:]-])ssh[[:space:]]' <<<"$FUNC" && bad "a função chama ssh (ela só pode LER arquivos do provider)" || ok "a função não chama ssh nem gc-session-ssh"
grep -q 'gc-session-ssh' <<<"$FUNC" && bad "a função chama o gc-session-ssh" || ok "a função não abre o provider (sem ssh por despacho)"

# ── controle negativo ───────────────────────────────────────────────────────────────────────────────────────────────────────
if [ -z "${NS_NO_MUTANTS:-}" ] && [ -z "${NS_MUTANT:-}" ]; then
  echo "── controle negativo: cada mutante tem que reprovar uma das duas baterias"
  [ -f "$DOWN_TEST" ] || { echo "FATAL: $DOWN_TEST não existe" >&2; exit 2; }
  MUT_DIR="$WORK/mut"; mkdir -p "$MUT_DIR"
  for f in "$DOWN_TEST" "$SELF_DIR/selftest-sandbox-path.lib.sh" "${BASH_SOURCE[0]}"; do cp "$f" "$MUT_DIR/"; done
  SELF_COPY="$MUT_DIR/$(basename "${BASH_SOURCE[0]}")"
  mutant() { # mutant <nome> <trecho exato> <troca>
    local name="$1" from="$2" to="$3" n
    python3 -I - "$DISPATCHER" "$MUT_DIR/pilot-dispatcher.sh" "$from" "$to" <<'PY' || { bad "mutante '$name': o trecho a trocar não está no dispatcher (o selftest ficou velho)"; return; }
import sys
src, dst, a, b = sys.argv[1:5]
s = open(src, encoding="utf-8").read()
if s.count(a) != 1:
    sys.exit(1)
open(dst, "w", encoding="utf-8").write(s.replace(a, b))
PY
    local k=0
    PILOT_DISPATCHER_PATH="$MUT_DIR/pilot-dispatcher.sh" NS_MUTANT=1 bash "$SELF_COPY" >/dev/null 2>&1 || k=1
    if [ "$k" = 0 ]; then
      PILOT_DISPATCHER_PATH="$MUT_DIR/pilot-dispatcher.sh" bash "$MUT_DIR/pilot-dispatcher.node-host-down.selftest.sh" >/dev/null 2>&1 || k=1
    fi
    [ "$k" = 1 ] && ok "mutante '$name' pego" || bad "mutante '$name' SOBREVIVEU: as duas baterias passaram com o dispatcher quebrado"
  }
  # o despacho escreve sem olhar o host
  mutant "sem a guarda do despacho" '  if [ "$_PNF_HOST_STATE" != up ]; then' '  if false; then'
  # "não sei" passa a valer como de pé
  mutant "não sei vira nó" '  if [ "$_PNF_HOST_STATE" != up ]; then' '  if [ "$_PNF_HOST_STATE" = down ]; then'
  # a janela deixa de ter teto de 30 s
  mutant "janela de 300 s" '{ [ "${#_hs_ttl}" -le 2 ] && [ "$_hs_ttl" -le 30 ]; } || _hs_ttl=30' ': ; _hs_ttl=300'
  # a geração do fato deixa de ser conferida
  mutant "geração ignorada (resposta)" 'and $cj.gen == $gen and' 'and'
  mutant "geração ignorada (fora)" 'and $dj.gen == $gen and' 'and'
  # carimbo do futuro aceito
  mutant "carimbo do futuro aceito (resposta)" 'and ($n - $cj.ts) >= 0 then $cj' 'then $cj'
  mutant "carimbo do futuro aceito (fora)" 'and ($n - $dj.ts) >= 0 then $dj' 'then $dj'
  # resposta incompleta aceita
  mutant "resposta sem live aceita" 'and ($cj.live | type) == "array" and' 'and'
  # o "fora" não ganha da resposta
  mutant "fora não ganha" 'if $down != null and ($n - $down.ts) < $ttl then "down|' 'if false then "down|'
  # o "fora" sem forma conta
  mutant "fora sem msg aceito" 'and ($dj.msg | type) == "string" and ($dj.msg | length) > 0' ''
  # o nome do host sem validação
  mutant "nome do host sem validação" "    ''|.|..|*[!A-Za-z0-9._-]*) _PNF_HOST_WHY=" "    ZZZ_NUNCA) _PNF_HOST_WHY="
  # o 16 passa a valer pelo fato do Hetzner
  mutant "16 lido pelo host do Hetzner" '  [ "${_PNF_HOST:-}" != mini16 ] || _nd_host="${PILOT_NODE_HOST_MINI16:-mini16}"' '  :'
  # geração ilegível lida como vazia
  mutant "lr/gen ilegível vira geração vazia" '_hs_gen=$(cat "$_hs_dir/gen" 2>/dev/null) || { _PNF_HOST_WHY="não consegui ler a geração do cache ($_hs_dir/gen)"; return 0; }' '_hs_gen=$(cat "$_hs_dir/gen" 2>/dev/null) || _hs_gen=""'
  # o fato "fora" que EXISTE e não se lê (ga-kruo90e): lido como "sem fora" · guarda que não vê o link quebrado, só vê o link, ou fica sempre aberta · qualquer link tratado como não sei · a leitura que aborta ou cala o porquê · o mesmo guard no lr/gen
  mutant "down.json ilegível vira sem fora" '_hs_d=$(cat "$_hs_dir/down.json" 2>/dev/null) || { _PNF_HOST_WHY="não consegui ler o fato de host fora ($_hs_dir/down.json)"; return 0; }' '_hs_d=$(cat "$_hs_dir/down.json" 2>/dev/null) || _hs_d=""'
  mutant "down.json link quebrado não existe" 'if [ -e "$_hs_dir/down.json" ] || [ -L "$_hs_dir/down.json" ]; then' 'if [ -e "$_hs_dir/down.json" ]; then'
  mutant "down.json guarda só de link" 'if [ -e "$_hs_dir/down.json" ] || [ -L "$_hs_dir/down.json" ]; then' 'if [ -L "$_hs_dir/down.json" ]; then'
  mutant "down.json guarda sempre aberta" 'if [ -e "$_hs_dir/down.json" ] || [ -L "$_hs_dir/down.json" ]; then' 'if true; then'
  mutant "down.json qualquer link vira não sei" '_hs_d=$(cat "$_hs_dir/down.json" 2>/dev/null) ||' '[ ! -L "$_hs_dir/down.json" ] || return 0; _hs_d=$(cat "$_hs_dir/down.json" 2>/dev/null) ||'
  mutant "down.json ilegível aborta" '($_hs_dir/down.json)"; return 0; }' '($_hs_dir/down.json)"; return 1; }'
  mutant "down.json ilegível sem porquê" '_PNF_HOST_WHY="não consegui ler o fato de host fora ($_hs_dir/down.json)"' '_PNF_HOST_WHY=""'
  mutant "lr/gen link quebrado não existe" 'if [ -e "$_hs_dir/gen" ] || [ -L "$_hs_dir/gen" ]; then' 'if [ -e "$_hs_dir/gen" ]; then'
fi
echo "── $PASS ok, $FAIL falhas"
[ -z "${NS_MUTANT:-}" ] || echo "RESULT $FAIL/$((PASS+FAIL))"
[ "$FAIL" = 0 ]
