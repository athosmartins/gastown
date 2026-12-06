#!/usr/bin/env bash
# mini16-node-capacity.selftest.sh — hermético: o `gc-session-ssh gate mini16` e o `gc-session-ssh list-running` são stubs (arquivos com a saída e o rc); o oráculo é o REAL. (ga-svly3kb.2.2.2)
#
# Contents
#   Casos · Controle negativo · Como rodar
#
# CASOS: gate libera COM `admission true` (vaga = min(cap do host − sessões do host, teto do template − sessões do template); `effective` = vivas do template + vagas) · gate RECUSA (o motivo passa adiante; a lista nem
#   é esperada) · gate ilegível/incoerente/sem freio/sem teto/de outro host/prazo NUNCA vira node · lista ilegível, com linha que não é nome ou com rc ≠ 0 = unknown · lista VAZIA com rc 0 = nenhuma sessão ·
#   o host é do 16 inteiro (o revisor do gate gasta vaga do wa-worker e do dog) · template fora da lista, agent.toml ausente ou sem teto = unknown · config de teste ilegível = unknown · argv com NUL = nao_roda · o prazo que verdict() monta (1..40, padrão 25, gate e lista separados) · prazo mata o GRUPO ·
#   o oráculo pergunta ao `list-running` com GC_SSH_HOST=mini16 · saída é UM objeto JSON.
# CONTROLE NEGATIVO: cada mutante troca UMA linha do oráculo numa cópia e o caso designado tem de reprovar; mutante que sobrevive reprova esta bateria.
# COMO RODAR: bash scripts/mini16-node-capacity.selftest.sh   (macOS /bin/bash 3.2 e Linux; precisa de jq e python3)
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"
REAL="$HERE/mini16-node-capacity.py"
T=$(mktemp -d "${TMPDIR:-/tmp}/mini16-node-cap.XXXXXX")
SLP="37.$$"   # duração única por execução: pkill/pgrep -f só enxerga o sleep DESTA rodada
trap 'pkill -f "sleep $SLP" 2>/dev/null; find "$T" -mindepth 1 -delete 2>/dev/null; rmdir "$T" 2>/dev/null' EXIT
fails=0; n=0
ok()  { n=$((n+1)); echo "ok   $1"; }
bad() { n=$((n+1)); echo "FAIL $1"; fails=$((fails+1)); }
command -v jq >/dev/null 2>&1 || { echo "jq ausente"; exit 2; }

GATEOUT="$T/gate.out"; GATERC="$T/gate.rc"; LISTOUT="$T/list.out"; LISTRC="$T/list.rc"; HOSTSEEN="$T/host.seen"
cat > "$T/gate.sh" <<'SHEOF'
#!/bin/sh
cat "$STUB_GATEOUT"; exit "$(cat "$STUB_GATERC")"
SHEOF
cat > "$T/list.sh" <<'SHEOF'
#!/bin/sh
printf '%s' "${GC_SSH_HOST:-<vazio>}" > "$STUB_HOSTSEEN"
cat "$STUB_LISTOUT"; exit "$(cat "$STUB_LISTRC")"
SHEOF
cat > "$T/hang.sh" <<'SHEOF'
#!/bin/sh
sleep "$STUB_SLEEP" &
wait
SHEOF
chmod +x "$T/gate.sh" "$T/list.sh" "$T/hang.sh"
export STUB_SLEEP="$SLP" STUB_GATEOUT="$GATEOUT" STUB_GATERC="$GATERC" STUB_LISTOUT="$LISTOUT" STUB_LISTRC="$LISTRC" STUB_HOSTSEEN="$HOSTSEEN"

# os agentes de teste: wa-worker-remote-mini16 com teto 3, dog-remote-mini16 com teto 2
AG="$T/agents"; mkdir -p "$AG/wa-worker-remote-mini16" "$AG/dog-remote-mini16" "$AG/sem-teto" "$AG/zero"
printf '# comentário\nmax_active_sessions = 3\nmin_active_sessions = 0\n' > "$AG/wa-worker-remote-mini16/agent.toml"
printf 'max_active_sessions = 2   # teto do dog\n' > "$AG/dog-remote-mini16/agent.toml"
printf 'min_active_sessions = 0\n' > "$AG/sem-teto/agent.toml"
printf 'max_active_sessions = 0\n' > "$AG/zero/agent.toml"

GATE_OK='{"admission":true,"cap":3,"host":"mini16","ok":true,"reason":"host com folga","slot_cap":null}'
LIST_NONE=''
gate() { printf '%s' "$1" > "$GATEOUT"; printf '%s' "${2:-0}" > "$GATERC"; }
lst() { printf '%s' "$1" > "$LISTOUT"; printf '%s' "${2:-0}" > "$LISTRC"; }
reset() { gate "$GATE_OK" 0; lst "$LIST_NONE" 0; rm -f "$HOSTSEEN"; unset MINI16_NODE_GATE_CMD MINI16_NODE_LIST_CMD MINI16_NODE_GATE_TIMEOUT_S MINI16_NODE_LIST_TIMEOUT_S MINI16_NODE_TEMPLATE
  export MINI16_NODE_GATE_CMD="[\"$T/gate.sh\"]" MINI16_NODE_LIST_CMD="[\"$T/list.sh\"]" MINI16_NODE_AGENTS_DIR="$AG"; }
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
verd() { run_oracle "$REAL" --json verdict "$@"; }

# ---- o gate libera: vagas = min(cap do host − sessões do host, teto do template − sessões do template)
reset; verd; expect "gate libera, host vazio: node, free 3 (teto do wa-worker 3, cap 3)" 0 node ok 3
[ "$(jget effective)" = 3 ] && [ "$(jget host_cap)" = 3 ] && [ "$(jget template_cap)" = 3 ] && [ "$(jget live)" = 0 ] && [ "$(jget host_live)" = 0 ] && [ "$(jget template)" = wa-worker-remote-mini16 ] \
  && ok "o JSON diz cap, teto do template, efetivo, vivas do host e do template, e o template" || bad "campos do JSON: $OUT"
[ "$(cat "$HOSTSEEN" 2>/dev/null)" = mini16 ] && ok "o list-running é perguntado com GC_SSH_HOST=mini16 (sem host ele soma todos os hosts da config)" || bad "list-running sem GC_SSH_HOST=mini16: '$(cat "$HOSTSEEN" 2>/dev/null)'"
reset; lst $'gate-reviewer-remote-mini16-gax1\n'; verd
expect "o revisor do gate (1 sessão do host) gasta vaga do wa-worker: free 2" 0 node ok 2
reset; lst $'gate-reviewer-remote-mini16-gax1\ndog-remote-mini16-gax2\n'; verd
expect "revisor + dog vivos: sobra 1 do cap do host (3) para o wa-worker" 0 node ok 1
[ "$(jget effective)" = 1 ] && [ "$(jget live)" = 0 ] && [ "$(jget host_live)" = 2 ] && ok "effective = 0 vivas do template + 1 vaga" || bad "effective/live/host_live: $OUT"
reset; lst $'gate-reviewer-remote-mini16-gax1\ndog-remote-mini16-gax2\nwa-worker-remote-mini16-gax3\n'; verd
expect "host cheio (3 de 3, de papéis diferentes): local sem_vaga, free 0" 1 local sem_vaga 0
reset; lst $'wa-worker-remote-mini16-gax1\nwa-worker-remote-mini16-gax2\n'; verd
expect "2 wa-workers vivos (teto 3, cap 3): free 1" 0 node ok 1
[ "$(jget effective)" = 3 ] && [ "$(jget live)" = 2 ] && ok "effective 3 = 2 vivas + 1 vaga" || bad "effective com 2 vivas: $OUT"
reset; lst $'dog-remote-mini16-gax1\ndog-remote-mini16-gax2\n'; verd --template dog-remote-mini16
expect "2 dogs vivos (teto do dog 2): local sem_vaga pelo TETO DO TEMPLATE, embora o host tenha 1 vaga" 1 local sem_vaga 0
reset; lst $'dog-remote-mini16-gax1\n'; verd --template dog-remote-mini16
expect "dog: 1 viva, teto 2: free 1, effective 2" 0 node ok 1
[ "$(jget effective)" = 2 ] && [ "$(jget template)" = dog-remote-mini16 ] && ok "o dog lê o próprio teto e o próprio nome" || bad "dog effective/template: $OUT"
reset; lst $'dog-remote-gax1\nwa-worker-remote-gax2\n'; verd
expect "nomes de outros templates na lista: não contam no teto do template, mas contam no cap do host (2 de 3: free 1)" 0 node ok 1
[ "$(jget live)" = 0 ] && [ "$(jget host_live)" = 2 ] && ok "vivas do template 0, do host 2" || bad "live/host_live: $OUT"
reset; lst $'wa-worker-remote-mini16\n'; verd
expect "nome igual ao template, sem cauda, NÃO é do template (prefixo é <template>-): conta só no host" 0 node ok 2
reset; export MINI16_NODE_TEMPLATE=dog-remote-mini16; verd
expect "MINI16_NODE_TEMPLATE troca o padrão do --template" 0 node ok 2
[ "$(jget template)" = dog-remote-mini16 ] && ok "o template do JSON é o do ambiente" || bad "template do ambiente: $OUT"

# ---- o gate RECUSA ou não se sabe: nunca node
reset; gate '{"admission":true,"cap":3,"host":"mini16","ok":false,"reason":"disco da casa abaixo de 15 GB","slot_cap":null}' 1; verd
expect "gate recusa (disco): local, o motivo passa adiante" 1 local gate
printf '%s' "$(jget detail)" | grep -q 'disco da casa' && ok "o motivo do provider vai no detail" || bad "detail sem o motivo: $OUT"
reset; gate '{"admission":true,"cap":3,"host":"mini16","ok":false,"reason":"","slot_cap":null}' 1; verd
expect "recusa sem motivo: local, com o motivo padrão" 1 local gate
reset; gate '{"cap":3,"host":"mini16","ok":true,"reason":"este host não tem regra de presença","slot_cap":null}' 0; verd
expect "ok sem a chave admission (host sem o bloco): unknown, freio ausente NÃO é freio que passou" 2 unknown gate_sem_freio
reset; gate '{"admission":false,"cap":3,"host":"mini16","ok":true,"slot_cap":null}' 0; verd
expect "admission false com ok true: unknown" 2 unknown gate_sem_freio
reset; gate '{"admission":true,"cap":3,"host":"hetzner","ok":true,"slot_cap":null}' 0; verd
expect "veredito de outro host: unknown" 2 unknown gate_outro_host
reset; gate '{"admission":true,"host":"mini16","ok":true,"slot_cap":null}' 0; verd
expect "ok sem cap: unknown" 2 unknown gate_sem_teto
reset; gate '{"admission":true,"cap":0,"host":"mini16","ok":true,"slot_cap":null}' 0; verd
expect "cap 0: unknown" 2 unknown gate_sem_teto
reset; gate '{"admission":true,"cap":true,"host":"mini16","ok":true,"slot_cap":null}' 0; verd
expect "cap booleano: unknown" 2 unknown gate_sem_teto
reset; gate '{"admission":true,"cap":"3","host":"mini16","ok":true,"slot_cap":null}' 0; verd
expect "cap texto: unknown" 2 unknown gate_sem_teto
reset; gate '{"admission":true,"cap":3,"host":"mini16","ok":true}' 1; verd
expect "rc 1 com ok true: incoerente, unknown" 2 unknown gate_incoerente
reset; gate '{"admission":true,"cap":3,"host":"mini16","ok":false}' 0; verd
expect "rc 0 com ok false: incoerente, unknown" 2 unknown gate_incoerente
reset; gate 'não é json' 0; verd
expect "gate com texto solto: unknown" 2 unknown gate_ilegivel
reset; gate '' 0; verd
expect "gate sem saída nenhuma: unknown" 2 unknown gate_ilegivel
reset; gate '[]' 0; verd
expect "gate que devolve um array: unknown" 2 unknown gate_ilegivel
reset; gate '{"admission":true,"cap":3,"host":"mini16","ok":true}' 255; verd
expect "gate com rc 255 e ok true: unknown" 2 unknown gate_incoerente
reset; export MINI16_NODE_GATE_CMD="[\"$T/hang.sh\"]" MINI16_NODE_GATE_TIMEOUT_S=1; verd
expect "gate que não responde no prazo: unknown, não node" 2 unknown gate_prazo
sleep 1; pgrep -f "sleep $SLP" >/dev/null 2>&1 && bad "o prazo NÃO matou o grupo do gate (sleep órfão)" || ok "o prazo mata o GRUPO do gate (nenhum sleep órfão)"

# ---- a lista: três estados
reset; lst '' 0; verd
expect "lista VAZIA com rc 0 = nenhuma sessão: node" 0 node ok 3
reset; lst 'erro de ssh' 255; verd
expect "list-running com rc 255: unknown, NUNCA 'zero sessões'" 2 unknown lista_falhou
reset; lst $'wa-worker-remote-mini16-gax1\nlinha com espaço\n' 0; verd
expect "linha que não é nome de sessão: unknown (lista que não entendo)" 2 unknown lista_ilegivel
reset; lst $'wa-worker-remote-mini16-gax1;rm -rf x\n' 0; verd
expect "linha com ; (não é nome): unknown" 2 unknown lista_ilegivel
reset; export MINI16_NODE_LIST_CMD="[\"$T/hang.sh\"]" MINI16_NODE_LIST_TIMEOUT_S=1; verd
expect "list-running que não responde no prazo: unknown" 2 unknown lista_prazo
reset; export MINI16_NODE_LIST_CMD="[\"$T/nao-existe.sh\"]"; verd
expect "list-running que não roda (script ausente): unknown" 2 unknown lista_nao_roda
reset; gate "$GATE_OK" 1; verd
expect "gate libera com rc 1: unknown (a lista nem importa)" 2 unknown gate_incoerente

# ---- o template e o teto dele
reset; verd --template gate-reviewer-remote-mini16
expect "template que não é de construtor (o do revisor): unknown" 2 unknown template
reset; verd --template wa-worker-remote
expect "template do Hetzner: unknown, nunca decidido aqui" 2 unknown template
reset; MINI16_NODE_AGENTS_DIR="$T/nao-existe" verd
expect "pasta de agentes ausente: unknown" 2 unknown template_sem_teto
reset
mv "$AG/wa-worker-remote-mini16/agent.toml" "$AG/wa-worker-remote-mini16/agent.toml.bak"; cp "$AG/sem-teto/agent.toml" "$AG/wa-worker-remote-mini16/agent.toml"; verd
expect "agent.toml sem max_active_sessions: unknown, nunca um teto inventado" 2 unknown template_sem_teto
cp "$AG/zero/agent.toml" "$AG/wa-worker-remote-mini16/agent.toml"; verd
expect "max_active_sessions 0: unknown" 2 unknown template_sem_teto
mv "$AG/wa-worker-remote-mini16/agent.toml.bak" "$AG/wa-worker-remote-mini16/agent.toml"

# ---- config de teste ilegível
reset; export MINI16_NODE_GATE_CMD='isto não é json'; verd
expect "MINI16_NODE_GATE_CMD que não é JSON: unknown config" 2 unknown config
reset; export MINI16_NODE_LIST_CMD='[]'; verd
expect "MINI16_NODE_LIST_CMD lista vazia: unknown config" 2 unknown config
reset; export MINI16_NODE_GATE_CMD='["x\u0000y"]' MINI16_NODE_GATE_TIMEOUT_S=1; verd
expect "argv com byte NUL (ValueError do Popen): unknown nao_roda, não 'prazo'" 2 unknown gate_nao_roda

# ---- o prazo: o que verdict() MONTA pra cada leitura. O stub responde na hora, então olhar o veredito não enxerga o prazo; este probe carrega o oráculo por importlib (o guarda __main__
# protege o import), troca Job por um registro e imprime «prazo do gate, prazo da lista». Nenhum comando roda e nenhum prazo é esperado.
PRAZO_PROBE="$T/prazo_probe.py"
cat > "$PRAZO_PROBE" <<'PYEOF'
import importlib.util, sys
spec = importlib.util.spec_from_file_location("mini16_node_capacity", sys.argv[1])
m = importlib.util.module_from_spec(spec)
spec.loader.exec_module(m)
seen = {}
class Rec:
    def __init__(self, label, cmd, timeout, env=None):
        seen[label] = timeout
    def start(self): pass
    def kill(self): pass
    def wait(self): return ("unknown", "gate_prazo", "probe")
m.Job = Rec
m.verdict("wa-worker-remote-mini16")
print(seen.get("gate"), seen.get("lista"))
PYEOF
prazo_get() { env "${@:2}" python3 -I -X utf8 "$PRAZO_PROBE" "$1" 2>&1 | tail -n 3; }   # prazo_get <oráculo> [VAR=valor ...]
prazo_case() { # prazo_case <rótulo> <esperado> [VAR=valor ...]
  local got; reset; got=$(prazo_get "$REAL" "${@:3}")
  [ "$got" = "$2" ] && ok "$1" || bad "$1 :: prazos='$got' (esperado '$2')"
}
prazo_case "sem variável: gate 25 e lista 25 (os padrões)" "25 25" MINI16_NODE_PRAZO_NENHUM=1
for nm in MINI16_NODE_GATE_TIMEOUT_S MINI16_NODE_LIST_TIMEOUT_S; do
  if [ "$nm" = MINI16_NODE_GATE_TIMEOUT_S ]; then pos=1; else pos=2; fi
  for v in 1 7 40; do
    if [ "$pos" = 1 ]; then want="$v 25"; else want="25 $v"; fi
    prazo_case "$nm=$v vale, e só na leitura dele" "$want" "$nm=$v"
  done
  for v in 900 41 0 -1 abc "" 1.5 " 7" $'\xd9\xa3' $'\xc2\xb2'; do
    prazo_case "$nm='${v:-<vazio>}' volta ao padrão 25 (nunca alonga o prazo)" "25 25" "$nm=$v"
  done
done

# ---- a saída
reset; verd; printf '%s' "$OUT" | jq -e 'type == "object"' >/dev/null 2>&1 && [ "$(printf '%s\n' "$OUT" | wc -l | tr -d ' ')" = 1 ] && ok "a saída é UM objeto JSON numa linha" || bad "saída não é um objeto numa linha: $OUT"
reset; OUT=$(python3 -I "$REAL" verdict 2>/dev/null); RC=$?; printf '%s' "$OUT" | grep -q '^node ok:' && [ "$RC" = 0 ] && ok "sem --json a saída é uma linha de texto e o rc é o mesmo" || bad "saída em texto: rc=$RC '$OUT'"

# ---- controle negativo: cada mutante troca UMA linha do oráculo (numa cópia) e o caso designado tem de reprovar
MUT="$T/mut.py"
mk_mutant() { python3 -I - "$REAL" "$MUT" "$1" "$2" <<'EOF'
import sys
src, dst, old, new = sys.argv[1:5]
t = open(src, encoding="utf-8").read()
if t.count(old) != 1:
    sys.exit(3)
open(dst, "w", encoding="utf-8").write(t.replace(old, new))
EOF
}
mutant() { # mutant <nome> <trecho original> <trecho novo> <cenário> <rc esperado> <reason esperado>
  local name="$1"
  mk_mutant "$2" "$3" || { bad "mutante $name: o trecho original não existe (o oráculo mudou? atualize o mutante)"; return; }
  reset; "$4"; run_oracle "$REAL" --json verdict "${@:8}"
  if [ "$RC" != "$5" ] || [ "$(jget reason)" != "$6" ]; then bad "mutante $name VAZIO: o oráculo ORIGINAL já reprova o caso designado (rc=$RC reason=$(jget reason), esperado $5/$6)"; return; fi
  run_oracle "$MUT" --json verdict "${@:8}"
  if [ "$RC" = "$5" ] && [ "$(jget reason)" = "$6" ]; then bad "mutante $name SOBREVIVEU (o caso designado ainda passa)"; else ok "mutante $name morreu"; fi
}
sc_noadm()   { gate '{"cap":3,"host":"mini16","ok":true,"slot_cap":null}' 0; }
sc_otherhost() { gate '{"admission":true,"cap":3,"host":"hetzner","ok":true}' 0; }
sc_cap0()    { gate '{"admission":true,"cap":0,"host":"mini16","ok":true}' 0; }
sc_capbool() { gate '{"admission":true,"cap":true,"host":"mini16","ok":true}' 0; }
sc_rc1ok()   { gate "$GATE_OK" 1; }
sc_rc0no()   { gate '{"admission":true,"cap":3,"host":"mini16","ok":false}' 0; }
sc_hostfull() { lst $'gate-reviewer-remote-mini16-g1\ndog-remote-mini16-g2\nwa-worker-remote-mini16-g3\n'; }
sc_tplfull() { lst $'dog-remote-mini16-g1\ndog-remote-mini16-g2\n'; }
sc_listrc()  { lst 'x' 255; }
sc_badline() { lst $'linha com espaço\n'; }
sc_empty()   { lst '' 0; }
sc_prefix()  { lst $'dog-remote-mini16xtra-g1\ndog-remote-mini16xtra-g2\n'; }
mutant sem-freio-passa     'if doc.get("admission") is not True:'                              'if False:'                                              sc_noadm 2 gate_sem_freio
mutant outro-host-passa    'if doc.get("host") != HOST:'                                       'if False:'                                              sc_otherhost 2 gate_outro_host
mutant cap-zero-passa      'if not isinstance(cap, int) or isinstance(cap, bool) or cap < 1:'  'if not isinstance(cap, int) or isinstance(cap, bool) or cap < 0:' sc_cap0 2 gate_sem_teto
mutant cap-booleano-passa  'if not isinstance(cap, int) or isinstance(cap, bool) or cap < 1:'  'if not isinstance(cap, int) or cap < 1:'              sc_capbool 2 gate_sem_teto
mutant rc1-com-ok-libera   'if rc == 0 and ok is True:'                                        'if ok is True:'                                         sc_rc1ok 2 gate_incoerente
mutant rc0-com-ok-false    'if rc == 1 and ok is False:'                                       'if ok is False:'                                        sc_rc0no 2 gate_incoerente
mutant vaga-pelo-maior     'free = min(cap - total, tcap - mine)'                              'free = max(cap - total, tcap - mine)'                   sc_tplfull 1 sem_vaga true --template dog-remote-mini16
mutant so-teto-do-template 'free = min(cap - total, tcap - mine)'                              'free = tcap - mine'                                     sc_hostfull 1 sem_vaga
mutant so-cap-do-host      'free = min(cap - total, tcap - mine)'                              'free = cap - total'                                     sc_tplfull 1 sem_vaga true --template dog-remote-mini16
mutant vaga-zero-passa     'if free < 1:'                                                      'if free < 0:'                                           sc_hostfull 1 sem_vaga
mutant lista-rc-ignorado   'if rc != 0:'                                                       'if False:'                                              sc_listrc 2 lista_falhou
mutant linha-ruim-passa    'if not SESSION_NAME_RE.fullmatch(line):'                           'if False:'                                              sc_badline 2 lista_ilegivel
mutant conta-so-o-template 'total += 1'                                                        'total += 0'                                             sc_hostfull 1 sem_vaga
mutant prefixo-sem-traco   'if line.startswith(template + "-"):'                               'if line.startswith(template):'                          sc_prefix 0 ok true --template dog-remote-mini16

mutant_prazo() { # mutant_prazo <nome> <trecho original> <trecho novo> <prazos do ORIGINAL> <prazos do MUTANTE> [VAR=valor ...]
  local name="$1" got
  mk_mutant "$2" "$3" || { bad "mutante $name: o trecho original não existe (o oráculo mudou? atualize o mutante)"; return; }
  reset; got=$(prazo_get "$REAL" "${@:6}")
  [ "$got" = "$4" ] || { bad "mutante $name VAZIO: o oráculo ORIGINAL já reprova o cenário (prazos='$got', esperado '$4')"; return; }
  got=$(prazo_get "$MUT" "${@:6}")
  if [ "$got" = "$5" ]; then ok "mutante $name morreu"
  elif [ "$got" = "$4" ]; then bad "mutante $name SOBREVIVEU (prazos='$got', igual ao original)"
  else bad "mutante $name deu um resultado que não é nem o do original nem o esperado (prazos='$got', esperado '$5')"; fi
}
mutant_prazo prazo-sem-teto-40    '1 <= int(raw) <= 40'                                   '1 <= int(raw) <= 99999'                                  "25 25" "900 25" MINI16_NODE_GATE_TIMEOUT_S=900
mutant_prazo prazo-lista-sem-teto '1 <= int(raw) <= 40'                                   '1 <= int(raw) <= 99999'                                  "25 25" "25 900" MINI16_NODE_LIST_TIMEOUT_S=900
mutant_prazo prazo-aceita-zero    '1 <= int(raw) <= 40'                                   '0 <= int(raw) <= 40'                                     "25 25" "0 25" MINI16_NODE_GATE_TIMEOUT_S=0
mutant_prazo prazo-aceita-nao-ascii 'raw.isdigit() and raw.isascii() and 1'               'raw.isdigit() and 1'                                     "25 25" "3 25" MINI16_NODE_GATE_TIMEOUT_S=$'\xd9\xa3'
mutant_prazo gate-le-a-var-da-lista 'timeout_s("MINI16_NODE_GATE_TIMEOUT_S", 25)'         'timeout_s("MINI16_NODE_LIST_TIMEOUT_S", 25)'             "7 25" "25 25" MINI16_NODE_GATE_TIMEOUT_S=7
mutant_prazo lista-le-a-var-do-gate 'timeout_s("MINI16_NODE_LIST_TIMEOUT_S", 25)'         'timeout_s("MINI16_NODE_GATE_TIMEOUT_S", 25)'             "25 9" "25 25" MINI16_NODE_LIST_TIMEOUT_S=9
mutant_prazo padrao-do-gate-400   'timeout_s("MINI16_NODE_GATE_TIMEOUT_S", 25)'         'timeout_s("MINI16_NODE_GATE_TIMEOUT_S", 400)'            "25 25" "400 25" MINI16_NODE_PRAZO_NENHUM=1
mutant_prazo padrao-da-lista-400  'timeout_s("MINI16_NODE_LIST_TIMEOUT_S", 25)'         'timeout_s("MINI16_NODE_LIST_TIMEOUT_S", 400)'            "25 25" "25 400" MINI16_NODE_PRAZO_NENHUM=1

echo "$n verificações, $fails falha(s)"
[ "$fails" = 0 ] && { echo "SELFTEST OK"; exit 0; } || { echo "SELFTEST FALHOU"; exit 1; }
