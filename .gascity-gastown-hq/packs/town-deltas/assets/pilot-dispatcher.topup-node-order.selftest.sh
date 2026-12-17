#!/usr/bin/env bash
# pilot-dispatcher.topup-node-order.selftest.sh — ga-r3jqo3p (gate-fix 1): a ORDEM das definições no pilot-dispatcher.sh REAL.
#
# Por que existe: pilot-dispatcher.topup-node-first.selftest.sh (travado) extrai só _pilot_pool_topup/_topup_node_first_try/_topup_node_first_max com awk e põe stubs nas outras cinco peças — num harness assim toda peça «existe». Em
# produção o dispatcher é UM script linear, lido do começo ao fim a cada varredura, e `_pilot_pool_topup "wa-worker"` roda no nível de cima ANTES de qualquer função definida depois dele. O gancho do nó (_pilot_wa_node_decide,
# _pilot_wa_node_adopt, _pilot_wa_node_unadopt e o que eles chamam) estava definido ~2.500 linhas ABAIXO da chamada: a guarda `declare -F` de _topup_node_first_try dizia «ausente», voltava 1 em silêncio e o nó nunca era perguntado
# (o mini abria a sessão como antes do conserto; gate_run ga-wv26z1u). O teste travado ficou verde o tempo todo porque não enxerga a ordem.
#
# O QUE PROVA, no arquivo REAL (nada de stub para a ordem):
#   1. toda função da guarda `for _f in ...` de _topup_node_first_try, e todas as que elas chamam (o fecho transitivo, por nome), está definida UMA vez e ANTES da chamada de nível de cima `_pilot_pool_topup "wa-worker"`;
#   2. a sonda dinâmica: as definições que o bash teria executado ATÉ a chamada (só as funções de nível de cima com linha < chamada) bastam para `declare -F` achar as cinco peças da guarda;
#   3. peça ausente na hora da pergunta = AVISO (uma vez por varredura, com o nome da peça), INERTE (rc 1, _TNF_STOP=1, nada adotado, nada perguntado) — nunca o `return 1` mudo de antes;
#   4. (não-bloqueante do gate) a bead que o nó levou NÃO é perguntada de novo quando a releitura da fila ainda a devolve: a trava ga-qnarixf (_spawned_here) para o top-up do pool, sem mini e sem segunda pergunta.
# Variáveis: PILOT_DISPATCHER_PATH
set -uo pipefail
SELF_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
DISPATCHER="${PILOT_DISPATCHER_PATH:-$SELF_DIR/pilot-dispatcher.sh}"
PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); echo "  ✓ $*"; }
bad() { FAIL=$((FAIL+1)); echo "  ✗ $*"; }
[ -f "$DISPATCHER" ] || { echo "FATAL: dispatcher not found at $DISPATCHER" >&2; exit 2; }
. "$SELF_DIR/selftest-sandbox-path.lib.sh" || { echo "FATAL: cannot source $SELF_DIR/selftest-sandbox-path.lib.sh" >&2; exit 2; }

WORK="$(mktemp -d "${TMPDIR:-/tmp}/pilot-tno-selftest.XXXXXX")"
trap 'chmod -R u+rwX "$WORK" 2>/dev/null; rm -rf "$WORK"' EXIT

# ── 1. a ordem no arquivo real ──────────────────────────────────────────────────────────────────────────────────────────────────────────────
# order_report <arquivo>: imprime «CALL <linha>», «ROOTS <as peças da guarda>» e, por função do fecho, «OK nome linha» | «LATE nome linha» | «DUP nome l1,l2» | «MISSING nome». rc 2 = não consegui analisar (sem chamada, sem guarda).
# vazio (nenhuma chamada de nível de cima, nenhuma guarda `for _f in`) e falhou/ilegível (arquivo que o python não lê) → rc 2 e NADA de «OK»: o teste reprova (FATAL), nunca «a ordem está certa» por não ter achado nada.
order_report() {
  python3 -I - "$1" <<'PY'
import re, sys
try:
    L = open(sys.argv[1], encoding='utf-8').read().split('\n')
except OSError as e:
    print('FATAL cannot read', e); sys.exit(2)
defre = re.compile(r'^([A-Za-z_][A-Za-z0-9_]*)\(\) *\{')
defs = {}      # nome -> [(início, fim)]
cur = None
for i, l in enumerate(L, 1):
    m = defre.match(l)
    if m and cur is None:
        cur = (m.group(1), i)
    elif cur and l == '}':
        defs.setdefault(cur[0], []).append((cur[1], i)); cur = None
calls = [i for i, l in enumerate(L, 1) if l.startswith('_pilot_pool_topup "wa-worker"')]
if len(calls) != 1:
    print('FATAL chamadas de nível de cima de _pilot_pool_topup "wa-worker":', calls); sys.exit(2)
call = calls[0]
if '_topup_node_first_try' not in defs:
    print('FATAL _topup_node_first_try não existe'); sys.exit(2)
s, e = defs['_topup_node_first_try'][0]
body = '\n'.join(L[s - 1:e])
m = re.search(r'for _f in ([^;\n]+); do', body)
if not m:
    print('FATAL a guarda `for _f in ...` de _topup_node_first_try sumiu'); sys.exit(2)
roots = m.group(1).split()
names = set(defs)
word = re.compile(r'[A-Za-z_][A-Za-z0-9_]*')
def code(n):
    a, b = defs[n][0]
    return '\n'.join(re.sub(r'(^|\s)#.*$', '', x) for x in L[a - 1:b])
seen = set(); st = list(roots)
while st:
    n = st.pop()
    if n in seen: continue
    seen.add(n)
    if n in defs:
        st += [w for w in word.findall(code(n)) if w in names and w != n and w not in seen]
print('CALL', call)
print('ROOTS', ' '.join(roots))
for n in sorted(seen, key=lambda x: (defs[x][0][0] if x in defs else 10**9, x)):
    if n not in defs: print('MISSING', n); continue
    ls = [a for a, _ in defs[n]]
    if len(ls) != 1: print('DUP', n, ','.join(map(str, ls)))
    elif ls[0] >= call: print('LATE', n, ls[0])
    else: print('OK', n, ls[0])
PY
}

echo "── a ordem no pilot-dispatcher.sh real: toda peça do gancho do nó definida ANTES da chamada do top-up"
REP="$WORK/order.txt"
order_report "$DISPATCHER" > "$REP" 2>&1; rc=$?
if [ "$rc" != 0 ]; then
  bad "não consegui analisar a ordem do dispatcher (rc=$rc): $(head -3 "$REP" | tr '\n' ' ')"
else
  CALL="$(awk '$1=="CALL"{print $2}' "$REP")"
  n_ok=$(grep -c '^OK ' "$REP" || true)
  late="$(grep -E '^(LATE|DUP|MISSING) ' "$REP" | tr '\n' ';')"
  [ "$n_ok" -ge 5 ] && ok "o fecho do gancho tem $n_ok funções (≥ as 5 da guarda); chamada do top-up na linha $CALL" || bad "o fecho do gancho tem só $n_ok funções: a análise não achou as peças ($(head -3 "$REP" | tr '\n' ' '))"
  [ -z "$late" ] && ok "nenhuma peça do fecho fica DEPOIS da chamada (nem duplicada, nem ausente)" || bad "peças fora de ordem (definidas na linha ≥ $CALL, duplicadas ou ausentes): $late"
  for _f in $(awk '$1=="ROOTS"{for(i=2;i<=NF;i++)print $i}' "$REP"); do
    grep -qE "^OK $_f " "$REP" && ok "peça da guarda $_f: definida antes da chamada" || bad "peça da guarda $_f NÃO está definida antes da chamada ($(grep -E " $_f( |\$)" "$REP" | head -1))"
  done
fi

# ── 2. a sonda dinâmica: o que o bash executaria até a chamada ──────────────────────────────────────────────────────────────────────────────
echo "── a sonda dinâmica: as funções que existem na linha da chamada achadas por declare -F"
CALL="$(awk '$1=="CALL"{print $2}' "$REP" 2>/dev/null)"; ROOTS="$(awk '$1=="ROOTS"{for(i=2;i<=NF;i++)print $i}' "$REP" 2>/dev/null)"
case "$CALL" in ''|*[!0-9]*) bad "sem a linha da chamada, a sonda dinâmica não roda" ;; *)
  # só as DEFINIÇÕES de nível de cima com linha < chamada (o resto do script, que faz coisa de verdade, não roda aqui)
  head -n "$((CALL - 1))" "$DISPATCHER" | awk '/^[A-Za-z_][A-Za-z0-9_]*\(\) *\{/{f=1} f{print} f&&/^}$/{f=0}' > "$WORK/prefix-fns.sh"
  [ -s "$WORK/prefix-fns.sh" ] || bad "nenhuma função de nível de cima antes da chamada (extração vazia)"
  miss="$( ( set +eu; . "$WORK/prefix-fns.sh" >/dev/null 2>&1; for f in $ROOTS; do declare -F "$f" >/dev/null 2>&1 || printf '%s ' "$f"; done ) )"
  [ -n "$ROOTS" ] && [ -z "$miss" ] && ok "as 5 peças da guarda existem quando o top-up de nível de cima roda" || bad "peças da guarda que NÃO existem quando o top-up roda: ${miss:-<lista da guarda vazia>}" ;;
esac

# ── 3. peça ausente = aviso uma vez por varredura + INERTE ──────────────────────────────────────────────────────────────────────────────────
echo "── peça do gancho ausente: aviso (uma vez), inerte — nunca um return 1 mudo"
fn_src() { awk -v n="$1" '$0 ~ "^"n"\\(\\) *\\{"{f=1} f{print} f&&/^}$/{exit}' "$DISPATCHER"; }
FUNC_TRY="$(fn_src _topup_node_first_try)"
[ -n "$FUNC_TRY" ] || { echo "FATAL: _topup_node_first_try() not found in $DISPATCHER" >&2; exit 2; }
# try_run <peça que falta|none> <peça que falta na 2ª chamada|none>: roda _topup_node_first_try duas vezes (a mesma «varredura» = o mesmo shell) com as 5 peças stubbadas menos a(s) que faltam
try_run() {
  local miss1="$1" miss2="$2"
  : > "$WORK/t.lines"; : > "$WORK/t.calls"; : > "$WORK/t.out"
  (
    PILOT_WA_NODE_ROUTE=auto; unset PILOT_WA_NODE_SPAWN _TNF_MISSING_WARNED
    log()  { echo "LOG $*" >> "$WORK/t.lines"; }
    warn() { echo "WARN $*" >> "$WORK/t.lines"; }
    eval "$FUNC_TRY"
    _stubs() {
      local _skip="$1" _n
      for _n in _topup_pending_store _pilot_wa_node_adopt _pilot_wa_node_unadopt _pilot_wa_node_decide _pilot_node_breaker_open; do unset -f "$_n"; done
      [ "$_skip" = _topup_pending_store ]     || _topup_pending_store() { echo "STORE $*" >> "$WORK/t.calls"; printf '%s' "$WORK/store"; }
      [ "$_skip" = _pilot_wa_node_adopt ]     || _pilot_wa_node_adopt() { echo "ADOPT $*" >> "$WORK/t.calls"; return 0; }
      [ "$_skip" = _pilot_wa_node_unadopt ]   || _pilot_wa_node_unadopt() { echo "UNADOPT $*" >> "$WORK/t.calls"; return 0; }
      [ "$_skip" = _pilot_wa_node_decide ]    || _pilot_wa_node_decide() { echo "DECIDE $*" >> "$WORK/t.calls"; return 1; }
      [ "$_skip" = _pilot_node_breaker_open ] || _pilot_node_breaker_open() { return 1; }
    }
    _stubs "$miss1"; _topup_node_first_try wa-worker wa-x1; echo "rc1=$? stop1=${_TNF_STOP:-?}" >> "$WORK/t.out"
    _stubs "$miss2"; _topup_node_first_try wa-worker wa-x2; echo "rc2=$? stop2=${_TNF_STOP:-?}" >> "$WORK/t.out"
  ) >/dev/null 2>&1
}
nwarn() { grep -c '^WARN ga-r3jqo3p: .* ausente' "$WORK/t.lines" || true; }

try_run _pilot_wa_node_decide _pilot_wa_node_decide
[ "$(nwarn)" = 1 ] && ok "decide ausente nas duas perguntas da varredura: UM aviso (não um por bead)" || bad "esperava 1 aviso de peça ausente, deu $(nwarn): $(cat "$WORK/t.lines" | head -3)"
grep -q '^WARN ga-r3jqo3p: _pilot_wa_node_decide ausente' "$WORK/t.lines" && ok "o aviso diz QUAL peça falta (_pilot_wa_node_decide) e que o nó não é perguntado" || bad "o aviso não nomeia a peça: $(head -2 "$WORK/t.lines")"
grep -q 'NÃO pergunta ao nó' "$WORK/t.lines" && ok "o aviso diz o efeito (o top-up NÃO pergunta ao nó)" || bad "o aviso não diz o efeito"
grep -q '^rc1=1 stop1=1$' "$WORK/t.out" && grep -q '^rc2=1 stop2=1$' "$WORK/t.out" && ok "INERTE: rc 1 e _TNF_STOP=1 nas duas (o mini abre como antes e o top-up para de perguntar)" || bad "retorno errado com peça ausente: $(tr '\n' ' ' < "$WORK/t.out")"
! grep -qE '^(ADOPT|DECIDE) ' "$WORK/t.calls" && ok "nada adotado e nada perguntado (a guarda vem antes de qualquer escrita)" || bad "escreveu/perguntou com uma peça ausente: $(tr '\n' ' ' < "$WORK/t.calls")"

try_run _pilot_wa_node_adopt _topup_pending_store
[ "$(nwarn)" = 1 ] && ok "duas peças DIFERENTES ausentes na mesma varredura: ainda UM aviso só" || bad "esperava 1 aviso para duas peças ausentes na mesma varredura, deu $(nwarn)"
grep -q '^WARN ga-r3jqo3p: _pilot_wa_node_adopt ausente' "$WORK/t.lines" && ok "o aviso é o da PRIMEIRA peça que falhou" || bad "o aviso não é o da primeira peça: $(head -2 "$WORK/t.lines")"

try_run none none
[ "$(nwarn)" = 0 ] && ok "com as 5 peças definidas: nenhum aviso de ausência" || bad "avisou ausência com as 5 peças definidas: $(head -2 "$WORK/t.lines")"
[ "$(grep -c '^ADOPT ' "$WORK/t.calls" || true)" = 2 ] && [ "$(grep -c '^DECIDE ' "$WORK/t.calls" || true)" = 2 ] && ok "com as 5 peças definidas o nó é adotado e perguntado (2 beads, 2 perguntas)" || bad "o gancho não rodou com as peças definidas: $(tr '\n' ' ' < "$WORK/t.calls")"

# ── 4. a releitura que ainda devolve a bead que o nó levou ────────────────────────────────────────────────────────────────────────────────────
echo "── o nó levou a bead e a fila ainda a devolve: não pergunta de novo, não abre sessão no mini (ga-qnarixf)"
fn_need() { local s; s="$(fn_src "$1")"; [ -n "$s" ] || { echo "FATAL: $1() not found in $DISPATCHER" >&2; exit 2; }; printf '%s' "$s"; }
FUNC_JSON="$(fn_need gc_json_or_unknown)"; FUNC_LIVE="$(fn_need _pilot_live_session_count)"; FUNC_VSC="$(fn_need _pilot_variable_session_count)"; FUNC_GVSC="$(fn_need gc_variable_session_count)"
FUNC_SLOW="$(fn_need _pilot_slow_spawn_budget_spent)"; FUNC_TIMING="$(fn_need _pilot_note_spawn_timing)"; FUNC_TOPSPAWN="$(fn_need _pilot_topup_spawn)"; FUNC_TOPUP="$(fn_need _pilot_pool_topup)"
FUNC_NF_MAX="$(fn_need _topup_node_first_max)"
mkdir -p "$WORK/bin"
cat > "$WORK/bin/gc" <<'EOF'
#!/usr/bin/env bash
W="${SELFTEST_WORK:?}"
case "$*" in
  *"session list"*) printf '{"sessions":[]}'; exit 0 ;;
  *"session new"*) echo "$*" >> "$W/new.log"; exit 0 ;;
esac
exit 0
EOF
printf '#!/usr/bin/env bash\nexit 0\n' > "$WORK/bin/bd"
chmod +x "$WORK/bin/gc" "$WORK/bin/bd"
sandbox_path_init "$WORK" jq timeout mkdir dirname cat date grep sed || exit 2
: > "$WORK/calls.txt"; : > "$WORK/lines.txt"; rm -f "$WORK/new.log"
(
  PATH="$SANDBOX_PATH"; SELFTEST_WORK="$WORK"; export SELFTEST_WORK
  GC_CITY="test-city"; DRY_RUN=0; GC_VARIABLE_SESSION_MAX=99
  PILOT_DOLT_SATURATED_AT_START=0; PILOT_SPAWN_TIMEOUT_SECS=5; PILOT_TOPUP_RETRY_DELAY_SECS=0; PILOT_SESSION_LIST_TIMEOUT_SECS=5
  unset GC_VARIABLE_SESSION_COUNT_OVERRIDE PILOT_TEST_WA_WORKER_LIVE_COUNT PILOT_TEST_PS_WORKER_LIVE_COUNT PILOT_TEST_LOCAL_BUILDER_COUNT PILOT_LOCAL_BUILDER_MAX PILOT_TOPUP_NODE_MAX
  PILOT_WA_NODE_ROUTE=auto
  log()  { echo "LOG $*" >> "$WORK/lines.txt"; }
  warn() { echo "WARN $*" >> "$WORK/lines.txt"; }
  for _f in "$FUNC_JSON" "$FUNC_LIVE" "$FUNC_VSC" "$FUNC_GVSC" "$FUNC_SLOW" "$FUNC_TIMING" "$FUNC_TOPSPAWN" "$FUNC_TOPUP" "$FUNC_TRY" "$FUNC_NF_MAX"; do eval "$_f"; done
  # a fila NUNCA avança: depois do nó levar wa-pend1 a releitura devolve wa-pend1 de novo (o que o gate apontou como dependência implícita)
  PILOT_TEST_WA_WORKER_TOPUP_PENDING="wa-pend1"; PILOT_TEST_PS_WORKER_TOPUP_PENDING=""
  _topup_bind_after_spawn() { echo "BIND $*" >> "$WORK/calls.txt"; return 0; }
  _topup_pending_store() { printf '%s' "$WORK/store"; }
  _pilot_wa_node_adopt() { echo "ADOPT $*" >> "$WORK/calls.txt"; return 0; }
  _pilot_wa_node_unadopt() { echo "UNADOPT $*" >> "$WORK/calls.txt"; return 0; }
  _pilot_node_breaker_open() { return 1; }
  _pilot_wa_node_decide() { echo "DECIDE $*" >> "$WORK/calls.txt"; _PWN_APPLY_RC=""; return 0; }
  _pilot_pool_topup wa-worker 4
) >/dev/null 2>&1
[ "$(grep -c '^DECIDE ' "$WORK/calls.txt" || true)" = 1 ] && ok "o nó foi perguntado UMA vez pela bead que a fila continuou devolvendo" || bad "perguntou ao nó $(grep -c '^DECIDE ' "$WORK/calls.txt" || true) vezes pela mesma bead"
[ ! -s "$WORK/new.log" ] && ok "nenhuma sessão do mini aberta (a bead é do nó)" || bad "abriu sessão no mini para a bead que o nó levou: $(cat "$WORK/new.log")"
grep -q 'ga-qnarixf: pool top-up NOT opening a second' "$WORK/lines.txt" && ok "a trava ga-qnarixf parou o top-up com o aviso (a releitura não pode virar uma 2ª pergunta nem um spawn)" || bad "a trava ga-qnarixf não parou o laço: $(head -3 "$WORK/lines.txt")"

echo "── $PASS ok, $FAIL falhas"
[ "$FAIL" = 0 ]
