#!/usr/bin/env bash
# pilot-dispatcher.topup-node-first-order.selftest.sh — ga-r3jqo3p (gate ga-wv26z1u, 15/12): a ORDEM em que o dispatcher define o gancho do nó
#
## Contents
# · O que o gate achou · O que prova (três camadas) · Variáveis
#
# O QUE O GATE ACHOU no conserto «o top-up do wa-worker passa pelo node-first» (de7a3cc5b): o dispatcher é UM script linear, um processo novo por varredura (launchd), e o bash só conhece uma função depois de executar a linha que a define.
# O top-up roda no nível de topo (as duas chamadas de _pilot_pool_topup) e as peças do gancho do nó (_pilot_wa_node_decide, _pilot_wa_node_adopt, _pilot_wa_node_unadopt e tudo o que elas chamam) eram definidas MAIS ABAIXO no arquivo:
# na hora da pergunta elas não existiam, o `declare -F` de _topup_node_first_try falhava a cada varredura e o conserto era um NO-OP silencioso (o mini abria a sessão como antes: 36 spawns/dia com o Hetzner em 0/10).
# O teste travado (pilot-dispatcher.topup-node-first.selftest.sh) extrai as funções e INVENTA as cinco peças do gancho antes de rodar: ele nunca vê a ordem em que o ARQUIVO DE VERDADE as define. Este vê.
#
# O QUE PROVA (três camadas; TNF_ORDER_ONLY=static|dynamic|warn roda só uma, vazio roda as três):
#   static  no ARQUIVO REAL: toda função alcançável a partir de _topup_node_first_try (o fechamento de chamadas, não só as cinco que o laço de `declare -F` lista) tem a 1ª definição ANTES da 1ª chamada de topo de _pilot_pool_topup.
#   dynamic no PROCESSO REAL: o dispatcher CORTADO na chamada de topo (só existe o que já foi executado ali: a condição de produção, com `set -euo pipefail` e tudo) com bd, gc e os despachantes do nó falsos. No modo pilot (o do plist):
#           o nó aceitando = o mini NÃO abre sessão e o alias do nó recebe a sessão; o nó recusando ou cheio = o mini abre como sempre e a rota volta; a bead com o rótulo de veto node:never NÃO vai ao nó (o veto vale no top-up);
#           com o mini 16 ligado a cadeia 16 → Hetzner funciona;
#           a bead que o nó levou e que a leitura devolve de novo não vira sessão do mini (a guarda ga-qnarixf do laço); e nenhuma linha de «função ausente» aparece em cenário nenhum.
#   warn    a peça do gancho que NÃO existe deixa UMA linha de aviso com o nome dela (nada escrito, o mini abre como antes): o terceiro estado «não consegui saber» nunca mais se disfarça de «o nó recusou».
# Variáveis: PILOT_DISPATCHER_PATH · TNF_ORDER_ONLY
set -uo pipefail
SELF_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
DISPATCHER="${PILOT_DISPATCHER_PATH:-$SELF_DIR/pilot-dispatcher.sh}"
ONLY="${TNF_ORDER_ONLY:-}"
case "$ONLY" in ''|static|dynamic|warn) ;; *) echo "FATAL: TNF_ORDER_ONLY='$ONLY' (esperava static, dynamic ou warn)" >&2; exit 2 ;; esac
PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); echo "  ✓ $*"; }
bad() { FAIL=$((FAIL+1)); echo "  ✗ $*"; }
want() { [ -z "$ONLY" ] || [ "$ONLY" = "$1" ]; }
[ -f "$DISPATCHER" ] || { echo "FATAL: dispatcher not found at $DISPATCHER" >&2; exit 2; }
. "$SELF_DIR/selftest-sandbox-path.lib.sh" || { echo "FATAL: cannot source $SELF_DIR/selftest-sandbox-path.lib.sh" >&2; exit 2; }

WORK="$(mktemp -d "${TMPDIR:-/tmp}/pilot-tnf-order.XXXXXX")"
trap 'chmod -R u+rwX "$WORK" 2>/dev/null; rm -rf "$WORK"' EXIT

# ══════════════════════════════════════ estático ══════════════════════════════════════
if want static; then
echo "── estático: o que o top-up precisa existe ANTES da 1ª chamada de topo (o fechamento de chamadas, no arquivo de verdade)"
# vazio (python sem nenhuma linha OK/FAIL) → reprova adiante; falhou/ilegível (python ausente ou que saiu com erro, arquivo que não abre) → reprova também: «não consegui saber» nunca vira «em ordem»
# o programa vai para um arquivo: um heredoc dentro de $(...) com aspas ou parênteses sem par é erro de sintaxe no bash 3.2 do macOS (verificado em 15/12; o bash 5 aceita), e os selftests rodam nos dois
cat > "$WORK/static-order.py" <<'PYEOF'
import re
import sys

path = sys.argv[1]
try:
    # vazio (arquivo sem linhas) → sem chamada de topo → FAIL abaixo; falhou/ilegível (não abre) → FAIL com o motivo, nunca «em ordem»
    lines = open(path, encoding="utf-8", errors="replace").read().split("\n")
except OSError as e:
    print("FAIL não consegui ler o dispatcher (%s): não sei dizer se está em ordem" % e)
    sys.exit(0)

DEF = re.compile(r'^(?:function\s+)?([A-Za-z_][A-Za-z0-9_]*)\s*\(\)\s*\{')
defs, cur = {}, None
for idx, ln in enumerate(lines, 1):
    if cur is None:
        m = DEF.match(ln)
        if not m:
            continue
        if ln.count('{') == ln.count('}') and ln.rstrip().endswith('}'):
            defs.setdefault(m.group(1), []).append((idx, idx))   # função de uma linha só
        else:
            cur = (m.group(1), idx)
    elif ln.startswith('}'):
        defs.setdefault(cur[0], []).append((cur[1], idx))
        cur = None

# vazio (nenhuma chamada de topo) → FAIL: o teste não sabe onde o top-up roda; falhou/ilegível → o mesmo
call = next((i for i, ln in enumerate(lines, 1) if re.match(r'^_pilot_pool_topup[ \t]+"wa-worker"', ln)), None)
if call is None:
    print('FAIL não achei a chamada de topo `_pilot_pool_topup "wa-worker"` no dispatcher: não sei onde o top-up roda')
    sys.exit(0)
ROOT = "_topup_node_first_try"
if ROOT not in defs:
    print("FAIL %s não existe no dispatcher: o top-up não tem a pergunta ao nó" % ROOT)
    sys.exit(0)

# fechamento de chamadas: todo nome de função do arquivo que aparece no corpo (fora de comentário de linha inteira) de uma função já alcançada.
# Aproxima POR CIMA (um nome citado numa mensagem de log também conta): mover uma definição para antes é sempre inofensivo, esquecer uma é o defeito.
TOK = re.compile(r'(?<![A-Za-z0-9_$\-./])([A-Za-z_][A-Za-z0-9_]*)(?![A-Za-z0-9_\-/.])')


def callees(name):
    out = set()
    for a, b in defs[name]:
        for ln in lines[a - 1:b]:
            if ln.lstrip().startswith('#'):
                continue
            for t in TOK.findall(ln):
                if t in defs and t != name:
                    out.add(t)
    return out


seen, stack = set(), [ROOT]
while stack:
    n = stack.pop()
    if n in seen:
        continue
    seen.add(n)
    stack.extend(sorted(callees(n) - seen))


def first_def(n):
    return min(a for a, _ in defs[n])


# o piso de sanidade: peças FUNDAS que o gancho chama (o veto de rótulo, a reserva, o 16, a abertura da sessão, a leitura de estado) têm de estar no fechamento; se não estiverem, a análise ficou cega e o teste não prova nada
DEEP = ["_pilot_node_first_veto", "_pilot_node_reserved_for", "_pilot_mini16_node_try", "_pilot_node_remote_open", "_pilot_wa_node_pass_state"]
blind = [d for d in DEEP if d not in seen]
if blind:
    print("FAIL o fechamento de chamadas não enxerga %s (o que o gancho chama): a análise ficou cega, o teste não prova nada" % ", ".join(blind))
late = sorted((first_def(n), n) for n in seen if first_def(n) > call)
for ln, n in late:
    print("FAIL %s é definida na linha %d, DEPOIS da chamada de topo do top-up (linha %d): na hora da pergunta ao nó ela não existe" % (n, ln, call))
if not blind and not late:
    print("OK as %d funções alcançáveis de %s são todas definidas antes da chamada de topo (linha %d); a última, na linha %d" % (len(seen), ROOT, call, max(first_def(n) for n in seen)))
PYEOF
ST_OUT="$(python3 -I "$WORK/static-order.py" "$DISPATCHER" 2>&1)" || ST_OUT="$ST_OUT"$'\n'"FAIL o python3 saiu com erro (veja acima)"
if printf '%s\n' "$ST_OUT" | grep -q '^FAIL'; then
  ST_FAILS="$(printf '%s\n' "$ST_OUT" | grep '^FAIL')"
  while IFS= read -r _l; do bad "${_l#FAIL }"; done <<< "$ST_FAILS"
elif printf '%s\n' "$ST_OUT" | grep -q '^OK '; then
  ok "$(printf '%s\n' "$ST_OUT" | grep -m1 '^OK ' | sed 's/^OK //')"
else
  bad "a análise estática não respondeu (saída: $(printf '%s' "$ST_OUT" | head -c 200))"
fi
fi

# ══════════════════════════════════════ dinâmico ══════════════════════════════════════
if want dynamic; then
echo "── dinâmico: o dispatcher de verdade CORTADO na chamada de topo (o que existe ali é o que existe em produção)"
# vazio (a chamada de topo não está no arquivo) → nenhum cenário roda e o teste reprova; falhou/ilegível (grep sem número) → o mesmo
CALL_LINE="$(grep -nE '^_pilot_pool_topup[[:space:]]+"wa-worker"' "$DISPATCHER" | head -1 | cut -d: -f1)"
case "$CALL_LINE" in ''|*[!0-9]*) bad "não achei a chamada de topo de _pilot_pool_topup \"wa-worker\" no dispatcher (linha='$CALL_LINE'): não há onde cortar"; CALL_LINE="" ;; esac
fi
if want dynamic && [ -n "${CALL_LINE:-}" ]; then
# os irmãos do dispatcher (ele os acha pelo diretório do PRÓPRIO arquivo): um link para cada um, e o dispatcher cortado no lugar do original. O corte fica uma linha depois da 2ª chamada (ps-worker).
FARM="$WORK/assets"; mkdir -p "$FARM"
for _e in "$SELF_DIR"/* "$SELF_DIR"/.[!.]*; do
  [ -e "$_e" ] || continue
  _b="$(basename "$_e")"; [ "$_b" = pilot-dispatcher.sh ] && continue
  ln -s "$_e" "$FARM/$_b" 2>/dev/null || true
done
head -n "$((CALL_LINE + 1))" "$DISPATCHER" > "$FARM/pilot-dispatcher.sh"

# run_prefix <nome> [CHAVE=VALOR ...] — uma varredura do dispatcher cortado numa cidade-fixture nova. Chaves que o cenário pode pôr: WND_RC (rc do despachante do Hetzner), M16_RC (rc do despachante do 16), M16_ON=1 (liga a bandeira do 16),
# SPAWN (pilot|pool; padrão pilot, o do plist). Deixa: PFX_RC (rc do processo), LOGF (o log), GCC (as chamadas do gc), BDC (as do bd e dos despachantes).
run_prefix() {
  local name="$1" T; shift
  T="$WORK/$name"
  mkdir -p "$T/bin" "$T/city/.gc/logs" "$T/city/scripts" "$T/state" "$T/home"
  cat > "$T/bin/gc" <<'GCEOF'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "${GC_CALL_LOG:?}"
case "$*" in
  *"session list"*) printf '{"sessions":[]}' ;;
  *"rig list"*) printf '{"rigs":[{"name":"gascity","path":"%s","hq":true}]}' "${FIXCITY:?}" ;;
  *"session new"*) printf '{"session_id":"sess-test1"}' ;;
esac
exit 0
GCEOF
  # a bead wa-tnf1 muda de cara conforme o que os despachantes falsos escrevem: «routed» (o carimbo do pool), «owner» (o alias do nó, que o apply do modo pilot grava com a marca pilot.wa_node_alias)
  cat > "$T/bin/bd" <<'BDEOF'
#!/usr/bin/env bash
W="${FIXWORK:?}"
printf 'BD %s\n' "$*" >> "$W/bd.calls"
case "$*" in
  *" show wa-tnf1"*)
    L='["story:approved"]'; [ ! -f "$W/labels" ] || L="$(cat "$W/labels")"
    if [ -f "$W/owner" ]; then
      a="$(cat "$W/owner")"
      printf '[{"id":"wa-tnf1","title":"bead de teste","status":"in_progress","assignee":"%s","priority":2,"labels":%s,"metadata":{"pilot.wa_node_alias":"%s"}}]' "$a" "$L" "$a"
    elif [ -f "$W/routed" ]; then
      printf '[{"id":"wa-tnf1","title":"bead de teste","status":"open","priority":2,"labels":%s,"metadata":{"gc.routed_to":"wa-worker"}}]' "$L"
    else
      printf '[{"id":"wa-tnf1","title":"bead de teste","status":"open","priority":2,"labels":%s,"metadata":{}}]' "$L"
    fi ;;
  *"update wa-tnf1 --unset-metadata gc.routed_to"*) rm -f "$W/routed" ;;
  *"update wa-tnf1 --set-metadata gc.routed_to=wa-worker"*) : > "$W/routed" ;;
  *" show "*) printf '{"error":"no issues found matching the provided IDs"}'; exit 1 ;;
  *" update "*|*" label "*|*" comment "*|*" close "*) : ;;
  *) printf '[]' ;;
esac
exit 0
BDEOF
  printf '#!/usr/bin/env bash\nexit 0\n' > "$T/bin/notify"
  cat > "$T/city/scripts/wa-node-dispatch.sh" <<'WNDEOF'
#!/usr/bin/env bash
W="${FIXWORK:?}"
printf 'WND %s [spawn=%s slots=%s]\n' "$*" "${WA_NODE_SPAWN:-}" "${WA_NODE_SLOTS:-}" >> "$W/bd.calls"
rc="${WND_RC:-0}"
if [ "$rc" = 0 ] && [ "$1" = apply ]; then printf 'wa-worker-remote-1' > "$W/owner"; fi
exit "$rc"
WNDEOF
  cat > "$T/city/scripts/mini16-node-dispatch.sh" <<'M16EOF'
#!/usr/bin/env bash
W="${FIXWORK:?}"
printf 'M16 %s\n' "$*" >> "$W/bd.calls"
rc="${M16_RC:-10}"
if [ "$rc" = 0 ] && [ "$1" = apply ]; then printf 'wa-worker-remote-mini16-1' > "$W/owner"; fi
exit "$rc"
M16EOF
  chmod +x "$T/bin/gc" "$T/bin/bd" "$T/bin/notify" "$T/city/scripts/wa-node-dispatch.sh" "$T/city/scripts/mini16-node-dispatch.sh"
  sandbox_path_init "$T" jq timeout git python3 || { echo "FATAL: no sandbox PATH for $name" >&2; exit 2; }
  : > "$T/gc.calls"; : > "$T/bd.calls"; : > "$T/routed"
  local _kv _m16on="" _wnd_rc=0 _m16_rc=10 _spawn=pilot
  for _kv in "$@"; do
    case "$_kv" in
      WND_RC=*) _wnd_rc="${_kv#WND_RC=}" ;;
      M16_RC=*) _m16_rc="${_kv#M16_RC=}" ;;
      M16_ON=1) _m16on=1 ;;
      SPAWN=*)  _spawn="${_kv#SPAWN=}" ;;
      LABELS=*) printf '%s' "${_kv#LABELS=}" > "$T/labels" ;;
    esac
  done
  [ -z "$_m16on" ] || : > "$T/city/.gc/pilot-remote-mini16.on"
  # vazio (o processo sai 0 sem log) → o cenário reprova nas asserções, que procuram linhas específicas; falhou/ilegível (o dispatcher morre: set -e, variável sem valor, função inexistente) → PFX_RC ≠ 0 e o cenário reprova
  env -i \
    DRAIN_WINDOW_OVERRIDE=OPEN \
    PATH="$SANDBOX_PATH" HOME="$T/home" TMPDIR="$T" \
    PILOT_RAM_LEVEL_FILE=/nonexistent-hermetic-ram-level \
    DISK_FREE_OVERRIDE_MB=100000 \
    PILOT_CITY_OVERRIDE="$T/city" PILOT_TEST_STATE="$T/state" \
    PILOT_DISPATCHABLE_FILE="$T/city/.gc/pilot-dispatchable.json" \
    PILOT_DOLT_LATENCY_OVERRIDE_MS=100 PILOT_DOLT_CPU_OVERRIDE=10 \
    PILOT_WA_WORKER_MAX=2 PILOT_PS_WORKER_MAX=1 PILOT_SPAWN_WA_WORKER=1 PILOT_SPAWN_PS_WORKER=1 \
    GC_VARIABLE_SESSION_MAX=15 PILOT_LOCAL_BUILDER_MAX=12 \
    PILOT_WA_NODE_ROUTE=auto PILOT_WA_NODE_SPAWN="$_spawn" PILOT_WA_NODE_SLOTS=8 \
    PILOT_TEST_WA_WORKER_LIVE_COUNT=0 PILOT_TEST_PS_WORKER_LIVE_COUNT=0 \
    PILOT_TEST_WA_WORKER_TOPUP_PENDING=wa-tnf1 PILOT_TEST_PS_WORKER_TOPUP_PENDING="" \
    GC_CALL_LOG="$T/gc.calls" FIXCITY="$T/city" FIXWORK="$T" WND_RC="$_wnd_rc" M16_RC="$_m16_rc" \
    timeout 120 bash "$FARM/pilot-dispatcher.sh" > "$T/out.txt" 2> "$T/err.txt"
  PFX_RC=$?
  LOGF="$T/city/.gc/logs/pilot-dispatcher.log"; GCC="$T/gc.calls"; BDC="$T/bd.calls"
  return 0
}
in_log() { grep -qF -- "$1" "$LOGF" 2>/dev/null; }
in_bd()  { grep -qF -- "$1" "$BDC" 2>/dev/null; }
n_gc()   { local n; n="$(grep -cE -- "$1" "$GCC" 2>/dev/null)" || n=0; echo "${n:-0}"; }
reached_topup() { in_log "ga-93yxc: pool top-up" || in_log "node-first (top-up)" || in_log "ga-r3jqo3p:"; }
common() {   # o que vale em TODO cenário: o processo terminou inteiro, chegou ao top-up e não registrou função ausente
  [ "$PFX_RC" = 0 ] && ok "$1: o dispatcher cortado terminou (rc 0) — nada abortou na hora da pergunta ao nó (set -e / variável sem valor / função inexistente)" || bad "$1: o dispatcher cortado saiu com rc=$PFX_RC (stderr: $(head -c 300 "$WORK/$2/err.txt" 2>/dev/null | tr '\n' ' '))"
  reached_topup && ok "$1: a varredura chegou ao top-up do pool" || bad "$1: a varredura NÃO chegou ao top-up (a fixture não prova nada; log: $(tail -2 "$LOGF" 2>/dev/null | cut -c1-160 | tr '\n' ' '))"
  ! in_log "AUSENTE" && ok "$1: nenhuma linha de função do gancho ausente" || bad "$1: o log registra função do gancho ausente: $(grep -F 'AUSENTE' "$LOGF" | head -1 | cut -c1-260)"
  # uma função que não existe, chamada onde o chamador lê o rc 127 como «não» (um `if f; then`, um `$(f)` sob `||`, onde o set -e não vale) some calada: o bash a denuncia («<função>: command not found»), e o dispatcher manda o stderr
  # para o PRÓPRIO log (exec >> "$LOG" 2>&1, logo no começo), então é o log que tem de estar limpo. vazio (log sem a frase) → ok; falhou/ilegível (o log não existe) → reprova: sem ele não sei dizer
  if [ -f "$LOGF" ] && ! grep -q 'command not found' "$LOGF"; then ok "$1: nenhuma mensagem «command not found» no log do processo"; else bad "$1: o log do processo tem «command not found» (ou não existe): $(grep -m1 'command not found' "$LOGF" 2>/dev/null | cut -c1-200)"; fi
}

echo "· modo pilot (o do plist): o nó aceita"
run_prefix pilot-take WND_RC=0
common "pilot/aceita" pilot-take
in_log "node-first (top-up): wa-tnf1 VAI ao nó" && ok "pilot/aceita: o log diz «VAI ao nó» (o que o Mayor conta para o critério de aceite)" || bad "pilot/aceita: o top-up NÃO levou a bead ao nó (o mini abriu a sessão como antes?) log: $(grep -F 'top-up' "$LOGF" 2>/dev/null | head -2 | cut -c1-200 | tr '\n' ' ')"
[ "$(n_gc 'session new wa-worker --')" = 0 ] && ok "pilot/aceita: o mini NÃO abriu sessão de wa-worker" || bad "pilot/aceita: o mini abriu $(n_gc 'session new wa-worker --') sessão(ões) de wa-worker com o nó aceitando a bead"
[ "$(n_gc 'session new wa-worker-remote --alias wa-worker-remote-1 ')" = 1 ] && ok "pilot/aceita: o alias do nó recebeu UMA sessão (wa-worker-remote-1)" || bad "pilot/aceita: esperava 1 sessão do alias do nó, deu $(n_gc 'session new wa-worker-remote --alias wa-worker-remote-1 ')"
in_bd "update wa-tnf1 --unset-metadata gc.routed_to" && in_bd "WND apply wa-tnf1" && ok "pilot/aceita: adotou (tirou o carimbo), perguntou ao despachante do nó e..." || bad "pilot/aceita: o top-up não adotou/perguntou (bd+despachante: $(cut -c1-90 "$BDC" 2>/dev/null | grep -E 'unset-metadata|WND' | head -3 | tr '\n' ';'))"
in_bd "[spawn=pilot slots=8]" && ok "pilot/aceita: ...o despachante recebeu o modo pilot com 8 vagas (WA_NODE_SPAWN/WA_NODE_SLOTS do plist)" || bad "pilot/aceita: o despachante não recebeu spawn=pilot slots=8"
in_bd "label add wa-tnf1 story:in-flight" && in_bd "label add wa-tnf1 pilot:dispatched" && ok "pilot/aceita: a bead sai marcada story:in-flight + pilot:dispatched" || bad "pilot/aceita: a bead foi ao nó sem story:in-flight/pilot:dispatched"
in_log "ga-qnarixf: pool top-up NOT opening a second wa-worker session for wa-tnf1" && ok "pilot/aceita: a leitura que devolve a MESMA bead depois que o nó a levou para o laço (guarda ga-qnarixf), não vira sessão do mini" || bad "pilot/aceita: sem a guarda do laço quando a mesma bead volta como pendente depois de ir ao nó"

echo "· modo pilot: o nó recusa (rc 10: a bead não é do nó)"
run_prefix pilot-refuse WND_RC=10
common "pilot/recusa" pilot-refuse
! in_log "VAI ao nó" && ok "pilot/recusa: nenhuma linha «VAI ao nó»" || bad "pilot/recusa: o log diz «VAI ao nó» com o nó recusando"
[ "$(n_gc 'session new wa-worker --')" = 1 ] && [ "$(n_gc 'session new wa-worker-remote')" = 0 ] && ok "pilot/recusa: o mini abre UMA sessão, como sempre, e o nó nenhuma" || bad "pilot/recusa: sessões do mini=$(n_gc 'session new wa-worker --') do nó=$(n_gc 'session new wa-worker-remote') (esperava 1 e 0)"
in_bd "update wa-tnf1 --set-metadata gc.routed_to=wa-worker" && ok "pilot/recusa: a rota gc.routed_to=wa-worker voltou para a bead (o que a adoção tirou)" || bad "pilot/recusa: a rota NÃO foi devolvida (a bead ficaria sem fila)"
in_bd "WND apply wa-tnf1" && ok "pilot/recusa: o despachante do nó foi mesmo perguntado" || bad "pilot/recusa: o despachante do nó nem foi perguntado (o gancho não rodou)"

echo "· modo pilot: o nó está cheio (rc 12)"
run_prefix pilot-full WND_RC=12
common "pilot/cheio" pilot-full
! in_log "VAI ao nó" && [ "$(n_gc 'session new wa-worker --')" = 1 ] && ok "pilot/cheio: o mini abre a sessão como sempre" || bad "pilot/cheio: sessões do mini=$(n_gc 'session new wa-worker --') (esperava 1, sem «VAI ao nó»)"
in_bd "update wa-tnf1 --set-metadata gc.routed_to=wa-worker" && ok "pilot/cheio: a rota voltou" || bad "pilot/cheio: a rota NÃO voltou"

echo "· o veto de rótulo (node:never): a bead que o humano proibiu de ir ao nó NÃO vai, mesmo com o nó aceitando tudo (o despachante responderia rc 0)"
run_prefix pilot-veto WND_RC=0 'LABELS=["story:approved","node:never"]'
common "pilot/veto" pilot-veto
! in_log "VAI ao nó" && ! in_bd "WND apply" && ok "pilot/veto: o despachante do nó NEM foi perguntado e a bead não foi ao nó (o veto de rótulo vale no top-up)" || bad "pilot/veto: a bead com node:never foi ao nó ou o despachante foi perguntado (VAI=$(in_log 'VAI ao nó' && echo sim || echo não), WND=$(in_bd 'WND apply' && echo sim || echo não))"
in_log "traz o rótulo de veto node:never" && ok "pilot/veto: o log diz que o veto node:never segurou a bead" || bad "pilot/veto: o log não registra o veto node:never"
[ "$(n_gc 'session new wa-worker --')" = 1 ] && [ "$(n_gc 'session new wa-worker-remote')" = 0 ] && ok "pilot/veto: o mini abre a sessão, como sempre, e o nó nenhuma" || bad "pilot/veto: sessões do mini=$(n_gc 'session new wa-worker --') do nó=$(n_gc 'session new wa-worker-remote') (esperava 1 e 0)"
in_bd "update wa-tnf1 --set-metadata gc.routed_to=wa-worker" && ok "pilot/veto: a rota voltou para a bead" || bad "pilot/veto: a rota NÃO voltou"

echo "· mini 16 ligado e recusando, Hetzner aceitando (a cadeia 16 → Hetzner)"
run_prefix m16-chain M16_ON=1 M16_RC=10 WND_RC=0
common "16 recusa" m16-chain
in_bd "M16 apply wa-tnf1" && ok "16 recusa: o despachante do 16 foi perguntado primeiro" || bad "16 recusa: o 16 não foi perguntado (a bandeira está ligada)"
in_log "node-first (top-up): wa-tnf1 VAI ao nó" && [ "$(n_gc 'session new wa-worker --')" = 0 ] && ok "16 recusa: o Hetzner levou a bead e o mini não abriu sessão" || bad "16 recusa: a cadeia não terminou no Hetzner (VAI ao nó=$(in_log 'VAI ao nó' && echo sim || echo não), sessões do mini=$(n_gc 'session new wa-worker --'))"

echo "· mini 16 ligado e aceitando"
run_prefix m16-take M16_ON=1 M16_RC=0
common "16 aceita" m16-take
in_log "node-first (top-up): wa-tnf1 VAI ao nó" && [ "$(n_gc 'session new wa-worker --')" = 0 ] && [ "$(n_gc 'session new wa-worker-remote-mini16 --alias wa-worker-remote-mini16-1 ')" = 1 ] && ok "16 aceita: a sessão abriu no alias do 16 (wa-worker-remote-mini16-1) e o mini 64 não abriu nada" || bad "16 aceita: VAI=$(in_log 'VAI ao nó' && echo sim || echo não) mini=$(n_gc 'session new wa-worker --') alias16=$(n_gc 'session new wa-worker-remote-mini16 --alias wa-worker-remote-mini16-1 ')"
! in_bd "WND apply" && ok "16 aceita: o Hetzner nem foi perguntado (o 16 vem primeiro)" || bad "16 aceita: o Hetzner foi perguntado depois de o 16 aceitar"
fi

# ══════════════════════════════════════ aviso ══════════════════════════════════════
if want warn; then
echo "── aviso: a peça do gancho que não existe deixa uma linha, nunca um «o nó recusou» calado"
fn_src() { awk -v n="$1" '$0 ~ "^"n"\\(\\) *\\{"{f=1} f{print} f&&/^}$/{exit}' "$DISPATCHER"; }
FUNC_TRY="$(fn_src _topup_node_first_try)"
if [ -z "$FUNC_TRY" ]; then
  bad "_topup_node_first_try não existe no dispatcher: o top-up não tem a pergunta ao nó"
else
  WW="$WORK/warn"; mkdir -p "$WW"
  # run_try <peças a DEFINIR, separadas por espaço> — chama _topup_node_first_try duas vezes (a 2ª mostra o «uma vez por varredura»); deixa linhas/chamadas em $WW e imprime «rc1 rc2 stop»
  run_try() {
    : > "$WW/lines.txt"; : > "$WW/calls.txt"
    (
      PILOT_WA_NODE_ROUTE=auto; unset PILOT_WA_NODE_SPAWN _TNF_MISSING_WARNED
      log()  { echo "LOG $*" >> "$WW/lines.txt"; }
      warn() { echo "WARN $*" >> "$WW/lines.txt"; }
      bd()   { echo "BD $*" >> "$WW/calls.txt"; return 0; }
      for _p in $1; do
        case "$_p" in
          _topup_pending_store)     _topup_pending_store() { echo "TSTORE $*" >> "$WW/calls.txt"; printf '%s' "$WW/store"; } ;;
          _pilot_wa_node_adopt)     _pilot_wa_node_adopt() { echo "ADOPT $*" >> "$WW/calls.txt"; return 0; } ;;
          _pilot_wa_node_unadopt)   _pilot_wa_node_unadopt() { echo "UNADOPT $*" >> "$WW/calls.txt"; return 0; } ;;
          _pilot_wa_node_decide)    _pilot_wa_node_decide() { echo "DECIDE $*" >> "$WW/calls.txt"; _PWN_APPLY_RC=""; return 1; } ;;
          _pilot_node_breaker_open) _pilot_node_breaker_open() { return 1; } ;;
        esac
      done
      eval "$FUNC_TRY"
      r1=0; _topup_node_first_try wa-worker wa-w1 || r1=$?
      s1="${_TNF_STOP:-?}"
      r2=0; _topup_node_first_try wa-worker wa-w2 || r2=$?
      echo "$r1 $r2 $s1"
    ) 2>/dev/null
  }
  ALL="_topup_pending_store _pilot_wa_node_adopt _pilot_wa_node_unadopt _pilot_wa_node_decide _pilot_node_breaker_open"
  out="$(run_try "$ALL")"
  nw="$(grep -c '^WARN' "$WW/lines.txt" 2>/dev/null)" || nw=0
  [ "$nw" = 0 ] && grep -q '^DECIDE wa-w1' "$WW/calls.txt" && ok "todas as peças existem: nenhum aviso e o gancho é perguntado" || bad "com todas as peças o aviso saiu ou o gancho não foi perguntado (avisos=$nw; saída='$out')"
  out="$(run_try "_topup_pending_store _pilot_wa_node_decide _pilot_node_breaker_open")"
  nw="$(grep -c '^WARN' "$WW/lines.txt" 2>/dev/null)" || nw=0
  r1="${out%% *}"; stop="${out##* }"
  [ "$nw" = 1 ] && grep '^WARN' "$WW/lines.txt" | grep -q '_pilot_wa_node_adopt' && grep '^WARN' "$WW/lines.txt" | grep -q '_pilot_wa_node_unadopt' && grep '^WARN' "$WW/lines.txt" | grep -qF 'NÃO pergunta ao nó' \
    && ok "adopt e unadopt ausentes (o defeito do gate): UM aviso (mesmo com 2 chamadas) que diz as duas e que o nó NÃO é perguntado" || bad "esperava 1 aviso com adopt+unadopt e «NÃO pergunta ao nó»: avisos=$nw linhas=$(grep '^WARN' "$WW/lines.txt" | head -2 | cut -c1-200 | tr '\n' '|')"
  [ "$r1" = 1 ] && [ "$stop" = 1 ] && ok "peça ausente: devolve 1 (o mini abre como antes) e _TNF_STOP=1 (o laço não volta a perguntar)" || bad "peça ausente: rc=$r1 _TNF_STOP=$stop (esperava 1 e 1)"
  ! grep -qE '^(ADOPT|DECIDE|UNADOPT|BD) ' "$WW/calls.txt" && ok "peça ausente: NADA foi adotado, perguntado nem escrito" || bad "peça ausente mas mexeu com a bead: $(cut -c1-60 "$WW/calls.txt" | tr '\n' ';')"
  out="$(run_try "_topup_pending_store _pilot_wa_node_adopt _pilot_wa_node_unadopt _pilot_node_breaker_open")"
  nw="$(grep -c '^WARN' "$WW/lines.txt" 2>/dev/null)" || nw=0
  [ "$nw" = 1 ] && grep '^WARN' "$WW/lines.txt" | grep -q '_pilot_wa_node_decide' && ! grep '^WARN' "$WW/lines.txt" | grep -q '_pilot_wa_node_adopt' && ok "só o decide ausente: o aviso nomeia o decide e só ele" || bad "só o decide ausente: avisos=$nw linhas=$(grep '^WARN' "$WW/lines.txt" | head -2 | cut -c1-200 | tr '\n' '|')"
fi
fi

echo "── $PASS ok, $FAIL falhas"
[ "$FAIL" = 0 ]
