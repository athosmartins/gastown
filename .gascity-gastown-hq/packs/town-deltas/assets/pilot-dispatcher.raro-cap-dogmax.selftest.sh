#!/usr/bin/env bash
# pilot-dispatcher.raro-cap-dogmax.selftest.sh — ga-dnap4dj.1: de onde vem a vaga do pool gastown.dog para o teto de conserto raro.
#
# O dog não tem agents/gastown.dog/agent.toml: o teto REAL dele mora no bloco [[patches.agent]] name = "gastown.dog" do city.toml, que o eval-window-concurrency-guard reescreve no lugar a cada
# janela. Sem ler isso o teto de raro do dog seria "ilegível" para sempre e toda raro do HQ ficaria na fila (a regra segura o que não consegue medir). Este arquivo prova a leitura e a ordem
# de preferência (PILOT_DOG_POOL_MAX > city.toml > teto do motor).
#
# Contents
#   O que prova · Como roda · Controle negativo
#
# O QUE PROVA: um valor → ele; o mesmo valor em dois blocos → ele; DOIS valores diferentes em blocos distintos → nada (não dá para dizer qual vale: "não sei", nunca o primeiro); só o bloco do
#   gastown.dog conta (o max de outro agente não); chave antes do name vale; comentário no fim da linha; sem city.toml / sem a chave → nada; a ordem de preferência em _pilot_raro_pool_max.
#   O rc 1 do leitor nos casos «não sei» (ambíguo, ilegível, valor que não é número) e o que o teto faz com ele: pilot-dispatcher.raro-cap-absent-vs-unread.selftest.sh (ga-0nwdkb9).
# COMO RODA: as duas funções saem VERBATIM do dispatcher (awk) e rodam num shell filho com PATH enxuto. Contra um dispatcher sem elas o arquivo se recusa a começar (exit 2).
# CONTROLE NEGATIVO: o leitor sem o filtro de nome do agente tem que reprovar (RCAPD_NO_MUTANTS=1 pula).
set -uo pipefail
SELF_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
DISPATCHER="${PILOT_DISPATCHER_PATH:-$SELF_DIR/pilot-dispatcher.sh}"
PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); [ -n "${RCAPD_MUTANT:-}" ] || echo "  ✓ $*"; }
bad() { FAIL=$((FAIL+1)); echo "  ✗ $*"; [ -z "${RCAPD_MUTANT:-}" ] || { echo "RESULT $FAIL/$((PASS+FAIL))"; exit 1; }; }
[ -f "$DISPATCHER" ] || { echo "FATAL: dispatcher not found at $DISPATCHER" >&2; exit 2; }
. "$SELF_DIR/selftest-sandbox-path.lib.sh" || { echo "FATAL: cannot source $SELF_DIR/selftest-sandbox-path.lib.sh" >&2; exit 2; }
fn_src() { awk -v n="$1" '$0 ~ "^"n"\\(\\) *\\{"{f=1} f{print} f&&/^}$/{exit}' "$DISPATCHER"; }
FUNC_READER="$(fn_src _pilot_raro_dog_max_from_city)"; FUNC_PMAX="$(fn_src _pilot_raro_pool_max)"
{ [ -n "$FUNC_READER" ] && [ -n "$FUNC_PMAX" ]; } || { echo "FATAL: _pilot_raro_dog_max_from_city / _pilot_raro_pool_max not found in $DISPATCHER (ga-dnap4dj.1 not applied)" >&2; exit 2; }

WORK="$(mktemp -d "${TMPDIR:-/tmp}/pilot-raro-dogmax.XXXXXX")"
trap 'chmod -R u+rwX "$WORK" 2>/dev/null; rm -rf "$WORK"' EXIT
mkdir -p "$WORK/bin" "$WORK/city"
sandbox_path_init "$WORK" awk jq cat || exit 2

# run_dm '<código>' — roda o código num filho com GC_CITY=$WORK/city e as funções do dispatcher
run_dm() {
  (
    set -uo pipefail
    PATH="$SANDBOX_PATH"; GC_CITY="$WORK/city"
    unset PILOT_DOG_POOL_MAX
    [ "${DM_KNOB+x}" = x ] && PILOT_DOG_POOL_MAX="$DM_KNOB"
    eval "$FUNC_READER"; eval "$FUNC_PMAX"
    [ "${DM_ENGINE+x}" = x ] && pool_ceiling_engine_cap() { printf '%s' "$DM_ENGINE"; }
    eval "$1"
  ) 2>&1 | tail -1
}
toml() { cat > "$WORK/city/city.toml"; }

echo "── leitura do city.toml"
toml <<'EOF'
[[patches.agent]]
dir = ""
name = "gastown.dog"
max_active_sessions = 3
EOF
r=$(run_dm 'echo "[$(_pilot_raro_dog_max_from_city)]"'); [ "$r" = "[3]" ] && ok "um bloco do dog com max 3 → 3" || bad "um bloco: $r"
toml <<'EOF'
[[patches.agent]]
dir = ""
name = "gastown.dog"
provider = "claude-headless"

[[patches.agent]]
dir = ""
name = "gastown.dog"
max_active_sessions = 3   # janela normal

[[patches.agent]]
name = "gastown.dog"
max_active_sessions = 3
EOF
r=$(run_dm 'echo "[$(_pilot_raro_dog_max_from_city)]"'); [ "$r" = "[3]" ] && ok "blocos sem a chave são ignorados; o mesmo valor em dois blocos → 3; comentário no fim da linha não atrapalha" || bad "vários blocos iguais: $r"
toml <<'EOF'
[[patches.agent]]
name = "gastown.dog"
max_active_sessions = 3

[[patches.agent]]
name = "gastown.dog"
max_active_sessions = 6
EOF
r=$(run_dm 'echo "[$(_pilot_raro_dog_max_from_city)]"'); [ "$r" = "[]" ] && ok "dois valores DIFERENTES em blocos do dog → nada (não sei, nunca o primeiro nem o maior)" || bad "valores divergentes: $r"
toml <<'EOF'
[[patches.agent]]
name = "wa-worker"
max_active_sessions = 8

[[patches.agent]]
name = "gastown.dog"
provider = "claude-headless"
EOF
r=$(run_dm 'echo "[$(_pilot_raro_dog_max_from_city)]"'); [ "$r" = "[]" ] && ok "o max de OUTRO agente não vale para o dog; bloco do dog sem a chave → nada" || bad "max de outro agente: $r"
toml <<'EOF'
[[patches.agent]]
max_active_sessions = 3
name = "gastown.dog"
EOF
r=$(run_dm 'echo "[$(_pilot_raro_dog_max_from_city)]"'); [ "$r" = "[3]" ] && ok "a chave antes do name, no mesmo bloco, também vale" || bad "chave antes do name: $r"
toml <<'EOF'
[agent]
name = "gastown.dog"
max_active_sessions = 4
EOF
r=$(run_dm 'echo "[$(_pilot_raro_dog_max_from_city)]"'); [ "$r" = "[]" ] && ok "tabela que não é [[patches.agent]] não conta" || bad "outra tabela: $r"
rm -f "$WORK/city/city.toml"
r=$(run_dm 'echo "[$(_pilot_raro_dog_max_from_city)]"'); [ "$r" = "[]" ] && ok "sem city.toml → nada (rc 0)" || bad "sem arquivo: $r"

echo "── _pilot_raro_pool_max gastown.dog: PILOT_DOG_POOL_MAX > city.toml > teto do motor"
toml <<'EOF'
[[patches.agent]]
name = "gastown.dog"
max_active_sessions = 3
EOF
r=$(DM_KNOB=5 DM_ENGINE=2 run_dm 'echo "[$(_pilot_raro_pool_max gastown.dog)]"'); [ "$r" = "[5]" ] && ok "o botão PILOT_DOG_POOL_MAX vence" || bad "botão: $r"
r=$(DM_ENGINE=2 run_dm 'echo "[$(_pilot_raro_pool_max gastown.dog)]"'); [ "$r" = "[3]" ] && ok "sem botão: o city.toml vence o teto do motor" || bad "city.toml: $r"
rm -f "$WORK/city/city.toml"
r=$(DM_ENGINE=2 run_dm 'echo "[$(_pilot_raro_pool_max gastown.dog)]"'); [ "$r" = "[2]" ] && ok "sem botão e sem city.toml: o teto do motor" || bad "motor: $r"
r=$(run_dm 'echo "[$(_pilot_raro_pool_max gastown.dog)]"'); [ "$r" = "[]" ] && ok "nenhum dos três → nada (a regra de raro lê isso como 'não sei' e segura)" || bad "nenhuma fonte: $r"

if [ -z "${RCAPD_MUTANT:-}" ] && [ -z "${RCAPD_NO_MUTANTS:-}" ] && [ "$FAIL" = 0 ]; then
  echo "── controle negativo"
  copy="$WORK/mut-dogname.sh"
  python3 -I - "$DISPATCHER" "$copy" <<'PY' || { echo "FATAL: mutante: trecho não encontrado exatamente 1 vez" >&2; exit 2; }
import sys
src, dst = sys.argv[1:3]
a = 'inb && /^name[ \\t]*=[ \\t]*"gastown\\.dog"[ \\t]*(#.*)?$/ { isdog = 1; next }'
s = open(src, encoding='utf-8').read()
if s.count(a) != 1:
    sys.exit(1)
open(dst, 'w', encoding='utf-8').write(s.replace(a, 'inb { isdog = 1 }'))
PY
  if RCAPD_MUTANT=1 PILOT_DISPATCHER_PATH="$copy" bash "$0" >/dev/null 2>&1; then bad "mutante 'sem filtro de nome' NÃO foi pego"; else ok "mutante 'sem filtro de nome do agente' reprovado, como deve"; fi
fi
echo
echo "RESULT $FAIL/$((PASS+FAIL)) falhas"
[ "$FAIL" = 0 ] || { echo "FALHOU"; exit 1; }
echo "OK"
