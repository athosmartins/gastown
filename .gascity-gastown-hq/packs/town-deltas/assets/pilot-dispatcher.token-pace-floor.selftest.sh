#!/usr/bin/env bash
# pilot-dispatcher.token-pace-floor.selftest.sh (ga-rapwwud) — o PISO FIXO do freio de tokens: o arquivo $GC_CITY/.gc/token-pace.floor (1 ou 2) faz o Pilot nunca abrir sessão
# nova para P3/P4 (piso 1) nem P2/P3/P4 (piso 2), seja qual for a medida do ritmo e MESMO com o botão PILOT_TOKEN_PACE=off (Athos 19/12: «desde agora, eu já quero que a gente
# não puxe sozinha beads P2 ou inferior»). Roda o bloco REAL do Pilot (extraído) sob `set -euo pipefail`, a opção do próprio Pilot, e o _filter_candidates REAL.
#
# Contents
#   Conteúdo do arquivo · Arquivo presente mas ilegível · Nível medido x piso · O nível do piso exportado · Âncora em $GC_CITY · Ponta a ponta com o botão · Amarração · Paridade com o watchdog
#
# Trava o que o review adversarial do commit 7abe34fea achou: (1) o botão off/0 anulava o piso dentro do _filter_candidates (o bloco subia o nível, o filtro o zerava e o log dizia que
# P2/P3/P4 estavam seguradas); (2) piso presente mas ilegível (sem permissão, pasta) matava a varredura INTEIRA pelo set -e e link pendurado soltava o piso em silêncio; (3) o arquivo
# era procurado ao lado do script, não em $GC_CITY/.gc (a âncora de todo .gc do Pilot e da semente de teste PILOT_CITY_OVERRIDE); (4) qualquer texto com um «1» ou «2» virava piso.
# O leitor do watchdog (_pmrw_floor_min, scripts/pilot-missing-route-watchdog.sh) lê o mesmo arquivo com a mesma regra: a tabela de conteúdos roda nos dois e a paridade é conferida.
# As camadas são separadas de propósito: a semântica (cenários 1-3, 5) passa o caminho por TOKEN_PACE_FLOOR_FILE, que o Pilot de antes do conserto também respeita; a âncora é o cenário 4.
# Hermético: estado, log, notify e piso são temporários; nada toca o .gc vivo, nem bd/gc/rede. DISPATCHER=<pilot> troca o Pilot sob teste; ORIG_DISPATCHER=<pré-patch> faz o diferencial.
set -uo pipefail
SELF_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
DISPATCHER="${DISPATCHER:-$SELF_DIR/pilot-dispatcher.sh}"
ORIG_DISPATCHER="${ORIG_DISPATCHER:-}"
WATCHDOG="${WATCHDOG:-$SELF_DIR/../../../scripts/pilot-missing-route-watchdog.sh}"
ASSETS="$(cd "$(dirname "$DISPATCHER")" && pwd)"
TPM="${TOKEN_PACE_PY:-$ASSETS/token-pace-mode.py}"
PASS=0; FAIL=0
ok()  { echo "  ✓ $*"; PASS=$((PASS+1)); }
bad() { echo "  ✗ $*"; FAIL=$((FAIL+1)); }
WORK="$(mktemp -d "${TMPDIR:-/tmp}/pilot-token-pace-floor-selftest.XXXXXX")"
trap 'chmod -R u+rwx "$WORK" 2>/dev/null; rm -rf "$WORK"' EXIT

[ -r "$DISPATCHER" ] && [ -r "$TPM" ] || { echo "FATAL: Pilot ($DISPATCHER) ou token-pace-mode.py ($TPM) ilegível" >&2; exit 2; }
extract_block() { sed -n '/^PILOT_TOKEN_PACE_LEVEL=0$/,/^export PILOT_TOKEN_PACE_LEVEL$/p' "$1"; }
extract_block "$DISPATCHER" > "$WORK/block.sh"
{ [ "$(wc -l < "$WORK/block.sh")" -ge 5 ] && [ "$(tail -1 "$WORK/block.sh")" = "export PILOT_TOKEN_PACE_LEVEL" ]; } || { echo "FATAL: bloco do freio não encontrado em $DISPATCHER" >&2; exit 2; }
printf '#!/bin/sh\necho "$*" >> "${NOTIFY_SINK:?}"\n' > "$WORK/notify"; chmod +x "$WORK/notify"

CITY="$WORK/city"; mkdir -p "$CITY/.gc"; FLOOR="$CITY/.gc/token-pace.floor"
put() { rm -rf "$FLOOR"; printf "$1" > "$FLOOR"; }          # $1 = formato do printf (o conteúdo do arquivo do piso)

# run_block <tag> <nível medido 0|1|2> <PILOT_TOKEN_PACE> <city> [TOKEN_PACE_FLOOR_FILE] → "rc=<n> LEVEL=<n|DIED> FLOOR=<n|unset|?>"; o stderr fica em $WORK/<tag>.err
# O script gerado mora em $WORK/s/x/y/: o «3 níveis acima do script» de uma âncora errada cai em $WORK, longe de $CITY.
run_block() {
  local tag="$1" measured="$2" pace="$3" city="$4" floor_env="${5:-}" now rc lvl
  now=$(date +%s); mkdir -p "$WORK/s/x/y"
  printf 'level=%s\nsince=%s\np3_since=%s\npace=80.0\nmeasured=3\naccounts=4\nat=%s\n' "$measured" "$((now-600))" "$((now-600))" "$((now-60))" > "$WORK/$tag.state"
  : > "$WORK/$tag.notify"
  {
    echo 'set -euo pipefail'                                  # a opção REAL do Pilot (pilot-dispatcher.sh:79)
    echo 'log() { echo "[x] [pilot-dispatcher] $*" >&2; }'
    echo 'DRY_RUN=0'
    echo "PILOT_TOKEN_PACE=$pace"
    echo "GC_CITY=\"$city\""
    echo "TOKEN_PACE_PY=\"$TPM\""
    [ -z "$floor_env" ] || echo "TOKEN_PACE_FLOOR_FILE=\"$floor_env\""
    cat "$WORK/block.sh"
    echo 'echo "LEVEL=$PILOT_TOKEN_PACE_LEVEL FLOOR=${PILOT_TOKEN_PACE_FLOOR_LEVEL:-unset}"'
  } > "$WORK/s/x/y/$tag.run.sh"
  env TOKEN_PACE_STATE_FILE="$WORK/$tag.state" TOKEN_PACE_LOG="$WORK/$tag.log" TOKEN_PACE_OFF_FILE="$WORK/nope.off" \
      TOKEN_PACE_NOTIFY_CMD="$WORK/notify" NOTIFY_SINK="$WORK/$tag.notify" MTM_USAGE_STORE="$WORK/nao-existe.json" \
      bash "$WORK/s/x/y/$tag.run.sh" > "$WORK/$tag.out" 2> "$WORK/$tag.err"
  rc=$?
  lvl=$(grep -o '^LEVEL=.*' "$WORK/$tag.out" | tail -1)
  echo "rc=$rc ${lvl:-LEVEL=DIED FLOOR=?}"
}
blk() { run_block "$1" "$2" "$3" "$CITY" "$FLOOR"; }          # o arquivo é passado por TOKEN_PACE_FLOOR_FILE: a semântica, sem depender da âncora
expect() { [ "$1" = "$2" ] && ok "$3" || bad "$3: esperava [$2], veio [$1]"; }
expect_lv() { local g="${1% FLOOR=*}"; [ "$g" = "$2" ] && ok "$3" || bad "$3: esperava [$2], veio [$g]"; }     # só rc e LEVEL (o contrato que o Pilot de antes também cumpre)
warned() { grep -q 'WARN: token pace floor' "$WORK/$1.err"; }

echo "Scenario 1: conteúdo do arquivo (nível medido 0, botão ligado) — ausente = sem piso; presente = 1ª palavra da 1ª linha, só 1 ou 2; o resto = piso 2 COM aviso"
rm -rf "$FLOOR"
expect_lv "$(blk c-aus 0 1)" "rc=0 LEVEL=0" "sem arquivo: sem piso, vale a medida (0)"; warned c-aus && bad "arquivo ausente não pode avisar"
put '2\n';                 expect_lv "$(blk c-2 0 1)"    "rc=0 LEVEL=2" "«2» → piso 2"
put '1\n';                 expect_lv "$(blk c-1 0 1)"    "rc=0 LEVEL=1" "«1» → piso 1"
put '2';                   expect_lv "$(blk c-2n 0 1)"   "rc=0 LEVEL=2" "«2» sem quebra de linha final → piso 2"
put ' 2 \r\n';             expect_lv "$(blk c-crlf 0 1)" "rc=0 LEVEL=2" "espaços e CRLF em volta do «2» não importam"
put '2 # Athos 19/12\n';   expect_lv "$(blk c-2c 0 1)"   "rc=0 LEVEL=2" "«2 # nota» → piso 2 (só a 1ª palavra conta)"
put '1 # nota 2\n';        expect_lv "$(blk c-1c 0 1)"   "rc=0 LEVEL=1" "«1 # nota 2» → piso 1, não 2 (o número da nota não conta)"
for row in 'vazio|' 'abc|abc\n' 'zero|0\n' 'três|3\n' 'doze|12\n' 'prosa com um 1|sem piso, ver 1\n' 'comentário antes|# 1\n2\n' 'linha em branco antes|\n2\n'; do
  name="${row%%|*}"; fmt="${row#*|}"; tag="c-j-${name// /_}"; put "$fmt"
  expect_lv "$(blk "$tag" 0 1)" "rc=0 LEVEL=2" "ilegível/fora de 1|2 ($name) → piso 2, a dúvida segura"
  warned "$tag" && ok "…e o aviso fica no log ($name)" || bad "…faltou o aviso de piso ilegível ($name)"
done

echo "Scenario 2: o arquivo EXISTE mas não dá para ler — a varredura NÃO morre (set -e) e o piso NÃO solta"
if [ "$(id -u)" != 0 ]; then
  put '2\n'; chmod 000 "$FLOOR"
  expect_lv "$(blk u-perm 0 1)" "rc=0 LEVEL=2" "sem permissão de leitura: a varredura segue com piso 2 (antes: rc=1, o Pilot morria calado)"
  warned u-perm && ok "…com aviso no log" || bad "…sem aviso no log"
  chmod 644 "$FLOOR"
else echo "  (root: chmod 000 não impede a leitura — caso pulado)"; fi
rm -rf "$FLOOR"; mkdir "$FLOOR"
expect_lv "$(blk u-dir 0 1)" "rc=0 LEVEL=2" "é uma pasta: a varredura segue com piso 2 (antes: rc=1)"
warned u-dir && ok "…com aviso no log" || bad "…sem aviso no log"
rmdir "$FLOOR"
ln -s "$WORK/alvo-que-sumiu" "$FLOOR"
expect_lv "$(blk u-dang 0 1)" "rc=0 LEVEL=2" "link pendurado conta como piso PRESENTE e ilegível (antes: nível 0, o piso soltava em silêncio)"
warned u-dang && ok "…com aviso no log" || bad "…sem aviso no log"
rm -f "$FLOOR"; printf '2\n' > "$WORK/alvo"; ln -s "$WORK/alvo" "$FLOOR"
expect_lv "$(blk u-link 0 1)" "rc=0 LEVEL=2" "link válido para um arquivo com «2» → piso 2"; warned u-link && bad "link válido não pode avisar"
rm -f "$FLOOR" "$WORK/alvo"

echo "Scenario 3: nível medido x piso — o nível da varredura é o MAIOR dos dois; o piso nunca solta uma medida mais alta"
put '2\n'
expect_lv "$(blk m-21 1 1)" "rc=0 LEVEL=2" "piso 2 com medida 1 → 2"
expect_lv "$(blk m-22 2 1)" "rc=0 LEVEL=2" "piso 2 com medida 2 → 2"
put '1\n'
expect_lv "$(blk m-10 0 1)" "rc=0 LEVEL=1" "piso 1 com medida 0 → 1"
expect_lv "$(blk m-12 2 1)" "rc=0 LEVEL=2" "piso 1 com medida 2 → 2 (a medida mais alta vale; o piso é só o chão)"
rm -f "$FLOOR"
expect_lv "$(blk m-02 2 1)" "rc=0 LEVEL=2" "sem piso, a medida 2 vale sozinha"

echo "Scenario 3b: o piso aplicado é exportado em PILOT_TOKEN_PACE_FLOOR_LEVEL (0 sem arquivo, 1, 2) — é o que o _filter_candidates lê quando o botão está off"
rm -f "$FLOOR";  expect "$(blk x-0 0 1)" "rc=0 LEVEL=0 FLOOR=0" "sem arquivo → FLOOR=0 (e não «unset»)"
put '1\n';       expect "$(blk x-1 0 1)" "rc=0 LEVEL=1 FLOOR=1" "piso 1 → FLOOR=1"
put '2\n';       expect "$(blk x-2 0 off)" "rc=0 LEVEL=2 FLOOR=2" "piso 2 com o botão off → LEVEL=2 FLOOR=2"
put 'abc\n';     expect "$(blk x-j 0 1)" "rc=0 LEVEL=2 FLOOR=2" "piso ilegível → FLOOR=2"
rm -f "$FLOOR"

echo "Scenario 4: o arquivo é procurado em \$GC_CITY/.gc (âncora do Pilot e da semente PILOT_CITY_OVERRIDE), não ao lado do script"
rm -f "$FLOOR"; mkdir -p "$WORK/.gc"; printf '2\n' > "$WORK/.gc/token-pace.floor"        # isca: 3 níveis acima de $WORK/s/x/y, onde o script gerado mora
expect_lv "$(run_block a-decoy 0 1 "$CITY")" "rc=0 LEVEL=0" "piso ao lado do script mas fora de \$GC_CITY é IGNORADO (antes: lido, e o teste de uma cidade de fixture herdava o piso vivo)"
rm -f "$WORK/.gc/token-pace.floor"
put '2\n'
expect_lv "$(run_block a-city 0 1 "$CITY")" "rc=0 LEVEL=2" "piso em \$GC_CITY/.gc vale (caminho padrão), com o script morando em outro lugar"
rm -f "$FLOOR"; printf '2\n' > "$WORK/override.floor"
expect_lv "$(run_block a-env 0 1 "$CITY" "$WORK/override.floor")" "rc=0 LEVEL=2" "TOKEN_PACE_FLOOR_FILE troca o arquivo (semente de teste)"

echo "Scenario 5: ponta a ponta — o bloco REAL + o _filter_candidates REAL; o botão PILOT_TOKEN_PACE=off|0 desliga a MEDIDA, não o piso do Athos"
cat > "$WORK/input.json" <<'JSON'
[ {"id":"ga-p0","priority":0,"labels":[],"description":"x"}, {"id":"ga-p1","priority":1,"labels":[],"description":"x"},
  {"id":"ga-p2","priority":2,"labels":[],"description":"x"}, {"id":"ga-p3","priority":3,"labels":[],"description":"x"},
  {"id":"ga-p4","priority":4,"labels":[],"description":"x"} ]
JSON
# run_e2e <pilot> <tag> <PILOT_TOKEN_PACE> <ABSENT|conteúdo do piso> → ids que PASSAM pelo filtro; o stderr (log do Pilot) fica em $WORK/<tag>.err
run_e2e() {
  local src="$1" tag="$2" pace="$3" floor="$4" now city; now=$(date +%s); city="$WORK/e2e-$tag"; mkdir -p "$city/.gc" "$WORK/s/x/y"
  [ "$floor" = ABSENT ] || printf '%s\n' "$floor" > "$city/.gc/token-pace.floor"
  printf 'level=0\nsince=%s\np3_since=%s\npace=80.0\nmeasured=3\naccounts=4\nat=%s\n' "$((now-600))" "$((now-600))" "$((now-60))" > "$WORK/$tag.state"
  : > "$WORK/$tag.notify"
  {
    echo 'set -uo pipefail'
    echo 'log() { echo "[x] [pilot-dispatcher] $*" >&2; }'
    echo 'DRY_RUN=0'
    echo "PILOT_TOKEN_PACE=$pace"; echo 'export PILOT_TOKEN_PACE'
    echo "GC_CITY=\"$city\""; echo "TOKEN_PACE_PY=\"$TPM\""
    echo "TOKEN_PACE_FLOOR_FILE=\"$city/.gc/token-pace.floor\""
    sed -n '/^_log_exclusions() {/,/^}$/p' "$src"
    echo "source \"$ASSETS/framework-marker-labels.sh\""
    awk '/^_FILTER_PREAPPROVAL_LABELS=/{print} /^_FILTER_FRAMEWORK_MARKER_LABELS=/{print} /^_FILTER_RECLAIM_CAP=/{print} /^_PILOT_ENGINE_REBUILD_RE=/{print} /^_PILOT_ENGINE_REBUILD_NONREQUEST_RE=/{print}' "$src"
    sed -n '/^_filter_candidates() {/,/^}$/p' "$src"
    echo 'SELF_BEAD_ID=""; PILOT_GATE_FOCUS=0'
    extract_block "$src"
    echo "_filter_candidates < \"$WORK/input.json\""
  } > "$WORK/s/x/y/$tag.run.sh"
  env TOKEN_PACE_STATE_FILE="$WORK/$tag.state" TOKEN_PACE_LOG="$WORK/$tag.log" TOKEN_PACE_OFF_FILE="$WORK/nope.off" \
      TOKEN_PACE_NOTIFY_CMD="$WORK/notify" NOTIFY_SINK="$WORK/$tag.notify" MTM_USAGE_STORE="$WORK/nao-existe.json" \
      bash "$WORK/s/x/y/$tag.run.sh" > "$WORK/$tag.out" 2> "$WORK/$tag.err"
  jq -r '[.[].id] | join(" ")' "$WORK/$tag.out" 2>/dev/null || echo "ILEGIVEL"
}
ALL="ga-p0 ga-p1 ga-p2 ga-p3 ga-p4"; P01="ga-p0 ga-p1"; P012="ga-p0 ga-p1 ga-p2"
expect "$(run_e2e "$DISPATCHER" e-ctl 1 ABSENT)"  "$ALL"  "controle: sem piso e botão ligado, nada é segurado (nível 0)"
expect "$(run_e2e "$DISPATCHER" e-on2 1 2)"       "$P01"  "piso 2, botão ligado: só P0/P1 passam"
expect "$(run_e2e "$DISPATCHER" e-on1 1 1)"       "$P012" "piso 1, botão ligado: P0/P1/P2 passam (P3/P4 seguradas)"
for b in off OFF Off 0; do
  expect "$(run_e2e "$DISPATCHER" "e-off2-$b" "$b" 2)" "$P01" "piso 2 com PILOT_TOKEN_PACE=$b: só P0/P1 passam (antes: o filtro zerava o nível e P0..P4 passavam)"
done
expect "$(run_e2e "$DISPATCHER" e-off1 off 1)"    "$P012" "piso 1 com o botão off: P3/P4 seguradas"
expect "$(run_e2e "$DISPATCHER" e-offj off abc)"  "$P01"  "piso ilegível com o botão off: vale 2"
expect "$(run_e2e "$DISPATCHER" e-offn off ABSENT)" "$ALL" "SEM piso, o botão off continua desligando tudo (o botão não mudou para quem não tem piso)"
grep -q 'Token pace FLOOR 2' "$WORK/e-off2-off.err" && ok "o log do Pilot diz «FLOOR 2» com o botão off…" || bad "faltou a linha «Token pace FLOOR 2» no log"
[ "$(run_e2e "$DISPATCHER" e-off2-log off 2)" = "$P01" ] && ok "…e é VERDADE: P2/P3/P4 realmente não passam (o log não promete mais do que o código faz)" || bad "o log diz que P2/P3/P4 não ganham sessão, mas o filtro as deixou passar"
if [ -n "$ORIG_DISPATCHER" ]; then
  [ "$(run_e2e "$ORIG_DISPATCHER" e-orig off 2)" != "$P01" ] && ok "diferencial: o Pilot pré-patch deixa P2+ passar com o botão off — o teste distingue a mudança" || bad "diferencial: o pré-patch já segurava P2+ com o botão off"
fi

echo "Scenario 6: amarração — o que os outros selftests e o prod-test do freio dependem"
[ "$(grep -c '"\$_tp_py" tick' "$DISPATCHER")" -eq 1 ] && ok "o tick do freio continua sendo chamado UMA vez" || bad "esperava 1 chamada do tick"
[ "$(grep -c '^export PILOT_TOKEN_PACE_LEVEL$' "$DISPATCHER")" -eq 1 ] && ok "a linha «export PILOT_TOKEN_PACE_LEVEL» continua exata e única (a faixa extraída por 2 selftests termina nela)" || bad "a linha de export mudou ou duplicou"
grep -q '^export PILOT_TOKEN_PACE_FLOOR_LEVEL$' "$DISPATCHER" && ok "o nível do piso é exportado (o filtro lê com o botão off)" || bad "PILOT_TOKEN_PACE_FLOOR_LEVEL não é exportado"
lt=$(grep -n '"\$_tp_py" tick' "$DISPATCHER" | head -1 | cut -d: -f1); lf=$(grep -n '^_tp_floor_file=' "$DISPATCHER" | head -1 | cut -d: -f1)
{ [ -n "$lt" ] && [ -n "$lf" ] && [ "$lf" -gt "$lt" ]; } && ok "o piso é lido DEPOIS do tick (linha $lf > $lt): o nível final é o maior dos dois" || bad "ordem errada: tick [$lt], piso [$lf]"
grep -q 'GC_CITY/.gc/token-pace.floor' "$WORK/block.sh" && ok "o caminho padrão do piso é \$GC_CITY/.gc/token-pace.floor" || bad "o caminho padrão do piso não é \$GC_CITY/.gc/token-pace.floor"

echo "Scenario 7: paridade — o leitor do watchdog (_pmrw_floor_min) lê o MESMO arquivo com a MESMA regra (0 sem piso, 3 = piso 1, 2 = piso 2)"
if [ -r "$WATCHDOG" ] && grep -q '^_pmrw_floor_min() {' "$WATCHDOG"; then
  { echo 'log() { echo "[x] [pmrw] $*" >&2; }'; sed -n '/^_pmrw_floor_min() {/,/^}$/p' "$WATCHDOG"; } > "$WORK/wd-fn.sh"
  wd_min() { env PMRW_TOKEN_FLOOR_FILE="$1" bash -c 'source "$0"; _pmrw_floor_min' "$WORK/wd-fn.sh" 2>/dev/null; }
  pilot_to_wd() { case "$1" in 0) echo 0 ;; 1) echo 3 ;; 2) echo 2 ;; *) echo "?" ;; esac; }
  rm -rf "$FLOOR"; expect "$(wd_min "$FLOOR")" "0" "watchdog: sem arquivo → 0 (nada segurado)"
  for row in '2|2\n' '1|1\n' '2 sem LF|2' 'crlf|  2 \r\n' 'comentário|2 # nota\n' 'nota com número|1 # nota 2\n' 'vazio|' 'abc|abc\n' 'zero|0\n' 'doze|12\n' 'prosa|sem piso, ver 1\n' 'comentário antes|# 1\n2\n'; do
    name="${row%%|*}"; fmt="${row#*|}"; put "$fmt"
    p=$(blk "p-${name// /_}" 0 1); pf="${p##*FLOOR=}"
    expect "$(wd_min "$FLOOR")" "$(pilot_to_wd "$pf")" "paridade com o Pilot para «$name» (piso do Pilot $pf)"
  done
  rm -rf "$FLOOR"; mkdir "$FLOOR";   expect "$(wd_min "$FLOOR")" "2" "watchdog: o arquivo é uma pasta → 2 (a dúvida segura, como no Pilot)"; rmdir "$FLOOR"
  ln -s "$WORK/sumiu" "$FLOOR";      expect "$(wd_min "$FLOOR")" "2" "watchdog: link pendurado → 2"; rm -f "$FLOOR"
else
  bad "o leitor do watchdog (_pmrw_floor_min em $WATCHDOG) não existe: o REPAIR do watchdog devolveria ao pool as beads que o piso segura"
fi

echo "── RESULTS: $PASS passed, $FAIL failed ──"
[ "$FAIL" -eq 0 ]
