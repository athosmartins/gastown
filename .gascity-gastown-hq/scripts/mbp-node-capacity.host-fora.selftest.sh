#!/usr/bin/env bash
# mbp-node-capacity.host-fora.selftest.sh — o teste que REPRODUZ o ga-62olujp: o oráculo do MBP não pode ler como «0 vivas» um host que NÃO respondeu à lista.
#
# Contents
#   O bug · O que o teste prova · Como rodar
#
# O BUG  O MBP é um host `sleeps` (notebook): quando o ssh dele não responde e não há sessão nossa registrada, o `gc-session-ssh list-running` o tira da lista EM SILÊNCIO (rc 0, nada no stdout nem no stderr), porque
#   o engine só quer saber das sessões que existem e um notebook fora do ar não derruba a lista do servidor. O oráculo (ga-kx08xop) conta as sessões do MBP por esse mesmo comando e lê «rc 0 e nada impresso» como «o host
#   respondeu e não tem sessão nossa»: com o gate dizendo «saudável» no mesmo instante em que o ssh da lista falha (ou lê o fato «host fora» guardado há segundos), ele devolve `node` com todas as vagas sobre um MBP que
#   não respondeu, e o despachante tenta abrir sessão num host que não está lá.
# O QUE O TESTE PROVA  Hermético: o oráculo e o provider são os REAIS (a lista padrão do oráculo, sem MBP_NODE_HOST_SESSIONS_CMD); só o `ssh` (GC_SSH_BIN) e o gate (MBP_NODE_GATE_CMD, sempre «livre») são falsos.
#   Vermelhos hoje (host `sleeps`, nada registrado, o gate libera): R1 ssh sai 255 · R2 o 2º pedido lê o fato «host fora» guardado pelo 1º (ssh nem tentado) · R3 o ssh estoura o prazo → todos têm de dar `unknown`
#   (rc 2, razão `sessoes_*`, sem número de vagas), nunca `node`.
#   Controles (verdes hoje e depois): K1 host de pé sem sessão → `node` com as 4 vagas (o MBP ocioso é o objetivo do ga-kx08xop) · K2 host de pé com 2 sessões → 2 vagas · K3 host fora COM uma sessão registrada → `unknown` ·
#   K4 o `list-running` PURO (o que o engine lê) com o host fora e nada registrado segue rc 0 e mudo: o contrato do engine não muda · K5 com o host fora, 6 pedidos seguidos não enchem o session-ssh.log (ga-mswg06s).
# COMO RODAR: bash scripts/mbp-node-capacity.host-fora.selftest.sh   (macOS /bin/bash 3.2 e Linux; precisa de jq e python3)
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"
ORACLE="$HERE/mbp-node-capacity.py"
PROV="$HERE/gc-session-ssh"
T=$(mktemp -d "${TMPDIR:-/tmp}/mbp-node-hostfora.XXXXXX")
trap 'find "$T" -mindepth 1 -delete 2>/dev/null; rmdir "$T" 2>/dev/null' EXIT
command -v jq >/dev/null 2>&1 || { echo "jq ausente"; exit 2; }
n=0; fails=0; red=""
ok()  { n=$((n+1)); echo "ok   $1"; }
bad() { n=$((n+1)); echo "FAIL $1"; fails=$((fails+1)); red="${red:+$red,}${1%% *}"; }

mkdir -p "$T/home" "$T/state"
# o ssh falso: lê o script que o provider manda e responde conforme o modo guardado em $T/mode (down = a conexão não sai, rc 255; hang = não responde no prazo; up = o host responde com as sessões de $STUB_NAMES)
cat > "$T/ssh" <<'SHEOF'
#!/bin/sh
cat >/dev/null
case "$(cat "$STUB_MODE")" in
  down) echo "ssh: connect to host fakembp port 22: Operation timed out" >&2; exit 255 ;;
  hang) sleep 4 ;;
  up)   echo "@@GC-BEGIN@@"; [ -z "${STUB_NAMES:-}" ] || printf '%s\n' $STUB_NAMES; echo "@@GC-END@@"; exit 0 ;;
esac
SHEOF
cat > "$T/gate.sh" <<'SHEOF'
#!/bin/sh
printf '%s' '{"cap":4,"host":"mbp","ok":true,"reason":"Athos fora e MBP saudável","slot_cap":8,"mem_free_pct":52}'
SHEOF
chmod +x "$T/ssh" "$T/gate.sh"
# o MBP da config: notebook (sleeps exige presence_gate, gui_agent e session_env); `timeout` 1 s para o caso do ssh que não responde não esperar 25 s
cat > "$T/cfg.json" <<'JEOF'
{"default_host":"mbp","hosts":{"mbp":{"ssh":"fakembp","cap":4,"remote_root":"/Users/athos/gt-remote","remote_home":"/Users/athos","socket":"gc-remote","mini_home":"/Users/test",
 "presence_gate":true,"sleeps":true,"gui_agent":true,"session_env":{"path":["/usr/bin","/bin"],"claude":"/usr/local/bin/claude"},"timeout":1}}}
JEOF
export HOME="$T/home" GC_SSH_CONFIG="$T/cfg.json" GC_EXEC_STATE_DIR="$T/state" GC_SSH_BIN="$T/ssh" STUB_MODE="$T/mode"
unset GC_SSH_HOST GC_SSH_DRYRUN MBP_NODE_HOST_SESSIONS_CMD MBP_NODE_GATE_TIMEOUT_S MBP_NODE_HOST_SESSIONS_TIMEOUT_S
export MBP_NODE_GATE_CMD="[\"$T/gate.sh\"]"

fresh() { find "$T/state" -mindepth 1 -delete 2>/dev/null; echo "$1" > "$T/mode"; }   # estado do provider limpo (registro, cache, fato «host fora», log) e o modo do ssh
register() { mkdir -p "$T/state/mbp/running"; : > "$T/state/mbp/running/$1"; }       # uma sessão nossa no registro do provider
OUT=""; RC=0
oracle() { OUT=$(python3 -I "$ORACLE" --json verdict 2>/dev/null); RC=$?; }
jget() { printf '%s' "$OUT" | jq -r ".$1 // \"\"" 2>/dev/null; }
# unknown <id> <rótulo>: o oráculo disse «não sei» (rc 2, razão sessoes_*) e NÃO prometeu vaga nenhuma
unknown() {
  local why=""
  [ "$RC" = 2 ] || why="rc=$RC (esperado 2)"
  [ "$(jget verdict)" = unknown ] || why="$why verdict=$(jget verdict) (esperado unknown)"
  case "$(jget reason)" in sessoes_*) ;; *) why="$why reason=$(jget reason) (esperado sessoes_*)" ;; esac
  [ -z "$(jget free)" ] || why="$why free=$(jget free) (esperado nenhum número de vagas)"
  if [ -n "$why" ]; then bad "$1 $2 ::$why :: $(printf '%s' "$OUT" | cut -c1-200)"; else ok "$1 $2"; fi
}
node() { # node <id> <rótulo> <vagas esperadas>
  local why=""
  [ "$RC" = 0 ] || why="rc=$RC (esperado 0)"
  [ "$(jget verdict)" = node ] || why="$why verdict=$(jget verdict) (esperado node)"
  [ "$(jget free)" = "$3" ] || why="$why free=$(jget free) (esperado $3)"
  if [ -n "$why" ]; then bad "$1 $2 ::$why :: $(printf '%s' "$OUT" | cut -c1-200)"; else ok "$1 $2"; fi
}

# ---- vermelhos hoje: o host `sleeps` NÃO respondeu e nada está registrado → o oráculo não sabe, e diz que não sabe
fresh down; oracle
unknown R1 "ssh sai 255 (host fora), nada registrado, gate libera: unknown, não '0 vivas'"
fresh down; oracle; oracle
unknown R2 "o 2º pedido lê o fato 'host fora' guardado pelo 1º (o ssh nem é tentado): unknown"
fresh hang; oracle
unknown R3 "o ssh não responde no prazo (1 s), nada registrado: unknown"

# ---- controles: o que não pode mudar
fresh up; STUB_NAMES="" oracle
node K1 "host de pé SEM sessão: node com as 4 vagas (o MBP ocioso continua recebendo bead)" 4
fresh up; STUB_NAMES="wa-worker-remote-mbp-1 wa-worker-remote-mbp-2" oracle
node K2 "host de pé com 2 sessões: 2 vagas" 2
fresh down; register wa-worker-remote-mbp-1; oracle
unknown K3 "host fora COM uma sessão nossa registrada: unknown (já era assim)"
# K4: o engine lê o list-running PURO (sem o modo do oráculo): host `sleeps` fora e nada registrado sai da lista em silêncio, como o contrato sempre disse
fresh down
OUTK4=$(GC_SSH_HOST=mbp python3 -I "$PROV" list-running "" 2>"$T/k4.err"); RCK4=$?
[ "$RCK4" = 0 ] && [ -z "$OUTK4" ] && [ ! -s "$T/k4.err" ] && ok "K4 list-running puro com o host fora e nada registrado: rc 0, sem stdout nem stderr (contrato do engine)" || bad "K4 list-running puro mudou: rc=$RCK4 stdout='$OUTK4' stderr='$(head -c 120 "$T/k4.err")'"
# K5: 6 pedidos seguidos com o host fora gravam poucas linhas no log (o fato guardado não repete a linha a cada chamada, ga-mswg06s)
fresh down; for _ in 1 2 3 4 5 6; do oracle; done
LOGN=$(wc -l < "$T/state/mbp/session-ssh.log" 2>/dev/null | tr -d ' ')
[ "${LOGN:-0}" -le 2 ] && ok "K5 6 pedidos com o host fora: ${LOGN:-0} linha(s) no session-ssh.log (no máximo 2)" || bad "K5 o log encheu: $LOGN linhas em 6 pedidos"

echo "---"; echo "$((n-fails))/$n ok"
[ $fails -eq 0 ] && echo "SELFTEST OK" || echo "SELFTEST FALHOU ($fails)"
echo "RESULTADO falhas=$fails de $n: ${red:-nenhuma}"   # sempre a ÚLTIMA linha: o `--expect` do repro-lock só lê as últimas 12 e ancora nela
[ $fails -eq 0 ]
