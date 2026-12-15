#!/usr/bin/env bash
# gate-kzulj9w5-split-repro.selftest.sh (ga-kzulj9w.5) — REPRODUZ o defeito: a finalização (Phase C) roda DENTRO da varredura de admissão.
#
# O defeito (medido 08/12 11:37-11:44, com ga-kzulj9w.3 já no ar): a varredura levou 431 s até admitir. A Phase C de UMA run FAIL custou ~3,5 min
# (forensics, classificação, nudge de autor, needs-fix, daemon-refresh), e tudo isso roda sob o MESMO lock e no MESMO processo que abre os
# revisores: enquanto uma run fecha, nenhuma é admitida. Na última hora: 6 admissões, 4 vereditos, 2-3 revisores vivos com teto 8 e fila 29.
#
# O que este teste prova (o dispatcher REAL como processo real, numa cidade de rascunho com bd/gc falsos; sem Dolt/gc/launchd vivos):
#   A. com GATE_ROLE=admit a varredura NÃO confere nenhuma das 4 runs em voo e chega a "Found 1 queued marker(s)" (admite sem finalizar);
#   B. com GATE_ROLE=finalize a varredura confere as 4 runs e NÃO chega à admissão; o lock que ela toma é o PRÓPRIO (o da admissão não é criado);
#   C. com o lock da admissão preso por um processo vivo, o finalizador roda do mesmo jeito (não cede);
#   D. com o lock do finalizador preso por um processo vivo, a admissão roda do mesmo jeito (não espera finalização).
# Exit 0 iff tudo vale. No HEAD anterior ao conserto FALHA em A, B e C (GATE_ROLE não existe: toda varredura finaliza E admite sob um lock só).
# Test seam: QG_KZULJ9W5_DISPATCHER aponta o teste para outro arquivo do dispatcher.
set -uo pipefail
# ga-9r7febl: o despachante ganhou esperas de verdade nas leituras que falham: a contagem global de sessões ilegível (GATE_VARIABLE_COUNT_WAIT_SECS, até 90 s por varredura) e a releitura do marker no claim
# (GATE_CLAIM_READ_RETRY_SLEEP, 2 x 8 s por claim cujo `bd show` falha; medido no gate-kzulj9w5-split). Numa cidade de rascunho, como a que este teste monta, não há cache da lista de sessões: o tmux responde, mas o shim do
# cache dá `unknown — no cache within the ceiling` a toda leitura da contagem (medido nas 8 suítes que levam esta linha), e a varredura dormiria os 90 s. A espera não é o objeto daqui: 0 = o fail-closed imediato de antes
# na contagem, e as releituras do claim continuam, sem o sono (quem testa a espera são gate-9r7febl-transient-reads*.selftest.sh).
export GATE_VARIABLE_COUNT_WAIT_SECS=0 GATE_CLAIM_READ_RETRY_SLEEP=0

SELF_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
DISPATCHER="${QG_KZULJ9W5_DISPATCHER:-$SELF_DIR/quality-gate-dispatcher.sh}"
REPO_ROOT="$(cd "$SELF_DIR/../../.." && pwd)"

PASS=0
FAIL=0
ok()  { echo "  ok $*"; PASS=$((PASS+1)); }
bad() { echo "  FAIL $*"; FAIL=$((FAIL+1)); }
eq()  { if [ "$2" = "$3" ]; then ok "$1 (=$2)"; else bad "$1: expected [$3], got [$2]"; fi; }

ROOT="$(mktemp -d "${TMPDIR:-/tmp}/gate-kzulj9w5.XXXXXX")"
HOLDER=""
trap '[ -n "$HOLDER" ] && kill "$HOLDER" 2>/dev/null; [ -n "${ROOT:-}" ] && rm -rf "$ROOT"' EXIT

CITY2="$ROOT/city2"; A2="$CITY2/packs/town-deltas/assets"
mkdir -p "$A2" "$CITY2/.gc/logs" "$ROOT/fakebin" "$ROOT/tmp5"
: > "$CITY2/.gc/events.jsonl"
ln -s "$REPO_ROOT/scripts" "$CITY2/scripts"
ln -s "$REPO_ROOT/agents" "$CITY2/agents"
for _f in "$SELF_DIR"/*; do
  _b="$(basename "$_f")"
  case "$_b" in quality-gate-dispatcher.sh) continue ;; esac
  if [ -f "$_f" ] && grep -q '^GC_CITY="/Users/athos/gt/.gascity-gastown-hq"' "$_f" 2>/dev/null; then
    sed "s|^GC_CITY=\"/Users/athos/gt/.gascity-gastown-hq\"|GC_CITY=\"$CITY2\"|" "$_f" > "$A2/$_b"
  else
    ln -s "$_f" "$A2/$_b"
  fi
done
STAGED="$A2/quality-gate-dispatcher.sh"
sed "s|^GC_CITY=.*|GC_CITY=\"$CITY2\"|" "$DISPATCHER" > "$STAGED"

# 4 runs em voo (cada uma termina em "could not resolve rig context": rig inexistente) e 1 marker na fila.
cat > "$ROOT/fakebin/bd" <<'FAKEBD'
#!/bin/bash
case "$*" in
  *gate-status:running*)
    for i in 1 2 3 4; do
      d="source_bead: b$i\nauthor: x\nrig: norig\nbranch: br$i\ntier: code\nrequired_reviewers: 1\nbranch_sha: abc\nmarker_id: m$i\nstarted_at: 2026-10-29T00:00:00Z\nverdict_timeout_minutes: 22"
      s="${s:+$s,}{\"id\":\"r$i\",\"title\":\"gate-run: br$i (b$i)\",\"description\":\"$d\"}"
    done
    echo "[$s]" ;;
  *gate-status:queued*)
    echo '[{"id":"m9","title":"gate-marker: br9 (b9)","labels":["type:quality-gate-marker","gate-status:queued"],"description":"source_bead: b9\nbranch: br9\nauthor: x\nrig: norig","created_at":"2026-10-29T00:00:00Z","priority":2,"metadata":{}}]' ;;
  *"--json"*) echo "[]" ;;
esac
exit 0
FAKEBD
cat > "$ROOT/fakebin/gc" <<'FAKEGC'
#!/bin/bash
case "$*" in
  *"rig list"*) echo '{"rigs":[]}' ;;
  *"session list"*) echo '[]' ;;
esac
exit 0
FAKEGC
chmod +x "$ROOT/fakebin/bd" "$ROOT/fakebin/gc"
LOG2="$CITY2/.gc/logs/quality-gate-dispatcher.log"
_cityslug="$(printf '%s' "$CITY2" | tr '/ ' '__')"
ADMIT_LOCK="$ROOT/tmp5/quality-gate-dispatcher${_cityslug}.lock.d"
FIN_LOCK="$ROOT/tmp5/quality-gate-finalizer${_cityslug}.lock.d"

# sweep [VAR=value ...] → UMA varredura do dispatcher real (round 0, sem marcas de rajada), com teto de 120 s.
sweep() {
  : > "$LOG2"
  local p n=0
  env PATH="$ROOT/fakebin:$PATH" TMPDIR="$ROOT/tmp5" GC_CITY="$CITY2" BD_CACHE_OFF=1 BD_CACHE_DIR="$ROOT/cache5" DRAIN_WINDOW_OVERRIDE="OPEN" \
      GATE_MAX_REVIEWERS=6 GATE_REVIEWERS_PER_RUN=1 GATE_ADMIT_FIRST=0 GATE_PREADMIT_BUDGET_SECS=0 "$@" \
      bash "$STAGED" >/dev/null 2>&1 &
  p=$!
  while kill -0 "$p" 2>/dev/null && [ "$n" -lt 240 ]; do sleep 0.5; n=$((n+1)); done
  if kill -0 "$p" 2>/dev/null; then kill "$p" 2>/dev/null; wait "$p" 2>/dev/null; return 124; fi
  wait "$p"
}
reached() { grep -o 'gate-run r[0-9] — could not resolve rig context' "$LOG2" | sed 's/gate-run \(r[0-9]\) .*/\1/' | sort | tr '\n' ' ' | sed 's/ $//'; }
saw()     { grep -c -- "$1" "$LOG2" 2>/dev/null || true; }
# hold LOCKDIR → um processo VIVO que "segura" o lock (heartbeat fresco com o pid dele): o que um holder de verdade deixa.
hold() { rm -rf "$1"; mkdir -p "$1"; sleep 300 & HOLDER=$!; printf '%s\n' "$HOLDER:held" > "$1/heartbeat"; }
release() { [ -n "$HOLDER" ] && kill "$HOLDER" 2>/dev/null; HOLDER=""; rm -rf "$1"; }

echo "── A. GATE_ROLE=admit: admite sem finalizar ──"
rm -rf "$ADMIT_LOCK" "$FIN_LOCK"
sweep GATE_ROLE=admit; _rc=$?
eq "A: a varredura termina normalmente" "$_rc" "0"
eq "A: NENHUMA das 4 runs em voo foi conferida (a finalização é de outro processo)" "$(reached)" ""
eq "A: chega a 'Found 1 queued marker(s)' (a admissão acontece)" "$(saw 'Found 1 queued marker(s)')" "1"

echo "── B. GATE_ROLE=finalize: finaliza sem admitir, com o lock próprio ──"
rm -rf "$ADMIT_LOCK" "$FIN_LOCK"
sweep GATE_ROLE=finalize; _rc=$?
eq "B: a varredura termina normalmente" "$_rc" "0"
eq "B: as 4 runs em voo são conferidas" "$(reached)" "r1 r2 r3 r4"
eq "B: NÃO chega à admissão (nenhuma linha 'Found N queued marker(s)')" "$(saw 'queued marker(s)')" "0"
eq "B: o lock da admissão nunca foi tomado (nem sobrou)" "$([ -d "$ADMIT_LOCK" ] && echo existe || echo ausente)" "ausente"
eq "B: o lock do finalizador foi solto no fim" "$([ -d "$FIN_LOCK" ] && echo existe || echo ausente)" "ausente"

echo "── C. o lock da admissão está preso por um processo vivo: o finalizador não cede ──"
hold "$ADMIT_LOCK"
sweep GATE_ROLE=finalize; _rc=$?
eq "C: a varredura termina normalmente" "$_rc" "0"
eq "C: as 4 runs em voo são conferidas mesmo com a admissão em curso" "$(reached)" "r1 r2 r3 r4"
eq "C: o lock da admissão continua do dono (heartbeat intocado)" "$(head -n1 "$ADMIT_LOCK/heartbeat" 2>/dev/null)" "$HOLDER:held"
release "$ADMIT_LOCK"

echo "── D. o lock do finalizador está preso por um processo vivo: a admissão não espera ──"
hold "$FIN_LOCK"
sweep GATE_ROLE=admit; _rc=$?
eq "D: a varredura termina normalmente" "$_rc" "0"
eq "D: chega a 'Found 1 queued marker(s)'" "$(saw 'Found 1 queued marker(s)')" "1"
eq "D: o lock do finalizador continua do dono (heartbeat intocado)" "$(head -n1 "$FIN_LOCK/heartbeat" 2>/dev/null)" "$HOLDER:held"
release "$FIN_LOCK"

echo
echo "gate-kzulj9w5-split-repro: PASS=$PASS FAIL=$FAIL"
[ "$FAIL" -eq 0 ]
