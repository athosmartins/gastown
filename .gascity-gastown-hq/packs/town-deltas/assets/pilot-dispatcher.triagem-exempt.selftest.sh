#!/usr/bin/env bash
# pilot-dispatcher.triagem-exempt.selftest.sh — ga-4vdgyrc
#
# What it pins: a bead de TRIAGEM TÉCNICA (label `triagem-tecnica`, aberta por escalacao-tecnica.sh a pedido do
# next-action-coordinator-alert ou do R5 do gate-auto-unblock) vai para o dog na PRIMEIRA varredura, qualquer que
# seja a loja do alvo.
#
# O bug (17/12, 3 casos: ga-1iu8g3o alvo wa-vd4gji.1, ga-vjbt8vl alvo wa-hh2rym, ga-wynokyu alvo wa-w2ixi3.3.2): a
# descrição da triagem NOMEIA o alvo e o rig dele (whatsapp_automation). bead_content_rig lê isso como «build de
# domínio WA», o WA não tem dono persistente mapeado, e a guarda de rota de domínio (ga-lfvs6) RECUSA o dog e
# carimba pilot:held por 1 h, a cada varredura. Depois de ~16 adiamentos o Pilot escreve ao Mayor, que decidiu os 3
# casos à mão. Triagem é trabalho de DOG (ler as tentativas, escolher fechar/redespachar/fatiar), não build de
# domínio: o alvo morar no WA não a torna trabalho do WA.
#
# Conserto sob teste (pilot-dispatcher.sh): no bloco framework-dog-exempt, a label `triagem-tecnica` é uma razão
# a mais de isenção («triagem-tecnica-label»), na mesma família de `digest` (ga-mhbyc).
#
# Run real: o pilot-dispatcher.sh de verdade, DRY_RUN=1, contra uma cidade de fixture, com `bd`/`gc` que são
# executáveis REAIS num PATH que não tem o gc/bd de verdade (selftest-sandbox-path.lib.sh).
# PILOT_DISPATCHER_PATH aponta a corrida para outra cópia do dispatcher (a de antes do conserto, para ver VERMELHO).
#
# Exit 0 sse todo cenário se comporta como esperado.

set -uo pipefail

SELF_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
DISPATCHER="${PILOT_DISPATCHER_PATH:-$SELF_DIR/pilot-dispatcher.sh}"

PASS=0
FAIL=0
ok()  { echo "  ✓ $*"; PASS=$((PASS+1)); }
bad() { echo "  ✗ $*"; FAIL=$((FAIL+1)); }

[ -f "$DISPATCHER" ] || { echo "FATAL: dispatcher not found at $DISPATCHER" >&2; exit 2; }
. "$SELF_DIR/selftest-sandbox-path.lib.sh" || { echo "FATAL: cannot source $SELF_DIR/selftest-sandbox-path.lib.sh" >&2; exit 2; }

WORK="$(mktemp -d "${TMPDIR:-/tmp}/pilot-triagem-exempt.XXXXXX")"
trap 'rm -rf "$WORK"' EXIT

# O corpo é o das triagens reais: nomeia o alvo, o rig e o protocolo; «whatsapp_automation» é o que dispara o
# bead_content_rig.
TRIAGE_DESC='Triagem técnica de bead travada (aberta por order:next-action-coordinator-alert).\n\nAlvo: wa-vd4gji.1 (rig /Users/athos/gt/whatsapp_automation, loja do whatsapp_automation).\nOrigem: next-action.\n\nProtocolo: leia as tentativas, escolha UMA saída: fechar (com prova), redespachar ou fatiar.'

# bead_json <id> <labels-json-array> <created_by> — a triagem como o `bd list --json` a devolve.
bead_json() {
  printf '{"id":"%s","title":"Triagem técnica: wa-vd4gji.1 — ","priority":2,"issue_type":"task","description":"%s","status":"open","labels":%s,"assignee":null,"created_by":"%s","created_at":"2026-12-17T12:00:00Z","metadata":{"gc.routed_to":"gastown.dog","triagem.alvo":"wa-vd4gji.1","triagem.origem":"next-action","triagem.rig":"/Users/athos/gt/whatsapp_automation"}}' \
    "$1" "$TRIAGE_DESC" "$2" "$3"
}

# run_sweep <name> <bead-json> [KEY=VAL ...] — uma varredura DRY do dispatcher real com UMA candidata. Define LOG
# (o texto do log do Pilot) e BUILDER (o builder da linha «→ story:in-flight (builder=X»; vazio = não despachou).
run_sweep() {
  local name="$1" bead="$2" T; shift 2
  T="$WORK/$name"
  mkdir -p "$T/bin" "$T/city/.gc/logs" "$T/state" "$T/home"
  printf '[%s]' "$bead" > "$T/bugs.json"
  # bd: a candidata vem na consulta `-t bug` (a mesma porta que o selftest grande usa); `show <id>` devolve a bead
  # inteira; escrita (label/update/comment/close) é aceita e ignorada; qualquer outra leitura = lista vazia.
  cat > "$T/bin/bd" <<'BDEOF'
#!/usr/bin/env bash
case "$*" in
  *" show "*)
    _id=""; for _a in "$@"; do _id="$_a"; done
    jq -c --arg id "$_id" '.[] | select(.id == $id)' "${BUGS_FILE:?}" 2>/dev/null | head -1 ;;
  *" update "*|*" label "*|*" comment "*|*" close "*) : ;;
  *"-t bug"*) cat "${BUGS_FILE:?}" ;;
  *) printf '[]' ;;
esac
exit 0
BDEOF
  cat > "$T/bin/gc" <<'GCEOF'
#!/usr/bin/env bash
case "$*" in
  *"session list"*) printf '{"sessions":[]}' ;;
  *"rig list"*)     printf '{"rigs":[]}' ;;
esac
exit 0
GCEOF
  printf '#!/usr/bin/env bash\nexit 0\n' > "$T/bin/notify"
  chmod +x "$T/bin/gc" "$T/bin/bd" "$T/bin/notify"
  sandbox_path_init "$T" jq timeout git python3 || { echo "FATAL: no sandbox PATH for $name" >&2; exit 2; }
  : > "$T/city/.gc/logs/pilot-dispatcher.log"
  env -i \
    DRAIN_WINDOW_OVERRIDE=OPEN \
    PATH="$SANDBOX_PATH" \
    HOME="$T/home" \
    PILOT_RAM_LEVEL_FILE=/nonexistent-hermetic-ram-level \
    DISK_FREE_OVERRIDE_MB=100000 \
    DRY_RUN=1 \
    DISPATCH_TO_CAPACITY=1 \
    PILOT_CITY_OVERRIDE="$T/city" \
    PILOT_TEST_STATE="$T/state" \
    PILOT_DISPATCHABLE_FILE="$T/city/.gc/pilot-dispatchable.json" \
    PILOT_DOLT_LATENCY_OVERRIDE_MS=100 PILOT_DOLT_CPU_OVERRIDE=10 \
    BUGS_FILE="$T/bugs.json" \
    "$@" \
    bash "$DISPATCHER" > "$T/out.txt" 2> "$T/err.txt" || true
  LOG="$(cat "$T/city/.gc/logs/pilot-dispatcher.log" 2>/dev/null || true)"
  BUILDER="$(printf '%s\n' "$LOG" | grep -oE '→ story:in-flight \(builder=[^ )]+' | sed -E 's/.*builder=//' | head -1)"
  return 0
}

echo "── triagem técnica com alvo no WA ──"

echo "Scenario a (o bug): triagem (label triagem-tecnica, alvo no WA) → despachada ao dog na 1ª varredura, não recusada"
run_sweep a "$(bead_json ga-triagem-a '["triagem-tecnica","origem:next-action"]' 'order:next-action-coordinator-alert')"
case "$BUILDER" in
  gastown.dog*) ok "a triagem foi despachada ao pool de dog (builder=$BUILDER)" ;;
  *) bad "a triagem NÃO foi despachada ao dog (builder='${BUILDER:-none}') — o vermelho de antes do conserto" ;;
esac
if printf '%s\n' "$LOG" | grep -F "REFUSING to dispatch whatsapp_automation domain build ga-triagem-a" >/dev/null; then
  bad "a guarda de domínio WA recusou a triagem e a carimbou pilot:held (1 h)"
else
  ok "a guarda de domínio WA não recusou a triagem"
fi
if printf '%s\n' "$LOG" | grep -F "framework-dog-exempt: ga-triagem-a is gascity-framework work (triagem-tecnica-label)" >/dev/null; then
  ok "a razão «triagem-tecnica-label» foi registrada no log"
else
  bad "a razão «triagem-tecnica-label» não aparece no log"
fi

echo "Scenario b: a triagem do R5 (outra origem, outro criador) também passa — a chave é a label, não quem criou"
run_sweep b "$(bead_json ga-triagem-b '["triagem-tecnica","origem:r5"]' 'gate-auto-unblock')"
case "$BUILDER" in
  gastown.dog*) ok "a triagem de origem r5 foi despachada ao pool de dog (builder=$BUILDER)" ;;
  *) bad "a triagem de origem r5 NÃO foi despachada ao dog (builder='${BUILDER:-none}')" ;;
esac

echo "Scenario c (controle): o MESMO corpo sem a label triagem-tecnica continua recusado — é a label que salva, não outro acaso"
run_sweep c "$(bead_json ga-triagem-c '["origem:next-action"]' 'order:next-action-coordinator-alert')"
if printf '%s\n' "$LOG" | grep -F "REFUSING to dispatch whatsapp_automation domain build ga-triagem-c" >/dev/null; then
  ok "controle: sem a label a mesma bead É recusada (a isenção não afrouxou a guarda de domínio)"
else
  bad "controle falhou: a bead sem a label não foi recusada (builder='${BUILDER:-none}') — não dá para atribuir o passe do cenário a à label"
fi

echo "Scenario d: PILOT_FRAMEWORK_DOG_EXEMPT=0 desliga a isenção também para a triagem (um só botão para todas as razões)"
run_sweep d "$(bead_json ga-triagem-d '["triagem-tecnica","origem:next-action"]' 'order:next-action-coordinator-alert')" PILOT_FRAMEWORK_DOG_EXEMPT=0
if printf '%s\n' "$LOG" | grep -F "REFUSING to dispatch whatsapp_automation domain build ga-triagem-d" >/dev/null; then
  ok "com o botão desligado a triagem volta a ser recusada"
else
  bad "o botão PILOT_FRAMEWORK_DOG_EXEMPT=0 não desligou a isenção da triagem (builder='${BUILDER:-none}')"
fi

echo "Scenario e: drift-guard — a razão está ligada no dispatcher vivo"
if grep -qF 'triagem-tecnica-label' "$DISPATCHER"; then
  ok "a razão «triagem-tecnica-label» está no dispatcher"
else
  bad "a razão «triagem-tecnica-label» não está no dispatcher"
fi

echo
echo "pilot-dispatcher.triagem-exempt: $PASS ok, $FAIL falhas"
[ "$FAIL" -eq 0 ]
