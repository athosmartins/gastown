#!/usr/bin/env bash
# mini16-node-dispatch.selftest.sh — hermético: bd e gc são stubs (estado JSON em pasta temporária); o despachante é o REAL (wa-node-dispatch.sh), o oráculo é o REAL (mini16-node-capacity.py) nos casos de ponta
# a ponta e um stub nos demais, e o classificador é o stub com veredito escolhido + casos com o real do WA. (ga-svly3kb.2.2.2)
#
# Contents
#   Casos · Controle negativo · Como rodar
#
# CASOS: a casca fixa a identidade do 16 (alias -mini16-1..3, template, log, modo pilot SEM gc.routed_to) mesmo com WA_NODE_* no ambiente, inclusive o ORÁCULO · o oráculo manda (freio do provider/sem vaga/ilegível/ausente
#   = nada escrito) · até 3 slots (padrão 3; MINI16_NODE_SLOTS=1..3 baixa; qualquer outro valor definido = 1), slot só do 16 · só bead wa-* · despachante ausente = 11 · release só solta bead de alias do 16 · ponta a
#   ponta com o oráculo e o classificador REAIS · o teto 3 é o mesmo no agente, na casca e nos padrões de alias do Pilot.
# CONTROLE NEGATIVO: cada mutante troca UMA linha da casca numa cópia e o caso designado tem de reprovar; mutante que sobrevive reprova esta bateria.
# COMO RODAR: bash scripts/mini16-node-dispatch.selftest.sh   (macOS /bin/bash 3.2 e Linux; precisa de jq e python3)
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"
REAL="$HERE/mini16-node-dispatch.sh"
WA_DISPATCH="$HERE/wa-node-dispatch.sh"
T=$(mktemp -d "${TMPDIR:-/tmp}/mini16-node-disp.XXXXXX")
trap 'find "$T" -mindepth 1 -delete 2>/dev/null; rmdir "$T" 2>/dev/null' EXIT
fails=0; n=0
ok()  { n=$((n+1)); echo "ok   $1"; }
bad() { n=$((n+1)); echo "FAIL $1"; fails=$((fails+1)); }
command -v jq >/dev/null 2>&1 || { echo "jq ausente"; exit 2; }

CITY="$T/city"; WASTORE="$T/wa-store"; PSSTORE="$T/ps-store"; mkdir -p "$CITY/.beads" "$CITY/.gc" "$WASTORE" "$PSSTORE" "$CITY/scripts"
printf '{"prefix":"ga","path":"."}\n{"prefix":"wa","path":"../wa-store"}\n{"prefix":"ps","path":"../ps-store"}\n' > "$CITY/.beads/routes.jsonl"
# a casca acha o despachante, o classificador e o oráculo ao lado dela: as cópias em $CITY/scripts são o que os mutantes alteram sem tocar os originais
cp "$WA_DISPATCH" "$CITY/scripts/wa-node-dispatch.sh"; cp "$HERE/wa-node-classify.py" "$HERE/mini16-node-capacity.py" "$CITY/scripts/"
cp "$HERE/hetzner-rsync-filter.wa.txt" "$HERE/hetzner-mac-only.txt" "$HERE/hetzner-mirror.sh" "$CITY/scripts/"
STATE="$T/state.json"; CALLS="$T/bd.calls"; GCCALLS="$T/gc.calls"; SESS="$T/sessions.json"; CLSOUT="$T/cls.json"; CLSRC="$T/cls.rc"; CAPOUT="$T/cap.json"; CAPRC="$T/cap.rc"
GATEOUT="$T/gate.json"; GATERC="$T/gate.rc"

# ---- stubs (os mesmos do ps-node-dispatch.selftest.sh)
cat > "$T/bd" <<'PYEOF'
#!/usr/bin/env python3
import json, os, sys
a = sys.argv[1:]
open(os.environ["STUB_CALLS"], "a").write("|".join(a) + "\n")
if a[:1] == ["-C"]: a = a[2:]
st = json.load(open(os.environ["STUB_STATE"]))
cmd, rest = a[0], a[1:]
def save(): json.dump(st, open(os.environ["STUB_STATE"], "w"))
if cmd == "show":
    if os.environ.get("STUB_FAIL_SHOW"): sys.exit(1)
    b = st.get(rest[0])
    if b is None: sys.exit(1)
    print(json.dumps([b])); sys.exit(0)
if cmd == "list":
    if os.environ.get("STUB_FAIL_LIST"): sys.exit(1)
    o = {rest[i]: rest[i + 1] for i in range(len(rest) - 1) if rest[i].startswith("--")}
    print(json.dumps([b for b in st.values() if isinstance(b, dict) and b.get("assignee") == o.get("--assignee") and b.get("status") == o.get("--status")])); sys.exit(0)
if cmd == "blocked":   # ga-0qcsdce: o apply real lê `bd -C <loja> blocked --json` antes de classificar; aqui nada está bloqueado (a lista vazia que o bd imprime) até STUB_BLOCKED trocar a saída crua
    sys.stdout.write(os.environ.get("STUB_BLOCKED", "[]")); sys.exit(0)
if cmd == "comment":
    st[rest[0]].setdefault("comments", []).append(rest[1]); save(); sys.exit(0)
if cmd == "update":
    b = st[rest[0]]; i = 1; sets = {}; unsets = []; ifa = ifs = None
    while i < len(rest):
        k = rest[i]
        if k == "-q": i += 1; continue
        v = rest[i + 1]; i += 2
        if k == "--if-assignee": ifa = v
        elif k == "--if-status": ifs = v
        elif k == "--assignee": sets["assignee"] = v
        elif k == "--status": sets["status"] = v
        elif k == "--set-metadata": kk, vv = v.split("=", 1); b.setdefault("metadata", {})[kk] = vv
        elif k == "--unset-metadata": unsets.append(v)
    if ifa is not None and (b.get("assignee") or "") != ifa: sys.exit(13)
    if ifs is not None and b.get("status") != ifs: sys.exit(13)
    b.update(sets)
    for u in unsets: b.get("metadata", {}).pop(u, None)
    save(); sys.exit(0)
sys.exit(1)
PYEOF
cat > "$T/gc" <<'SHEOF'
#!/bin/sh
echo "$*" >> "$STUB_GCCALLS"
[ "$1 $2" = "session list" ] && { cat "$STUB_SESS"; exit 0; }
[ "$3 $4" = "session list" ] && { cat "$STUB_SESS"; exit 0; }
exit 1
SHEOF
chmod +x "$T/bd" "$T/gc"
# classificador-stub: chamado como `python3 -I <script>`; ignora a bead e devolve o veredito escolhido
cat > "$T/cls.py" <<'PYEOF'
import os, sys
sys.stdin.read()
sys.stdout.write(open(os.environ["STUB_CLSOUT"]).read())
sys.exit(int(open(os.environ["STUB_CLSRC"]).read().strip()))
PYEOF
# oráculo-stub: chamado como `python3 -I <script> --json verdict`; devolve o JSON de CAPOUT com o rc de CAPRC
cat > "$T/cap.py" <<'PYEOF'
import os, sys
sys.stdout.write(open(os.environ["STUB_CAPOUT"]).read())
sys.exit(int(open(os.environ["STUB_CAPRC"]).read().strip()))
PYEOF
# gate-stub (para o oráculo REAL): imprime GATEOUT e sai com GATERC
cat > "$T/gate.sh" <<'SHEOF'
#!/bin/sh
cat "$STUB_GATEOUT"; exit "$(cat "$STUB_GATERC")"
SHEOF
chmod +x "$T/gate.sh"

export STUB_CALLS="$CALLS" STUB_STATE="$STATE" STUB_GCCALLS="$GCCALLS" STUB_SESS="$SESS" STUB_CLSOUT="$CLSOUT" STUB_CLSRC="$CLSRC" STUB_CAPOUT="$CAPOUT" STUB_CAPRC="$CAPRC" STUB_GATEOUT="$GATEOUT" STUB_GATERC="$GATERC"
export GC_CITY="$CITY" MINI16_NODE_BD="$T/bd" MINI16_NODE_GC="$T/gc" MINI16_NODE_CLASSIFY="$T/cls.py" MINI16_NODE_CAPACITY="$T/cap.py" MINI16_NODE_TIMEOUT=20

# o agente do 16 e a pasta de agentes do oráculo real (a casca acha o oráculo ao lado dela; o oráculo acha agents/ ao lado de scripts/)
mkdir -p "$CITY/agents/wa-worker-remote-mini16" "$CITY/agents/dog-remote-mini16"
cp "$HERE/../agents/wa-worker-remote-mini16/agent.toml" "$CITY/agents/wa-worker-remote-mini16/agent.toml"; cp "$HERE/../agents/dog-remote-mini16/agent.toml" "$CITY/agents/dog-remote-mini16/agent.toml"

NODE_TEXT='{"verdict":"node","basis":"text","reasons":["prova-no-texto:1-teste(s)+1-codigo"],"paths":[],"tests":[],"info":[]}'
cls() { printf '%s' "$1" > "$CLSOUT"; printf '%s' "$2" > "$CLSRC"; }
cap() { printf '%s' "$1" > "$CAPOUT"; printf '%s' "$2" > "$CAPRC"; }
gate() { printf '%s' "$1" > "$GATEOUT"; printf '%s' "$2" > "$GATERC"; }
CAP_NODE='{"verdict":"node","free":2,"reason":"ok"}'; CAP_LOCAL='{"verdict":"local","reason":"gate","detail":"disco da casa abaixo de 15 GB"}'
GATE_OK='{"admission":true,"cap":3,"host":"mini16","ok":true,"reason":"host com folga","slot_cap":null}'; GATE_NO='{"admission":true,"cap":3,"host":"mini16","ok":false,"reason":"memória livre 12% com job de navegador rodando","slot_cap":null}'
LISTOUT="$T/list.out"; LISTRC="$T/list.rc"
lst() { printf '%s' "$1" > "$LISTOUT"; printf '%s' "${2:-0}" > "$LISTRC"; }
cat > "$T/list.sh" <<'SHEOF'
#!/bin/sh
cat "$STUB_LISTOUT"; exit "$(cat "$STUB_LISTRC")"
SHEOF
chmod +x "$T/list.sh"; export STUB_LISTOUT="$LISTOUT" STUB_LISTRC="$LISTRC"
fresh() { # fresh [json mesclado na wa-t1]
  printf '{"wa-t1":{"id":"wa-t1","title":"t","status":"open","assignee":"","metadata":{}},"wa-t2":{"id":"wa-t2","title":"t2","status":"open","assignee":"","metadata":{}},"ps-t1":{"id":"ps-t1","title":"t","status":"open","assignee":"","metadata":{}},"ga-x":{"id":"ga-x","title":"t","status":"open","assignee":"","metadata":{}}}' > "$STATE"
  if [ -n "${1:-}" ]; then jq -c --argjson m "$1" '."wa-t1" += $m' "$STATE" > "$STATE.n" && mv "$STATE.n" "$STATE"; fi
  : > "$CALLS"; : > "$GCCALLS"; rm -f "$CITY/.gc/mini16-node-route.jsonl" "$CITY/.gc/wa-node-route.jsonl"; echo '{"ok":true,"sessions":[]}' > "$SESS"; cls "$NODE_TEXT" 0; cap "$CAP_NODE" 0; gate "$GATE_OK" 0; lst '' 0
  unset STUB_FAIL_SHOW STUB_FAIL_LIST STUB_BLOCKED MINI16_NODE_SLOTS MINI16_NODE_DISPATCH MINI16_NODE_GATE_CMD MINI16_NODE_LIST_CMD MINI16_NODE_AGENTS_DIR
  unset WA_NODE_ALIAS WA_NODE_ROUTE_TEMPLATE WA_NODE_CLASSIFY WA_NODE_LOG WA_NODE_SELF WA_NODE_STORY WA_NODE_SPAWN WA_NODE_SLOTS WA_NODE_ALIAS_PREFIX WA_NODE_CAPACITY
  export MINI16_NODE_CAPACITY="$T/cap.py"
}
SCRIPT="$REAL"; OUT=""; RC=0
d() { OUT=$("$SCRIPT" "$@" 2>&1); RC=$?; }
wrote() { grep -q '^-C|[^|]*|update|' "$CALLS" 2>/dev/null; }
bead() { jq -r "$1" "$STATE"; }
expect_rc() { # expect_rc <rótulo> <rc esperado> [w0 = nada escrito]
  if [ "$RC" != "$2" ]; then bad "$1 (rc=$RC, esperado $2; saída: $(printf '%s' "$OUT" | tr '\n' ' ' | cut -c1-200))"; return 1; fi
  if [ "${3:-}" = w0 ] && wrote; then bad "$1 (rc ok, mas houve escrita: $(grep update "$CALLS" | head -n 1))"; return 1; fi
  ok "$1"
}
busy() { # busy <id> <alias>: uma bead em andamento do alias
  jq -c --arg id "$1" --arg a "$2" '. + {($id):{"id":$id,"status":"in_progress","assignee":$a,"metadata":{}}}' "$STATE" > "$STATE.n" && mv "$STATE.n" "$STATE"
}
M16LOG="$CITY/.gc/mini16-node-route.jsonl"; WALOG="$CITY/.gc/wa-node-route.jsonl"

# ---- apply: o caminho feliz carimba a identidade DO 16
fresh; d apply wa-t1
expect_rc "apply: bead wa livre + node -> 0" 0
[ "$(bead '."wa-t1".assignee')" = wa-worker-remote-mini16-1 ] && [ "$(bead '."wa-t1".status')" = in_progress ] && [ "$(bead '."wa-t1".metadata["pilot.wa_node_alias"]')" = wa-worker-remote-mini16-1 ] && [ "$(bead '."wa-t1".metadata["gc.routed_to"] // ""')" = "" ] \
  && ok "apply: dono wa-worker-remote-mini16-1, em andamento, marca pilot.wa_node_alias igual ao dono e SEM gc.routed_to (o pool do 16 pede zero sessões)" || bad "apply: estado $(jq -c '."wa-t1"' "$STATE")"
bead '."wa-t1".comments[0]' | grep -q 'ga-svly3kb.2.2.2' && bead '."wa-t1".comments[0]' | grep -q 'mini16-node-dispatch.sh release wa-t1' && ok "apply: o comentário da bead cita a história do 16 e o release do 16 (WA_NODE_SELF/WA_NODE_STORY)" || bad "apply: comentário: $(bead '."wa-t1".comments[0]')"
[ -s "$M16LOG" ] && [ ! -e "$WALOG" ] && ok "apply: a decisão vai para mini16-node-route.jsonl e NÃO para o log do WA/Hetzner" || bad "apply: logs: mini16=$([ -s "$M16LOG" ] && echo sim || echo não) wa=$([ -e "$WALOG" ] && echo existe || echo não)"
# ---- um ambiente com as variáveis do WA/Hetzner não desvia nada — inclusive o oráculo
fresh; WA_NODE_ALIAS=wa-worker-remote-1 WA_NODE_ALIAS_PREFIX=wa-worker-remote- WA_NODE_ROUTE_TEMPLATE=wa-worker-remote WA_NODE_CLASSIFY=/bin/false WA_NODE_LOG="$WALOG" WA_NODE_SPAWN=pool WA_NODE_SLOTS=3 d apply wa-t1
expect_rc "ambiente com WA_NODE_* (alias, prefixo, rota, classificador, log do WA, modo pool, 3 slots): a bead vai ao 16 -> 0" 0
[ "$(bead '."wa-t1".assignee')" = wa-worker-remote-mini16-1 ] && [ "$(bead '."wa-t1".metadata["pilot.wa_node_alias"]')" = wa-worker-remote-mini16-1 ] && [ "$(bead '."wa-t1".metadata["gc.routed_to"] // ""')" = "" ] && [ -s "$M16LOG" ] && [ ! -e "$WALOG" ] \
  && ok "ambiente do WA: alias, modo pilot e log continuam os do 16" || bad "ambiente do WA desviou: $(jq -c '."wa-t1"' "$STATE")"
# O CASO CENTRAL: um oráculo do Hetzner herdado no ambiente diz "node"; o do 16 diz "local" (freio). Quem manda é o do 16: nada é escrito.
cat > "$T/cap-hz.py" <<'HZEOF'
import sys
sys.stdout.write('{"verdict":"node","free":6,"reason":"ok"}')
sys.exit(0)
HZEOF
fresh; cap "$CAP_LOCAL" 1; WA_NODE_CAPACITY="$T/cap-hz.py" d apply wa-t1
expect_rc "oráculo do Hetzner herdado (WA_NODE_CAPACITY) diz node, o do 16 diz local -> 12 sem escrita" 12 w0

# ---- só bead wa-*
fresh; d apply ps-t1;  expect_rc "apply: bead ps-* -> 11 sem escrita e sem chamar o bd" 11 w0; [ ! -s "$CALLS" ] && ok "apply: ps-* não chegou a chamar o bd" || bad "apply: ps-* chamou o bd: $(head -n 2 "$CALLS")"
fresh; d check ps-t1;  expect_rc "check: bead ps-* -> 11" 11 w0
fresh; d release ps-t1; expect_rc "release: bead ps-* -> 11" 11 w0
fresh; d apply "";      expect_rc "apply: id vazio -> 11" 11 w0
fresh; d apply;         expect_rc "sem argumentos -> uso (2)" 2
fresh; d apply wa-t1 --dry-run; expect_rc "apply --dry-run -> 0 sem escrita" 0 w0
fresh; STUB_BLOCKED='[{"id":"wa-t1"}]' d apply wa-t1; expect_rc "apply: bead no bd blocked -> 14 (o código do despachante real chega ao chamador) sem escrita" 14 w0
fresh '{"labels":["pilot:no-auto-dispatch"]}'; d apply wa-t1; expect_rc "apply: bead com pilot:no-auto-dispatch -> 14 sem escrita" 14 w0
fresh; MINI16_NODE_DISPATCH="$T/nao-existe.sh" d apply wa-t1; expect_rc "despachante real ausente -> 11 sem escrita" 11 w0
printf '#!/bin/sh\necho "WA_NODE_TIMEOUT=${WA_NODE_TIMEOUT-unset}"\n' > "$T/echo-timeout.sh"; chmod +x "$T/echo-timeout.sh"
got=$( unset WA_NODE_TIMEOUT; export MINI16_NODE_TIMEOUT=7 MINI16_NODE_DISPATCH="$T/echo-timeout.sh"; "$REAL" check wa-t1 2>&1 )
[ "$got" = "WA_NODE_TIMEOUT=7" ] && ok "MINI16_NODE_TIMEOUT=7 chega ao despachante como WA_NODE_TIMEOUT=7" || bad "MINI16_NODE_TIMEOUT=7: o despachante recebeu '$got'"
got=$( unset MINI16_NODE_TIMEOUT; export WA_NODE_TIMEOUT=9 MINI16_NODE_DISPATCH="$T/echo-timeout.sh"; "$REAL" check wa-t1 2>&1 )
[ "$got" = "WA_NODE_TIMEOUT=9" ] && ok "sem MINI16_NODE_TIMEOUT o WA_NODE_TIMEOUT=9 do ambiente passa intacto" || bad "sem MINI16_NODE_TIMEOUT: o despachante recebeu '$got' (esperado 9 herdado)"

# ---- até 3 slots do 16 (e só do 16). Padrão 3 (o teto do agente); MINI16_NODE_SLOTS=1..3 baixa; o resto vale 1 (o inerte: erro de digitação nunca vira mais sessões)
fresh; busy wa-b1 wa-worker-remote-mini16-1; d apply wa-t1
expect_rc "1º slot ocupado (bead em andamento do -mini16-1) -> a bead vai ao 2º slot -> 0" 0
[ "$(bead '."wa-t1".assignee')" = wa-worker-remote-mini16-2 ] && ok "slots: a bead foi ao wa-worker-remote-mini16-2" || bad "slots: dono $(bead '."wa-t1".assignee')"
CAP_NODE9='{"verdict":"node","free":9,"reason":"ok"}'
fill() { local i=1; while [ "$i" -le "$1" ]; do busy "wa-b$i" "wa-worker-remote-mini16-$i"; i=$((i+1)); done; }   # fill <n>: uma bead em andamento por alias, -mini16-1..n
slots_case() { # slots_case <rótulo> <MINI16_NODE_SLOTS | -: não definida> <quantos aliases ocupados> <rc esperado> <alias que recebe a bead | -: nada escrito>
  fresh; cap "$CAP_NODE9" 0; fill "$3"
  if [ "$2" = - ]; then d apply wa-t1; else MINI16_NODE_SLOTS="$2" d apply wa-t1; fi
  if [ "$5" = - ]; then expect_rc "$1" "$4" w0
  else expect_rc "$1" "$4" && { [ "$(bead '."wa-t1".assignee')" = "$5" ] && ok "  e foi ao $5" || bad "  dono '$(bead '."wa-t1".assignee')' (esperado $5)"; }
  fi
}
slots_case "padrão (MINI16_NODE_SLOTS não definida): 0 ocupados -> -mini16-1" - 0 0 wa-worker-remote-mini16-1
slots_case "padrão 3: 2 ocupados -> o 3º slot (-mini16-3)" - 2 0 wa-worker-remote-mini16-3
slots_case "padrão 3: os 3 ocupados -> 12 sem escrita (não há 4º)" - 3 12 -
slots_case "MINI16_NODE_SLOTS=3: 2 ocupados -> -mini16-3" 3 2 0 wa-worker-remote-mini16-3
slots_case "MINI16_NODE_SLOTS=2: 1 ocupado -> -mini16-2" 2 1 0 wa-worker-remote-mini16-2
slots_case "MINI16_NODE_SLOTS=2: 2 ocupados -> 12 sem escrita (o 3º não abre)" 2 2 12 -
slots_case "MINI16_NODE_SLOTS=1 (canário): 0 ocupados -> -mini16-1" 1 0 0 wa-worker-remote-mini16-1
slots_case "MINI16_NODE_SLOTS=1: com o -mini16-1 ocupado -> 12 sem escrita" 1 1 12 -
for badv in 4 5 9 10 0 "" abc 2.5 -1 03 " 2" "3 "; do
  slots_case "MINI16_NODE_SLOTS='$badv' (fora de 1..3): vale 1 slot — 1 ocupado -> 12 sem escrita" "$badv" 1 12 -
  slots_case "MINI16_NODE_SLOTS='$badv': sem ocupados a bead vai ao -mini16-1 (1 slot, não o padrão 3)" "$badv" 0 0 wa-worker-remote-mini16-1
done
fresh; cap "$CAP_NODE9" 0; MINI16_NODE_SLOTS=5 d apply wa-t1; printf '%s' "$OUT" | grep -qF "MINI16_NODE_SLOTS='5' não é 1..3" && ok "valor ilegível AVISA no stderr (não é 1..3) e diz que usa 1 slot" || bad "aviso do valor ilegível: $OUT"
fresh; cap "$CAP_NODE9" 0; MINI16_NODE_SLOTS=3 d apply wa-t1; printf '%s' "$OUT" | grep -q 'MINI16_NODE_SLOTS' && bad "valor válido (3) não devia avisar: $OUT" || ok "valor válido (3) não avisa"
# ---- o slot do 16 é só do 16
fresh; busy wa-hz wa-worker-remote-1; d apply wa-t1
expect_rc "bead em andamento do wa-worker-remote-1 (Hetzner) NÃO ocupa o slot do 16 -> 0" 0
fresh; busy wa-mb wa-worker-remote-mbp-1; d apply wa-t1
expect_rc "bead em andamento do wa-worker-remote-mbp-1 NÃO ocupa o slot do 16 -> 0" 0
fresh; echo '{"ok":true,"sessions":[{"template":"wa-worker-remote","state":"active","closed":false,"alias":"wa-worker-remote-1"}]}' > "$SESS"
d apply wa-t1; expect_rc "sessão ativa do wa-worker-remote (Hetzner) NÃO ocupa o slot do 16 -> 0" 0
fresh; echo '{"ok":true,"sessions":[{"template":"wa-worker","state":"active","alias":"wa-worker-adhoc-1"}]}' > "$SESS"
d apply wa-t1; expect_rc "wa-worker do mini 64 ativo não ocupa o slot do 16 -> 0" 0
live_m16() { # live_m16 <n>: n sessões ativas do template do 16, uma por alias -mini16-1..n
  local i=1 rows=""; while [ "$i" -le "$1" ]; do rows="$rows${rows:+,}{\"template\":\"wa-worker-remote-mini16\",\"state\":\"active\",\"closed\":false,\"alias\":\"wa-worker-remote-mini16-$i\"}"; i=$((i+1)); done
  printf '{"ok":true,"sessions":[%s]}\n' "$rows" > "$SESS"
}
fresh; cap "$CAP_NODE9" 0; live_m16 3
d apply wa-t1; expect_rc "3 sessões ativas do wa-worker-remote-mini16 (padrão 3) -> 12 sem escrita" 12 w0
fresh; cap "$CAP_NODE9" 0; live_m16 2
d apply wa-t1; expect_rc "2 sessões ativas (padrão 3) -> a bead vai ao 3º alias -> 0" 0
[ "$(bead '."wa-t1".assignee')" = wa-worker-remote-mini16-3 ] && ok "2 sessões ativas: a bead foi ao -mini16-3 (o alias que NENHUMA sessão viva tem)" || bad "2 sessões ativas: dono '$(bead '."wa-t1".assignee')'"
fresh; cap "$CAP_NODE9" 0; live_m16 1
MINI16_NODE_SLOTS=1 d apply wa-t1; expect_rc "1 sessão ativa com MINI16_NODE_SLOTS=1 -> 12 sem escrita" 12 w0
fresh; echo '{"ok":true,"sessions":[{"template":"wa-worker-remote-mini16","state":"asleep","closed":false,"alias":"wa-worker-remote-mini16-1"}]}' > "$SESS"
d apply wa-t1; expect_rc "sessão do wa-worker-remote-mini16 DORMINDO não segura o slot (o Pilot a acorda) -> 0" 0
# ---- o teto 3 mora no agente, no padrão e no último valor aceito da casca e nos padrões de alias do Pilot, e tem de ser o MESMO número. Um deles diferente deixa bead dona de um alias que ninguém serve: o Pilot recusa abrir a
# sessão e a bead fica segura como "já é do nó". vazio (arquivo ou padrão que não achei) → o número fica vazio e o caso REPROVA; nunca "igual" por falta de leitura.
AGENT_TOML="$HERE/../agents/wa-worker-remote-mini16/agent.toml"; DOG_TOML="$HERE/../agents/dog-remote-mini16/agent.toml"; PILOT_SH="$HERE/../packs/town-deltas/assets/pilot-dispatcher.sh"
t_agent=$(sed -n 's/^max_active_sessions *= *\([0-9][0-9]*\).*/\1/p' "$AGENT_TOML" 2>/dev/null | head -n 1)
t_dog=$(sed -n 's/^max_active_sessions *= *\([0-9][0-9]*\).*/\1/p' "$DOG_TOML" 2>/dev/null | head -n 1)
t_default=$(sed -n 's/^SLOTS=\([0-9][0-9]*\)$/\1/p' "$REAL" 2>/dev/null | head -n 1)
t_upto=$(sed -n 's/.*case "\$MINI16_NODE_SLOTS" in \([0-9|]*\)) SLOTS=.*/\1/p' "$REAL" 2>/dev/null | tr '|' '\n' | sort -n | tail -n 1)
t_pilot=$(grep -o 'wa-worker-remote-mini16-\[1-[0-9]\]' "$PILOT_SH" 2>/dev/null | sed 's/.*\[1-\([0-9]\)\]/\1/' | sort -u | tr '\n' ' ')
t_pilot_n=$(grep -o 'wa-worker-remote-mini16-\[1-[0-9]\]' "$PILOT_SH" 2>/dev/null | wc -l | tr -d ' ')
case "$t_agent" in ''|*[!0-9]*) bad "teto do agente ilegível em $AGENT_TOML ('$t_agent')" ;; *)
  [ "$t_default" = "$t_agent" ] && ok "o padrão de SLOTS da casca ($t_default) é o max_active_sessions do agente ($t_agent)" || bad "padrão de SLOTS da casca '$t_default' ≠ max_active_sessions do agente '$t_agent'"
  [ "$t_upto" = "$t_agent" ] && ok "o último valor que MINI16_NODE_SLOTS aceita ($t_upto) é o teto do agente ($t_agent)" || bad "MINI16_NODE_SLOTS aceita até '$t_upto' ≠ teto do agente '$t_agent'"
  [ "$t_pilot" = "$t_agent " ] && [ "${t_pilot_n:-0}" -ge 2 ] && ok "os padrões de alias do Pilot (abrir e desfazer: $t_pilot_n) vão até -mini16-$t_agent, o teto do agente" || bad "padrões de alias do Pilot: '$t_pilot' ($t_pilot_n) ≠ -mini16-$t_agent"
  [ "$t_dog" = "$t_agent" ] && ok "o teto do dog-remote-mini16 ($t_dog) é o do wa-worker-remote-mini16 ($t_agent): os dois são limitados pelo cap do host (3), que o oráculo lê" || bad "teto do dog '$t_dog' ≠ teto do wa-worker '$t_agent'"
;; esac

# ---- o oráculo de capacidade do 16 manda (modo pilot): sem vaga, ilegível ou ausente a bead fica na cadeia e nada é escrito
fresh; cap "$CAP_LOCAL" 1; d apply wa-t1; expect_rc "oráculo diz local (rc 1: freio, sem vaga, gate recusou) -> 12 sem escrita" 12 w0
fresh; cap '{"verdict":"unknown","reason":"gate_ilegivel"}' 2; d apply wa-t1; expect_rc "oráculo diz unknown (rc 2) -> 11 sem escrita" 11 w0
fresh; cap '{"verdict":"node","free":0}' 0; d apply wa-t1; expect_rc "oráculo diz node mas sem vaga livre (free 0) -> 11 sem escrita" 11 w0
fresh; cap 'isto nao e json' 0; d apply wa-t1; expect_rc "oráculo com saída ilegível -> 11 sem escrita" 11 w0
fresh; cap "$CAP_NODE" 3; d apply wa-t1; expect_rc "oráculo que sai com rc fora de 0/1 -> 11 sem escrita" 11 w0
fresh; MINI16_NODE_CAPACITY="$T/nao-existe.py" d apply wa-t1; expect_rc "oráculo ausente -> 11 sem escrita" 11 w0
# ---- bead que já tem rota/dono não é carimbada de novo
fresh '{"metadata":{"gc.routed_to":"wa-worker-remote"}}'; d apply wa-t1; expect_rc "bead com a rota do Hetzner -> 12 sem escrita" 12 w0
fresh '{"metadata":{"gc.routed_to":"wa-worker-remote-mini16"},"assignee":"wa-worker-remote-mini16-1","status":"in_progress"}'; d apply wa-t1; expect_rc "bead que já é do 16 -> 12 sem escrita" 12 w0
fresh '{"assignee":"wa-worker-remote-1","status":"in_progress","metadata":{"pilot.wa_node_alias":"wa-worker-remote-1"}}'; d apply wa-t1; expect_rc "bead que já é do nó do Hetzner -> 12 sem escrita" 12 w0
fresh '{"assignee":"wa-worker-remote-mbp-1","status":"in_progress","metadata":{"pilot.wa_node_alias":"wa-worker-remote-mbp-1"}}'; d apply wa-t1; expect_rc "bead que já é do MBP -> 12 sem escrita" 12 w0
# ga-egqjt2x: a rota do pool PADRÃO (wa-worker) é "livre" para o 16 — a bead aprovada já nasce com ela, e o modo pilot só escreve dono + marca, SEM tocar em gc.routed_to (medido 10/12: 20 de 63 recusas
# `nao-elegivel status=open assignee= rota=wa-worker`). Rota de OUTRO destino, ou bead com dono, segue recusada; a rota wa-worker fica intacta depois do apply.
fresh '{"metadata":{"gc.routed_to":"wa-worker"}}'; d apply wa-t1
expect_rc "bead aberta, sem dono, com a rota do pool padrão (wa-worker) -> 0 (ga-egqjt2x)" 0
[ "$(bead '."wa-t1".assignee')" = wa-worker-remote-mini16-1 ] && [ "$(bead '."wa-t1".status')" = in_progress ] && [ "$(bead '."wa-t1".metadata["pilot.wa_node_alias"]')" = wa-worker-remote-mini16-1 ] && [ "$(bead '."wa-t1".metadata["gc.routed_to"]')" = wa-worker ] \
  && ok "rota wa-worker: dono do 16, em andamento, marca do Pilot e a rota wa-worker INTACTA (o apply não escreve gc.routed_to)" || bad "rota wa-worker: estado $(jq -c '."wa-t1"' "$STATE")"
fresh '{"metadata":{"gc.routed_to":"wa-worker"}}'; d apply wa-t1 --dry-run
expect_rc "rota wa-worker + --dry-run -> 0 sem escrita (a sonda do Pilot promete o mesmo que o apply)" 0 w0
fresh '{"metadata":{"gc.routed_to":"ps-worker"}}'; d apply wa-t1; expect_rc "rota de OUTRO pool (ps-worker) -> 12 sem escrita" 12 w0
fresh '{"metadata":{"gc.routed_to":"wa-worker-2"}}'; d apply wa-t1; expect_rc "rota que só COMEÇA como wa-worker (wa-worker-2) -> 12 sem escrita (nome inteiro, não prefixo)" 12 w0
fresh '{"metadata":{"gc.routed_to":"wa-worker "}}'; d apply wa-t1; expect_rc "rota wa-worker com espaço no fim -> 12 sem escrita (nome exato)" 12 w0
fresh '{"assignee":"batista-wa","metadata":{"gc.routed_to":"wa-worker"}}'; d apply wa-t1; expect_rc "rota wa-worker mas COM dono (batista-wa) -> 12 sem escrita" 12 w0
fresh '{"status":"in_progress","assignee":"wa-worker-adhoc-d21c1a6fb9","metadata":{"gc.routed_to":"wa-worker"}}'; d apply wa-t1; expect_rc "rota wa-worker, em andamento com dono de outra sessão -> 12 sem escrita" 12 w0
fresh '{"labels":["pilot:no-auto-dispatch"],"metadata":{"gc.routed_to":"wa-worker"}}'; d apply wa-t1; expect_rc "rota wa-worker + veto pilot:no-auto-dispatch -> 14 sem escrita (a rota livre não afrouxa o veto)" 14 w0
fresh '{"metadata":{"gc.routed_to":"wa-worker"}}'; cap "$CAP_LOCAL" 1; d apply wa-t1; expect_rc "rota wa-worker + oráculo do 16 diz local -> 12 sem escrita (a rota livre não afrouxa o oráculo)" 12 w0
fresh '{"metadata":{"gc.routed_to":"wa-worker"}}'; cls '{"verdict":"mini","basis":"","reasons":["x"],"paths":[],"tests":[],"info":[]}' 10; d apply wa-t1; expect_rc "rota wa-worker + classificador diz mini -> 10 sem escrita (a rota livre não afrouxa o classificador)" 10 w0
# ---- release
fresh '{"assignee":"wa-worker-remote-mini16-1","status":"in_progress","metadata":{"pilot.wa_node_alias":"wa-worker-remote-mini16-1"}}'; d release wa-t1
expect_rc "release: bead do alias do 16 com a marca do Pilot (a forma que o apply escreve) -> 0" 0
[ -z "$(bead '."wa-t1".assignee')" ] && [ "$(bead '."wa-t1".metadata["pilot.wa_node_alias"] // ""')" = "" ] && ok "release: dono e marca soltos" || bad "release: estado: $(jq -c '."wa-t1"' "$STATE")"
fresh '{"assignee":"wa-worker-remote-mini16-3","status":"in_progress","metadata":{"pilot.wa_node_alias":"wa-worker-remote-mini16-3"}}'; d release wa-t1
expect_rc "release: bead do 3º alias do 16 -> 0" 0
fresh '{"assignee":"wa-worker-remote-mini16-1","status":"in_progress","metadata":{"pilot.wa_node_alias":"wa-worker-remote-mini16-2"}}'; d release wa-t1
expect_rc "release: marca de OUTRO alias -> 12 sem escrita" 12 w0
fresh '{"assignee":"wa-worker-remote-1","status":"in_progress","metadata":{"pilot.wa_node_alias":"wa-worker-remote-1"}}'; d release wa-t1
expect_rc "release: bead do alias do Hetzner (wa-worker-remote-1) -> 12 sem escrita (não é do 16)" 12 w0
fresh '{"assignee":"wa-worker-remote-mbp-1","status":"in_progress","metadata":{"pilot.wa_node_alias":"wa-worker-remote-mbp-1"}}'; d release wa-t1
expect_rc "release: bead do alias do MBP -> 12 sem escrita (não é do 16)" 12 w0
fresh '{"assignee":"wa-worker-remote-mini16-1","status":"in_progress","metadata":{"gc.routed_to":"wa-worker"}}'; d release wa-t1
expect_rc "release: dono do 16 mas rota de outro pool, SEM a marca do Pilot -> 12 sem escrita" 12 w0
# ga-egqjt2x: a bead que o 16 levou COM a rota wa-worker (apply acima) tem de poder ser solta: solta dono e marca, e a rota wa-worker VOLTA a valer sozinha (é ela que devolve a bead ao pool padrão)
fresh '{"metadata":{"gc.routed_to":"wa-worker"}}'; d apply wa-t1; d release wa-t1
expect_rc "release: bead que o 16 levou com a rota wa-worker (apply -> release) -> 0 (ga-egqjt2x)" 0
[ -z "$(bead '."wa-t1".assignee')" ] && [ "$(bead '."wa-t1".metadata["pilot.wa_node_alias"] // ""')" = "" ] && [ "$(bead '."wa-t1".metadata["gc.routed_to"] // ""')" = wa-worker ] \
  && ok "release: dono e marca soltos e a rota wa-worker segue na bead (volta ao pool padrão)" || bad "release com rota wa-worker: estado $(jq -c '."wa-t1"' "$STATE")"
fresh '{"assignee":"wa-worker-remote-mini16-1","status":"in_progress","metadata":{"pilot.wa_node_alias":"wa-worker-remote-mini16-1","gc.routed_to":"ps-worker"}}'; d release wa-t1
expect_rc "release: marca do 16 mas rota de OUTRO pool (ps-worker) -> 12 sem escrita" 12 w0

# ---- ponta a ponta com o ORÁCULO REAL (sem MINI16_NODE_CAPACITY): gate-stub + list-running-stub + os agentes copiados
e2e() { fresh; unset MINI16_NODE_CAPACITY; export MINI16_NODE_GATE_CMD="[\"$T/gate.sh\"]" MINI16_NODE_LIST_CMD="[\"$T/list.sh\"]"; }
e2e; d apply wa-t1; expect_rc "oráculo real: gate libera (freio avaliado, cap 3), host vazio -> 0" 0
[ "$(bead '."wa-t1".assignee')" = wa-worker-remote-mini16-1 ] && ok "oráculo real: dono wa-worker-remote-mini16-1" || bad "oráculo real: $(jq -c '."wa-t1"' "$STATE")"
e2e; gate "$GATE_NO" 1; d apply wa-t1; expect_rc "oráculo real: gate RECUSA (o freio: memória baixa com job de navegador) -> 12 sem escrita" 12 w0
e2e; gate 'texto sem json' 1; d apply wa-t1; expect_rc "oráculo real: gate sem JSON (host fora da config) -> 11 sem escrita" 11 w0
e2e; gate '' 0; d apply wa-t1; expect_rc "oráculo real: gate com saída vazia e rc 0 -> 11 sem escrita" 11 w0
e2e; gate '{"cap":3,"host":"mini16","ok":true,"reason":"x","slot_cap":null}' 0; d apply wa-t1; expect_rc "oráculo real: ok SEM admission (host sem o bloco do freio) -> 11 sem escrita" 11 w0
e2e; lst 'erro' 255; d apply wa-t1; expect_rc "oráculo real: o list-running falha -> 11 sem escrita" 11 w0
e2e; lst $'gate-reviewer-remote-mini16-g1\ndog-remote-mini16-g2\nwa-worker-remote-mini16-g3\n'; d apply wa-t1; expect_rc "oráculo real: o host está cheio (3 de 3, papéis diferentes) -> 12 sem escrita" 12 w0
e2e; lst $'gate-reviewer-remote-mini16-g1\n'; d apply wa-t1; expect_rc "oráculo real: o revisor do gate gasta UMA das 3 vagas e ainda sobra -> 0" 0
e2e; MINI16_NODE_SLOTS=1 d apply wa-t1; expect_rc "oráculo real + 1 slot -> 0" 0
unset MINI16_NODE_GATE_CMD MINI16_NODE_LIST_CMD
# ---- o classificador REAL do WA, ponta a ponta (sem MINI16_NODE_CLASSIFY): o padrão da casca aponta para scripts/wa-node-classify.py
fresh '{"description":"Em lib/foo_parser.py a funcao quebra com string vazia. Teste em tests/test_foo_parser.py."}'
REAL_CLS_SAVED="$MINI16_NODE_CLASSIFY"; unset MINI16_NODE_CLASSIFY; d check wa-t1; expect_rc "classificador real: código + teste citados -> node (0)" 0 w0
printf '%s' "$OUT" | grep -q '"verdict": "node"' && ok "classificador real: a saída é a do classificador do WA" || bad "classificador real: saída $OUT"
fresh '{"description":"lib/foo.py lê data/helper.py; tests/test_foo.py"}'
d check wa-t1; expect_rc "classificador real: cita código que o filtro não deixa sair (data/helper.py) -> mini (10)" 10 w0
fresh '{"description":"Em lib/foo_parser.py a funcao quebra. Teste em tests/test_foo_parser.py."}'
d apply wa-t1; expect_rc "classificador real + apply: bead com código e teste -> 0" 0
[ "$(bead '."wa-t1".assignee')" = wa-worker-remote-mini16-1 ] && ok "classificador real + apply: dono wa-worker-remote-mini16-1" || bad "classificador real + apply: $(jq -c '."wa-t1"' "$STATE")"
export MINI16_NODE_CLASSIFY="$REAL_CLS_SAVED"

# ---- controle negativo: cada mutante troca UMA linha da casca (numa cópia) e o caso designado tem de reprovar
MUTF="$CITY/scripts/mini16-node-dispatch.mut.sh"
mk_mutant() { # mk_mutant <nome> <trecho original> <trecho novo> -> $MUTF; rc 1 se o trecho não existe
  rm -f "$MUTF"
  python3 -I - "$REAL" "$MUTF" "$2" "$3" <<'PYMUT' || return 1
import sys
src = open(sys.argv[1], encoding="utf-8").read()
if sys.argv[3] not in src:
    sys.exit(1)
open(sys.argv[2], "w", encoding="utf-8").write(src.replace(sys.argv[3], sys.argv[4], 1))
PYMUT
  chmod +x "$MUTF"
}
mutant() { # mutant <nome> <trecho original> <trecho novo> <preparo: função de cenário> <rc esperado> <verificação: função que devolve 0 se o estado é o certo>
  local name="$1"
  mk_mutant "$name" "$2" "$3" || { bad "mutante $name: o trecho original não existe (a casca mudou? atualize o mutante)"; return; }
  $4; SCRIPT="$REAL"; d $SC_ARGS
  if [ "$RC" != "$5" ] || ! $6; then bad "mutante $name VAZIO: a casca ORIGINAL já reprova o caso designado (rc=$RC, esperado $5)"; return; fi
  $4; SCRIPT="$MUTF"; d $SC_ARGS
  if [ "$RC" = "$5" ] && $6; then bad "mutante $name SOBREVIVEU (o caso designado ainda passa)"; else ok "mutante $name morreu"; fi
  SCRIPT="$REAL"
}
sc_apply()     { fresh; SC_ARGS="apply wa-t1"; }
sc_ps()        { fresh; SC_ARGS="apply ps-t1"; }
sc_missing()   { fresh; SC_ARGS="apply wa-t1"; export MINI16_NODE_DISPATCH="$CITY/scripts/nao-existe.sh"; }
sc_env()       { fresh; SC_ARGS="apply wa-t1"; export WA_NODE_ALIAS=wa-worker-remote-1 WA_NODE_ALIAS_PREFIX=wa-worker-remote- WA_NODE_ROUTE_TEMPLATE=wa-worker-remote WA_NODE_CLASSIFY=/bin/false WA_NODE_LOG="$WALOG"; }
sc_alias_env() { fresh; SC_ARGS="apply wa-t1"; export WA_NODE_ALIAS=wa-worker-remote-1; }
sc_pool_env()  { fresh; SC_ARGS="apply wa-t1"; export WA_NODE_SPAWN=pool; }
sc_cap_env()   { fresh; SC_ARGS="apply wa-t1"; cap "$CAP_LOCAL" 1; export WA_NODE_CAPACITY="$T/cap-hz.py"; }
sc_cap_default() { e2e; gate "$GATE_NO" 1; SC_ARGS="apply wa-t1"; }
sc_tpl()       { fresh; SC_ARGS="apply wa-t1"; export MINI16_NODE_SLOTS=1; echo '{"ok":true,"sessions":[{"template":"wa-worker-remote-mini16","state":"active","closed":false,"alias":"outro-alias"}]}' > "$SESS"; }
sc_tpl_env()   { sc_tpl; export WA_NODE_ROUTE_TEMPLATE=wa-worker-remote; }
sc_slots_env() { fresh; SC_ARGS="apply wa-t1"; cap "$CAP_NODE9" 0; fill 3; export WA_NODE_SLOTS=5; }
sc_two()       { fresh; SC_ARGS="apply wa-t1"; cap "$CAP_NODE9" 0; fill 1; }
sc_def3()      { fresh; SC_ARGS="apply wa-t1"; cap "$CAP_NODE9" 0; fill 2; }
sc_bad5()      { fresh; SC_ARGS="apply wa-t1"; cap "$CAP_NODE9" 0; fill 1; export MINI16_NODE_SLOTS=5; }
sc_bad4()      { fresh; SC_ARGS="apply wa-t1"; cap "$CAP_NODE9" 0; fill 1; export MINI16_NODE_SLOTS=4; }
sc_three()     { fresh; SC_ARGS="apply wa-t1"; cap "$CAP_NODE9" 0; fill 2; export MINI16_NODE_SLOTS=3; }
sc_empty()     { fresh; SC_ARGS="apply wa-t1"; cap "$CAP_NODE9" 0; fill 1; export MINI16_NODE_SLOTS=; }
st_m16()       { [ "$(bead '."wa-t1".assignee')" = wa-worker-remote-mini16-1 ] && [ "$(bead '."wa-t1".metadata["pilot.wa_node_alias"]')" = wa-worker-remote-mini16-1 ]; }
st_pilot()     { [ "$(bead '."wa-t1".metadata["pilot.wa_node_alias"]')" = wa-worker-remote-mini16-1 ] && [ "$(bead '."wa-t1".metadata["gc.routed_to"] // ""')" = "" ]; }
st_log()       { [ -s "$M16LOG" ] && [ ! -e "$WALOG" ]; }
st_clean()     { ! wrote; }
st_second()    { [ "$(bead '."wa-t1".assignee')" = wa-worker-remote-mini16-2 ]; }
st_third()     { [ "$(bead '."wa-t1".assignee')" = wa-worker-remote-mini16-3 ]; }
mutant prefixo-do-hetzner   'export WA_NODE_ALIAS_PREFIX="wa-worker-remote-mini16-"'   'export WA_NODE_ALIAS_PREFIX="wa-worker-remote-"'   sc_apply 0 st_m16
mutant rota-do-hetzner      'export WA_NODE_ROUTE_TEMPLATE="wa-worker-remote-mini16"'  'export WA_NODE_ROUTE_TEMPLATE="wa-worker-remote"'  sc_tpl 12 st_clean
mutant log-do-hetzner       '${MINI16_NODE_LOG:-$CITY/.gc/mini16-node-route.jsonl}'     '${MINI16_NODE_LOG:-$CITY/.gc/wa-node-route.jsonl}'  sc_apply 0 st_log
mutant prefixo-do-ambiente-vence 'export WA_NODE_ALIAS_PREFIX="wa-worker-remote-mini16-"' 'export WA_NODE_ALIAS_PREFIX="${WA_NODE_ALIAS_PREFIX:-wa-worker-remote-mini16-}"' sc_env 0 st_m16
mutant rota-do-ambiente-vence 'export WA_NODE_ROUTE_TEMPLATE="wa-worker-remote-mini16"' 'export WA_NODE_ROUTE_TEMPLATE="${WA_NODE_ROUTE_TEMPLATE:-wa-worker-remote-mini16}"' sc_tpl_env 12 st_clean
mutant alias-unico-herdado  'unset WA_NODE_ALIAS'                                    ':'                                                  sc_alias_env 0 st_m16
mutant oraculo-do-ambiente-vence 'export WA_NODE_CAPACITY="${MINI16_NODE_CAPACITY:-$HERE/mini16-node-capacity.py}"' 'export WA_NODE_CAPACITY="${WA_NODE_CAPACITY:-${MINI16_NODE_CAPACITY:-$HERE/mini16-node-capacity.py}}"' sc_cap_env 12 st_clean
mutant oraculo-do-hetzner   '$HERE/mini16-node-capacity.py}"'                        '$HERE/hetzner-capacity.py}"'                        sc_cap_default 12 st_clean
mutant modo-pool            'export WA_NODE_SPAWN="pilot"'                           'export WA_NODE_SPAWN="pool"'                        sc_apply 0 st_pilot
mutant modo-do-ambiente-vence 'export WA_NODE_SPAWN="pilot"'                         'export WA_NODE_SPAWN="${WA_NODE_SPAWN:-pilot}"'     sc_pool_env 0 st_pilot
mutant slots-do-ambiente-vence 'export WA_NODE_SLOTS="$SLOTS"'                       'export WA_NODE_SLOTS="${WA_NODE_SLOTS:-$SLOTS}"'    sc_slots_env 12 st_clean
mutant um-slot-so           'SLOTS=3
if'                                                                                  'SLOTS=1
if'                                                                                  sc_two 0 st_second
mutant padrao-volta-a-2     'SLOTS=3
if'                                                                                  'SLOTS=2
if'                                                                                  sc_def3 0 st_third
mutant slot-ilegivel-vale-o-valor 'SLOTS=1; say "MINI16_NODE_SLOTS='"'"'$MINI16_NODE_SLOTS'"'"' não é 1..3'  'SLOTS="$MINI16_NODE_SLOTS"; say "MINI16_NODE_SLOTS='"'"'$MINI16_NODE_SLOTS'"'"' não é 1..3' sc_bad5 12 st_clean
mutant aceita-ate-4         '1|2|3)'                                                 '1|2|3|4)'                                           sc_bad4 12 st_clean
mutant so-1-ou-2            '1|2|3)'                                                 '1|2)'                                               sc_three 0 st_third
mutant slots-vazio-vale-padrao '"${MINI16_NODE_SLOTS+set}" = set'                    '"${MINI16_NODE_SLOTS:+set}" = set'                  sc_empty 12 st_clean
mutant sem-guarda-de-prefixo 'case "$2" in wa-*) ;; *) say "$2 não é uma bead do WA (prefixo wa-): não decido — fica onde está"; exit 11 ;; esac' ':' sc_ps 11 st_clean
mutant sem-guarda-do-despachante '[ -x "$REAL" ] || { say "despachante $REAL ausente ou não executável — a cadeia segue"; exit 11; }' ':' sc_missing 11 st_clean
echo "---"; echo "$((n-fails))/$n ok"
[ $fails -eq 0 ] && echo "SELFTEST OK" || { echo "SELFTEST FALHOU ($fails)"; exit 1; }
