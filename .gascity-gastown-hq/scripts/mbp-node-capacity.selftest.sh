#!/usr/bin/env bash
# mbp-node-capacity.selftest.sh — hermético: o `gc-session-ssh gate mbp` e o `gc-session-ssh list-running` (as sessões que existem no MBP, uma por linha) são stubs (arquivos com a saída e o rc); o oráculo é o REAL, numa cópia
# ao lado de um gc-session-ssh de mentira (o teste nunca fala com o MBP de verdade). (ga-w7qwl1.2.1; a contagem pelo host, ga-kx08xop)
#
# Contents
#   Casos · Controle negativo · Como rodar
#
# CASOS: gate libera (vaga = min(cap, slot_cap, teto da memória) − sessões do MBP vivas; teto da memória = 4 com leitura positiva de memória livre >= 35%, 2 sem ela, ga-ixr6fh4) · gate RECUSA (o motivo passa adiante; a lista nem é esperada;
#   o Athos de volta = nenhuma sessão nova, com qualquer memória) · gate ilegível/incoerente/sem teto/de outro host/prazo NUNCA vira node ·
#   toda sessão que o host lista ocupa vaga, de qualquer papel (worker, revisor de gate, dog); host sem sessão = 0 vivas · lista que falha, pendura ou vem ilegível = unknown · o comando PADRÃO da lista é o
#   `GC_SSH_HOST=mbp GC_SSH_LIST_STRICT=1 gc-session-ssh list-running ""` e nunca a lista global do engine (a que levou 47 s no Dolt lento); o modo estrito faz o MBP que não respondeu e não tem sessão registrada dar unknown, não 0 vivas (ga-62olujp) ·
#   config de teste ilegível = unknown · prazo mata o GRUPO · saída é UM objeto JSON.
#   Os testes que REPRODUZEM os bugs moram, travados, em mbp-node-capacity.hostlist.selftest.sh (ga-kx08xop: a lista global pendurada com o host respondendo) e em mbp-node-capacity.host-fora.selftest.sh (ga-62olujp: o host que não respondeu lido como 0 vivas, de ponta a ponta com o provider REAL).
# CONTROLE NEGATIVO: cada mutante troca UMA linha do oráculo numa cópia e o caso designado tem de reprovar; mutante que sobrevive reprova esta bateria.
# COMO RODAR: bash scripts/mbp-node-capacity.selftest.sh   (macOS /bin/bash 3.2 e Linux; precisa de jq e python3)
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"
T=$(mktemp -d "${TMPDIR:-/tmp}/mbp-node-cap.XXXXXX")
REAL="$T/mbp-node-capacity.py"   # cópia: o oráculo acha o gc-session-ssh pelo próprio diretório, e aqui ele é o de mentira (abaixo), nunca o que fala com o MBP
cp "$HERE/mbp-node-capacity.py" "$REAL"
trap 'pkill -f "sleep 37.31" 2>/dev/null; find "$T" -mindepth 1 -delete 2>/dev/null; rmdir "$T" 2>/dev/null' EXIT
fails=0; n=0
ok()  { n=$((n+1)); echo "ok   $1"; }
bad() { n=$((n+1)); echo "FAIL $1"; fails=$((fails+1)); }
command -v jq >/dev/null 2>&1 || { echo "jq ausente"; exit 2; }

GATEOUT="$T/gate.out"; GATERC="$T/gate.rc"; SESSOUT="$T/sess.out"; SESSRC="$T/sess.rc"
cat > "$T/gate.sh" <<'SHEOF'
#!/bin/sh
cat "$STUB_GATEOUT"; exit "$(cat "$STUB_GATERC")"
SHEOF
cat > "$T/sess.sh" <<'SHEOF'
#!/bin/sh
cat "$STUB_SESSOUT"; exit "$(cat "$STUB_SESSRC")"
SHEOF
cat > "$T/gc-session-ssh" <<'SHEOF'
#!/bin/sh
# o provider de mentira que o oráculo acha pelo diretório (só `list-running ""` com GC_SSH_HOST=mbp responde; qualquer outra chamada é recusada com rc 64)
[ "${GC_SSH_HOST:-}" = mbp ] && [ "$#" = 2 ] && [ "$1" = list-running ] && [ -z "$2" ] || { echo "uso errado: GC_SSH_HOST=${GC_SSH_HOST:-} args=$*" >&2; exit 64; }
# MBP «fora do ar e sem sessão registrada» (o arquivo $STUB_HOSTFORA existe): o provider de verdade cala com rc 0 (o contrato do engine) e, com GC_SSH_LIST_STRICT ligado, sai rc 1 (ga-62olujp)
if [ -e "$STUB_HOSTFORA" ]; then
  case "${GC_SSH_LIST_STRICT:-}" in ""|0) exit 0 ;; *) echo "gc-session-ssh list-running: (modo estrito) host que dorme, nada registrado: host mbp não respondeu" >&2; exit 1 ;; esac
fi
cat "$STUB_SESSOUT"; exit "$(cat "$STUB_SESSRC")"
SHEOF
cat > "$T/hang.sh" <<'SHEOF'
#!/bin/sh
sleep 37.31 &
wait
SHEOF
chmod +x "$T/gate.sh" "$T/sess.sh" "$T/hang.sh" "$T/gc-session-ssh"
HOSTFORA="$T/hostfora"   # existe = o MBP está fora do ar e sem sessão registrada (o provider de mentira calado sem o modo estrito)
export STUB_GATEOUT="$GATEOUT" STUB_GATERC="$GATERC" STUB_SESSOUT="$SESSOUT" STUB_SESSRC="$SESSRC" STUB_HOSTFORA="$HOSTFORA"

GATE_OK='{"cap":2,"host":"mbp","ok":true,"reason":"Athos fora e MBP saudável","slot_cap":3}'
SESS_NONE=''   # host sem sessão nossa: rc 0 e nada impresso
gate() { printf '%s' "$1" > "$GATEOUT"; printf '%s' "${2:-0}" > "$GATERC"; }
sess() { printf '%s' "$1" > "$SESSOUT"; printf '%s' "${2:-0}" > "$SESSRC"; }
sessn() { # sessn <n>: o host lista n sessões (nomes de papéis diferentes, um por linha: todas ocupam)
  local i=1 names="" roles="wa-worker-remote-mbp gate-reviewer-remote-mbp dog-remote-mbp"; local r; while [ "$i" -le "$1" ]; do r=$(printf '%s' "$roles" | cut -d' ' -f$(( (i-1) % 3 + 1 ))); names="$names$r-ga$i"$'\n'; i=$((i+1)); done
  sess "$names"
}
reset() { rm -f "$HOSTFORA"; gate "$GATE_OK" 0; sess "$SESS_NONE" 0; unset MBP_NODE_GATE_CMD MBP_NODE_HOST_SESSIONS_CMD MBP_NODE_GATE_TIMEOUT_S MBP_NODE_HOST_SESSIONS_TIMEOUT_S MBP_NODE_SESSIONS_CMD MBP_NODE_SESSIONS_TIMEOUT_S; export MBP_NODE_GATE_CMD="[\"$T/gate.sh\"]" MBP_NODE_HOST_SESSIONS_CMD="[\"$T/sess.sh\"]"; }
OUT=""; RC=0; STDERR_F="$T/stderr"
run_oracle() { OUT=$(python3 -I "$1" "${@:2}" 2>"$STDERR_F"); RC=$?; }
jget() { printf '%s' "$OUT" | jq -r ".$1 // \"\"" 2>/dev/null; }
# expect <rótulo> <rc> <verdict> [reason] [free]
expect() {
  local why=""
  [ "$RC" = "$2" ] || why="rc=$RC (esperado $2)"
  [ "$(jget verdict)" = "$3" ] || why="$why verdict=$(jget verdict) (esperado $3)"
  [ -z "${4:-}" ] || [ "$(jget reason)" = "$4" ] || why="$why reason=$(jget reason) (esperado $4)"
  [ -z "${5:-}" ] || [ "$(jget free)" = "$5" ] || why="$why free=$(jget free) (esperado $5)"
  if [ -n "$why" ]; then bad "$1 ::$why :: $(printf '%s' "$OUT" | cut -c1-240)"; else ok "$1"; fi
}
verd() { run_oracle "$REAL" --json verdict; }

# ---- o gate libera: vagas = menor entre cap e slot_cap, menos as sessões do MBP vivas
reset; verd; expect "gate libera, sem sessões: node, free 2 (cap 2, slot_cap 3)" 0 node ok 2
[ "$(jget effective)" = 2 ] && [ "$(jget host_cap)" = 2 ] && [ "$(jget slot_cap)" = 3 ] && [ "$(jget live)" = 0 ] && ok "o JSON diz cap, slot_cap, efetivo e vivas" || bad "campos do JSON: $OUT"
reset; gate '{"cap":2,"host":"mbp","ok":true,"reason":"x","slot_cap":1}'; verd; expect "slot_cap 1 (RAM) < cap 2: free 1" 0 node ok 1
reset; gate '{"cap":1,"host":"mbp","ok":true,"reason":"x","slot_cap":3}'; verd; expect "cap 1 < slot_cap 3: free 1" 0 node ok 1
reset; sessn 1; verd
expect "1 sessão do MBP viva: free 1" 0 node ok 1
reset; sessn 2; verd
expect "2 sessões do MBP vivas (teto 2): local sem_vaga, free 0" 1 local sem_vaga 0
reset; sessn 3; verd
expect "3 sessões vivas (acima do teto): local sem_vaga, free 0 (nunca negativo)" 1 local sem_vaga 0

# ---- o teto DINÂMICO (ga-ixr6fh4): leitura POSITIVA de memória livre >= 35% (memory_pressure, que o gate repassa) -> teto 4; menos, ausente ou ilegível -> 2, o teto de antes. O cap do host e o slot_cap só baixam.
gate_mem() { # gate_mem <cap> <slot_cap> <mem_free_pct em JSON: 52, null, "abc" (com aspas), true...>: o gate libera com esse campo
  gate "{\"cap\":$1,\"host\":\"mbp\",\"ok\":true,\"reason\":\"Athos fora e MBP saudável\",\"slot_cap\":$2,\"mem_free_pct\":$3}"
}
eff() { # eff <rótulo> <effective esperado> <mem_cap esperado> <mem_free_pct esperado no JSON de saída; vazio = nulo>
  local why=""
  [ "$(jget effective)" = "$2" ] || why="effective=$(jget effective) (esperado $2)"
  [ "$(jget mem_cap)" = "$3" ] || why="$why mem_cap=$(jget mem_cap) (esperado $3)"
  [ "$(jget mem_free_pct)" = "$4" ] || why="$why mem_free_pct='$(jget mem_free_pct)' (esperado '$4')"
  if [ -n "$why" ]; then bad "$1 ::$why :: $(printf '%s' "$OUT" | cut -c1-260)"; else ok "$1"; fi
}
reset; gate_mem 4 8 52; verd; expect "Athos fora, 52% de memória livre, cap 4, slot_cap 8, nenhuma sessão: node, free 4" 0 node ok 4
eff "  teto 4 pela memória (mem_cap 4) e o JSON diz o que leu (mem_free_pct 52)" 4 4 52
for pair in 35:4 36:4 52:4 100:4 34:2 20:2 0:2; do
  p="${pair%%:*}"; want="${pair##*:}"
  reset; gate_mem 4 8 "$p"; verd; expect "memória $p% livre (cap 4, slot_cap 8): teto $want" 0 node ok "$want"
  eff "  mem_cap $want e mem_free_pct $p no JSON" "$want" "$want" "$p"
  [ "$(jget mem_state)" = ok ] && ok "  mem_state ok (leitura positiva)" || bad "  mem_state=$(jget mem_state) (esperado ok)"
done
# TRÊS estados: tem (número 0..100) / não tem (campo ausente ou nulo) / não consegui saber (texto, booleano, decimal, fora da faixa, lista, objeto): os dois últimos NUNCA liberam o 4
for v in null '"52"' '"abc"' '""' true false -1 101 1000 52.5 '[]' '{}'; do
  reset; gate_mem 4 8 "$v"; verd; expect "mem_free_pct=$v (ausente ou ilegível): teto 2 (o de antes), nunca o 4" 0 node ok 2
  eff "  mem_cap 2 e o JSON não repete o valor que não se leu (mem_free_pct nulo)" 2 2 ""
  want_state=ilegivel; [ "$v" = null ] && want_state=ausente
  [ "$(jget mem_state)" = "$want_state" ] && ok "  mem_state $want_state (a mesma decisão, o motivo fica no JSON)" || bad "  mem_state=$(jget mem_state) (esperado $want_state)"
done
reset; gate '{"cap":4,"host":"mbp","ok":true,"reason":"x","slot_cap":8}'; verd; expect "gate sem a chave mem_free_pct (provider antigo): teto 2, nunca o 4" 0 node ok 2
[ "$(jget mem_state)" = ausente ] && ok "  mem_state ausente" || bad "  mem_state=$(jget mem_state) (esperado ausente)"
reset; gate_mem 4 8 52; sessn 3; verd; expect "3 vivas com teto 4: ainda cabe a 4ª (free 1)" 0 node ok 1
reset; gate_mem 4 8 52; sessn 4; verd; expect "4 vivas (teto 4): local sem_vaga, free 0" 1 local sem_vaga 0
reset; gate_mem 4 8 52; sessn 5; verd; expect "5 vivas (acima do teto): local sem_vaga, free 0 (nunca negativo)" 1 local sem_vaga 0
# a memória cai com sessões vivas: o oráculo só decide a PRÓXIMA (as vivas seguem); sem leitura positiva volta o teto de antes
reset; gate_mem 4 8 30; sessn 1; verd; expect "memória 30% com 1 viva: node, free 1 (teto de antes, 2)" 0 node ok 1
reset; gate_mem 4 8 30; sessn 2; verd; expect "memória caiu a 30% com 2 vivas: local sem_vaga (o 3º não abre)" 1 local sem_vaga 0
reset; gate_mem 4 8 30; sessn 3; verd; expect "memória 30% com 3 vivas (acima do teto 2): local sem_vaga, free 0" 1 local sem_vaga 0
reset; gate_mem 4 8 35; sessn 3; verd; expect "memória volta a 35% com 3 vivas: node, free 1 (a 4ª)" 0 node ok 1
# o cap do host (a config do provider) e o slot_cap (RAM do mbp-run.sh) só BAIXAM; o teto do agente (4) nunca é passado
reset; gate_mem 2 8 52; verd; expect "cap 2 (config antiga do host) com memória 52%: o cap baixa -> free 2" 0 node ok 2
eff "  effective 2, mem_cap 4" 2 4 52
reset; gate_mem 3 8 52; verd; expect "cap 3 -> free 3" 0 node ok 3
reset; gate_mem 4 3 52; verd; expect "slot_cap 3 (RAM) < 4 -> free 3" 0 node ok 3
reset; gate_mem 4 1 52; verd; expect "slot_cap 1 -> free 1" 0 node ok 1
reset; gate_mem 8 8 52; verd; expect "cap 8 e slot_cap 8: o teto do agente (4) segura -> free 4, nunca mais" 0 node ok 4
eff "  effective 4 (não 8)" 4 4 52
reset; gate_mem 8 8 90; sessn 4; verd; expect "cap 8, slot_cap 8, 90% livre e 4 vivas: local sem_vaga" 1 local sem_vaga 0
# o Athos usando: o gate recusa e a memória NÃO muda isso (a regra de presença é só dele); a queda de 4 para nenhuma sessão nova é a recusa
reset; gate '{"cap":4,"host":"mbp","ok":false,"reason":"Athos está no MBP (presença=uso, motivo=input_recente)","slot_cap":null,"mem_free_pct":90}' 1; verd
expect "Athos usando, 90% de memória livre: local gate (nenhuma sessão nova)" 1 local gate
[ -z "$(jget free)" ] && ok "  e o JSON não diz que há vaga (free nulo)" || bad "  free=$(jget free)"
reset; gate_mem 4 8 90; sessn 1; verd; expect "Athos fora, 90% livre, 1 viva: free 3" 0 node ok 3
gate '{"cap":4,"host":"mbp","ok":false,"reason":"Athos está no MBP (presença=uso, motivo=input_recente)","slot_cap":null,"mem_free_pct":90}' 1; verd
expect "o Athos volta (a mesma memória, a mesma viva): local gate, sem vaga nenhuma" 1 local gate

# ---- o gate RECUSA: o motivo do provider passa adiante, e a lista de sessões nem é esperada
for why in "Athos está no MBP (presença=uso, motivo=input_recente)" "pausa do Athos ativa" "MBP sem saúde ou fora do ar (rc 98)" "bandeira mbp-offload desligada" "MBP desligado ou pausado (bandeira ou pausa do Athos)"; do
  reset; gate "{\"cap\":2,\"host\":\"mbp\",\"ok\":false,\"reason\":\"$why\",\"slot_cap\":null}" 1; verd
  expect "gate recusa ($why) -> local" 1 local gate
  [ "$(jget detail)" = "$why" ] && ok "  o motivo do provider chega no detail" || bad "  detail=$(jget detail)"
done
reset; gate '{"cap":2,"host":"mbp","ok":false,"reason":"","slot_cap":null}' 1; verd; expect "gate recusa sem motivo -> local (diz que não disse)" 1 local gate
reset; gate '{"cap":2,"host":"mbp","ok":false,"reason":"Athos no MBP","slot_cap":null}' 1; sess 'erro: host fora do ar' 1; verd; expect "gate recusa + lista de sessões que falha -> local (a lista nem importa)" 1 local gate
reset; gate '{"cap":2,"host":"mbp","ok":false,"reason":"Athos no MBP","slot_cap":null}' 1; export MBP_NODE_HOST_SESSIONS_CMD="[\"$T/hang.sh\"]" MBP_NODE_HOST_SESSIONS_TIMEOUT_S=20
t0=$SECONDS; verd; dt=$((SECONDS-t0)); expect "gate recusa + lista de sessões PENDURADA -> local" 1 local gate
[ "$dt" -lt 10 ] && ok "  e não esperou a lista pendurada (${dt}s)" || bad "  esperou a lista pendurada (${dt}s)"
pkill -f "sleep 37.31" 2>/dev/null

# ---- gate que não dá para ler NUNCA vira node
reset; gate 'gc-session-ssh gate: host mbp não está em .gc/session-ssh.json' 1; verd; expect "gate sem JSON (host fora da config) -> unknown" 2 unknown gate_ilegivel
reset; gate '' 0; verd; expect "gate com saída vazia e rc 0 -> unknown" 2 unknown gate_ilegivel
reset; gate '[]' 0; verd; expect "gate devolve um array, não objeto -> unknown" 2 unknown gate_ilegivel
reset; gate "$GATE_OK" 1; verd; expect "rc 1 com ok true (discordam) -> unknown" 2 unknown gate_incoerente
reset; gate '{"cap":2,"host":"mbp","ok":false,"reason":"x","slot_cap":null}' 0; verd; expect "rc 0 com ok false (discordam) -> unknown" 2 unknown gate_incoerente
reset; gate '{"cap":2,"host":"mbp","ok":null,"reason":"dry-run: não consultei a presença","slot_cap":null}' 2; verd; expect "rc 2 (dry-run, não consultou) -> unknown" 2 unknown gate_incoerente
reset; gate "$GATE_OK" 3; verd; expect "rc fora de 0/1/2 -> unknown" 2 unknown gate_incoerente
reset; gate '{"cap":2,"host":"mbp","ok":"true","reason":"x","slot_cap":3}' 0; verd; expect "ok como texto \"true\" -> unknown" 2 unknown gate_incoerente
reset; gate '{"cap":2,"host":"mbp","ok":true,"reason":"x","slot_cap":null}' 0; verd; expect "ok com slot_cap nulo (host sem presence_gate) -> unknown, não livre" 2 unknown gate_sem_teto
reset; gate '{"cap":2,"host":"mbp","ok":true,"reason":"x"}' 0; verd; expect "ok sem a chave slot_cap -> unknown" 2 unknown gate_sem_teto
reset; gate '{"cap":2,"host":"mbp","ok":true,"reason":"x","slot_cap":0}' 0; verd; expect "slot_cap 0 -> unknown" 2 unknown gate_sem_teto
reset; gate '{"cap":2,"host":"mbp","ok":true,"reason":"x","slot_cap":"3"}' 0; verd; expect "slot_cap como texto -> unknown" 2 unknown gate_sem_teto
reset; gate '{"cap":2,"host":"mbp","ok":true,"reason":"x","slot_cap":true}' 0; verd; expect "slot_cap booleano true -> unknown (true não é 1 vaga)" 2 unknown gate_sem_teto
reset; gate '{"host":"mbp","ok":true,"reason":"x","slot_cap":3}' 0; verd; expect "sem a chave cap -> unknown" 2 unknown gate_sem_teto
reset; gate '{"cap":2,"host":"hetzner","ok":true,"reason":"x","slot_cap":3}' 0; verd; expect "veredito de OUTRO host (hetzner) -> unknown" 2 unknown gate_outro_host
reset; export MBP_NODE_GATE_CMD="[\"$T/nao-existe.sh\"]"; verd; expect "gate que não roda (arquivo ausente) -> unknown" 2 unknown gate_nao_roda
# prazo: o gate pendura, o oráculo diz unknown no prazo e MATA o grupo (o sleep filho não fica órfão)
reset; export MBP_NODE_GATE_CMD="[\"$T/hang.sh\"]" MBP_NODE_GATE_TIMEOUT_S=1
t0=$SECONDS; verd; dt=$((SECONDS-t0)); expect "gate pendurado -> unknown gate_prazo" 2 unknown gate_prazo
[ "$dt" -lt 12 ] && ok "  no prazo (${dt}s)" || bad "  demorou ${dt}s com prazo de 1s"
sleep 1; if pgrep -f "sleep 37.31" >/dev/null 2>&1; then bad "  o processo filho do gate pendurado ficou órfão"; pkill -f "sleep 37.31"; else ok "  o grupo de processos foi morto (sem filho órfão)"; fi

# ---- as sessões: o que o host lista é o que ocupa (a lista vem do próprio MBP, por GC_SSH_HOST=mbp: nada de outro host entra)
reset; gate '{"cap":1,"host":"mbp","ok":true,"reason":"x","slot_cap":3}'; sess $'wa-worker-remote-mbp-gaxyz\n'; verd
expect "1 sessão do worker no host (cap 1): local sem_vaga" 1 local sem_vaga 0
for nm in gate-reviewer-remote-mbp-adhoc-abc123 dog-remote-mbp-1 wa-worker-remote-mbp-2 qualquer-nome-no-host; do
  reset; gate '{"cap":1,"host":"mbp","ok":true,"reason":"x","slot_cap":3}'; sess "$nm"$'\n'; verd
  expect "sessão '$nm' no host ocupa a vaga (qualquer papel: o MBP é um só)" 1 local sem_vaga 0
done
reset; gate '{"cap":1,"host":"mbp","ok":true,"reason":"x","slot_cap":3}'; sess 'wa-worker-remote-mbp-gaxyz'; verd
expect "nome sem quebra de linha no fim (uma só linha) também conta" 1 local sem_vaga 0
reset; gate_mem 4 8 52; sess $'\n  wa-worker-remote-mbp-1  \n\n\twa-worker-remote-mbp-2\n\n'; verd
expect "linhas em branco e espaços ao redor não são sessões: 2 vivas, free 2" 0 node ok 2
[ "$(jget live)" = 2 ] && [ "$(jget live_source)" = host ] && ok "  o JSON diz 2 vivas e que a fonte é o host" || bad "  live=$(jget live) live_source=$(jget live_source)"
reset; gate_mem 4 8 52; sess "" 0; verd; expect "host sem sessão (rc 0, nada impresso): 0 vivas, node, free 4 (vazio NÃO é unknown)" 0 node ok 4

# ---- lista de sessões que não se lê = unknown (nunca '0 vivas')
reset; sess '' 1; verd; expect "list-running sai com rc 1 e nada impresso (host não respondeu) -> unknown, não '0 vivas'" 2 unknown sessoes_falhou
reset; sess $'wa-worker-remote-mbp-1\n' 1; verd; expect "list-running sai com rc 1 mesmo com nomes impressos -> unknown (lista parcial)" 2 unknown sessoes_falhou
reset; sess 'erro: host mbp não responde' 0; verd; expect "texto solto (não é nome de sessão) com rc 0 -> unknown ilegível" 2 unknown sessoes_ilegiveis
reset; sess $'wa-worker-remote-mbp-1\nsegunda linha com texto\n' 0; verd; expect "uma linha ilegível no meio dos nomes -> unknown (não conta só as boas)" 2 unknown sessoes_ilegiveis
reset; sess '{"sessions":[]}' 0; verd; expect "JSON do engine no lugar dos nomes (alguém religou a lista global) -> unknown ilegível, nunca '0 vivas'" 2 unknown sessoes_ilegiveis
reset; export MBP_NODE_HOST_SESSIONS_CMD="[\"$T/nao-existe.sh\"]"; verd; expect "provider que não roda -> unknown" 2 unknown sessoes_nao_roda
t0=$SECONDS; reset; export MBP_NODE_HOST_SESSIONS_CMD="[\"$T/hang.sh\"]" MBP_NODE_HOST_SESSIONS_TIMEOUT_S=1; verd; dt=$((SECONDS-t0)); expect "lista pendurada -> unknown sessoes_prazo" 2 unknown sessoes_prazo
[ "$dt" -lt 12 ] && ok "  no prazo do host (${dt}s), não nos 25 s do padrão" || bad "  demorou ${dt}s com prazo de 1s (MBP_NODE_HOST_SESSIONS_TIMEOUT_S ignorado?)"
sleep 1; pkill -f "sleep 37.31" 2>/dev/null
# a lista GLOBAL do engine não é lida: variáveis do código de antes não mandam em nada, e o gc nem é chamado (o gc de mentira no PATH registra a chamada)
mkdir -p "$T/bin"; printf '#!/bin/sh\necho chamado >> "%s/gc.called"\nsleep 37.31\n' "$T" > "$T/bin/gc"; chmod +x "$T/bin/gc"
reset; gate_mem 4 8 52; export MBP_NODE_SESSIONS_CMD="[\"$T/hang.sh\"]" MBP_NODE_SESSIONS_TIMEOUT_S=20; t0=$SECONDS; OUT=$(PATH="$T/bin:$PATH" python3 -I "$REAL" --json verdict 2>/dev/null); RC=$?; dt=$((SECONDS-t0))
expect "variáveis da lista GLOBAL (MBP_NODE_SESSIONS_*) não valem mais: node, free 4" 0 node ok 4
[ "$dt" -lt 15 ] && [ ! -e "$T/gc.called" ] && ok "  e o gc (a lista global do Dolt) nem foi chamado (${dt}s)" || bad "  gc chamado ou esperou a lista global (${dt}s, chamado=$([ -e "$T/gc.called" ] && echo sim || echo não))"
pkill -f "sleep 37.31" 2>/dev/null

# ---- o comando PADRÃO da lista (sem MBP_NODE_HOST_SESSIONS_CMD): `GC_SSH_HOST=mbp gc-session-ssh list-running ""`, achado pelo diretório do oráculo (aqui, o provider de mentira, que recusa qualquer outra forma com rc 64)
reset; unset MBP_NODE_HOST_SESSIONS_CMD; gate_mem 4 8 52; sessn 3; verd; expect "comando padrão da lista: o provider do diretório, list-running, host mbp -> 3 vivas, free 1" 0 node ok 1
[ "$(jget live)" = 3 ] && ok "  e as 3 vivas vêm do provider (o JSON diz live 3)" || bad "  live=$(jget live)"
# o modo ESTRITO (ga-62olujp): o comando padrão liga GC_SSH_LIST_STRICT=1, então o MBP que não respondeu e não tem sessão registrada NÃO é «0 vivas» (o provider de mentira cala como o de verdade sem o modo, e sai rc 1 com ele)
reset; unset MBP_NODE_HOST_SESSIONS_CMD; gate_mem 4 8 52; : > "$HOSTFORA"; verd; expect "comando padrão com o MBP fora do ar e sem sessão registrada: unknown sessoes_falhou, não '0 vivas'" 2 unknown sessoes_falhou
case "$(jget detail)" in *"modo estrito"*) ok "  e o motivo que o provider deu (modo estrito) chega no detail" ;; *) bad "  detail=$(jget detail)" ;; esac
[ -z "$(jget free)" ] && ok "  e o JSON não promete vaga (free nulo)" || bad "  free=$(jget free)"

# ---- config de teste ilegível = unknown (o padrão NÃO volta calado)
reset; export MBP_NODE_GATE_CMD='isto não é json'; verd; expect "MBP_NODE_GATE_CMD que não é JSON -> unknown config (não o gate real)" 2 unknown config
reset; export MBP_NODE_GATE_CMD='[]'; verd; expect "MBP_NODE_GATE_CMD lista vazia -> unknown config" 2 unknown config
reset; export MBP_NODE_HOST_SESSIONS_CMD='[1,2]'; verd; expect "MBP_NODE_HOST_SESSIONS_CMD com item que não é texto -> unknown config" 2 unknown config
reset; export MBP_NODE_HOST_SESSIONS_CMD='{"a":1}'; verd; expect "MBP_NODE_HOST_SESSIONS_CMD objeto, não lista -> unknown config" 2 unknown config
reset; export MBP_NODE_HOST_SESSIONS_CMD='não é json'; verd; expect "MBP_NODE_HOST_SESSIONS_CMD que não é JSON -> unknown config (não o provider real)" 2 unknown config
# prazos: valor ilegível volta ao padrão, e nunca passa de 40 s (o despachante dá 45)
for pair in "abc:25" "0:25" "99:25" "-1:25" "1.5:25" ":25" "7:7" "40:40" "41:25"; do
  v="${pair%%:*}"; want="${pair##*:}"
  got=$(MBP_NODE_GATE_TIMEOUT_S="$v" python3 -I - "$REAL" <<'EOF'
import importlib.util, sys
spec = importlib.util.spec_from_file_location("cap", sys.argv[1]); m = importlib.util.module_from_spec(spec); spec.loader.exec_module(m)
print(m.timeout_s("MBP_NODE_GATE_TIMEOUT_S", 25))
EOF
)
  [ "$got" = "$want" ] && ok "prazo '$v' -> $want s" || bad "prazo '$v' -> $got s (esperado $want)"
  got=$(MBP_NODE_HOST_SESSIONS_TIMEOUT_S="$v" python3 -I - "$REAL" <<'EOF'
import importlib.util, sys
spec = importlib.util.spec_from_file_location("cap", sys.argv[1]); m = importlib.util.module_from_spec(spec); spec.loader.exec_module(m)
print(m.timeout_s("MBP_NODE_HOST_SESSIONS_TIMEOUT_S", 25))
EOF
)
  [ "$got" = "$want" ] && ok "  o prazo da lista do host '$v' -> $want s" || bad "  prazo da lista do host '$v' -> $got s (esperado $want)"
done

# ---- a linha de comando e a saída
reset; verd; [ "$(printf '%s' "$OUT" | jq -s 'length' 2>/dev/null)" = 1 ] && printf '%s' "$OUT" | jq -e 'type == "object"' >/dev/null 2>&1 && ok "a saída é UM objeto JSON" || bad "saída: $OUT"
reset; run_oracle "$REAL" verdict --json; expect "verdict --json (a opção depois do comando) -> o mesmo" 0 node ok 2
reset; run_oracle "$REAL" verdict; case "$OUT" in "node ok: "*) ok "sem --json: uma linha de texto" ;; *) bad "sem --json: $OUT" ;; esac
run_oracle "$REAL" --json; [ "$RC" = 2 ] && ok "sem comando -> uso (2)" || bad "sem comando: rc=$RC"
run_oracle "$REAL" --json bogus; [ "$RC" = 2 ] && ok "comando desconhecido -> uso (2)" || bad "comando desconhecido: rc=$RC"
reset; run_oracle "$REAL" --json verdict </dev/null; expect "entrada fechada (</dev/null) como o despachante a chama" 0 node ok 2

# ---- controle negativo: cada mutante troca UMA linha do oráculo (numa cópia) e o caso designado tem de reprovar
MUT="$T/mbp-node-capacity.mut.py"
mk_mutant() { python3 -I - "$REAL" "$MUT" "$1" "$2" <<'EOF'
import sys
src = open(sys.argv[1], encoding="utf-8").read()
if sys.argv[3] not in src:
    sys.exit(1)
open(sys.argv[2], "w", encoding="utf-8").write(src.replace(sys.argv[3], sys.argv[4], 1))
EOF
}
v_default() { return 0; }
v_noorphan() { sleep 1; if pgrep -f "sleep 37.31" >/dev/null 2>&1; then pkill -f "sleep 37.31"; return 1; fi; return 0; }
v_fast() { [ "${DT:-99}" -lt 10 ]; }
mutant() { # mutant <nome> <trecho original> <trecho novo> <cenário> <rc esperado> <reason esperado> [verificação extra]
  local name="$1" vx="${7:-v_default}"
  mk_mutant "$2" "$3" || { bad "mutante $name: o trecho original não existe (o oráculo mudou? atualize o mutante)"; return; }
  $4; t0=$SECONDS; run_oracle "$REAL" --json verdict; DT=$((SECONDS-t0))
  if [ "$RC" != "$5" ] || [ "$(jget reason)" != "$6" ] || ! $vx; then bad "mutante $name VAZIO: o oráculo ORIGINAL já reprova o caso designado (rc=$RC reason=$(jget reason), esperado $5/$6)"; return; fi
  $4; t0=$SECONDS; run_oracle "$MUT" --json verdict; DT=$((SECONDS-t0))
  if [ "$RC" = "$5" ] && [ "$(jget reason)" = "$6" ] && $vx; then bad "mutante $name SOBREVIVEU (o caso designado ainda passa)"; else ok "mutante $name morreu"; fi
}
sc_bool()    { reset; gate '{"cap":2,"host":"mbp","ok":true,"reason":"x","slot_cap":true}' 0; }
sc_null()    { reset; gate '{"cap":2,"host":"mbp","ok":true,"reason":"x","slot_cap":null}' 0; }
sc_zero()    { reset; gate '{"cap":2,"host":"mbp","ok":true,"reason":"x","slot_cap":0}' 0; }
sc_rc1ok()   { reset; gate "$GATE_OK" 1; }
sc_rc0no()   { reset; gate '{"cap":2,"host":"mbp","ok":false,"reason":"x","slot_cap":null}' 0; }
sc_hetz()    { reset; gate '{"cap":2,"host":"hetzner","ok":true,"reason":"x","slot_cap":3}' 0; }
sc_max()     { reset; sessn 2; }
sc_full()    { reset; gate '{"cap":1,"host":"mbp","ok":true,"reason":"x","slot_cap":3}'; sessn 1; }
sc_otherrole() { reset; gate '{"cap":1,"host":"mbp","ok":true,"reason":"x","slot_cap":3}'; sess $'gate-reviewer-remote-mbp-adhoc-abc123\n'; }
sc_blank()   { reset; gate_mem 4 8 52; sess $'\n  wa-worker-remote-mbp-1  \n\n\twa-worker-remote-mbp-2\n\n'; }
sc_empty()   { reset; gate_mem 4 8 52; sess '' 0; }
sc_loose()   { reset; sess 'erro: host mbp não responde' 0; }
sc_default() { reset; unset MBP_NODE_HOST_SESSIONS_CMD; gate_mem 4 8 52; sessn 3; }
sc_srcrc()   { reset; sess '' 1; }
sc_badcfg()  { reset; export MBP_NODE_GATE_CMD='isto não é json'; }
sc_hang()    { reset; export MBP_NODE_GATE_CMD="[\"$T/hang.sh\"]" MBP_NODE_GATE_TIMEOUT_S=1; }
sc_refuse()  { reset; gate '{"cap":2,"host":"mbp","ok":false,"reason":"Athos no MBP","slot_cap":null}' 1; }
sc_refuse_hang() { sc_refuse; export MBP_NODE_HOST_SESSIONS_CMD="[\"$T/hang.sh\"]" MBP_NODE_HOST_SESSIONS_TIMEOUT_S=20; }
sc_nokeys()  { reset; gate '{"host":"mbp","ok":true,"reason":"x","slot_cap":3}' 0; }
mutant slot-booleano-vale     'if not isinstance(v, int) or isinstance(v, bool) or v < 1:'                  'if not isinstance(v, int) or v < 1:'                       sc_bool 2 gate_sem_teto
mutant slot-nulo-passa        'for nm, v in (("cap", cap), ("slot_cap", slot)):'                            'for nm, v in (("cap", cap),):'                             sc_null 2 gate_sem_teto
mutant slot-zero-passa        'or v < 1:'                                                                   'or v < 0:'                                                 sc_zero 2 gate_sem_teto
mutant cap-ausente-passa      'for nm, v in (("cap", cap), ("slot_cap", slot)):'                            'for nm, v in (("slot_cap", slot),):'                       sc_nokeys 2 gate_sem_teto
mutant rc1-com-ok-true-libera 'if rc == 0 and ok is True:'                                                  'if ok is True:'                                            sc_rc1ok 2 gate_incoerente
mutant rc0-com-ok-false-recusa 'if rc == 1 and ok is False:'                                                'if ok is False:'                                           sc_rc0no 2 gate_incoerente
mutant host-errado-passa      'if doc.get("host") != HOST:'                                                 'if False:'                                                 sc_hetz 2 gate_outro_host
mutant vaga-pelo-maior        'effective = min(cap, slot, mcap)'                                            'effective = max(cap, slot, mcap)'                          sc_max 1 sem_vaga
mutant vaga-zero-passa        'if free < 1:'                                                                'if free < 0:'                                              sc_full 1 sem_vaga
mutant lista-sem-rc-vira-vazia   'if rc != 0:
        return ("unknown", "sessoes_falhou"'                                                                  'if False:
        return ("unknown", "sessoes_falhou"'                                                                                                                    sc_srcrc 2 sessoes_falhou
mutant linha-solta-vira-sessao   'if not SESSION_NAME_RE.fullmatch(ln):'                                    'if False:'                                                 sc_loose 2 sessoes_ilegiveis
mutant vazio-vira-unknown        'return ("ok", len(names))'                                                  'return ("ok", len(names)) if names else ("unknown", "sessoes_ilegiveis", "vazio")' sc_empty 0 ok
mutant linha-em-branco-conta     'names = [ln.strip() for ln in out.splitlines() if ln.strip()]'              'names = [ln.strip() for ln in out.splitlines()]'           sc_blank 0 ok
mutant so-conta-o-worker         'return ("ok", len(names))'                                                  'return ("ok", len([x for x in names if x.startswith("wa-worker-remote-mbp-")]))' sc_otherrole 1 sem_vaga
mutant lista-do-host-errado      'f"GC_SSH_HOST={HOST}"'                                                      'f"GC_SSH_HOST=hetzner"'                                    sc_default 0 ok
mutant subcomando-errado         '"list-running", ""'                                                         '"list-sessions", ""'                                       sc_default 0 ok
mutant prefixo-do-provider-some  '"list-running", ""'                                                         '"list-running"'                                            sc_default 0 ok
mutant lista-global-volta        '["env", f"GC_SSH_HOST={HOST}", "GC_SSH_LIST_STRICT=1", os.path.join(HERE, "gc-session-ssh"), "list-running", ""]' '["gc", "session", "list", "--json"]' sc_default 0 ok
sc_hostfora() { reset; unset MBP_NODE_HOST_SESSIONS_CMD; gate_mem 4 8 52; : > "$HOSTFORA"; }
mutant sem-o-modo-estrito        '"GC_SSH_LIST_STRICT=1", '                                                   ''                                                          sc_hostfora 2 sessoes_falhou
mutant modo-estrito-desligado    '"GC_SSH_LIST_STRICT=1"'                                                     '"GC_SSH_LIST_STRICT=0"'                                    sc_hostfora 2 sessoes_falhou
mutant config-ruim-vira-padrao 'raise ValueError(f"{name} não é JSON ({e})")'                               'return default'                                            sc_badcfg 2 config
mutant prazo-sem-matar-o-grupo 'os.killpg(p.pid, signal.SIGKILL)'                                           'p.kill()'                                                  sc_hang 2 gate_prazo v_noorphan
mutant gate-recusa-espera-a-lista 'if g[0] == "local":'                                                     'if g[0] == "local" and sess.wait()[0] != "x":'              sc_refuse_hang 1 gate v_fast
# ---- o teto dinâmico (ga-ixr6fh4): cada mutante tira UMA peça da regra (o mínimo dos três, o limiar, as três leituras da memória, os dois números) e o caso designado tem de reprovar
sc_mem52()    { reset; gate_mem 4 8 52; }
sc_mem35()    { reset; gate_mem 4 8 35; }
sc_mem30x1()  { reset; gate_mem 4 8 30; sessn 1; }
sc_mem30x2()  { reset; gate_mem 4 8 30; sessn 2; }
sc_memabcx2() { reset; gate_mem 4 8 '"abc"'; sessn 2; }
sc_mem101x2() { reset; gate_mem 4 8 101; sessn 2; }
sc_membool()  { reset; gate_mem 4 8 true; }
sc_memnull()  { reset; gate_mem 4 8 null; }
sc_cap2mem()  { reset; gate_mem 2 8 52; sessn 2; }
sc_slot1mem() { reset; gate_mem 4 1 52; sessn 1; }
sc_cap8()     { reset; gate_mem 8 8 90; sessn 4; }
v_eff4()   { [ "$(jget effective)" = 4 ]; }
v_free4()  { [ "$(jget free)" = 4 ]; }
v_mem52()  { [ "$(jget mem_free_pct)" = 52 ] && [ "$(jget mem_state)" = ok ]; }
v_unread() { [ "$(jget mem_state)" = ilegivel ] && [ -z "$(jget mem_free_pct)" ]; }
v_absent() { [ "$(jget mem_state)" = ausente ]; }
mutant memoria-ignorada       'effective = min(cap, slot, mcap)'                  'effective = min(cap, slot)'                         sc_mem30x2 1 sem_vaga
mutant cap-do-host-ignorado   'effective = min(cap, slot, mcap)'                  'effective = min(slot, mcap)'                        sc_cap2mem 1 sem_vaga
mutant slot-cap-ignorado      'effective = min(cap, slot, mcap)'                  'effective = min(cap, mcap)'                         sc_slot1mem 1 sem_vaga
mutant limiar-exclusivo       'mem >= MEM_FREE_FOR_MAX_PCT'                       'mem > MEM_FREE_FOR_MAX_PCT'                         sc_mem35 0 ok v_eff4
mutant abaixo-do-limiar-vale-o-maximo 'else SESSIONS_BASE'                        'else SESSIONS_MAX'                                  sc_mem30x2 1 sem_vaga
mutant sem-leitura-vale-o-maximo 'SESSIONS_MAX if mem is not None and mem >= MEM_FREE_FOR_MAX_PCT' 'SESSIONS_MAX if mem is None or mem >= MEM_FREE_FOR_MAX_PCT' sc_memabcx2 1 sem_vaga
mutant fora-da-faixa-vale     'and 0 <= v <= 100:'                                'and 0 <= v:'                                        sc_mem101x2 1 sem_vaga
mutant booleano-vale          'isinstance(v, int) and not isinstance(v, bool) and 0 <= v <= 100' 'isinstance(v, int) and 0 <= v <= 100' sc_membool 0 ok v_unread
mutant ausente-vira-ilegivel  'return None, "ausente"'                            'return None, "ilegivel"'                            sc_memnull 0 ok v_absent
mutant teto-do-agente-passa   'SESSIONS_MAX = 4'                                  'SESSIONS_MAX = 8'                                   sc_cap8 1 sem_vaga
mutant base-vira-1            'SESSIONS_BASE = 2'                                 'SESSIONS_BASE = 1'                                  sc_mem30x1 0 ok
mutant maximo-vira-3          'SESSIONS_MAX = 4'                                  'SESSIONS_MAX = 3'                                   sc_mem52 0 ok v_free4
mutant memoria-fora-do-json   '"mem_free_pct": mem, '                             ''                                                   sc_mem52 0 ok v_mem52
echo "---"; echo "$((n-fails))/$n ok"
[ $fails -eq 0 ] && echo "SELFTEST OK" || { echo "SELFTEST FALHOU ($fails)"; exit 1; }
