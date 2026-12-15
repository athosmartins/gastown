#!/bin/bash
# gate-wvfj70r-latch-order-and-owner-repro.selftest.sh — ga-wvfj70r: os dois achados RARO do gate em ga-crajhwb (trinco de reserva do quality-gate-dispatcher.sh).
#
# Contents
#   O que reproduz · Controles · Como roda · Plataforma
#
# O QUE REPRODUZ
#   A  a ORDEM de religar o job -2 (GATE_ADMIT_INSTANCE=2..9) só valia pelo runbook: se o -2 subia antes de o job 1 declarar GATE_ADMIT_INSTANCE=1 (ou se o job 1 voltava sem a
#      declaração), as duas admissões reservavam o MESMO marker sem trinco e só a releitura do claim as separava, sem aviso. Agora o -2 só admite com a declaração FRESCA do job 1.
#        A1 o -2 sobe sem o job 1 ter declarado nada → sai 0 com WARN que manda declarar GATE_ADMIT_INSTANCE=1 e NÃO chega à admissão
#        A3 o job 1 declarou e depois voltou SEM a declaração → o -2 volta a recusar (a declaração é retirada, não só envelhece)
#        A4 a declaração do job 1 é velha demais (GATE_ADMIT_DECLARED_TTL) → o -2 recusa
#   P  o trinco por marker era solto por CAMINHO (rmdir), sem dono: quem ficou parado entre pegar e reservar por mais de GATE_CLAIM_LATCH_TTL (180 s) tem o trinco retomado por outra
#      admissão, e a soltura TARDIA dele removia o trinco VIVO da outra, deixando uma terceira pegar o mesmo marker.
#        P1a a soltura tardia do dono antigo NÃO remove o trinco de quem o retomou
#        P1b e uma terceira admissão continua sem conseguir pegá-lo (rc 1, ocupado)
# CONTROLES (passam antes e depois do conserto): A2 o -2 admite quando o job 1 declarou agora; A5 o modo único (job 1 sem declaração) segue admitindo e não deixa trinco; C1 pegar e soltar o
#   próprio trinco apaga a pasta; C2 o trinco de um dono MORTO e velho é retomado (rc 0); C3 o trinco fresco de outra admissão dá rc 1.
# COMO: A roda o dispatcher REAL como processo, numa cidade de rascunho com bd/gc falsos (uma varredura por linha; a cidade e os locks recomeçam do zero a cada cenário). P extrai o bloco
#   claim-latch-fns do dispatcher (sentinelas SELFTEST-EXTRACT) e roda cada admissão num processo bash PRÓPRIO, como são as varreduras de produção.
# PLATAFORMA: o stat do nó Linux é o GNU; o cenário emula só o formato do macOS que o dispatcher usa (stat -f %m), e só quando o stat da máquina não o entende.
# WVFJ70R_ONLY=A|P roda só uma das partes (a bancada de mutantes usa P: leva menos de 1 s; A leva ~20 s). Vazio = as duas.
# Última linha: RESULTADO falhas=N de M: <ids vermelhos> (o repro-lock casa o conjunto exato).
set -u
# ga-9r7febl: o despachante ganhou esperas de verdade nas leituras que falham: a contagem global de sessões ilegível (GATE_VARIABLE_COUNT_WAIT_SECS, até 90 s por varredura) e a releitura do marker no claim
# (GATE_CLAIM_READ_RETRY_SLEEP, 2 x 8 s por claim cujo `bd show` falha; medido no gate-kzulj9w5-split). Numa cidade de rascunho, como a que este teste monta, não há cache da lista de sessões: o tmux responde, mas o shim do
# cache dá `unknown — no cache within the ceiling` a toda leitura da contagem (medido nas 8 suítes que levam esta linha), e a varredura dormiria os 90 s. A espera não é o objeto daqui: 0 = o fail-closed imediato de antes
# na contagem, e as releituras do claim continuam, sem o sono (quem testa a espera são gate-9r7febl-transient-reads*.selftest.sh).
export GATE_VARIABLE_COUNT_WAIT_SECS=0 GATE_CLAIM_READ_RETRY_SLEEP=0
# o que o chamador tem no ambiente não pode mudar o cenário: as variáveis do dispatcher que mudariam o resultado (a lista abaixo) saem daqui; cada cenário põe só as que escolhe
unset GATE_ADMIT_INSTANCE GATE_ROLE GATE_ADMIT_DECLARED_FILE GATE_ADMIT_DECLARED_TTL GATE_CLAIM_LATCH_DIR GATE_CLAIM_LATCH_TTL GATE_PHASE_C_ONLY GATE_LOCK_ENABLED GATE_ADMIT_ROUND
ONLY="${WVFJ70R_ONLY:-}"
HERE="$(cd "$(dirname "$0")" && pwd)"
DISP="${DISPATCHER:-$HERE/quality-gate-dispatcher.sh}"
REPO_ROOT="$(cd "$HERE/../../.." && pwd)"
ROOT=$(mktemp -d "${TMPDIR:-/tmp}/wvfj70r.XXXXXX") || { echo "FATAL: mktemp falhou" >&2; exit 2; }
trap 'rm -rf "$ROOT"' EXIT
pass=0; fail=0; red=""
ok()  { pass=$((pass+1)); echo "ok   $1 $2"; }
bad() { fail=$((fail+1)); red="$red $1"; echo "FAIL $1 $2"; }
# chk <id> <rótulo> <condição: 0 = vale> [detalhe do vermelho]
chk() { if [ "$3" = 0 ]; then ok "$1" "$2"; else bad "$1" "$2 — ${4:-}"; fi; }
has() { case "$1" in *"$2"*) return 0 ;; *) return 1 ;; esac; }
extract() { sed -n "/# SELFTEST-EXTRACT $1: BEGIN/,/# SELFTEST-EXTRACT $1: END/p" "$2"; }

SHIM="$ROOT/shim"; mkdir -p "$SHIM"
case "$(stat -f %m / 2>/dev/null || true)" in ''|*[!0-9]*) printf '#!/bin/sh\nif [ "$1" = "-f" ] && [ "$2" = "%%m" ]; then shift 2; exec /usr/bin/stat -c %%Y "$@"; fi\nexec /usr/bin/stat "$@"\n' > "$SHIM/stat"; chmod +x "$SHIM/stat" ;; esac
export PATH="$SHIM:$PATH"

# vazio → pasta ausente ou sem entradas = nenhum trinco; falhou/ilegível → "LS-FAILED", nunca lido como vazio (o caso reprova)
listing() { local e; [ -d "$1" ] || return 0; if e=$(ls -A "$1" 2>/dev/null); then printf '%s' "$e" | tr '\n' ' ' | sed 's/ *$//'; else printf 'LS-FAILED'; fi; }

# ── A. o dispatcher REAL: cidade de rascunho, bd/gc falsos, 1 marker na fila ─────────────────────────────────────────────────────────────────────
CITY="$ROOT/city"; ASSETS="$CITY/packs/town-deltas/assets"; TMPD="$ROOT/tmp"; LOG="$CITY/.gc/logs/quality-gate-dispatcher.log"
if [ "$ONLY" != P ]; then
mkdir -p "$ASSETS" "$ROOT/fakebin"
ln -s "$REPO_ROOT/scripts" "$CITY/scripts"; ln -s "$REPO_ROOT/agents" "$CITY/agents"
for f in "$HERE"/*; do
  b=$(basename "$f"); [ "$b" != quality-gate-dispatcher.sh ] || continue
  if [ -f "$f" ] && grep -q '^GC_CITY="/Users/athos/gt/.gascity-gastown-hq"' "$f" 2>/dev/null; then sed "s|^GC_CITY=\"/Users/athos/gt/.gascity-gastown-hq\"|GC_CITY=\"$CITY\"|" "$f" > "$ASSETS/$b"
  else ln -s "$f" "$ASSETS/$b"; fi
done
STAGED="$ASSETS/quality-gate-dispatcher.sh"; sed "s|^GC_CITY=.*|GC_CITY=\"$CITY\"|" "$DISP" > "$STAGED"
cat > "$ROOT/fakebin/bd" <<'FAKEBD'
#!/bin/bash
case "$*" in
  *gate-status:queued*)
    echo '[{"id":"m9","title":"gate-marker: br9 (b9)","labels":["type:quality-gate-marker","gate-status:queued"],"description":"source_bead: b9\nbranch: br9\nauthor: x\nrig: norig","created_at":"2026-10-29T00:00:00Z","priority":2,"metadata":{}}]' ;;
  *"--json"*) echo "[]" ;;
esac
exit 0
FAKEBD
printf '#!/bin/bash\ncase "$*" in *"rig list"*) echo %s ;; *"session list"*) echo "[]" ;; esac\nexit 0\n' "'{\"rigs\":[]}'" > "$ROOT/fakebin/gc"
chmod +x "$ROOT/fakebin/bd" "$ROOT/fakebin/gc"
# a cidade (.gc), os locks (TMPDIR) e o cache do bd recomeçam do zero a cada cenário, sem depender de onde o dispatcher guarda cada marca dentro deles
reset() { rm -rf "$CITY/.gc" "$TMPD" "$ROOT/cache"; mkdir -p "$CITY/.gc/logs" "$TMPD"; : > "$CITY/.gc/events.jsonl"; }
# sweep VAR=valor ... → UMA varredura do dispatcher real (round 0), teto de 120 s; rc em SWRC e o log só dela em $LOG
sweep() {
  : > "$LOG"
  local p n=0
  env PATH="$ROOT/fakebin:$PATH" TMPDIR="$TMPD" GC_CITY="$CITY" BD_CACHE_OFF=1 BD_CACHE_DIR="$ROOT/cache" DRAIN_WINDOW_OVERRIDE="OPEN" \
      GATE_MAX_REVIEWERS=6 GATE_REVIEWERS_PER_RUN=1 GATE_ADMIT_FIRST=0 GATE_PREADMIT_BUDGET_SECS=0 "$@" bash "$STAGED" >/dev/null 2>&1 &
  p=$!
  while kill -0 "$p" 2>/dev/null && [ "$n" -lt 240 ]; do sleep 0.5; n=$((n+1)); done
  if kill -0 "$p" 2>/dev/null; then kill "$p" 2>/dev/null; wait "$p" 2>/dev/null; SWRC=124; return 0; fi
  wait "$p"; SWRC=$?
}
admitted() { grep -c 'Found 1 queued marker(s)' "$LOG" 2>/dev/null || true; }
J2="GATE_ROLE=admit GATE_ADMIT_INSTANCE=2"; J1="GATE_ROLE=admit GATE_ADMIT_INSTANCE=1"; JU="GATE_ROLE=admit"

echo "== A: o job -2 só admite com a declaração fresca do job 1 =="
reset; sweep $J2
if [ "$SWRC" = 0 ] && [ "$(admitted)" = 0 ] && grep 'WARN' "$LOG" | grep -q 'GATE_ADMIT_INSTANCE=1'; then ok A1 "o -2 sobe sem o job 1 ter declarado: recusa com WARN e não chega à admissão"
else bad A1 "o -2 sobe sem o job 1 ter declarado: rc=$SWRC admitiu=$(admitted)x WARN com a instrução=$(grep 'WARN' "$LOG" | grep -c 'GATE_ADMIT_INSTANCE=1') (esperado: rc 0, 0 admissões, WARN)"; fi

reset; sweep $J1; sweep $J2; a2=$(admitted); rc2=$SWRC
chk A2 "o job 1 declarou agora: o -2 admite" "$([ "$rc2" = 0 ] && [ "$a2" = 1 ]; echo $?)" "rc=$rc2 admitiu=${a2}x (esperado: rc 0 e 1 admissão)"

reset; sweep $J1; sweep $JU; sweep $J2
chk A3 "o job 1 voltou sem a declaração: o -2 recusa" "$([ "$SWRC" = 0 ] && [ "$(admitted)" = 0 ] && grep 'WARN' "$LOG" | grep -q 'GATE_ADMIT_INSTANCE=1'; echo $?)" "rc=$SWRC admitiu=$(admitted)x (esperado: rc 0, 0 admissões, WARN)"

reset; sweep $J1; sleep 3; sweep $J2 GATE_ADMIT_DECLARED_TTL=1
chk A4 "a declaração do job 1 é mais velha que o TTL: o -2 recusa" "$([ "$SWRC" = 0 ] && [ "$(admitted)" = 0 ] && grep 'WARN' "$LOG" | grep -q 'GATE_ADMIT_INSTANCE=1'; echo $?)" "rc=$SWRC admitiu=$(admitted)x (esperado: rc 0, 0 admissões, WARN)"

# o modo único (o que roda hoje): admite e não deixa trinco (a pasta dos trincos pode existir vazia ou não existir; o listing não distingue)
reset; sweep $JU; left=$(listing "$CITY/.gc/runtime/gate-claim-latch")
chk A5 "modo único (job 1 sem declaração): admite e não deixa trinco" "$([ "$SWRC" = 0 ] && [ "$(admitted)" = 1 ] && [ -z "$left" ]; echo $?)" "rc=$SWRC admitiu=$(admitted)x trincos=[$left] (esperado: rc 0, 1 admissão, nenhum trinco)"
fi

# ── P. o trinco por marker: cada admissão é um processo bash próprio ────────────────────────────────────────────────────────────────────────────
if [ "$ONLY" != A ]; then
echo "== P: a soltura do trinco é do DONO =="
extract claim-latch-fns "$DISP" > "$ROOT/fns.sh"
if [ ! -s "$ROOT/fns.sh" ]; then bad P0 "o bloco claim-latch-fns não existe no dispatcher ($DISP)"; fi
n=0; L=""
fresh() { n=$((n+1)); L="$ROOT/p$n/latch"; mkdir -p "$ROOT/p$n"; }
# lp <trecho> → roda numa admissão NOVA (processo bash novo, com as funções do trinco); saída em OUT, rc em RC
lp() { OUT=$(GC_CITY=/x GATE_CLAIM_LATCH_DIR="$L" "${BASH:-bash}" -c ". '$ROOT/fns.sh'; $1" 2>&1); RC=$?; }
# waitgrep <arquivo> <regex>: espera o arquivo ter uma linha que case (no máximo ~20 s). vazio (ainda sem a linha) → continua esperando; falhou/tempo esgotado → rc 1, e o cenário o conta como vermelho, nunca como "apareceu"
waitgrep() { local i=0; while ! grep -q "$2" "$1" 2>/dev/null && [ "$i" -lt 200 ]; do sleep 0.1; i=$((i+1)); done; grep -q "$2" "$1" 2>/dev/null; }

# C1: o dono pega e solta o próprio trinco
fresh; lp 'gate_claim_latch_take ga-x; t=$?; gate_claim_latch_drop ga-x; echo "take=$t"'
chk C1 "pegar e soltar o próprio trinco apaga a pasta" "$([ "$RC" = 0 ] && has "$OUT" 'take=0' && [ ! -e "$L/ga-x" ]; echo $?)" "rc=$RC saída=[$OUT] trincos=[$(listing "$L")]"
# C3: trinco fresco de outra admissão (que terminou sem soltar)
fresh; lp 'gate_claim_latch_take ga-x'; lp 'gate_claim_latch_take ga-x'
chk C3 "trinco fresco de outra admissão: rc 1 (ocupado)" "$([ "$RC" = 1 ]; echo $?)" "rc=$RC (esperado 1)"
# C2: o dono morreu sem soltar e o trinco ficou velho: é retomado
fresh; lp 'gate_claim_latch_take ga-x'; touch -t 202001010000 "$L/ga-x"; lp 'gate_claim_latch_take ga-x'
chk C2 "trinco velho de um dono morto é retomado (rc 0)" "$([ "$RC" = 0 ] && [ -d "$L/ga-x" ]; echo $?)" "rc=$RC trincos=[$(listing "$L")] (esperado rc 0 e o trinco de pé)"

# P1: A pega o trinco e fica parado; ele envelhece; B o retoma; A acorda e solta; C tenta
fresh
( GC_CITY=/x GATE_CLAIM_LATCH_DIR="$L" "${BASH:-bash}" -c ". '$ROOT/fns.sh'; gate_claim_latch_take ga-x; echo \"took=\$?\" > '$ROOT/a.out'
    i=0; while [ ! -e '$ROOT/a.go' ] && [ \$i -lt 300 ]; do sleep 0.1; i=\$((i+1)); done
    gate_claim_latch_drop ga-x; echo dropped >> '$ROOT/a.out'" ) > /dev/null 2>&1 &
APID=$!
if waitgrep "$ROOT/a.out" '^took=0$'; then
  touch -t 202001010000 "$L/ga-x"                                   # A passou do TTL parada: a retomada é legítima
  lp 'gate_claim_latch_take ga-x'; brc=$RC                          # B retoma
  : > "$ROOT/a.go"                                                  # A acorda e solta (tarde)
  if waitgrep "$ROOT/a.out" '^dropped$'; then
    survived=$([ -d "$L/ga-x" ] && echo sim || echo não)
    lp 'gate_claim_latch_take ga-x'; crc=$RC                        # C tenta pegar o que B retomou
    chk P1a "a soltura tardia do dono antigo não remove o trinco de quem o retomou" "$([ "$brc" = 0 ] && [ "$survived" = sim ]; echo $?)" "B rc=$brc trinco de B depois da soltura de A=$survived (esperado: rc 0 e o trinco de pé)"
    chk P1b "uma terceira admissão não consegue pegar o trinco de B (rc 1)" "$([ "$crc" = 1 ]; echo $?)" "C rc=$crc (esperado 1; rc 0 = pegou o marker que B segura)"
  else bad P1a "o dono antigo não terminou a soltura em 20 s"; bad P1b "idem"; fi
else
  bad P1a "o dono antigo não chegou a pegar o trinco ($(cat "$ROOT/a.out" 2>/dev/null))"; bad P1b "idem"
fi
kill "$APID" 2>/dev/null; wait "$APID" 2>/dev/null
fi

echo "RESULTADO falhas=$fail de $((pass+fail)):$red"
[ "$fail" = 0 ]
