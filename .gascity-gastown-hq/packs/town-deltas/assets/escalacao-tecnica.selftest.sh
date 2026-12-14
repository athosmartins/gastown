#!/usr/bin/env bash
# escalacao-tecnica.selftest.sh (ga-eoic236) — o helper escalacao-tecnica.sh e as duas integrações (R5 do auto-destrave,
# alerta next-action:mayor). O caso-repro do R5 mora em gate-auto-unblock-triagem.selftest.sh (travado). Aqui: o helper
# nos 5 estados (novo / aberta / teto / esgotada / não sei) e, em CADA integração, que «não consegui abrir a triagem» cai
# no caminho antigo (Mayor) em vez de sumir. Hermético: bd/gc são shims dirigidos por fixture.
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ET="$HERE/escalacao-tecnica.sh"; GAU="$HERE/gate-auto-unblock.sh"; NAA="$HERE/scripts/next-action-coordinator-alert.sh"
PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); printf '   ✓ %s\n' "$1"; }
bad() { FAIL=$((FAIL+1)); printf '   ✗ %s\n     %s\n' "$1" "${2:-}"; }
TMP="$(mktemp -d)"; trap 'rm -rf "$TMP"' EXIT
BIN="$TMP/bin"; mkdir -p "$BIN"
. "$HERE/selftest-sandbox-path.lib.sh" || { echo "FATAL: sandbox lib" >&2; exit 2; }
sandbox_path_init "$TMP" jq flock || exit 2
export PATH="$SANDBOX_PATH"

# bd falso (subcomando em $3, depois de «-C <dir>»). list: list.json (ou list_fail / list_garbage); show: show.<id>.json;
# create: grava o argv e imprime ga-triN (create_fail → rc 1; create_empty → rc 0 sem id); comment: grava; comment_fail.
cat > "$BIN/bd" <<'SH'
#!/usr/bin/env bash
FX="${FX_DIR:?}"
case "${3:-}" in
  list)    [ -f "$FX/list_fail" ] && exit 1; [ -f "$FX/list_garbage" ] && { echo "oops"; exit 0; }; cat "$FX/list.json" 2>/dev/null || echo '[]'; exit 0 ;;
  show)    cat "$FX/show.${4:-}.json" 2>/dev/null || exit 1; exit 0 ;;
  label)   exit 0 ;;
  comment) [ -f "$FX/comment_fail" ] && exit 1; printf '%s\t%s\n' "${4:-}" "${@: -1}" >> "$FX/comments.log"; exit 0 ;;
  create)  [ -f "$FX/create_fail" ] && exit 1; [ -f "$FX/create_empty" ] && exit 0
           N="$(( $(cat "$FX/n_created" 2>/dev/null || echo 0) + 1 ))"; echo "$N" > "$FX/n_created"
           printf '%s\n' "$*" >> "$FX/created.log"; echo "ga-tri$N"; exit 0 ;;
esac
exit 0
SH
cat > "$BIN/gc" <<'SH'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "${FX_DIR:?}/mail.log"; exit 0
SH
printf '#!/usr/bin/env bash\nexit 0\n' > "$BIN/git"; printf '#!/usr/bin/env bash\nexit 0\n' > "$BIN/notify"
chmod +x "$BIN/bd" "$BIN/gc" "$BIN/git" "$BIN/notify"

# setup <nome> <lista-json-do-HQ>   (a mesma lista serve de «triagens» e de «beads da loja»)
setup() {
  FX="$TMP/fx.$1"; rm -rf "$FX"; mkdir -p "$FX" "$TMP/.gc"; export FX_DIR="$FX"
  printf '%s\n' "${2:-[]}" > "$FX/list.json"; : > "$FX/comments.log"; : > "$FX/created.log"; : > "$FX/mail.log"
  printf '[{"id":"ga-alvo","priority":1}]\n' > "$FX/show.ga-alvo.json"
}
ensure() { BD=bd ET_CITY="$TMP" "$@" bash "$ET" ensure "$TMP" ga-alvo r5 "motivo de teste" 2>&1; }
TRI='{"id":"ga-tri9","status":"%s","labels":["triagem-tecnica"],"metadata":{"triagem.alvo":"%s"}}'

echo "escalacao-tecnica (ga-eoic236) selftest"
# ── o helper ──
setup a "[]"; OUT="$(ensure env)"; RC=$?
[ "$RC" -eq 0 ] && [ "$OUT" = "novo ga-tri1" ] && grep -q -- '-p 1 ' "$FX/created.log" && grep -q '"triagem.origem":"r5"' "$FX/created.log" \
  && ok "lista vazia: cria a triagem («novo ga-tri1»), com a prioridade do alvo (P1) e a origem" || bad "lista vazia deveria criar" "rc=$RC out=$OUT created=$(head -c 300 "$FX/created.log")"
setup a "[$(printf "$TRI" open ga-alvo)]"; OUT="$(ensure env)"; RC=$?
[ "$RC" -eq 0 ] && [ "$OUT" = "aberta ga-tri9" ] && [ ! -s "$FX/created.log" ] && ok "triagem aberta do alvo: «aberta ga-tri9», não cria outra" || bad "deveria reaproveitar a aberta" "rc=$RC out=$OUT"
TRIAGE_AT='{"id":"ga-tri9","status":"open","labels":["triagem-tecnica"],"created_at":"%s","metadata":{"triagem.alvo":"ga-alvo"}}'
setup a "[$(printf "$TRIAGE_AT" "$(date -u -v-2H +%Y-%m-%dT%H:%M:%SZ 2>/dev/null || date -u -d '2 hours ago' +%Y-%m-%dT%H:%M:%SZ)")]"; OUT="$(ensure env)"; RC=$?
[ "$RC" -eq 0 ] && [ "$OUT" = "aberta ga-tri9" ] && ok "triagem aberta há 2 h (com data lida): «aberta», dentro das 24 h" || bad "2 h deveria ser aberta" "rc=$RC out=$OUT"
setup a "[$(printf "$TRIAGE_AT" "$(date -u -v-2d +%Y-%m-%dT%H:%M:%SZ 2>/dev/null || date -u -d '2 days ago' +%Y-%m-%dT%H:%M:%SZ)")]"; OUT="$(ensure env)"; RC=$?
[ "$RC" -eq 1 ] && [ "$OUT" = "velha ga-tri9" ] && [ ! -s "$FX/created.log" ] && ok "triagem aberta há 2 dias: «velha», rc 1 — ninguém a fechou, o Mayor volta a ser avisado" || bad "2 dias deveria ser velha" "rc=$RC out=$OUT"
setup a "[$(printf "$TRI" open ga-outro)]"; OUT="$(ensure env ET_OPEN_MAX=1)"; RC=$?
[ "$RC" -eq 1 ] && [ "$OUT" = "teto" ] && [ ! -s "$FX/created.log" ] && ok "teto de triagens abertas (ET_OPEN_MAX): «teto», rc 1, não cria" || bad "deveria recusar no teto" "rc=$RC out=$OUT"
setup a "[$(printf "$TRI" closed ga-alvo),$(printf "$TRI" closed ga-alvo),$(printf "$TRI" closed ga-alvo)]"; OUT="$(ensure env)"; RC=$?
[ "$RC" -eq 1 ] && [ "$OUT" = "esgotada" ] && [ ! -s "$FX/created.log" ] && ok "3 triagens já feitas para o alvo: «esgotada», rc 1 (a triagem não resolveu: vai ao Mayor)" || bad "deveria declarar esgotada" "rc=$RC out=$OUT"
setup a "[]"; : > "$FX/list_fail"; OUT="$(ensure env)"; RC=$?
[ "$RC" -eq 2 ] && [ ! -s "$FX/created.log" ] && ok "bd list falhando: rc 2 («não sei»), NÃO cria (não vira «não há»)" || bad "list falho deveria dar rc 2 sem criar" "rc=$RC out=$OUT"
setup a "[]"; : > "$FX/list_garbage"; OUT="$(ensure env)"; RC=$?
[ "$RC" -eq 2 ] && [ ! -s "$FX/created.log" ] && ok "bd list ilegível: rc 2, não cria" || bad "list ilegível deveria dar rc 2" "rc=$RC out=$OUT"
setup a "[]"; : > "$FX/create_fail"; OUT="$(ensure env)"; RC=$?
[ "$RC" -eq 2 ] && ok "bd create falhando: rc 2" || bad "create falho deveria dar rc 2" "rc=$RC out=$OUT"
setup a "[]"; : > "$FX/create_empty"; OUT="$(ensure env)"; RC=$?
[ "$RC" -eq 2 ] && ok "bd create saiu 0 sem devolver id: rc 2 (a triagem pode não existir)" || bad "create sem id deveria dar rc 2" "rc=$RC out=$OUT"
setup a "[]"; OUT="$(BD=bd ET_CITY="$TMP" bash "$ET" ensure "$TMP" ga-alvo r5 $'linha1\nlinha2' 2>&1)"
TITLE_LINES="$(head -n 1 "$FX/created.log" | grep -c 'Triagem técnica: ga-alvo — linha1 linha2')"
[ "$TITLE_LINES" -eq 1 ] && ok "motivo multilinha vira título de UMA linha" || bad "título deveria ser uma linha" "$(head -c 200 "$FX/created.log")"

# ── R5 do auto-destrave: cai no Mayor quando a triagem não sai ──
r5() {  # r5 <nome> <create_fail 0|1> [env...] — bead técnica travada no disjuntor; devolve a saída do sweep
  setup "$1" "[{\"id\":\"ga-alvo\",\"status\":\"open\",\"labels\":[\"gate:needs-human:technical\",\"gate:fix-attempt:3\",\"story:approved\"]}]"
  local cf="$2"; shift 2; [ "$cf" = 1 ] && : > "$FX/create_fail"
  printf '[{"id":"ga-alvo","status":"open","labels":["gate:needs-human:technical","gate:fix-attempt:3","story:approved"]}]\n' > "$FX/show.ga-alvo.json"
  printf '[{"id":"ga-alvo","status":"open","labels":["gate:needs-human:technical","gate:fix-attempt:3","story:approved"],"comments":[]}]\n' > "$FX/show.ga-alvo.full.json"
  rm -rf "$TMP/.gc/runtime/gate-auto-unblock-r5-alerted"
  env "$@" GC_CITY_PATH="$TMP" WA_RIG="$TMP/none" PS_RIG="$TMP/none" GATE_AUTO_UNBLOCK_LOG="$TMP/log" \
    GATE_AUTO_UNBLOCK_LOCK="$TMP/gau.lock" BD=bd GIT=git bash "$GAU" > "$TMP/last.out" 2>&1
}
r5 b 1; OUT="$(cat "$TMP/last.out")"
grep -q 'Escalando ao Mayor' "$FX/comments.log" && ok "R5, triagem não saiu (bd create falhou): cai no comentário ao Mayor, não some" || bad "R5 deveria cair no Mayor" "$OUT"
r5 c 0 GATE_AUTO_UNBLOCK_TRIAGE_MAX=0
grep -q 'Escalando ao Mayor' "$FX/comments.log" && [ ! -s "$FX/created.log" ] && ok "R5 com GATE_AUTO_UNBLOCK_TRIAGE_MAX=0 (ou torto): caminho antigo, nada criado" || bad "TRIAGE_MAX=0 deveria manter o Mayor" "$(cat "$FX/comments.log")"
r5 d 0 GATE_AUTO_UNBLOCK_TRIAGE_MAX=abc
grep -q 'Escalando ao Mayor' "$FX/comments.log" && [ ! -s "$FX/created.log" ] && ok "TRIAGE_MAX torto → 0 (inerte): caminho antigo" || bad "TRIAGE_MAX torto deveria desligar a triagem" "$(cat "$FX/comments.log")"
# tentativas esgotadas: carimbo com contador 3, velho de 9 h → a 4ª tentativa passa do TRIAGE_MAX=3 → Mayor
setup e "[{\"id\":\"ga-alvo\",\"status\":\"open\",\"labels\":[\"gate:needs-human:technical\",\"gate:fix-attempt:3\"]}]"
printf '[{"id":"ga-alvo","status":"open","labels":["gate:needs-human:technical","gate:fix-attempt:3"]}]\n' > "$FX/show.ga-alvo.json"
printf '[{"id":"ga-alvo","status":"open","labels":["gate:needs-human:technical","gate:fix-attempt:3"],"comments":[]}]\n' > "$FX/show.ga-alvo.full.json"
mkdir -p "$TMP/.gc/runtime/gate-auto-unblock-r5-alerted"; printf '%s 3' "$(( $(date -u +%s) - 32400 ))" > "$TMP/.gc/runtime/gate-auto-unblock-r5-alerted/ga-alvo"
GC_CITY_PATH="$TMP" WA_RIG="$TMP/none" PS_RIG="$TMP/none" GATE_AUTO_UNBLOCK_LOG="$TMP/log" GATE_AUTO_UNBLOCK_LOCK="$TMP/gau.lock" BD=bd GIT=git bash "$GAU" >/dev/null 2>&1
grep -q 'tentativa #4' "$FX/comments.log" && [ ! -s "$FX/created.log" ] && ok "R5 na 4ª tentativa (a triagem não resolveu): volta ao Mayor, não abre outra" || bad "4ª tentativa deveria ir ao Mayor" "$(cat "$FX/comments.log")"

# ── alerta next-action:mayor ──
naa() {  # naa <nome> <labels-json> [env...]  (NAA_CF=1: bd create falha)
  local nm="$1" labels="$2"; shift 2
  setup "$nm" "[{\"id\":\"ga-na\",\"status\":\"open\",\"labels\":$labels}]"; [ "${NAA_CF:-0}" = 1 ] && : > "$FX/create_fail"
  env -i PATH="$PATH" HOME="$HOME" GC_CITY_PATH="$TMP" FX_DIR="$FX" NEXT_ACTION_ALERT_STORES="$TMP" NEXT_ACTION_ALERT_SEEN_FILE="$FX/seen.json" \
    GC_PACK_STATE_DIR="$FX/state" BD_BIN=bd GC_BIN=gc NOTIFY_BIN=notify "$@" bash "$NAA" > "$TMP/last.out" 2>&1
}
naa f '["next-action:mayor"]'; OUT="$(cat "$TMP/last.out")"
[ -s "$FX/created.log" ] && ! grep -q 'mail send' "$FX/mail.log" && grep -q 'ga-tri1' "$FX/comments.log" \
  && ok "alerta: next-action:mayor técnico → abre triagem, comenta a bead, NÃO manda mail ao Mayor" || bad "alerta deveria abrir triagem e não mailar" "created=$(head -c 120 "$FX/created.log") mail=$(cat "$FX/mail.log") out=$OUT"
for L in '["next-action:mayor","aguarda:athos"]' '["next-action:mayor","impacto:dano-ao-vivo"]' '["next-action:mayor","needs:engine-window"]' '["next-action:mayor","pilot:park-reason:x"]'; do
  naa g "$L"; OUT="$(cat "$TMP/last.out")"
  [ ! -s "$FX/created.log" ] && grep -q 'mail send' "$FX/mail.log" && ok "alerta: $L é do Mayor/Athos → mail de sempre, sem triagem" || bad "alerta $L deveria mailar sem criar" "created=$(head -c 120 "$FX/created.log") out=$OUT"
done
naa h '["next-action:mayor"]' NEXT_ACTION_ALERT_TRIAGEM=0; OUT="$(cat "$TMP/last.out")"
[ ! -s "$FX/created.log" ] && grep -q 'mail send' "$FX/mail.log" && ok "alerta com NEXT_ACTION_ALERT_TRIAGEM=0: mail de sempre" || bad "TRIAGEM=0 deveria mailar" "$OUT"
NAA_CF=1 naa i '["next-action:mayor"]'; OUT="$(cat "$TMP/last.out")"
grep -q 'mail send' "$FX/mail.log" && ok "alerta, triagem não saiu (bd create falhou): cai no mail ao Mayor, não some" || bad "create falho deveria mailar" "$OUT"
naa j '["next-action:deacon"]'; OUT="$(cat "$TMP/last.out")"
[ ! -s "$FX/created.log" ] && grep -q 'mail send' "$FX/mail.log" && ok "alerta: next-action:deacon não é tocado (só o Mayor tem triagem)" || bad "deacon deveria seguir no mail" "$OUT"

echo "──"; echo "passou: $PASS  falhou: $FAIL"
[ "$FAIL" -eq 0 ]
