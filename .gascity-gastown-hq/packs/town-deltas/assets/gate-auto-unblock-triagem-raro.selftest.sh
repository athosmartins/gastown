#!/usr/bin/env bash
# gate-auto-unblock-triagem-raro.selftest.sh — os 2 achados RARO do gate em ga-eoic236 (bead ga-2solq3t), reproduzidos (teste travado por repro-lock).
# O nome segue o sujeito do achado 1 (gate-auto-unblock.sh): o lastro de mutantes liga selftest e script pelo nome aparado. Os casos do achado 2
# (helper) também moram em escalacao-tecnica.selftest.sh, a família do escalacao-tecnica.sh.
#
# ACHADO 1 — o ramo «aberta» do R5 (gate-auto-unblock.sh, r5_triagem) renova o carimbo do cooldown sem entregar nada à bead travada e
# sem saber se o aviso do ramo «novo» chegou a sair. Se o aviso falha (bd comment com defeito) a triagem fica criada; o passe seguinte
# (a varredura roda a cada 20 min: StartInterval 1200 do gate-auto-unblock.plist) lê «aberta» e a bead travada fica sem o aviso, também nos
# passes seguintes (medido nos passes 2, 3 e 4). Dois caminhos levam a isso, e dois cenários protegem o conserto:
#   A  «novo», o aviso falha, o caminho antigo também falha → o passe seguinte vê «aberta» sem carimbo   (o relatado)
#   B  «novo», o aviso falha mas o comentário do caminho antigo passa → o carimbo existe e o aviso nunca mais sai
#   A' o aviso falha de novo no passe «aberta» → a falha não pode virar carimbo (o cooldown de 6 h calaria a bead)
#   D  o aviso é por TRIAGEM, não por bead: uma 2ª triagem aberta por outro caminho (o R5 nunca a avisou) também tem de ser citada
# ACHADO 2 — o helper (escalacao-tecnica.sh) trata só open|in_progress como triagem aberta. O filtro `bd list --status` aceita 7 situações
# (open, in_progress, blocked, deferred, closed, pinned, hooked): uma triagem que o dog PÔS em blocked/deferred (ou que está hooked/pinned) conta
# no N_ALVO mas não como aberta → o R5 (até 3 por alvo) abre uma triagem duplicada; com ET_PER_ALVO_MAX=1 (o que o alerta usa) o helper diz
# «esgotada», que o alerta lê como «mande o mail ao Mayor»; e o teto de abertas (ET_OPEN_MAX) não conta a parada. Aqui «viva» = qualquer
# situação menos closed.
#
# Caixa-preta: o gate-auto-unblock.sh e o escalacao-tecnica.sh inteiros rodam contra um bd falso dirigido por fixture; nenhuma bead real
# é lida ou mutada. «O aviso saiu» = um comentário NA BEAD TRAVADA (ga-tec) que cita o id da triagem: o teste não presume COMO o conserto
# lembra que o aviso saiu. A última linha, RESULTADO, nomeia o conjunto vermelho; os controles (ids A0, A2, B0, C*, K-*) já passam sem o
# conserto e existem para que um conserto errado (aviso a cada passe, aviso nunca, falha gravada como entrega) os quebre.
#
# Pontos de troca (A/B contra uma cópia congelada do código sem o conserto, sem mexer na árvore): GAU_UNDER_TEST, ET_UNDER_TEST.
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
GAU="${GAU_UNDER_TEST:-$HERE/gate-auto-unblock.sh}"
ET="${ET_UNDER_TEST:-$HERE/escalacao-tecnica.sh}"
PASS=0; FAIL=0; RED=""
ok()  { PASS=$((PASS+1)); printf '   ✓ %s\n' "$2"; }
bad() { FAIL=$((FAIL+1)); RED="${RED:+$RED,}$1"; printf '   ✗ %s: %s\n     %s\n' "$1" "$2" "${3:-}"; }
check() {  # check <id> <descrição> <rc do teste> [evidência]
  if [ "$3" -eq 0 ]; then ok "$1" "$2"; else bad "$1" "$2" "${4:-}"; fi
}

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
BIN="$TMP/bin"; mkdir -p "$BIN"
. "$HERE/selftest-sandbox-path.lib.sh" || { echo "FATAL: cannot source $HERE/selftest-sandbox-path.lib.sh" >&2; exit 2; }
sandbox_path_init "$TMP" jq flock || exit 2
export PATH="$SANDBOX_PATH"

# bd falso (subcomando SEMPRE em $3, depois de «-C <dir>»). A lista é UMA só (a loja e as triagens, como nos selftests irmãos); o create
# acrescenta a triagem criada a ela, para o passe seguinte enxergá-la como o bd real faria.
#   comment_fail     → todo bd comment falha (rc 1)
#   comment_fail_n   → os N primeiros bd comment falham, os seguintes passam (contador em comment_calls)
cat > "$BIN/bd" <<'SH'
#!/usr/bin/env bash
FX="${FX_DIR:?}"
case "${3:-}" in
  list)    cat "$FX/list.json" 2>/dev/null || echo '[]'; exit 0 ;;
  show)
    for a in "$@"; do [ "$a" = "--include-comments" ] && { cat "$FX/show.${4:-}.full.json"; exit 0; }; done
    cat "$FX/show.${4:-}.json"; exit 0 ;;
  label)   exit 0 ;;
  comment)
    [ -f "$FX/comment_fail" ] && exit 1
    if [ -f "$FX/comment_fail_n" ]; then
      C="$(( $(cat "$FX/comment_calls" 2>/dev/null || echo 0) + 1 ))"; echo "$C" > "$FX/comment_calls"
      if [ "$C" -le "$(cat "$FX/comment_fail_n")" ]; then exit 1; fi
    fi
    printf '%s\t%s\n' "${4:-}" "${@: -1}" >> "$FX/comments.log"; exit 0 ;;
  create)
    N="$(( $(cat "$FX/n_created" 2>/dev/null || echo 0) + 1 ))"; echo "$N" > "$FX/n_created"
    MD='{}'; PREV=''
    for a in "$@"; do [ "$PREV" = "--metadata" ] && MD="$a"; PREV="$a"; done
    jq --arg id "ga-tri$N" --argjson md "$MD" '. + [{id:$id,status:"open",labels:["triagem-tecnica"],metadata:$md}]' "$FX/list.json" > "$FX/list.tmp" \
      && mv "$FX/list.tmp" "$FX/list.json"
    printf '%s\n' "$*" >> "$FX/created.log"; echo "ga-tri$N"; exit 0 ;;
esac
exit 0
SH
printf '#!/usr/bin/env bash\nexit 0\n' > "$BIN/git"
chmod +x "$BIN/bd" "$BIN/git"

# ── cenários do R5: a varredura inteira sobre uma bead técnica travada no disjuntor (ga-tec) ──
LAB='["gate:needs-human:technical","gate:fix-attempt:3","story:approved"]'
setup() {  # setup <nome> — loja nova e SEM carimbo de cooldown
  FX="$TMP/fx.$1"; rm -rf "$FX"; mkdir -p "$FX"; export FX_DIR="$FX"
  printf '[{"id":"ga-tec","status":"open","labels":%s}]\n' "$LAB" > "$FX/list.json"
  printf '[{"id":"ga-tec","status":"open","labels":%s,"comments_omitted":true}]\n' "$LAB" > "$FX/show.ga-tec.json"
  printf '[{"id":"ga-tec","status":"open","labels":%s,"comments":[]}]\n' "$LAB" > "$FX/show.ga-tec.full.json"
  : > "$FX/comments.log"; : > "$FX/created.log"
  rm -rf "$TMP/.gc/runtime/gate-auto-unblock-r5-alerted"
}
sweep() {  # sweep [VAR=val...] — um passe sobre a fixture ATUAL; o carimbo do cooldown fica entre passes
  env "$@" GC_CITY_PATH="$TMP" WA_RIG="$TMP/none-wa" PS_RIG="$TMP/none-ps" GATE_AUTO_UNBLOCK_LOG="$TMP/log" \
    GATE_AUTO_UNBLOCK_LOCK="$TMP/gau.lock" GATE_AUTO_UNBLOCK_ET="$ET" BD=bd GIT=git bash "$GAU" > "$TMP/last.out" 2>&1
}
LATER="GATE_AUTO_UNBLOCK_R5_COOLDOWN=0"   # «a janela de 6 h já passou»: o carimbo existe mas não segura mais o passe
ptr()  { grep -c -E "^ga-tec"$'\t'".*$1" "$FX/comments.log" || true; }   # avisos NA BEAD TRAVADA que citam a triagem $1
mayor(){ grep -c -F 'Escalando ao Mayor' "$FX/comments.log" || true; }
made() { cat "$FX/n_created" 2>/dev/null || echo 0; }
close_tri() {  # close_tri <id> — o dog fechou a triagem (a bead segue travada)
  jq --arg id "$1" 'map(if .id == $id then .status = "closed" else . end)' "$FX/list.json" > "$FX/list.tmp" && mv "$FX/list.tmp" "$FX/list.json"
}

echo "gate-auto-unblock triagem, raros do gate em ga-eoic236 (ga-2solq3t) selftest"

# ═══ ACHADO 1 ═══
echo "── A: «novo», o aviso falha, o caminho antigo falha; o passe seguinte vê «aberta» ──"
setup a; : > "$FX/comment_fail"
sweep $LATER
check A0 "passe 1 (bd comment com defeito): a triagem ga-tri1 foi criada e nenhum comentário saiu" \
  "$([ "$(made)" = 1 ] && [ ! -s "$FX/comments.log" ]; echo $?)" "made=$(made) comments=[$(cut -f2 "$FX/comments.log" | head -c 200)] out=$(head -c 300 "$TMP/last.out")"
rm -f "$FX/comment_fail"
sweep $LATER
check A1 "passe 2 (bd comment voltou): a bead travada recebe o aviso que cita ga-tri1" \
  "$([ "$(ptr ga-tri1)" = 1 ]; echo $?)" "avisos=$(ptr ga-tri1) comments=[$(cut -f2 "$FX/comments.log" | head -c 200)]"
check A2 "passe 2: ainda UMA triagem e nada de «Escalando ao Mayor»" \
  "$([ "$(made)" = 1 ] && [ "$(mayor)" = 0 ]; echo $?)" "made=$(made) mayor=$(mayor)"
sweep $LATER; sweep $LATER
check A3 "passes 3 e 4: o aviso saiu UMA vez (sem repetir a cada passe), sem 2ª triagem e sem Mayor" \
  "$([ "$(ptr ga-tri1)" = 1 ] && [ "$(made)" = 1 ] && [ "$(mayor)" = 0 ]; echo $?)" "avisos=$(ptr ga-tri1) made=$(made) mayor=$(mayor)"

echo "── A': o aviso falha de novo no passe «aberta»: a falha não vira carimbo ──"
setup a2; : > "$FX/comment_fail"
sweep $LATER; sweep $LATER    # 1: cria a triagem; 2: «aberta», e o aviso falha outra vez
rm -f "$FX/comment_fail"
sweep    # passe 3 com o cooldown PADRÃO (6 h): se o passe 2 gravou carimbo sem entregar nada, este é suprimido e o aviso some por 6 h
check Ap1 "passe 3 (cooldown padrão): o aviso que falhou no passe 2 sai agora — a falha não foi gravada como entregue" \
  "$([ "$(ptr ga-tri1)" = 1 ]; echo $?)" "avisos=$(ptr ga-tri1) made=$(made) out=$(head -c 300 "$TMP/last.out")"

echo "── B: «novo», o aviso falha mas o comentário do caminho antigo passa ──"
setup b; echo 1 > "$FX/comment_fail_n"
sweep $LATER
check B0 "passe 1: triagem criada, o aviso falhou e só o comentário do caminho antigo (Mayor) saiu" \
  "$([ "$(made)" = 1 ] && [ "$(mayor)" = 1 ] && [ "$(ptr ga-tri1)" = 0 ]; echo $?)" "made=$(made) mayor=$(mayor) avisos=$(ptr ga-tri1)"
rm -f "$FX/comment_fail_n" "$FX/comment_calls"
sweep $LATER
check B1 "passe 2 (carimbo do caminho antigo já existe): o aviso que nunca saiu sai agora" \
  "$([ "$(ptr ga-tri1)" = 1 ]; echo $?)" "avisos=$(ptr ga-tri1) comments=[$(cut -f2 "$FX/comments.log" | head -c 300)]"
sweep $LATER
check B2 "passe 3: sem repetir o aviso e sem 2ª triagem" \
  "$([ "$(ptr ga-tri1)" = 1 ] && [ "$(made)" = 1 ]; echo $?)" "avisos=$(ptr ga-tri1) made=$(made)"

echo "── controles do achado 1 (já passam hoje; o conserto errado os quebra) ──"
setup c
sweep
check C1 "caminho feliz: UMA triagem, UM aviso que a cita, nada de Mayor" \
  "$([ "$(made)" = 1 ] && [ "$(ptr ga-tri1)" = 1 ] && [ "$(mayor)" = 0 ]; echo $?)" "made=$(made) avisos=$(ptr ga-tri1) mayor=$(mayor)"
sweep $LATER; sweep $LATER
check C2 "passes seguintes com a triagem aberta: quietos (o aviso não se repete, nada de 2ª triagem nem de Mayor)" \
  "$([ "$(ptr ga-tri1)" = 1 ] && [ "$(made)" = 1 ] && [ "$(mayor)" = 0 ]; echo $?)" "avisos=$(ptr ga-tri1) made=$(made) mayor=$(mayor)"
sweep    # cooldown padrão, carimbo fresco
check C3 "passe dentro do cooldown: suprimido, nenhum comentário novo" \
  "$([ "$(cut -f2 "$FX/comments.log" | grep -c . || true)" = 1 ]; echo $?)" "comentarios=$(wc -l < "$FX/comments.log" | tr -d ' ')"
close_tri ga-tri1
sweep $LATER
check C4 "a triagem 1 fechou e a bead segue travada: abre a 2ª e AVISA a 2ª (o aviso é por triagem, não por bead)" \
  "$([ "$(made)" = 2 ] && [ "$(ptr ga-tri2)" = 1 ]; echo $?)" "made=$(made) avisos2=$(ptr ga-tri2)"
sweep $LATER
check C5 "o passe seguinte, com a triagem 2 aberta: quieto (não repete o aviso da 2ª)" \
  "$([ "$(ptr ga-tri2)" = 1 ] && [ "$(made)" = 2 ]; echo $?)" "avisos2=$(ptr ga-tri2) made=$(made)"

echo "── D: o aviso é por triagem — a 2ª triagem, aberta por outro caminho, também tem de ser citada ──"
setup d
sweep
close_tri ga-tri1      # o dog fechou a 1ª (que o R5 avisou); a bead segue travada
jq '. + [{"id":"ga-tri2","status":"open","labels":["triagem-tecnica"],"metadata":{"triagem.alvo":"ga-tec"}}]' "$FX/list.json" > "$FX/list.tmp" && mv "$FX/list.tmp" "$FX/list.json"   # a 2ª veio de fora do R5 (o alerta, ou à mão)
sweep $LATER
check D1 "triagem 2 já aberta por outro caminho, a bead só cita a 1ª: o aviso da 2ª sai agora, sem 3ª triagem" \
  "$([ "$(ptr ga-tri2)" = 1 ] && [ "$(made)" = 1 ] && [ "$(mayor)" = 0 ]; echo $?)" "avisos2=$(ptr ga-tri2) made=$(made) mayor=$(mayor)"

# ═══ ACHADO 2 ═══
echo "── helper: triagem do alvo em cada situação do bd (alvo ga-tec) ──"
TRI='{"id":"ga-tri9","status":"%s","labels":["triagem-tecnica"],"metadata":{"triagem.alvo":"%s"}}'
hsetup() {  # hsetup <nome> <lista-json>
  FX="$TMP/fx.$1"; rm -rf "$FX"; mkdir -p "$FX"; export FX_DIR="$FX"
  printf '%s\n' "$2" > "$FX/list.json"; : > "$FX/comments.log"; : > "$FX/created.log"
  printf '[{"id":"ga-tec","priority":1}]\n' > "$FX/show.ga-tec.json"
}
hensure() {  # hensure [VAR=val...] — o helper direto; imprime «<rc>|<saída>»
  local out rc
  out="$(env BD=bd ET_CITY="$TMP" "$@" bash "$ET" ensure "$TMP" ga-tec r5 "motivo de teste" 2>&1)"; rc=$?
  printf '%s|%s' "$rc" "$out"
}
for ST in blocked deferred hooked pinned; do
  hsetup "h-$ST" "[$(printf "$TRI" "$ST" ga-tec)]"; R="$(hensure)"
  check "H-$ST" "triagem do alvo em «$ST»: continua viva — «aberta ga-tri9», não abre uma duplicada" \
    "$([ "$R" = '0|aberta ga-tri9' ] && [ ! -s "$FX/created.log" ]; echo $?)" "saida=[$R] created=$(head -c 120 "$FX/created.log")"
done
for ST in open in_progress; do
  hsetup "h-$ST" "[$(printf "$TRI" "$ST" ga-tec)]"; R="$(hensure)"
  check "K-$ST" "controle — triagem do alvo em «$ST»: «aberta ga-tri9»" "$([ "$R" = '0|aberta ga-tri9' ]; echo $?)" "saida=[$R]"
done
hsetup h-closed "[$(printf "$TRI" closed ga-tec)]"; R="$(hensure)"
check K-closed "controle — triagem do alvo FECHADA não é viva: abre outra («novo ga-tri1»)" "$([ "$R" = '0|novo ga-tri1' ]; echo $?)" "saida=[$R]"
hsetup h-semstatus '[{"id":"ga-tri9","labels":["triagem-tecnica"],"metadata":{"triagem.alvo":"ga-tec"}}]'; R="$(hensure)"
check H-semstatus "triagem do alvo SEM campo status (vazio): conta como viva, a dedup vale — «aberta», nunca uma duplicada" \
  "$([ "$R" = '0|aberta ga-tri9' ]; echo $?)" "saida=[$R]"
hsetup h-futura "[$(printf "$TRI" arquivada ga-tec)]"; R="$(hensure)"
check H-futura "situação que o helper não conhece («arquivada»): conta como viva — o inerte é não duplicar; a regra das 24 h devolve ao Mayor a que ninguém fecha" \
  "$([ "$R" = '0|aberta ga-tri9' ]; echo $?)" "saida=[$R]"
OLD2D="$(date -u -v-2d +%Y-%m-%dT%H:%M:%SZ 2>/dev/null || date -u -d '2 days ago' +%Y-%m-%dT%H:%M:%SZ)"   # «agora - 2 dias» (date BSD ou GNU)
hsetup h-velha "[{\"id\":\"ga-tri9\",\"status\":\"blocked\",\"labels\":[\"triagem-tecnica\"],\"created_at\":\"$OLD2D\",\"metadata\":{\"triagem.alvo\":\"ga-tec\"}}]"; R="$(hensure)"
check H-velha "triagem parada (blocked) há 2 dias que ninguém fechou: «velha», rc 1 — a regra das 24 h devolve ao Mayor a parada que ninguém resolve" \
  "$([ "$R" = '1|velha ga-tri9' ] && [ ! -s "$FX/created.log" ]; echo $?)" "saida=[$R] created=$(head -c 120 "$FX/created.log")"
hsetup h-alerta "[$(printf "$TRI" blocked ga-tec)]"; R="$(hensure ET_PER_ALVO_MAX=1)"
check H-alerta "o alerta (ET_PER_ALVO_MAX=1) com a triagem em blocked: «aberta», não «esgotada» (que mandaria o mail ao Mayor com a triagem parada)" \
  "$([ "$R" = '0|aberta ga-tri9' ]; echo $?)" "saida=[$R]"

echo "── helper: o teto de abertas (ET_OPEN_MAX=1) conta a triagem viva de OUTRO alvo, pela MESMA regra da dedup ──"
for ST in blocked deferred hooked pinned arquivada; do
  hsetup "t-$ST" "[$(printf "$TRI" "$ST" ga-outro)]"; R="$(hensure ET_OPEN_MAX=1)"
  check "T-$ST" "uma triagem de outro alvo em «$ST» ocupa o teto: «teto», rc 1, nada criado" \
    "$([ "$R" = '1|teto' ] && [ ! -s "$FX/created.log" ]; echo $?)" "saida=[$R] created=$(head -c 120 "$FX/created.log")"
done
hsetup t-semstatus '[{"id":"ga-tri9","labels":["triagem-tecnica"],"metadata":{"triagem.alvo":"ga-outro"}}]'; R="$(hensure ET_OPEN_MAX=1)"
check T-semstatus "uma triagem de outro alvo SEM campo status ocupa o teto: «teto» (vazio = viva também no teto)" \
  "$([ "$R" = '1|teto' ] && [ ! -s "$FX/created.log" ]; echo $?)" "saida=[$R] created=$(head -c 120 "$FX/created.log")"
hsetup t-closed "[$(printf "$TRI" closed ga-outro)]"; R="$(hensure ET_OPEN_MAX=1)"
check K-tclosed "controle — a triagem FECHADA de outro alvo não ocupa o teto: abre («novo ga-tri1»)" "$([ "$R" = '0|novo ga-tri1' ]; echo $?)" "saida=[$R]"
hsetup t-open "[$(printf "$TRI" open ga-outro)]"; R="$(hensure ET_OPEN_MAX=1)"
check K-topen "controle — a triagem aberta de outro alvo ocupa o teto: «teto»" "$([ "$R" = '1|teto' ]; echo $?)" "saida=[$R]"

echo "── R5 ponta a ponta: a triagem do alvo está em blocked ──"
setup p; jq --arg a ga-tec '. + [{"id":"ga-tri9","status":"blocked","labels":["triagem-tecnica"],"metadata":{"triagem.alvo":$a}}]' "$FX/list.json" > "$FX/list.tmp" && mv "$FX/list.tmp" "$FX/list.json"
sweep $LATER
check P1 "R5 com a triagem do alvo parada (blocked): NÃO abre uma duplicada nem escala ao Mayor" \
  "$([ "$(made)" = 0 ] && [ "$(mayor)" = 0 ]; echo $?)" "made=$(made) mayor=$(mayor) comments=[$(cut -f2 "$FX/comments.log" | head -c 200)]"
check P2 "R5 com a triagem do alvo parada (blocked): a bead travada passa a citar ga-tri9" \
  "$([ "$(ptr ga-tri9)" = 1 ]; echo $?)" "avisos=$(ptr ga-tri9)"

echo "──"
echo "passou: $PASS  falhou: $FAIL"
echo "RESULTADO falhas=$FAIL de $((PASS+FAIL)): $RED"
[ "$FAIL" -eq 0 ]
