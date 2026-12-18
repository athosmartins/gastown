#!/usr/bin/env bash
# pilot-dispatcher.token-pace.selftest.sh (ga-nx5cqvk.5) — a metade do Pilot do FREIO POR RITMO SEMANAL DE TOKENS: com PILOT_TOKEN_PACE_LEVEL=1 o _filter_candidates tira P3/P4; com 2, também P2.
# Trava: nível 0/ausente/unknown = filtro inerte (fail-open); P0/P1 nunca somem; prioridade ilegível (ausente, null, texto sem número, objeto, fora de 0..9) nunca é segurada, "P3"/"3" em
# texto são lidos; os outros vetos e a ordem ficam; nível torto e falha do jq deixam a lista passar COM aviso; cada segurada deixa uma linha EXCLUÍDO; PILOT_TOKEN_PACE=off desliga;
# o tick é chamado UMA vez, depois do bloco do modo foco, e o nível é exportado. ORIG_DISPATCHER=<pré-patch> faz o diferencial. Mesmo arnês de pilot-dispatcher.gate-focus.selftest.sh.
set -uo pipefail
SELF_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
DISPATCHER="${DISPATCHER:-$SELF_DIR/pilot-dispatcher.sh}"
ORIG_DISPATCHER="${ORIG_DISPATCHER:-}"
PASS=0; FAIL=0
ok()  { echo "  ✓ $*"; PASS=$((PASS+1)); }
bad() { echo "  ✗ $*"; FAIL=$((FAIL+1)); }
WORK="$(mktemp -d "${TMPDIR:-/tmp}/pilot-token-pace-selftest.XXXXXX")"
trap 'rm -rf "$WORK"' EXIT

cat > "$WORK/input.json" <<'JSON'
[
  {"id":"ga-p0","priority":0,"labels":[],"description":"x"}, {"id":"ga-p1","priority":1,"labels":[],"description":"x"},
  {"id":"ga-p2","priority":2,"labels":[],"description":"x"}, {"id":"ga-p3","priority":3,"labels":[],"description":"x"},
  {"id":"ga-p4","priority":4,"labels":[],"description":"x"}, {"id":"ga-raro","priority":3,"labels":["raro-de:gate"],"description":"x"},
  {"id":"ga-s-p3","priority":"P3","labels":[],"description":"x"}, {"id":"ga-s-3","priority":"3","labels":[],"description":"x"}, {"id":"ga-s-p0","priority":"P0","labels":[],"description":"x"},
  {"id":"ga-nopri","labels":[],"description":"x"}, {"id":"ga-nullpri","priority":null,"labels":[],"description":"x"}, {"id":"ga-junkpri","priority":"alta","labels":[],"description":"x"},
  {"id":"ga-objpri","priority":{"v":3},"labels":[],"description":"x"}, {"id":"ga-infpri","priority":"inf","labels":[],"description":"x"}, {"id":"ga-hugepri","priority":99,"labels":[],"description":"x"},
  {"id":"ga-p3-veto","priority":3,"labels":["gt:rig"],"description":"já cortada pelo marcador de framework"}
]
JSON

run_filter() { # src tag level [extra shell]
  local src="$1" tag="$2" level="$3" extra="${4:-}"
  { echo 'log()  { echo "[x] [pilot-dispatcher] $*"; }'
    sed -n '/^_log_exclusions() {/,/^}$/p' "$src"
    echo "source \"$SELF_DIR/framework-marker-labels.sh\""
    awk '/^_FILTER_PREAPPROVAL_LABELS=/{print} /^_FILTER_FRAMEWORK_MARKER_LABELS=/{print} /^_FILTER_RECLAIM_CAP=/{print} /^_PILOT_ENGINE_REBUILD_RE=/{print} /^_PILOT_ENGINE_REBUILD_NONREQUEST_RE=/{print}' "$src"
    sed -n '/^_filter_candidates() {/,/^}$/p' "$src"
    echo 'SELF_BEAD_ID=""; PILOT_GATE_FOCUS=0'
    [ "$level" = "__unset__" ] || printf 'PILOT_TOKEN_PACE_LEVEL=%q\n' "$level"
    echo "$extra"
    echo "_filter_candidates < \"$WORK/input.json\""
  } > "$WORK/$tag.sh"
  grep -q '^_filter_candidates() {' "$WORK/$tag.sh" || { echo "FATAL: _filter_candidates() not found in $src" >&2; exit 2; }
  bash "$WORK/$tag.sh" >"$WORK/$tag.out" 2>"$WORK/$tag.stderr"
  jq -r '.[].id' "$WORK/$tag.out" 2>/dev/null > "$WORK/$tag.ordered"; sort "$WORK/$tag.ordered" > "$WORK/$tag.ids"
}
ids() { tr '\n' ' ' < "$WORK/$1.ids" | sed 's/ $//'; }
ordered() { tr '\n' ' ' < "$WORK/$1.ordered" | sed 's/ $//'; }
want() { [ "$(ids "$1")" = "$2" ] && ok "$3" || bad "$3: esperava [$2], veio [$(ids "$1")]"; }

BASE_ALL="ga-hugepri ga-infpri ga-junkpri ga-nopri ga-nullpri ga-objpri ga-p0 ga-p1 ga-p2 ga-p3 ga-p4 ga-raro ga-s-3 ga-s-p0 ga-s-p3"
EXP1="ga-hugepri ga-infpri ga-junkpri ga-nopri ga-nullpri ga-objpri ga-p0 ga-p1 ga-p2 ga-s-p0"
EXP2="ga-hugepri ga-infpri ga-junkpri ga-nopri ga-nullpri ga-objpri ga-p0 ga-p1 ga-s-p0"

echo "Scenario 1: nível 0, ausente ou unknown — o filtro é inerte (e o veto antigo de framework segue valendo)"
run_filter "$DISPATCHER" l0 0;            want l0 "$BASE_ALL" "nível 0 mantém tudo que já passava (15)"
run_filter "$DISPATCHER" lunset __unset__; want lunset "$BASE_ALL" "nível ausente é inerte"
run_filter "$DISPATCHER" lunk unknown;    want lunk "$BASE_ALL" "unknown NÃO pausa nada (fail-open)"

echo "Scenario 2/3: nível 1 tira P3/P4; nível 2 tira também P2; P0/P1 nunca"
run_filter "$DISPATCHER" l1 1; want l1 "$EXP1" "nível 1 segura P3/P4/raro/'P3'/'3' e deixa P0/P1/P2 e as de prioridade ilegível"
run_filter "$DISPATCHER" l2 2; want l2 "$EXP2" "nível 2 segura P2 também; P0, P1 e 'P0' em texto seguem"
for keep in ga-p0 ga-p1 ga-s-p0 ga-nopri ga-nullpri ga-junkpri ga-objpri ga-infpri ga-hugepri; do
  grep -qx "$keep" "$WORK/l2.ids" && ok "$keep passa até no nível 2" || bad "$keep SUMIU no nível 2 (P0/P1 nunca param; prioridade ilegível nunca é segurada)"
done

echo "Scenario 4: a ordem da lista é a de entrada"
exp_order=$(jq -r '.[].id' "$WORK/l0.out" | grep -v -x -E 'ga-p3|ga-p4|ga-raro|ga-s-p3|ga-s-3' | tr '\n' ' ' | sed 's/ $//')
[ "$(ordered l1)" = "$exp_order" ] && ok "nível 1 = nível 0 menos as seguradas, na mesma ordem" || bad "a ordem mudou: [$(ordered l1)] vs [$exp_order]"

echo "Scenario 5: nível torto e falha do filtro passam a lista COM aviso"
run_filter "$DISPATCHER" lbad 9; want lbad "$BASE_ALL" "nível fora de 0/1/2/unknown é inerte"
grep -q "token-pace" "$WORK/lbad.stderr" && ok "…e avisa no log" || bad "nível torto não avisou"
run_filter "$DISPATCHER" lbadin 1 'jq() { case "$*" in *token-pace*) return 5 ;; esac; command jq "$@"; }'
want lbadin "$BASE_ALL" "falha do jq do freio deixa a lista inteira passar (P0 não para por erro de leitura)"
grep -q "token-pace" "$WORK/lbadin.stderr" && ok "…e avisa que o filtro não pôde ser aplicado" || bad "falha do filtro não deixou aviso"

echo "Scenario 6: cada segurada deixa o motivo; P0/P1 não"
run_filter "$DISPATCHER" l2log 2
grep -q "EXCLUÍDO ga-p2 .*token-pace:P2 nível 2" "$WORK/l2log.stderr" && ok "ga-p2 segurada com «token-pace:P2 nível 2»" || bad "faltou a linha de EXCLUÍDO da P2"
grep -q "EXCLUÍDO ga-raro .*token-pace:P3 nível 2" "$WORK/l2log.stderr" && ok "ga-raro segurada com «token-pace:P3 nível 2»" || bad "faltou a linha de EXCLUÍDO do raro"
grep -E "EXCLUÍDO ga-p[01] " "$WORK/l2log.stderr" | grep -q "token-pace" && bad "P0/P1 aparecem no log do freio" || ok "P0/P1 não têm linha de token-pace"

echo "Scenario 7: PILOT_TOKEN_PACE=off (ou 0) desliga; 1 aplica"
run_filter "$DISPATCHER" loff 2 'PILOT_TOKEN_PACE=off'; want loff "$BASE_ALL" "off com nível 2 no ambiente: nada some"
run_filter "$DISPATCHER" loff0 2 'PILOT_TOKEN_PACE=0';  want loff0 "$BASE_ALL" "0 também desliga"
run_filter "$DISPATCHER" lon 2 'PILOT_TOKEN_PACE=1';    want lon "$EXP2" "1 aplica o nível 2"

echo "Scenario 8: integração no corpo do Pilot"
[ "$(grep -c '"\$_tp_py" tick' "$DISPATCHER")" -eq 1 ] && ok "o tick do freio aparece UMA vez (uma decisão por varredura)" || bad "esperava 1 chamada do tick"
l_call=$(grep -n '^PILOT_TOKEN_PACE_LEVEL=' "$DISPATCHER" | head -1 | cut -d: -f1); l_gf=$(grep -n '^PILOT_GATE_FOCUS=0' "$DISPATCHER" | head -1 | cut -d: -f1)
[ -n "$l_call" ] && [ -n "$l_gf" ] && [ "$l_call" -gt "$l_gf" ] && ok "o bloco do freio vem DEPOIS do modo foco (linha $l_call > $l_gf), isto é, depois da emissão do painel" || bad "ordem errada: freio [$l_call], modo foco [$l_gf]"
grep -q '^export PILOT_TOKEN_PACE_LEVEL' "$DISPATCHER" && ok "o nível é exportado" || bad "o nível não é exportado"
sed -n "${l_call:-1},$((${l_call:-1}+40))p" "$DISPATCHER" | grep -q 'DRY_RUN' && ok "o bloco respeita DRY_RUN (--dry-run)" || bad "o bloco ignora DRY_RUN"

if [ -n "$ORIG_DISPATCHER" ]; then
  echo "Diferencial: um Pilot pré-patch tem que dar lista DIFERENTE no nível 2"
  run_filter "$ORIG_DISPATCHER" orig 2
  [ "$(ids orig)" != "$(ids l2)" ] && ok "pré-patch no nível 2 difere" || bad "pré-patch dá a mesma lista — o teste não distingue a mudança"
fi

echo "── RESULTS: $PASS passed, $FAIL failed ──"
[ "$FAIL" -eq 0 ]
