#!/usr/bin/env bash
# gate-remote-redeliver-tz.selftest.sh — ga-ns4nq8a (rodada de conserto após o FAIL do gate, 08/12): a re-entrega lê o FUSO dos carimbos do gc.
#
# O BUG que o gate achou (gate_redeliver_iso_epoch, quality-gate-dispatcher.sh): a função descartava o fuso (`${_t%%Z*}` + `date -j -u -f`, que aceita o «-03:00» final e o ignora).
# `gc session list --json` emite last_active como «2026-12-07T22:52:20-03:00» (fuso local), então a função devolvia 10800 s a menos que o real, e a guarda «ociosa há ≥ 90 s»
# NUNCA segurava: a tarefa inteira era re-enviada a uma sessão no meio do turno. gate-remote-redeliver.selftest.sh só gerava carimbos «...Z» (63 verdes com a guarda morta).
# Este arquivo é separado porque o outro está sob trava de teste (repro-lock) — um caso novo não pode entrar nele.
#
# O que fixa:
#   A. gate_redeliver_iso_epoch (texto REAL extraído pelo marcador SELFTEST-EXTRACT gate-remote-redeliver-fn): Z, ±HH:MM, ±HHMM, fração; SEM fuso ou lixo → 0 (ilegível, nunca um epoch
#      plausível-mas-errado); e o resultado bate com o _ts_to_epoch canônico do dispatcher (python) nos mesmos carimbos.
#   B. gate_phase_c_redeliver_task com last_active / last_woke_at no formato «-03:00»: sessão com atividade há 20 s NÃO recebe; ociosa há 300 s recebe, e o rótulo carrega o epoch certo.
#   C. `gc session submit` que estoura o tempo (rc 124/137) pode ter valido → o rótulo FICA e não reenvia; recusa comum (rc 1) desfaz o rótulo (a próxima varredura tenta).
#   D. bd comments com JSON ilegível ≠ «a bead não tem a tarefa»: o log distingue os dois.
#   E. mutantes: sem o sinal do fuso, sem subtrair o fuso, sem a guarda de ociosidade, sem o ramo do timeout, e a frase do jq — todos têm que morrer.
#
# ga-zg3mcvv: roda com GATE_REMOTE_POKE=0 (o resgate do 16/MBP desligado = a função de antes): aqui o que se mede é o parse de fuso, e com o fuso errado o resgate novo atenderia a sessão e mascararia o mutante.
# Rode contra outro dispatcher com GATE_REMOTE_REDELIVER_TZ_SELFTEST_DISPATCHER=<arquivo> (o de antes do conserto TEM que dar vermelho). Exit 0 sse tudo passar.

set -Eeuo pipefail
trap 'echo "FATAL: selftest aborted at line $LINENO (rc=$?) — a command failed outside an assertion"; exit 1' ERR

SELF_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
DISPATCHER="${GATE_REMOTE_REDELIVER_TZ_SELFTEST_DISPATCHER:-$SELF_DIR/quality-gate-dispatcher.sh}"
PASS=0; FAIL=0
ok()  { echo "  ok $*"; PASS=$((PASS+1)); }
bad() { echo "  FAIL $*"; FAIL=$((FAIL+1)); }

[ -r "$DISPATCHER" ] || { echo "FATAL: missing $DISPATCHER"; exit 2; }
command -v jq >/dev/null 2>&1 || { echo "FATAL: jq missing"; exit 2; }
command -v python3 >/dev/null 2>&1 || { echo "FATAL: python3 missing"; exit 2; }
HB=/bin/bash   # o shell para o qual o dispatcher é escrito (3.2 no mini)

SB="$(mktemp -d "${TMPDIR:-/tmp}/gate-remote-redeliver-tz-selftest.XXXXXX")"
trap 'rm -rf "$SB" 2>/dev/null || true' EXIT
CITY="$SB/city"; mkdir -p "$CITY/.gc"
echo "== gate-remote-redeliver-tz.selftest (ga-ns4nq8a) =="

FN="$SB/fn.txt"
sed -n '/# SELFTEST-EXTRACT gate-remote-redeliver-fn: BEGIN/,/# SELFTEST-EXTRACT gate-remote-redeliver-fn: END/p' "$DISPATCHER" > "$FN"
if [ ! -s "$FN" ] || ! grep -q '^gate_redeliver_iso_epoch()' "$FN" || ! grep -q '^gate_phase_c_redeliver_task()' "$FN"; then
  bad "o dispatcher não tem o bloco 'gate-remote-redeliver-fn' com gate_redeliver_iso_epoch e gate_phase_c_redeliver_task"
  trap - ERR; echo "RESULT: PASS=$PASS FAIL=$FAIL"; exit 1
fi
GJ="$SB/gj.txt"; sed -n '/^gc_json_or_unknown() {/,/^}/p' "$DISPATCHER" > "$GJ"
[ -s "$GJ" ] || { bad "gc_json_or_unknown não achada no dispatcher"; trap - ERR; echo "RESULT: PASS=$PASS FAIL=$FAIL"; exit 1; }
TSE="$SB/tse.txt"; sed -n '/^_ts_to_epoch() {/,/^}/p' "$DISPATCHER" > "$TSE"
[ -s "$TSE" ] || { bad "_ts_to_epoch (o parser canônico de carimbos com fuso) não achado no dispatcher"; trap - ERR; echo "RESULT: PASS=$PASS FAIL=$FAIL"; exit 1; }

# ── A. a função de epoch, isolada ──
echo "-- A. gate_redeliver_iso_epoch"
TRUE_E=1796694740   # 2026-12-08T01:52:20Z — o valor que o gate mediu ao vivo para «2026-12-07T22:52:20-03:00»
epoch_of() { # <fn-file> <carimbo> → epoch no bash 3.2
  $HB -c '. "$1"; gate_redeliver_iso_epoch "$2"' _ "$1" "$2"
}
unit_table() { # <fn-file> <prefixo da mensagem>; devolve em $UNIT_BAD o nº de linhas erradas
  local f="$1" n=0 want got s
  while IFS='|' read -r want s; do
    [ -n "$s$want" ] || continue
    got=$(epoch_of "$f" "$s")
    if [ "$got" != "$want" ]; then n=$((n+1)); echo "    «$s»: esperava $want, veio $got"; fi
  done <<EOF
$TRUE_E|2026-12-08T01:52:20Z
$TRUE_E|2026-12-07T22:52:20-03:00
$TRUE_E|2026-12-07T22:52:20.5-03:00
$TRUE_E|2026-12-07T22:52:20-0300
$TRUE_E|2026-12-08T01:52:20.123456789Z
$TRUE_E|2026-12-08T07:22:20+05:30
$TRUE_E|2026-12-08T10:52:20+09:00
0|2026-12-08T01:52:20
0|2026-12-08T01:52:20.5
0|garbage
0|2026-13-45T25:00:00Z
0|0001-01-01T00:00:00Z
EOF
  UNIT_BAD=$n
}
UNIT_BAD=0
unit_table "$FN" > "$SB/unit.out"   # (sem $(...): a subshell perderia UNIT_BAD)
if [ "$UNIT_BAD" = "0" ]; then ok "Z, ±HH:MM, ±HHMM, fração e +05:30/+09:00 dão o epoch UTC certo; sem fuso, lixo, mês 13 e ano 0001 dão 0"; else bad "a tabela de carimbos tem $UNIT_BAD linha(s) errada(s):"; cat "$SB/unit.out"; fi
if [ "$(epoch_of "$FN" '')" = "0" ]; then ok "carimbo vazio → 0"; else bad "carimbo vazio deveria devolver 0"; fi

# o mesmo carimbo, pelo parser canônico do dispatcher (python): têm que concordar quando ambos leem
agree=1
for s in "2026-12-07T22:52:20-03:00" "2026-12-08T01:52:20Z" "2026-12-08T07:22:20+05:30"; do
  a=$(epoch_of "$FN" "$s"); b=$($HB -c '. "$1"; _ts_to_epoch "$2"' _ "$TSE" "$s")
  [ "$a" = "$b" ] || { agree=0; echo "    «$s»: gate_redeliver_iso_epoch=$a, _ts_to_epoch=$b"; }
done
[ "$agree" = "1" ] && ok "concorda com o _ts_to_epoch canônico do dispatcher nos formatos que o gc emite" || bad "diverge do _ts_to_epoch canônico"

# ── harness da função REAL (os mesmos fakes do selftest principal, um diretório de scripts, comandados por FAKE_*) ──
NOW=1796679600   # 2026-12-07T21:40:00Z
iso()  { date -u -r "$1" +%Y-%m-%dT%H:%M:%SZ 2>/dev/null || date -u -d "@$1" +%Y-%m-%dT%H:%M:%SZ; }
iso3() { printf '%s-03:00' "$(date -u -r "$(( $1 - 10800 ))" +%Y-%m-%dT%H:%M:%S 2>/dev/null || date -u -d "@$(( $1 - 10800 ))" +%Y-%m-%dT%H:%M:%S)"; }   # fuso local -03:00
WOKE=$((NOW - 600)); DELIV=$((NOW - 2700)); ACTIVE_IDLE=$((NOW - 300)); ACTIVE_BUSY=$((NOW - 20))
TASK_TAIL="Run those commands and then exit your session. Do not start other work."
TASK_TEXT="QUALITY GATE REVIEW — You are reviewer 1 of 1 for branch: crew/wa-worker/wa-gvjao6
LENS: CORRECTNESS
diff --git a/x b/x
+linha nova
When done run:
bd -C \"/city\" label remove \"ga-vb1\" \"verdict:pending\"
bd -C \"/city\" close \"ga-vb1\"

$TASK_TAIL"

FAKEBIN="$SB/bin"; mkdir -p "$FAKEBIN"
cat > "$FAKEBIN/gc" <<'EOF'
#!/bin/bash
echo "gc $(printf '%s' "$*" | tr '\n' '|')" >> "$FAKE_LOG"
case "$*" in
  *"nudge status"*)  printf '%s\n' "$FAKE_NUDGE_JSON" ;;
  *"session submit"*) exit "${FAKE_SUBMIT_RC:-0}" ;;
  *"session list"*)   printf '%s\n' "$FAKE_ROSTER" ;;
esac
exit 0
EOF
cat > "$FAKEBIN/bd" <<'EOF'
#!/bin/bash
echo "bd $(printf '%s' "$*" | tr '\n' '|')" >> "$FAKE_LOG"
[ "${1:-}" = "-C" ] && shift 2
case "$1" in
  show) case "$2" in ga-vb1) printf '%s\n' "$FAKE_VB_JSON" ;; ga-sess1) printf '%s\n' "$FAKE_SESS_JSON" ;; *) exit 1 ;; esac ;;
  comments) printf '%s\n' "$FAKE_COMMENTS_JSON" ;;
esac
exit 0
EOF
chmod +x "$FAKEBIN/gc" "$FAKEBIN/bd"
export FAKE_LOG="$SB/calls.log"

mk_roster() { # <last_active já formatado>
  printf '{"ok":true,"sessions":[{"id":"ga-sess1","state":"active","template":"gate-reviewer-remote-mini16","session_name":"gate-reviewer-remote-mini16-gawisp2cm48z","closed":false,"last_active":"%s"}]}' "$1"
}
mk_sess() { printf '[{"id":"ga-sess1","metadata":{"last_woke_at":"%s","last_nudge_delivered_at":"%s"}}]' "$1" "$2"; }
mk_comments() { jq -n --arg t "$1" '[{"text":"unrelated first comment"},{"text":$t},{"text":"VERDICT: PASS"}]'; }
VB_OPEN='[{"id":"ga-vb1","status":"open","labels":["type:quality-gate-verdict","gate-run:ga-run1"]}]'
NQ_EMPTY='{"ok":true,"counts":{"pending":0,"in_flight":0,"dead":0},"pending":[],"in_flight":[]}'

run_case() { # <nome> [VAR=valor ...]
  shift
  : > "$FAKE_LOG"
  ( export PATH="$FAKEBIN:$PATH" GC_CITY="$CITY" GATE_RUN_ID="ga-run1" GATE_REDELIVER_NOW="$NOW" GATE_REMOTE_POKE=0 \
      FAKE_ROSTER="$(mk_roster "$(iso3 "$ACTIVE_IDLE")")" FAKE_SESS_JSON="$(mk_sess "$(iso "$WOKE")" "$(iso "$DELIV")")" \
      FAKE_COMMENTS_JSON="$(mk_comments "$TASK_TEXT")" FAKE_VB_JSON="$VB_OPEN" FAKE_NUDGE_JSON="$NQ_EMPTY"
    for kv in "$@"; do export "$kv"; done
    $HB -c '
      set -uo pipefail
      log() { echo "LOG: $*"; }; warn() { echo "WARN: $*"; }
      GATE_NUDGE_TIMEOUT=""
      VERDICT_BEAD_IDS=(ga-vb1); SESSION_IDS=(gate-reviewer-remote-mini16-gawisp2cm48z)
      . "$2"; . "$1"
      gate_phase_c_redeliver_task; echo "RC=$?"
    ' _ "${FNX:-$FN}" "$GJ" ) > "$SB/out.log" 2>&1 || true
}
submits()   { grep -c '^gc .*session submit' "$FAKE_LOG" || true; }
labeladds() { grep -c '^bd .*label add' "$FAKE_LOG" || true; }
labelrms()  { grep -c '^bd .*label remove' "$FAKE_LOG" || true; }
outlog()    { tr '\n' '|' < "$SB/out.log" | cut -c1-300; }

# ── B. a guarda de ociosidade com o formato REAL do roster (last_active «-03:00») ──
echo "-- B. last_active / last_woke_at em «-03:00»"
run_case busy-offset "FAKE_ROSTER=$(mk_roster "$(iso3 "$ACTIVE_BUSY")")"
if [ "$(submits)" = "0" ] && [ "$(labeladds)" = "0" ] && grep -q '^RC=0' "$SB/out.log"; then ok "sessão com atividade há 20 s (last_active em -03:00): NÃO recebe a tarefa, sem rótulo"; else bad "sessão ocupada em -03:00 recebeu a tarefa inteira (envios=$(submits) rótulos=$(labeladds)): $(outlog)"; fi
grep -Eq 'ativa há [0-9]+s' "$SB/out.log" && ok "o log diz a idade REAL da atividade (a ordem de 20 s, não 10820 s)" || bad "o log não mostra a idade da atividade: $(outlog)"
grep -Eq 'ativa há (1[0-9]{4}|[2-9][0-9]{3})s' "$SB/out.log" && bad "a idade da atividade saiu na ordem de horas — o fuso foi descartado: $(outlog)" || true

run_case idle-offset "FAKE_SESS_JSON=$(mk_sess "$(iso3 "$WOKE")" "$(iso "$DELIV")")"
if [ "$(submits)" = "1" ]; then ok "ociosa há 300 s, last_active e last_woke_at em -03:00: re-entrega UMA vez"; else bad "esperava 1 submit com carimbos em -03:00, houve $(submits): $(outlog)"; fi
grep -q "^bd .*label add ga-vb1 task-redelivered:$WOKE -q" "$FAKE_LOG" && ok "o rótulo carrega o epoch UTC certo de last_woke_at (fuso aplicado: $WOKE)" || bad "rótulo com epoch errado: $(grep '^bd .*label add' "$FAKE_LOG" | tr '\n' '|')"

run_case delivered-after-woke "FAKE_SESS_JSON=$(mk_sess "$(iso3 "$WOKE")" "$(iso "$((WOKE + 40))")")"
if [ "$(submits)" = "0" ] && [ "$(labeladds)" = "0" ]; then ok "woke em -03:00 e nudge entregue 40 s DEPOIS (Z): a encarnação já recebeu — inerte"; else bad "reenviou a quem já recebeu (envios=$(submits)): $(outlog)"; fi

run_case no-zone "FAKE_ROSTER=$(mk_roster "$(date -u -r "$ACTIVE_IDLE" +%Y-%m-%dT%H:%M:%S 2>/dev/null || date -u -d "@$ACTIVE_IDLE" +%Y-%m-%dT%H:%M:%S)")"
if [ "$(submits)" = "0" ] && [ "$(labeladds)" = "0" ] && grep -q 'ilegível' "$SB/out.log"; then ok "last_active SEM fuso é ambíguo: slot pulado com aviso (nunca um epoch plausível-mas-errado)"; else bad "carimbo sem fuso foi aceito (envios=$(submits)): $(outlog)"; fi

# ── C. o envio que estoura o tempo pode ter valido ──
echo "-- C. gc session submit: timeout ≠ recusa"
run_case submit-timeout "FAKE_SUBMIT_RC=124"
if [ "$(submits)" = "1" ] && [ "$(labeladds)" = "1" ] && [ "$(labelrms)" = "0" ]; then ok "rc 124 (timeout): o rótulo FICA — não reenvia uma tarefa que pode ter chegado"; else bad "rc 124: envios=$(submits) rótulos+=$(labeladds) rótulos-=$(labelrms): $(outlog)"; fi
grep -q 'pode ter sido entregue' "$SB/out.log" && ok "o log diz que pode ter sido entregue" || bad "o log não explica o timeout: $(outlog)"
run_case submit-kill "FAKE_SUBMIT_RC=137"
[ "$(labelrms)" = "0" ] && [ "$(labeladds)" = "1" ] && ok "rc 137 (timeout -k): o rótulo também fica" || bad "rc 137 desfez o rótulo (rótulos-=$(labelrms))"
run_case submit-refused "FAKE_SUBMIT_RC=1"
if [ "$(submits)" = "1" ] && [ "$(labelrms)" = "1" ]; then ok "rc 1 (recusa): o rótulo é desfeito — a próxima varredura tenta de novo"; else bad "rc 1: envios=$(submits) rótulos-=$(labelrms): $(outlog)"; fi

# ── D. leitura que falha ≠ leitura vazia ──
echo "-- D. bd comments: jq ilegível ≠ sem tarefa"
run_case comments-garbage "FAKE_COMMENTS_JSON=not-json"
if [ "$(submits)" = "0" ] && grep -q 'ilegível (jq falhou)' "$SB/out.log" && ! grep -q 'não tem a tarefa embutida' "$SB/out.log"; then ok "JSON ilegível nos comentários: inerte e o log diz «ilegível (jq falhou)», não «não tem a tarefa»"; else bad "falha de leitura saiu com a frase de «vazio» (envios=$(submits)): $(outlog)"; fi
run_case comments-empty "FAKE_COMMENTS_JSON=[]"
if [ "$(submits)" = "0" ] && grep -q 'não tem a tarefa embutida' "$SB/out.log"; then ok "lista de comentários vazia: inerte e o log diz que a bead não tem a tarefa"; else bad "comentários vazios: $(outlog)"; fi

# ── E. mutantes: cada guarda desta rodada tem que ter um teste que a pega ──
echo "-- E. mutantes"
mutate() { # <nome> <trecho> <troca> <alvo: unit|case> [VAR=valor ...]   (o trecho tem que aparecer exatamente uma vez)
  local name="$1" old="$2" new="$3" kind="$4"; shift 4
  FNX="$SB/fn.mut-$name.txt"
  if ! python3 -I - "$FN" "$FNX" "$old" "$new" <<'PY'
import sys
src, out, old, new = sys.argv[1:5]
t = open(src, encoding='utf-8').read()
if t.count(old) != 1:
    sys.exit(3)
open(out, 'w', encoding='utf-8').write(t.replace(old, new, 1))
PY
  then bad "mutante $name: o trecho a trocar não aparece exatamente uma vez (o teste ficou desatualizado)"; FNX=""; return 0; fi
  case "$kind" in
    unit)
      unit_table "$FNX" > "$SB/mut.out"
      if [ "$UNIT_BAD" -gt 0 ]; then ok "mutante $name morto pela tabela de carimbos ($UNIT_BAD linhas erradas)"; else bad "mutante $name SOBREVIVEU à tabela de carimbos"; fi ;;
    busy|idle|timeout|jq)
      run_case "mut-$name" "$@"
      case "$kind" in
        busy)    [ "$(submits)" = "1" ] && ok "mutante $name morto: sem a guarda a sessão ocupada (em -03:00) recebe" || bad "mutante $name SOBREVIVEU (envios=$(submits))" ;;
        idle)    [ "$(submits)" = "0" ] && ok "mutante $name morto: com o fuso errado a sessão ociosa (em -03:00) deixa de receber" || bad "mutante $name SOBREVIVEU (envios=$(submits))" ;;
        timeout) [ "$(labelrms)" = "1" ] && ok "mutante $name morto: sem o ramo do timeout o rótulo é desfeito" || bad "mutante $name SOBREVIVEU (rótulos-=$(labelrms))" ;;
        jq)      grep -q 'não tem a tarefa embutida' "$SB/out.log" && ok "mutante $name morto: a falha de leitura sai com a frase de «vazio»" || bad "mutante $name SOBREVIVEU: $(outlog)" ;;
      esac ;;
  esac
  FNX=""
}
BUSY3="FAKE_ROSTER=$(mk_roster "$(iso3 "$ACTIVE_BUSY")")"
IDLE3_SESS="FAKE_SESS_JSON=$(mk_sess "$(iso3 "$WOKE")" "$(iso "$DELIV")")"
mutate fuso-descartado   '_e=$(( _e - _off ))' ':'                                                  unit
mutate sinal-do-fuso     '[ "$_sg" = "-" ] && _off=$(( 0 - _off ))' ':'                             unit
mutate sem-guarda-ocioso 'if [ "$_rd_idle_for" -lt "$_rd_idle" ]; then' 'if false; then'           busy "$BUSY3"
mutate fuso-descartado-na-cena '_e=$(( _e - _off ))' ':'                                            idle "$IDLE3_SESS"
mutate ramo-timeout      'elif [ "$_rd_src" = "124" ] || [ "$_rd_src" = "137" ]; then' 'elif false; then' timeout "FAKE_SUBMIT_RC=124"
mutate frase-do-jq       'ilegível (jq falhou)' 'não tem a tarefa embutida (jq)'                    jq "FAKE_COMMENTS_JSON=not-json"

trap - ERR
echo "RESULT: PASS=$PASS FAIL=$FAIL"
[ "$FAIL" = "0" ] || exit 1
exit 0
