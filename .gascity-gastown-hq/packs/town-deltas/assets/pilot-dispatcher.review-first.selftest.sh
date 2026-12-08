#!/usr/bin/env bash
# pilot-dispatcher.review-first.selftest.sh — ga-kzulj9w (Pilot side): "Revisar antes de construir"
#
# Decisão do Athos (07/12): com bead pronta esperando o gate, o recurso vai primeiro para REVISAR. Medido 07/12: 10 beads no gate (7 queued), 2 revisores vivos de teto 6 — e o
# Pilot abrindo construtor novo: o teto global (GC_VARIABLE_SESSION_MAX = wa-worker + ps-worker + gate-reviewer) enche de construtores, e a vaga que um fim de sessão libera
# é de quem varre primeiro (o Pilot, a cada 1-2 min), não do gate (a cada ~8 min). A regra: marker na fila + vaga de revisor livre → R = min(fila, vagas livres, teto) vagas do
# teto global ficam RESERVADAS aos revisores; construtor novo só abre com a contagem global abaixo de (teto − R), com uma linha no log. Não derruba quem já roda.
#
# O QUE PROVA: (1) _pilot_review_first_calc (pura): R = min(fila, vagas, teto); fila vazia / sem vaga / leitura que não é número / relógio ilegível ou de volta / segurada velha demais = 0.
#   (2) _pilot_review_first_blocks: só bloqueia dentro da reserva (contagem em [teto−R, teto)), nunca com R=0, nunca com contagem ilegível. (3) _pilot_review_first_sweep com um gc e
#   um bd de verdade no PATH: a reserva da varredura a partir do roster e da fila; a fila que não se lê, o roster que não se lê, o botão desligado e o relógio com lixo/diretório
#   são R=0 DITOS no log; a segurada solta passado PILOT_REVIEW_FIRST_MAX_HOLD_SECS e o relógio recomeça quando a condição cai. (4) _pilot_review_first_hold_story: a mesma saída
#   do teto global (claim solto, story:approved mantido) com a linha que diz por quê. (5) o top-up do pool (_pilot_pool_topup real): não abre sessão dentro da reserva, recontaa depois
#   de cada spawn, e é o de antes com R=0. (6) os pontos de ligação existem nos dois braços de pool (wa-worker e ps-worker) e na varredura. (7) um mutante por guarda fica vermelho.
# COMO RODA: as funções saem VERBATIM do dispatcher (awk) e rodam num shell filho; gc e bd são executáveis de verdade num PATH de sandbox (selftest-sandbox-path.lib.sh). Contra um
#   dispatcher sem as funções o arquivo se recusa a começar (exit 2) — o vermelho honesto na base anterior.
# Variáveis: PILOT_DISPATCHER_PATH · RF_NO_MUTANTS=1
set -uo pipefail
SELF_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
DISPATCHER="${PILOT_DISPATCHER_PATH:-$SELF_DIR/pilot-dispatcher.sh}"
PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); echo "  ✓ $*"; }
bad() { FAIL=$((FAIL+1)); echo "  ✗ $*"; }
eq()  { if [ "$2" = "$3" ]; then ok "$1 (=$2)"; else bad "$1: esperado [$3], deu [$2]"; fi; }
[ -f "$DISPATCHER" ] || { echo "FATAL: dispatcher not found at $DISPATCHER" >&2; exit 2; }
. "$SELF_DIR/selftest-sandbox-path.lib.sh" || { echo "FATAL: cannot source $SELF_DIR/selftest-sandbox-path.lib.sh" >&2; exit 2; }

fn_src() { awk -v n="$1" '$0 ~ "^"n"\\(\\) *\\{"{f=1} f{print} f&&/^}$/{exit}' "${2:-$DISPATCHER}"; }
need_fn() { local s; s="$(fn_src "$1")"; [ -n "$s" ] || { echo "FATAL: $1() not found in $DISPATCHER (ga-kzulj9w not applied)" >&2; exit 2; }; printf '%s' "$s"; }
FUNC_CALC="$(need_fn _pilot_review_first_calc)"
FUNC_BLOCKS="$(need_fn _pilot_review_first_blocks)"
FUNC_HOLD="$(need_fn _pilot_review_first_hold_story)"
FUNC_SWEEP="$(need_fn _pilot_review_first_sweep)"
FUNC_JSON="$(need_fn gc_json_or_unknown)"
FUNC_LIVE="$(need_fn _pilot_live_session_count)"
FUNC_VSC="$(need_fn _pilot_variable_session_count)"
FUNC_GVSC="$(need_fn gc_variable_session_count)"
FUNC_SLOW="$(need_fn _pilot_slow_spawn_budget_spent)"
FUNC_TIMING="$(need_fn _pilot_note_spawn_timing)"
FUNC_TOPSPAWN="$(need_fn _pilot_topup_spawn)"
FUNC_TOPUP="$(need_fn _pilot_pool_topup)"
CONF="$(grep -E '^(PILOT_REVIEW_FIRST=|case "\$PILOT_REVIEW_FIRST|PILOT_REVIEW_FIRST_MAX_HOLD_SECS=|case "\$PILOT_REVIEW_FIRST_MAX_HOLD_SECS|PILOT_REVIEW_FIRST_STATE_FILE=|PILOT_REVIEW_RESERVE=)' "$DISPATCHER")"
[ "$(printf '%s\n' "$CONF" | grep -c .)" = 6 ] || { echo "FATAL: the PILOT_REVIEW_FIRST* knobs (6 lines) not found in $DISPATCHER" >&2; exit 2; }

WORK="$(mktemp -d "${TMPDIR:-/tmp}/pilot-rf-selftest.XXXXXX")"
trap 'chmod -R u+rwX "$WORK" 2>/dev/null; rm -rf "$WORK"' EXIT
mkdir -p "$WORK/bin" "$WORK/city/.gc"
# gc de verdade: `session list` devolve $WORK/sl.json (ou falha), `session new` grava o argv
cat > "$WORK/bin/gc" <<'EOF'
#!/usr/bin/env bash
W="${SELFTEST_WORK:?}"
case "$*" in
  *"session list"*)
    echo x >> "$W/list.calls"
    if [ -f "$W/sl.fail" ]; then echo "boom" >&2; exit 1; fi
    cat "$W/sl.json"; exit 0 ;;
  *"session new"*) echo "$*" >> "$W/new.log"; exit 0 ;;
esac
exit 0
EOF
# bd de verdade: a consulta da fila devolve $WORK/q.json (ou falha); o resto grava o argv
cat > "$WORK/bin/bd" <<'EOF'
#!/usr/bin/env bash
W="${SELFTEST_WORK:?}"
case "$*" in
  *"gate-status:queued"*)
    echo x >> "$W/q.calls"
    if [ -f "$W/q.fail" ]; then echo "boom" >&2; exit 1; fi
    cat "$W/q.json"; exit 0 ;;
  *) echo "$*" >> "$W/bd.log"; exit 0 ;;
esac
EOF
chmod +x "$WORK/bin/gc" "$WORK/bin/bd"
sandbox_path_init "$WORK" jq timeout mkdir dirname cat date grep sed tr mv rm || exit 2

reset() { rm -rf "$WORK"/list.calls "$WORK"/q.calls "$WORK"/new.log "$WORK"/bd.log "$WORK"/sl.* "$WORK"/q.* "$WORK"/lines.txt "$WORK/city/.gc/pilot-review-first-hold"; : > "$WORK/lines.txt"; }
roster() { # roster template:state ... -> $WORK/sl.json
  local _first=1 _s _i=0
  { printf '{"sessions":['
    for _s in "$@"; do
      [ "$_first" = 1 ] || printf ','
      _first=0; _i=$((_i+1))
      printf '{"id":"s%d","template":"%s","state":"%s"}' "$_i" "${_s%%:*}" "${_s##*:}"
    done
    printf ']}'; } > "$WORK/sl.json"
}
queue() { # queue N -> $WORK/q.json with N queued markers
  local _n="$1" _i=1 _s=""
  while [ "$_i" -le "$_n" ]; do _s="${_s:+$_s,}{\"id\":\"m$_i\"}"; _i=$((_i+1)); done   # (seq 1 0 conta para trás no macOS)
  printf '[%s]' "$_s" > "$WORK/q.json"
}
logged() { grep -qF -- "$1" "$WORK/lines.txt" 2>/dev/null; }
nlogged() { grep -cF -- "$1" "$WORK/lines.txt" 2>/dev/null || true; }
spawns() { [ -f "$WORK/new.log" ] && wc -l < "$WORK/new.log" | tr -d ' ' || echo 0; }
qcalls() { [ -f "$WORK/q.calls" ] && wc -l < "$WORK/q.calls" | tr -d ' ' || echo 0; }
lcalls() { [ -f "$WORK/list.calls" ] && wc -l < "$WORK/list.calls" | tr -d ' ' || echo 0; }
STATE="$WORK/city/.gc/pilot-review-first-hold"

# run_rf '<código>' — roda o código num filho sob `set -euo pipefail` (a varredura real roda com -e), depois das definições; imprime a última linha que ele echo-ar.
run_rf() {
  (
    set -euo pipefail
    PATH="$SANDBOX_PATH"; SELFTEST_WORK="$WORK"; export SELFTEST_WORK
    log()  { echo "LOG $*" >> "$WORK/lines.txt"; }
    warn() { echo "WARN $*" >> "$WORK/lines.txt"; }
    GC_CITY="$WORK/city"; DRY_RUN=0; GC_VARIABLE_SESSION_MAX="${RF_CAP:-6}"; MAX_REVIEWERS="${RF_MAXREV:-6}"
    PILOT_SESSION_LIST_TIMEOUT_SECS=5
    unset GC_VARIABLE_SESSION_COUNT_OVERRIDE PILOT_REVIEW_FIRST PILOT_REVIEW_FIRST_MAX_HOLD_SECS PILOT_REVIEW_FIRST_STATE_FILE
    if [ "${RF_ON+x}" = x ]; then PILOT_REVIEW_FIRST="$RF_ON"; fi
    if [ "${RF_HOLD+x}" = x ]; then PILOT_REVIEW_FIRST_MAX_HOLD_SECS="$RF_HOLD"; fi
    eval "$CONF"
    _PLSC_UNREADABLE=""; _PLSC_N=""
    eval "$FUNC_JSON"; eval "$FUNC_LIVE"; eval "$FUNC_VSC"; eval "$FUNC_GVSC"
    eval "$FUNC_CALC"; eval "$FUNC_BLOCKS"; eval "$FUNC_HOLD"; eval "$FUNC_SWEEP"
    _pilot_capacity_queued() { echo "CAPQ $*" >> "$WORK/lines.txt"; return 0; }
    eval "$1"
  ) 2>&1 | tail -1
}

# ── 1. _pilot_review_first_calc (pura) ─────────────────────────────────────────
echo "── 1. a conta da reserva: R = min(fila, vagas livres de revisor, teto)"
eval "$FUNC_CALC"
NOW=1800000000
calc() { _pilot_review_first_calc "$@" | awk '{print $1}'; }
#       ligado fila vagas teto desde agora máx
eq "5 na fila, 4 vagas, teto 6 → 4 (as vagas é que mandam)" "$(calc 1 5 4 6 '' $NOW 1200)" "4"
eq "2 na fila, 4 vagas → 2 (a fila é que manda)" "$(calc 1 2 4 6 '' $NOW 1200)" "2"
eq "9 na fila, 9 vagas, teto 6 → 6 (o teto global limita)" "$(calc 1 9 9 6 '' $NOW 1200)" "6"
eq "fila 0 → 0 (nada a guardar)" "$(calc 1 0 4 6 '' $NOW 1200)" "0"
eq "0 vagas livres de revisor → 0 (os revisores já ocupam o que podem)" "$(calc 1 5 0 6 '' $NOW 1200)" "0"
eq "desligado → 0" "$(calc 0 5 4 6 '' $NOW 1200)" "0"
eq "'ligado' vazio → 0" "$(calc '' 5 4 6 '' $NOW 1200)" "0"
echo "  (leitura vazia ou que não é número = 0: o Pilot de antes)"
eq "fila vazia (leitura que falhou) → 0" "$(calc 1 '' 4 6 '' $NOW 1200)" "0"
eq "vagas vazias → 0" "$(calc 1 5 '' 6 '' $NOW 1200)" "0"
eq "teto vazio → 0" "$(calc 1 5 4 '' '' $NOW 1200)" "0"
eq "relógio 'agora' vazio → 0" "$(calc 1 5 4 6 '' '' 1200)" "0"
eq "máximo vazio → 0" "$(calc 1 5 4 6 '' $NOW '')" "0"
eq "fila 'x3' → 0" "$(calc 1 x3 4 6 '' $NOW 1200)" "0"
eq "vagas '-1' → 0" "$(calc 1 5 -1 6 '' $NOW 1200)" "0"
eq "teto 0 → 0" "$(calc 1 5 4 0 '' $NOW 1200)" "0"
eq "zeros à esquerda são decimais (08)" "$(calc 1 08 09 06 '' $NOW 1200)" "6"
echo "  (a segurada: o relógio)"
eq "segurando há 100 s (máx 1200) → 4 (continua)" "$(calc 1 5 4 6 $((NOW-100)) $NOW 1200)" "4"
eq "segurando há 1199 s → 4" "$(calc 1 5 4 6 $((NOW-1199)) $NOW 1200)" "4"
eq "segurando há 1200 s → 0 (solta)" "$(calc 1 5 4 6 $((NOW-1200)) $NOW 1200)" "0"
eq "segurando há 5000 s → 0 (solta)" "$(calc 1 5 4 6 $((NOW-5000)) $NOW 1200)" "0"
eq "relógio de volta (desde no futuro) → 0" "$(calc 1 5 4 6 $((NOW+50)) $NOW 1200)" "0"
eq "'desde' com lixo → 0" "$(calc 1 5 4 6 'x' $NOW 1200)" "0"
eq "máximo 0 com uma segurada em curso → 0 (nunca segura)" "$(calc 1 5 4 6 $((NOW-1)) $NOW 0)" "0"
eq "máximo 0 SEM segurada em curso → 0 também (zero segundo de segurada é nenhuma: não é uma varredura de reserva)" "$(calc 1 5 4 6 '' $NOW 0)" "0"
eq "rc é sempre 0" "$(_pilot_review_first_calc >/dev/null; echo $?)" "0"

# ── 2. _pilot_review_first_blocks ──────────────────────────────────────────────
echo "── 2. quem a reserva barra: só a contagem dentro de [teto−R, teto)"
blk() { # blk <teto> <R> <contagem> → yes|no
  run_rf "GC_VARIABLE_SESSION_MAX=$1; PILOT_REVIEW_RESERVE=$2; if _pilot_review_first_blocks '$3'; then echo yes; else echo no; fi"
}
eq "R=2, teto 6, contagem 3 → no (3 < 4: ainda cabe um construtor)" "$(blk 6 2 3)" "no"
eq "R=2, contagem 4 → yes (as 2 últimas vagas são dos revisores)" "$(blk 6 2 4)" "yes"
eq "R=2, contagem 5 → yes" "$(blk 6 2 5)" "yes"
eq "R=2, contagem 6 → no (o teto comum é do outro ramo, não da reserva)" "$(blk 6 2 6)" "no"
eq "R=0 → no, em qualquer contagem" "$(blk 6 0 5)" "no"
eq "R vazio → no" "$(blk 6 "''" 5)" "no"
eq "R com lixo → no" "$(blk 6 "'x'" 5)" "no"
eq "contagem vazia → no (a contagem que não se lê é do fail-closed do chamador)" "$(blk 6 2 '')" "no"
eq "contagem com lixo → no" "$(blk 6 2 'x')" "no"
eq "R=6 (= teto), contagem 0 → yes (nenhuma vaga para construtor)" "$(blk 6 6 0)" "yes"
eq "PILOT_REVIEW_RESERVE nem definida (harness que não a conhece) → no" "$(run_rf 'unset PILOT_REVIEW_RESERVE; if _pilot_review_first_blocks 5; then echo yes; else echo no; fi')" "no"

# ── 3. _pilot_review_first_sweep ───────────────────────────────────────────────
echo "── 3. a reserva da varredura: roster + fila → PILOT_REVIEW_RESERVE (gc e bd de verdade no PATH)"
sweep() { run_rf '_pilot_review_first_sweep; echo "R=$PILOT_REVIEW_RESERVE"'; }
# 3.1 o caso do bead: 2 revisores vivos de teto 6 e 7 markers na fila
reset; roster gate-reviewer:active gate-reviewer:active wa-worker:active wa-worker:active ps-worker:active; queue 7
eq "2 revisores vivos + 7 na fila → R=4 (as 4 vagas livres de revisor, todas)" "$(sweep)" "R=4"
logged "ga-kzulj9w: review-first — 7 marker(s) queued, 4 reviewer slot(s) free: 4 of the 6 global slot(s) kept for reviewers (new builders open only while the global session count is below 2 of 6; running builders are left alone)." \
  && ok "a linha do log diz fila, vagas, R e o limite novo para construtor" || bad "sem a linha 'review-first — 7 marker(s) queued…': $(grep -F review-first "$WORK/lines.txt" | cut -c1-240)"
[ -s "$STATE" ] && ok "o relógio da segurada foi gravado" || bad "o relógio da segurada não foi gravado"
eq "…o relógio guarda uma época" "$(tr -d '[:space:]' < "$STATE" | grep -c '^[0-9][0-9]*$')" "1"
# 3.2 a segurada continua, sem reescrever o relógio
S1="$(cat "$STATE")"; sleep 1
eq "uma 2ª varredura segue com R=4" "$(sweep)" "R=4"
eq "…e NÃO reescreve o relógio (a segurada conta desde a 1ª)" "$(cat "$STATE")" "$S1"
# 3.3 fila vazia
reset; roster gate-reviewer:active; queue 0
eq "fila [] → R=0" "$(sweep)" "R=0"
[ ! -e "$STATE" ] && ok "…e não há relógio" || bad "relógio criado sem segurada"
eq "…e nada de 'review-first' no log (nada a dizer)" "$(nlogged 'review-first')" "0"
# 3.4 sem vaga de revisor: nem consulta a fila
reset; roster gate-reviewer:active gate-reviewer:active gate-reviewer:creating gate-reviewer:active gate-reviewer:active gate-reviewer:start-pending; queue 7
printf '%s\n' "$((NOW - 50))" > "$STATE"
eq "6 revisores vivos (active, creating, start-pending) → R=0" "$(sweep)" "R=0"
eq "…a fila nem é consultada (sem vaga, não há o que decidir)" "$(qcalls)" "0"
[ ! -e "$STATE" ] && ok "…e o relógio da segurada é apagado (a condição caiu)" || bad "o relógio ficou depois que a condição caiu"
# 3.5 sessões que não são vivas não contam
reset; roster gate-reviewer:asleep gate-reviewer:closed gate-reviewer:stopped gate-reviewer:active; queue 3
eq "só 1 revisor vivo (asleep/closed/stopped não contam) e 3 na fila → R=3" "$(sweep)" "R=3"
# 3.6 teto global limita
reset; roster; queue 9
eq "9 na fila, 0 revisores, teto 6 → R=6" "$(sweep)" "R=6"
# 3.7 a fila não se lê
reset; roster gate-reviewer:active; : > "$WORK/q.fail"
eq "bd falhando na fila → R=0 (o Pilot de antes)" "$(sweep)" "R=0"
logged "the gate's queued-marker list cannot be read — no slot reserved this sweep" && ok "…e DIZ isso no log" || bad "a fila ilegível não foi dita: $(cat "$WORK/lines.txt" | cut -c1-200)"
reset; roster gate-reviewer:active; echo '{"not":"an array"}' > "$WORK/q.json"
eq "fila que não é um array → R=0, dito" "$(sweep)|$(nlogged 'queued-marker list cannot be read')" "R=0|1"
reset; roster gate-reviewer:active; echo 'garbage' > "$WORK/q.json"
eq "fila com lixo → R=0, dito" "$(sweep)|$(nlogged 'queued-marker list cannot be read')" "R=0|1"
reset; roster gate-reviewer:active; : > "$WORK/q.fail"; printf '%s\n' "$((NOW - 50))" > "$STATE"
sweep >/dev/null
[ -e "$STATE" ] && ok "uma fila que não se leu NÃO apaga o relógio da segurada" || bad "o relógio foi apagado por uma leitura que falhou"
# 3.8 o roster não se lê
reset; : > "$WORK/sl.fail"; queue 5
eq "gc session list falhando → R=0, dito, e a fila nem é consultada" "$(sweep)|$(nlogged 'live gate-reviewer count cannot be read')|$(qcalls)" "R=0|1|0"
# 3.9 desligado
reset; roster gate-reviewer:active; queue 5
eq "PILOT_REVIEW_FIRST=0 → R=0" "$(RF_ON=0 sweep)" "R=0"
eq "…sem ler o roster nem a fila (o Pilot de antes, até nas chamadas)" "$(lcalls)|$(qcalls)" "0|0"
reset; roster gate-reviewer:active; queue 5
eq "PILOT_REVIEW_FIRST com erro de digitação ('sim') → ligado (o padrão), não um terceiro estado" "$(RF_ON=sim sweep)" "R=5"
# 3.10 a segurada solta
reset; roster gate-reviewer:active; queue 5; printf '%s\n' "$(( $(date +%s) - 1300 ))" > "$STATE"
eq "segurando há 1300 s (máx 1200) → R=0: solta" "$(sweep)|$(nlogged 'released')" "R=0|1"
[ -e "$STATE" ] && ok "…e o relógio FICA (a solta vale enquanto a condição durar; senão pingaria: solta, segura, solta)" || bad "o relógio foi apagado com a condição ainda de pé"
eq "…a varredura seguinte continua solta" "$(sweep)" "R=0"
queue 0
eq "…até a fila esvaziar (R=0)" "$(sweep)" "R=0"
[ ! -e "$STATE" ] && ok "…e então o relógio some: a próxima segurada recomeça do zero" || bad "o relógio sobreviveu à fila vazia"
queue 5
eq "…e com a fila de volta, segura de novo (R=5)" "$(sweep)" "R=5"
reset; roster gate-reviewer:active; queue 5
eq "PILOT_REVIEW_FIRST_MAX_HOLD_SECS=60 e relógio de 100 s → solta" "$(printf '%s\n' "$(( $(date +%s) - 100 ))" > "$STATE"; RF_HOLD=60 sweep)" "R=0"
reset; roster gate-reviewer:active; queue 5; printf '%s\n' "$(( $(date +%s) - 1300 ))" > "$STATE"
eq "PILOT_REVIEW_FIRST_MAX_HOLD_SECS com lixo ('abc') → o padrão 1200 (solta aos 1300 s)" "$(RF_HOLD=abc sweep)" "R=0"
# 3.11 relógio ilegível
reset; roster gate-reviewer:active; queue 5; echo 'lixo' > "$STATE"
eq "relógio com lixo → R=0 nesta varredura" "$(sweep)" "R=0"
[ ! -e "$STATE" ] && ok "…e o arquivo estragado é apagado (a próxima varredura abre um relógio novo)" || bad "o relógio estragado ficou"
eq "…a seguinte segura (R=5)" "$(sweep)" "R=5"
reset; roster gate-reviewer:active; queue 5; mkdir "$STATE"
eq "um DIRETÓRIO no lugar do relógio → R=0 (inerte: o lado seguro)" "$(sweep)" "R=0"
rmdir "$STATE" 2>/dev/null || rm -rf "$STATE"
# O relógio é o que SOLTA a segurada no limite: se não grava, cada varredura recomeçaria do zero e a reserva nunca expiraria (gate 1 de ga-kzulj9w.2). Falhou ao gravar → R=0 DITO, sempre.
reset; roster gate-reviewer:active; queue 5; mkdir -p "$WORK/city/.gc"; chmod 555 "$WORK/city/.gc"
eq "relógio que não dá para gravar → R=0 (não segura o que ninguém sabe soltar) e DIZ que não gravou" "$(sweep)|$(nlogged 'could not record the start of the hold')" "R=0|1"
logged "no slot reserved this sweep (the Pilot as before): a hold that cannot be timed would never be released" && ok "…a linha diz que nenhuma vaga foi reservada, e por quê" || bad "a linha do relógio que não grava não diz que não reservou: $(grep -F 'could not record' "$WORK/lines.txt" | cut -c1-240)"
eq "…nem o log de 'kept for reviewers' (nada foi reservado)" "$(nlogged 'kept for reviewers')" "0"
S2="$(sweep)"; S3="$(RF_HOLD=1 sweep)"; S4="$(sweep)"
eq "…e as varreduras SEGUINTES (inclusive com o limite de 1 s, bem passado) seguem em R=0: a válvula não depende de um arquivo que não existe" "$S2|$S3|$S4" "R=0|R=0|R=0"
[ ! -e "$STATE" ] && ok "…e nenhum relógio apareceu" || bad "um relógio apareceu num diretório que não grava"
chmod 755 "$WORK/city/.gc"
eq "controle: o mesmo cenário com o diretório gravável → R=5 (a reserva existe; o defeito era só o relógio)" "$(sweep)" "R=5"
reset; roster gate-reviewer:active; queue 5; rm -rf "$WORK/city/.gc"
eq "o diretório .gc ausente (GC_CITY sem .gc) → R=0, dito" "$(sweep)|$(nlogged 'could not record the start of the hold')" "R=0|1"
mkdir -p "$WORK/city/.gc"
reset; roster gate-reviewer:active; queue 5
eq "PILOT_REVIEW_FIRST_MAX_HOLD_SECS=0 → R=0 na PRIMEIRA varredura (desligado; antes era uma varredura de reserva)" "$(RF_HOLD=0 sweep)" "R=0"
[ ! -e "$STATE" ] && ok "…e nenhum relógio é gravado" || bad "MAX_HOLD_SECS=0 gravou um relógio"
# 3.12 sob `set -e` (a varredura real roda com -e): nenhuma saída intermediária pode abortar
reset; roster gate-reviewer:active gate-reviewer:active gate-reviewer:active gate-reviewer:active gate-reviewer:active gate-reviewer:active gate-reviewer:active; queue 3
eq "mais revisores vivos que o teto (7 de 6) sob set -e → R=0 sem abortar" "$(sweep)" "R=0"

# ── 4. _pilot_review_first_hold_story ──────────────────────────────────────────
echo "── 4. a bead segurada: a saída do teto global, com a linha que diz por quê"
reset
r=$(run_rf 'PILOT_REVIEW_RESERVE=3; _pilot_review_first_hold_story ga-story1 /rigcity wa-worker 4; echo "rc=$?"')
eq "rc 0 (quem chama define o DISPATCH_RESULT)" "$r" "rc=0"
logged "ga-kzulj9w: review-first — NOT opening a builder for ga-story1: 3 of the 6 global session slot(s) are kept for the gate's reviewers (marker(s) queued + reviewer slot free), global count 4/6 — QUEUED (claim released, story:approved retained; the next sweep re-checks)." \
  && ok "a linha diz bead, reserva, teto e contagem" || bad "sem a linha de review-first: $(grep -F review-first "$WORK/lines.txt" | cut -c1-240)"
grep -q 'label remove ga-story1 pilot:dispatching' "$WORK/bd.log" && grep -q 'update ga-story1 --unset-metadata pilot.dispatching_at' "$WORK/bd.log" \
  && ok "o claim é solto (label pilot:dispatching e pilot.dispatching_at saem)" || bad "o claim não foi solto: $(cat "$WORK/bd.log" 2>/dev/null)"
grep -q 'CAPQ ga-story1 wa-worker' "$WORK/lines.txt" && ok "a fila de saturação é contada (_pilot_capacity_queued, como o teto global)" || bad "_pilot_capacity_queued não foi chamada"
grep -q 'story:approved' "$WORK/bd.log" 2>/dev/null && bad "o story:approved foi tocado" || ok "o story:approved NÃO é tocado (a bead continua aprovada)"

# ── 5. o top-up do pool, de verdade ────────────────────────────────────────────
echo "── 5. top-up de pool: não abre sessão dentro da reserva e recontaa depois de cada spawn"
run_topup() { # $1 = R · $2 = max do pool · $3 = pool
  local _r="$1" _max="$2" _pool="$3"
  (
    PATH="$SANDBOX_PATH"; SELFTEST_WORK="$WORK"; export SELFTEST_WORK
    GC_CITY="test-city"; DRY_RUN=0; GC_VARIABLE_SESSION_MAX=6
    PILOT_DOLT_SATURATED_AT_START=0; PILOT_SPAWN_TIMEOUT_SECS=5; PILOT_TOPUP_RETRY_DELAY_SECS=0; PILOT_SESSION_LIST_TIMEOUT_SECS=5
    PILOT_TEST_WA_WORKER_TOPUP_PENDING="wa-pend1"; PILOT_TEST_PS_WORKER_TOPUP_PENDING="ps-pend1"
    unset GC_VARIABLE_SESSION_COUNT_OVERRIDE PILOT_TEST_WA_WORKER_LIVE_COUNT PILOT_TEST_PS_WORKER_LIVE_COUNT PILOT_TEST_LOCAL_BUILDER_COUNT PILOT_LOCAL_BUILDER_MAX
    log()  { echo "LOG $*" >> "$WORK/lines.txt"; }
    warn() { echo "WARN $*" >> "$WORK/lines.txt"; }
    PILOT_REVIEW_RESERVE="$_r"
    _PLSC_UNREADABLE=""; _PLSC_N=""
    for _f in "$FUNC_JSON" "$FUNC_LIVE" "$FUNC_VSC" "$FUNC_GVSC" "$FUNC_SLOW" "$FUNC_TIMING" "$FUNC_TOPSPAWN" "$FUNC_TOPUP"; do eval "$_f"; done
    [ -z "${TOPUP_NO_RF_FUNCS:-}" ] && { eval "$FUNC_BLOCKS"; }
    _PN=1
    _topup_bind_after_spawn() { _PN=$((_PN + 1)); PILOT_TEST_WA_WORKER_TOPUP_PENDING="wa-pend$_PN"; PILOT_TEST_PS_WORKER_TOPUP_PENDING="ps-pend$_PN"; return 0; }
    _pilot_topup_set_unreadable_guard() { :; }
    _pilot_pool_topup "$_pool" "$_max"
    echo "END" >> "$WORK/lines.txt"
  ) >/dev/null 2>&1
}
# 2 revisores + 2 wa-worker vivos = global 4 de teto 6
reset; roster gate-reviewer:active gate-reviewer:active wa-worker:active wa-worker:active
run_topup 2 4 wa-worker
eq "global 4/6 com 2 vagas reservadas: o top-up NÃO abre o wa-worker" "$(spawns)" "0"
logged "ga-kzulj9w: review-first — top-up of wa-worker held: global session count 4/6 is inside the 2 slot(s) kept for the gate's reviewers" && ok "…e diz por quê" || bad "o top-up barrado não disse por quê: $(grep -F 'top-up' "$WORK/lines.txt" | cut -c1-200)"
reset; roster gate-reviewer:active gate-reviewer:active wa-worker:active wa-worker:active
run_topup 0 4 wa-worker
[ "$(spawns)" -ge 1 ] && ok "controle: com R=0 o mesmo top-up abre (o Pilot de antes; $(spawns) spawn(s))" || bad "controle: com R=0 o top-up não abriu nada"
reset; roster gate-reviewer:active gate-reviewer:active wa-worker:active wa-worker:active
run_topup 1 4 wa-worker
eq "R=1, global 4/6: cabe UM (4 < 5), o laço recontaa (5) e para: exatamente 1 spawn" "$(spawns)" "1"
logged "ga-kzulj9w: review-first — top-up of wa-worker stops: global session count 5/6 reached the 1 slot(s) kept for the gate's reviewers" && ok "…e a volta que para diz por quê (5/6, 1 vaga reservada)" || bad "o laço não disse por que parou: $(grep -F 'top-up' "$WORK/lines.txt" | cut -c1-200)"
reset; roster gate-reviewer:active gate-reviewer:active wa-worker:active wa-worker:active
TOPUP_NO_RF_FUNCS=1 run_topup 2 4 wa-worker
[ "$(spawns)" -ge 1 ] && ok "harness antigo (as funções da reserva NÃO estão definidas: é o caso dos selftests que extraem só _pilot_pool_topup): o laço segue como sempre — rc 127 não é 'barrado'" || bad "função ausente parou o top-up"
reset; roster gate-reviewer:active wa-worker:active
run_topup 2 4 ps-worker
[ "$(spawns)" -ge 1 ] && ok "global 2/6 com R=2: 2 < 4, o top-up de ps-worker abre" || bad "o top-up abaixo da reserva não abriu"

# ── 6. os pontos de ligação ────────────────────────────────────────────────────
echo "── 6. ligação: os dois braços de pool e a varredura"
eq "wa-worker e ps-worker: cada um chama _pilot_review_first_blocks com a contagem global e segura a bead" "$(grep -c '^          if _pilot_review_first_blocks "\$_gc_variable_count"; then$' "$DISPATCHER")" "2"
eq "…e cada um chama _pilot_review_first_hold_story com a bead e o alvo" "$(grep -c '_pilot_review_first_hold_story "\$STORY_ID" "\$STORY_BEAD_CITY" "\$BUILDER_TARGET" "\$_gc_variable_count"' "$DISPATCHER")" "2"
L_BLK="$(grep -n '^          if _pilot_review_first_blocks "\$_gc_variable_count"; then$' "$DISPATCHER" | cut -d: -f1 | tr '\n' ' ')"
L_CAP="$(grep -n 'ga-jezvn: GLOBAL variable-session cap hit' "$DISPATCHER" | cut -d: -f1 | tr '\n' ' ')"
ok_order=1; set -- $L_BLK; B1="${1:-0}"; B2="${2:-0}"; set -- $L_CAP; C1="${1:-0}"; C2="${2:-0}"
{ [ "$C1" -gt 0 ] && [ "$B1" -gt "$C1" ] && [ "$C2" -gt 0 ] && [ "$B2" -gt "$C2" ]; } || ok_order=0
[ "$ok_order" = 1 ] && ok "a reserva vem DEPOIS do teto global comum nos dois braços (o teto comum fica de fora dela)" || bad "ordem errada: reserva em [$L_BLK], teto global em [$L_CAP]"
L_GATE="$(grep -n 'log "Gate reviewers: active=' "$DISPATCHER" | head -1 | cut -d: -f1)"
L_SW="$(grep -n '^_pilot_review_first_sweep$' "$DISPATCHER" | head -1 | cut -d: -f1)"
[ -n "$L_GATE" ] && [ -n "$L_SW" ] && [ "$L_SW" -gt "$L_GATE" ] && ok "a varredura calcula a reserva logo depois de 'Gate reviewers: active=…'" || bad "_pilot_review_first_sweep não é chamada depois de 'Gate reviewers' ($L_GATE / $L_SW)"
# a linha do laço fica como o selftest do teto local a fixa (local-builder-cap); a reserva é reconferida no CORPO, na primeira instrução, e sai com break
L_WHL="$(grep -n 'while \[ "\$_live" -lt "\$_max" \] && \[ "\$_global" -lt "\$GC_VARIABLE_SESSION_MAX" \]; do$' "$DISPATCHER" | head -1 | cut -d: -f1)"
if [ -n "$L_WHL" ] && sed -n "$((L_WHL+1)),$((L_WHL+8))p" "$DISPATCHER" | grep -q '^    if type -t _pilot_review_first_blocks >/dev/null 2>&1 && _pilot_review_first_blocks "\$_global"; then$' \
   && sed -n "$((L_WHL+1)),$((L_WHL+8))p" "$DISPATCHER" | grep -q '^      break$'; then
  ok "o laço do top-up reconfere a reserva a cada volta (no corpo, com break; a linha do laço continua intacta)"
else bad "o laço do top-up não reconfere a reserva no corpo (linha do while=$L_WHL)"; fi

# ── 7. mutantes ────────────────────────────────────────────────────────────────
if [ -z "${RF_NO_MUTANTS:-}" ]; then
  echo "── 7. mutantes: cada guarda desligada numa cópia do dispatcher tem que reprovar este arquivo"
  mutant_sub() { # mutant_sub <nome> <de> <para> → caminho da cópia com UMA ocorrência trocada ("" se não for exatamente uma)
    local out="$WORK/mutant-$1.sh"
    MS_FROM="$2" MS_TO="$3" awk '{ i = index($0, ENVIRON["MS_FROM"]); if (i > 0) { $0 = substr($0, 1, i - 1) ENVIRON["MS_TO"] substr($0, i + length(ENVIRON["MS_FROM"])); n++ } print } END { exit (n == 1 ? 0 : 3) }' "$DISPATCHER" > "$out" \
      && echo "$out" || echo ""
  }
  mutant_run() { # mutant_run <cópia> → quantas asserções esta suíte reprova na cópia (RF_NO_MUTANTS=1 evita recursão)
    local m="$1" o
    o=$(RF_NO_MUTANTS=1 PILOT_DISPATCHER_PATH="$m" bash "${BASH_SOURCE[0]}" 2>&1) || true
    printf '%s\n' "$o" | grep -c '^  ✗' || true
  }
  red() { # red <nome> <de> <para> <descrição>
    local m n
    m="$(mutant_sub "$1" "$2" "$3")"
    if [ -z "$m" ]; then bad "mutante $1: a âncora não está no dispatcher exatamente uma vez"; return; fi
    n="$(mutant_run "$m")"
    [ "${n:-0}" -ge 1 ] && ok "mutante: $4 → $n asserção(ões) ficam vermelhas" || bad "mutante: $4 NÃO deixou nada vermelho"
  }
  red nomin '_r=$_q; [ "$_free" -lt "$_r" ] && _r=$_free; [ "$_max" -lt "$_r" ] && _r=$_max' '_r=$_q' "R sem o limite das vagas livres e do teto"
  red nostale 'if [ $(( _now - _since )) -ge "$_hold" ]; then' 'if false; then' "a segurada nunca solta (sem o limite de tempo)"
  red nozero 'if [ "$_hold" -lt 1 ]; then echo "0 PILOT_REVIEW_FIRST_MAX_HOLD_SECS is 0' 'if false; then echo "0 PILOT_REVIEW_FIRST_MAX_HOLD_SECS is 0' "MAX_HOLD_SECS=0 não desliga a reserva"
  red nowritefail 'PILOT_REVIEW_RESERVE=0; log "  ga-kzulj9w: review-first — could not record' 'log "  ga-kzulj9w: review-first — could not record' "um relógio que não grava mantém a reserva (a válvula nunca dispara)"
  red nowritefaillog 'no slot reserved this sweep (the Pilot as before): a hold that cannot be timed would never be released.' 'ok.' "um relógio que não grava reserva calado (a linha não diz que não reservou)"
  red noclock 'if [ "$_now" -lt "$_since" ]; then echo' 'if false; then echo' "o relógio de volta não solta"
  red noblock '[ "$((10#$_c))" -ge "$(( GC_VARIABLE_SESSION_MAX - 10#$PILOT_REVIEW_RESERVE ))" ]' 'true' "a reserva barra qualquer contagem"
  red nocap '[ "$((10#$_c))" -lt "$GC_VARIABLE_SESSION_MAX" ] || return 1' 'true' "a reserva invade o ramo do teto comum"
  red nolog 'log "  ga-kzulj9w: review-first — NOT opening a builder for $1:' ': "  ga-kzulj9w: review-first — NOT opening a builder for $1:' "a bead segurada sem a linha no log"
  red noloop '      log "  ga-kzulj9w: review-first — top-up of $_pool stops: global' '      : "  ga-kzulj9w: review-first — top-up of $_pool stops: global' "o laço do top-up sem a linha que diz por que parou"
  red nobreak '    if type -t _pilot_review_first_blocks >/dev/null 2>&1 && _pilot_review_first_blocks "$_global"; then' '    if false; then' "o laço do top-up não reconfere a reserva depois de cada spawn"
  red noclear 'if { [ -n "$_rf_q" ] && [ "$_rf_q" = "0" ]; } || { [ -n "$_rf_free" ] && [ "$_rf_free" = "0" ]; }; then' 'if false; then' "o relógio não some quando a condição cai"
fi

echo
echo "RESULT: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
