#!/usr/bin/env bash
# gate-remote-reviewer-poll.selftest.sh — ga-zg3mcvv: o revisor remoto do mini 16 e do MBP ESPERA (limitado) pela bead e pela tarefa em vez de terminar o turno no 1º `[]`.
#
# O BUG (08/12): o dispatcher acorda a sessão ANTES de atribuir a bead de veredito, gravar a tarefa e enfileirá-la; o prompt mandava «termine o turno, o nudge acorda a sessão», o `drain` morreu com 137
# e a fila já deixou a tarefa parada numa sessão ociosa. O conserto no prompt é uma PASSADA de comandos (bloco entre <!-- passada:begin --> e <!-- passada:end -->) que o revisor repete até 8 vezes: este teste a EXTRAI do
# prompt e a roda de verdade (bash 3.2/5, dash) com bd/gc/sleep falsos, e confere o contrato do texto (as duas cópias iguais, os comandos dentro da lista permitida do atalho, nenhuma promessa falsa).
# ga-38g8fsw: o mesmo bloco passa a ser conferido contra o guarda do MBP por gate-remote-reviewer-guard.selftest.sh; aqui entram a seção 3b (a passada reconhece o cabeçalho de TODA tarefa que a lib
# renderiza: a faixa rápida abre com FAST-LANE REVIEW) e a seção 4 (a receita `bd comments <id> --json | awk` do prompt, que lê a tarefa da própria bead, roda de verdade com bd falso).
# O que NÃO prova: que o modelo siga a instrução (só o mini 64 / o 16 provam, com 3 revisões inteiras). Exit 0 sse tudo passar.
set -Eeuo pipefail
trap 'echo "FATAL: selftest aborted at line $LINENO (rc=$?)"; exit 1' ERR
SELF_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
CITY_SRC="${GATE_POLL_SELFTEST_CITY_SRC:-$(cd "$SELF_DIR/../../.." && pwd)}"
HB="${GATE_SELFTEST_BASH:-/bin/bash}"
PASS=0; FAIL=0; FAILED=""
ok()  { echo "  ok $*"; PASS=$((PASS+1)); }
bad() { echo "  FAIL $*"; FAIL=$((FAIL+1)); FAILED="$FAILED ${1%% *}"; }
SB="$(mktemp -d "${TMPDIR:-/tmp}/gate-remote-reviewer-poll.XXXXXX")"; trap 'rm -rf "$SB" 2>/dev/null || true' EXIT
P16="$CITY_SRC/agents/gate-reviewer-remote-mini16/prompt.template.md"; PMBP="$CITY_SRC/agents/gate-reviewer-remote-mbp/prompt.template.md"
[ -r "$P16" ] && [ -r "$PMBP" ] || { echo "FATAL: prompts não encontrados em $CITY_SRC/agents"; exit 2; }
snippet() { awk '/<!-- passada:begin/{f=1; next} /<!-- passada:end/{f=0} f' "$1" | awk '/^```bash$/{g=1; next} /^```$/{g=0} g'; }
S16="$(snippet "$P16")"; SMBP="$(snippet "$PMBP")"

echo "== gate-remote-reviewer-poll.selftest (ga-zg3mcvv) =="
echo "-- 1. o contrato do texto, nos dois prompts"
for pair in "mini16:$P16" "mbp:$PMBP"; do
  n="${pair%%:*}"; f="${pair#*:}"
  [ "$(grep -c '<!-- passada:begin' "$f")" = "1" ] && [ "$(grep -c '<!-- passada:end' "$f")" = "1" ] && ok "$n: UM bloco «passada» entre as marcas" || bad "$n: sem o bloco «passada» (marcas passada:begin/end) — o revisor ainda termina o turno no 1º []"
  grep -q 'o nudge acorda a sessão\|não há laço de espera' "$f" && bad "$n: ainda promete «o nudge acorda a sessão» / «não há laço de espera» (falso: no 16 a fila já deixou a tarefa parada numa sessão ociosa, ga-zg3mcvv)" || ok "$n: sem a promessa falsa de que o nudge acorda a sessão"
  grep -q 'até 8 passadas' "$f" && ok "$n: a espera é LIMITADA (até 8 passadas)" || bad "$n: não diz o limite da espera (até 8 passadas)"
  grep -q 'PODE ter esvaziado a fila' "$f" && ok "$n: rc≠0 do drain = «pode ter esvaziado a fila» (não é «vazio»)" || bad "$n: não separa o drain que falhou do drain vazio (falhou ≠ vazio)"
  grep -q '`GATE:`' "$f" && ok "$n: explica o lembrete «GATE:» do dispatcher" || bad "$n: não explica o lembrete GATE: que o dispatcher manda a um revisor ocioso"
  grep -E '^`bd show`, `bd list`' "$f" | grep -q 'gc nudge drain --inject' && ok "$n: a lista do que o atalho deixa passar nomeia gc nudge drain --inject" || bad "$n: a lista do que o atalho deixa passar não nomeia gc nudge drain --inject"
  # ga-38g8fsw: o revisor lê a tarefa da PRÓPRIA bead (o atalho libera bd comments desde o ga-62i7du7) e um guard que barra não é «sem tarefa»
  grep -E '^`bd show`, `bd list`' "$f" | grep -q '`bd comments <id> \[--json\]` (só leitura)' && ok "$n: a lista do que o atalho deixa passar nomeia bd comments (só leitura)" || bad "$n: a lista do que o atalho deixa passar não nomeia bd comments: o wrapper o libera desde o ga-62i7du7 e o revisor não o usaria"
  grep -E '^\*\*Voltam recusados' "$f" | grep -q 'bd comments' && bad "$n: ainda lista bd comments entre os recusados (rc 77), mas o wrapper o libera" || ok "$n: bd comments não está entre os recusados"
  grep -q 'FAST-LANE REVIEW (task-rapida) — You are reviewer' "$f" && ok "$n: o 1º prompt também reconhece a tarefa da faixa rápida (FAST-LANE REVIEW)" || bad "$n: só reconhece QUALITY GATE REVIEW: a tarefa da faixa rápida abre com FAST-LANE REVIEW (gate-review-task.lib.sh) e o revisor a leria como «sem tarefa»"
  grep -q 'remote-clone-guard' "$f" && ok "$n: diz que uma chamada barrada pelo guard NÃO é «sem tarefa» (ga-38g8fsw)" || bad "$n: não avisa que o remote-clone-guard pode barrar uma chamada e que isso não é «sem tarefa» (ga-38g8fsw)"
done
[ -n "$S16" ] && [ "$S16" = "$SMBP" ] && ok "as duas cópias da passada são iguais, byte a byte" || bad "a passada do 16 e a do MBP diferem (ou faltam): edite as duas"
printf '%s' "$S16" | grep -Eq 'jq|python|\[\[|\$'"'"'' && bad "a passada depende de jq/python/bashismo (o PATH do revisor só tem o atalho; o shell pode ser zsh)" || ok "a passada usa só POSIX + bd/gc (sem jq, python, [[ ou \$'...')"

echo "-- 2. os comandos da passada estão na lista permitida do atalho"
WL="$(python3 -I "$SELF_DIR/../../../scripts/remote-shim-wrapper.py" list 2>/dev/null || true)"
printf '%s\n' "$WL" | grep -E '^bd .*list ' | grep -q -- '--assignee' && printf '%s\n' "$WL" | grep -E '^bd .*list ' | grep -q -- '--label' && printf '%s\n' "$WL" | grep -E '^bd .*list ' | grep -q -- '--limit' && ok "bd list --assignee --label --json --limit: permitidos pelo wrapper" || bad "o wrapper não permite o bd list da passada (lista: $(printf '%s' "$WL" | head -2 | tr '\n' '|' | cut -c1-120))"
printf '%s\n' "$WL" | grep -qx 'gc nudge drain --inject' && ok "gc nudge drain --inject: permitido pelo wrapper" || bad "o wrapper não permite gc nudge drain --inject"
printf '%s\n' "$WL" | grep -Eq '^bd( \[-C <rig>\])? comments <id> \[--json\]$' && ok "bd comments <id> [--json]: permitido pelo wrapper (só leitura, ga-62i7du7)" || bad "o wrapper não permite bd comments <id> --json: a leitura da tarefa na própria bead (ga-38g8fsw) voltaria 77"

echo "-- 3. a passada, rodada de verdade com bd/gc/sleep falsos"
FAKEBIN="$SB/bin"; mkdir -p "$FAKEBIN"; export FAKE_LOG="$SB/calls.log"
printf '#!/bin/bash\necho "bd $*" >> "$FAKE_LOG"\nprintf "%%s" "${FAKE_BD_OUT:-[]}"\n[ -z "${FAKE_BD_ERR:-}" ] || echo "$FAKE_BD_ERR" >&2\nexit "${FAKE_BD_RC:-0}"\n' > "$FAKEBIN/bd"
printf '#!/bin/bash\necho "gc $*" >> "$FAKE_LOG"\nprintf "%%s\\n" "${FAKE_GC_OUT:-}"\nexit "${FAKE_GC_RC:-0}"\n' > "$FAKEBIN/gc"
printf '#!/bin/bash\necho "sleep $*" >> "$FAKE_LOG"\n' > "$FAKEBIN/sleep"; chmod +x "$FAKEBIN/bd" "$FAKEBIN/gc" "$FAKEBIN/sleep"
CLOCK='<system-reminder>relógio: 2026-12-09T12:00:00Z</system-reminder>'; TASK='QUALITY GATE REVIEW — You are reviewer 1 of 1 for branch: x'
run_pass() { # <shell> [VAR=valor ...] → stdout/stderr da passada em $SB/out.log, chamadas em $FAKE_LOG
  local sh="$1"; shift; : > "$FAKE_LOG"
  ( export PATH="$FAKEBIN:$PATH" GC_SESSION_NAME=gate-reviewer-remote-mini16-gawisp9test; for kv in "$@"; do export "$kv"; done; "$sh" -c "$S16" ) > "$SB/out.log" 2>&1 || true
}
res()    { grep -c '^RESULTADO: '"$1" "$SB/out.log" || true; }
sleeps() { grep -c '^sleep 20$' "$FAKE_LOG" || true; }
for sh in "$HB" "$(command -v dash || true)"; do
  [ -n "$sh" ] || continue; t="${sh##*/}"; [ "$sh" = "$HB" ] && t="bash $("$HB" -c 'echo "${BASH_VERSION%%(*}"')"
  run_pass "$sh" "FAKE_GC_OUT=$CLOCK
$TASK"
  [ "$(res TAREFA)" = "1" ] && [ "$(sleeps)" = "0" ] && ok "$t: tarefa na saída do drain → RESULTADO: TAREFA, sem espera" || bad "$t: tarefa no drain não deu TAREFA sem sleep: $(tr '\n' '|' < "$SB/out.log" | cut -c1-200)"
  run_pass "$sh" "FAKE_BD_OUT=[{\"id\":\"ga-vb1\"}]" "FAKE_GC_OUT=$CLOCK"
  [ "$(res BEAD-SEM-TAREFA)" = "1" ] && [ "$(sleeps)" = "1" ] && ok "$t: achou a bead mas não a tarefa → BEAD-SEM-TAREFA e UMA espera de 20 s" || bad "$t: bead sem tarefa: $(tr '\n' '|' < "$SB/out.log" | cut -c1-200)"
  run_pass "$sh" "FAKE_GC_OUT=$CLOCK"
  [ "$(res NADA)" = "1" ] && [ "$(sleeps)" = "1" ] && ok "$t: sem bead e sem tarefa → NADA e UMA espera de 20 s" || bad "$t: nada: $(tr '\n' '|' < "$SB/out.log" | cut -c1-200)"
done
run_pass "$HB" FAKE_GC_RC=137 "FAKE_GC_OUT=$CLOCK
$TASK"
[ "$(res TAREFA)" = "1" ] && grep -q '^\[drain\] rc=137' "$SB/out.log" && ok "drain morreu com 137 MAS a tarefa está na saída: TAREFA, e o rc 137 aparece (não se descarta a saída por causa do rc)" || bad "drain 137 com tarefa na saída: $(tr '\n' '|' < "$SB/out.log" | cut -c1-200)"
run_pass "$HB" FAKE_GC_RC=137 "FAKE_BD_OUT=[{\"id\":\"ga-vb1\"}]"
[ "$(res BEAD-SEM-TAREFA)" = "1" ] && grep -q '^\[drain\] rc=137' "$SB/out.log" && [ "$(sleeps)" = "1" ] && ok "drain 137 e vazio: não conclui «sem tarefa» calado: mostra rc=137, espera e repete" || bad "drain 137 vazio: $(tr '\n' '|' < "$SB/out.log" | cut -c1-200)"
run_pass "$HB" FAKE_BD_RC=75 "FAKE_BD_ERR=nada rodou" "FAKE_BD_OUT=" "FAKE_GC_OUT=$CLOCK"
[ "$(res NADA)" = "1" ] && grep -q '^\[bd list\] rc=75' "$SB/out.log" && grep -q '^gc nudge drain --inject$' "$FAKE_LOG" && ok "bd list falhou (75): mostra o rc, vira NADA e o drain roda mesmo assim" || bad "bd list 75: $(tr '\n' '|' < "$SB/out.log" | cut -c1-200)"
run_pass "$HB" "FAKE_GC_OUT=$CLOCK"
[ "$(sed -n '1p' "$FAKE_LOG")" = "bd list --assignee gate-reviewer-remote-mini16-gawisp9test --label type:quality-gate-verdict --json --limit 5" ] && [ "$(sed -n '2p' "$FAKE_LOG")" = "gc nudge drain --inject" ] && ok "os comandos são EXATAMENTE os da lista permitida (argv conferido)" || bad "argv inesperado: $(tr '\n' '|' < "$FAKE_LOG" | cut -c1-200)"
[ "$(grep -c '^RESULTADO: ' "$SB/out.log" || true)" = "1" ] && ok "cada passada imprime UMA linha RESULTADO:" || bad "mais de uma linha RESULTADO: numa passada"

echo "-- 3b. a passada reconhece TODO cabeçalho de tarefa que a lib renderiza (ga-38g8fsw: a faixa rápida abre com FAST-LANE REVIEW, não com QUALITY GATE REVIEW)"
LIBT="$SELF_DIR/gate-review-task.lib.sh"
for mode in "" task-rapida; do
  lbl="faixa normal"; [ -n "$mode" ] && lbl="faixa rápida (GATE_REVIEW_PROMPT_MODE=$mode)"
  # a tarefa REAL, renderizada pela lib REAL (o mesmo gate_render_review_task do dispatcher); falhou/vazio → o caso reprova, nunca passa calado
  TXT="$(GATE_REVIEW_PROMPT_MODE="$mode" "$HB" -c 'source "$1"; gate_render_review_task 1 1 fix/ga-demo someone gascity 0123456789abcdef0123456789abcdef01234567 CORRECTNESS a.sh "1 file" hdr diff "$2" ga-vb-demo bead' _ "$LIBT" "$SB" 2>/dev/null || true)"
  if [ -z "$TXT" ]; then bad "$lbl: a lib não renderizou a tarefa (nada para a passada reconhecer)"; continue; fi
  for sh in "$HB" "$(command -v dash || true)"; do
    [ -n "$sh" ] || continue; t="${sh##*/}"
    run_pass "$sh" "FAKE_GC_OUT=$CLOCK
$TXT"
    [ "$(res TAREFA)" = "1" ] && [ "$(sleeps)" = "0" ] && ok "$t: a tarefa da $lbl na saída do drain → RESULTADO: TAREFA, sem espera" || bad "$t: a tarefa da $lbl (abre com «$(printf '%s' "$TXT" | head -n1 | cut -c1-40)») não deu TAREFA: $(tr '\n' '|' < "$SB/out.log" | cut -c1-160)"
  done
done

echo "-- 4. a receita «bd comments <id> --json | awk … > arquivo» do prompt, rodada de verdade com bd falso (ga-38g8fsw: ler a tarefa da própria bead)"
JSON='[{"id":"c1","issue_id":"ga-vb1","author":"gate","text":"QUALITY GATE REVIEW — You are reviewer 1 of 1 for branch: x\nlinha dois\n  linha três com aspas \"x\"","created_at":"2026-12-15T00:00:00Z"}]'
for pair in "mini16:$P16" "mbp:$PMBP"; do
  n="${pair%%:*}"; f="${pair#*:}"
  REC="$(awk '/^```bash$/{g=1; b=""; next} /^```$/{if (g && b ~ /^bd comments /) printf "%s", b; g=0; next} g{b=b $0 "\n"}' "$f")"
  if [ -z "$REC" ]; then bad "$n: o prompt não traz o bloco bash com «bd comments» (a leitura da tarefa na própria bead)"; continue; fi
  for sh in "$HB" "$(command -v dash || true)"; do
    [ -n "$sh" ] || continue; t="${sh##*/}"; OUTF="$SB/task.$n.$t"; rm -f "$OUTF"
    CMD="$(printf '%s' "$REC" | sed -e 's/<id-da-bead>/ga-vb1/' -e "s#<arquivo no seu scratchpad>#$OUTF#")"
    : > "$FAKE_LOG"; ( export PATH="$FAKEBIN:$PATH"; export FAKE_BD_OUT="$JSON"; "$sh" -c "$CMD" ) > "$SB/rec.out" 2>&1 || true
    [ "$(cat "$FAKE_LOG")" = "bd comments ga-vb1 --json" ] && ok "$n/$t: a receita chama EXATAMENTE bd comments ga-vb1 --json (na lista do atalho)" || bad "$n/$t: argv inesperado: $(tr '\n' '|' < "$FAKE_LOG" | cut -c1-160)"
    [ -s "$OUTF" ] && [ "$(grep -c '^linha dois$' "$OUTF")" = "1" ] && grep -q '^  linha três com aspas' "$OUTF" && grep -q 'QUALITY GATE REVIEW — You are reviewer 1 of 1' "$OUTF" && ok "$n/$t: o arquivo tem a tarefa com quebras de linha de verdade (\\n virou linha) e o resto do texto intacto" || bad "$n/$t: a receita não deixou a tarefa legível em linhas no arquivo: $(tr '\n' '|' < "$OUTF" 2>/dev/null | cut -c1-200)"
  done
done

trap - ERR
echo "RESULT: PASS=$PASS FAIL=$FAIL${FAILED:+ ($FAILED )}"
[ "$FAIL" = "0" ] || exit 1
