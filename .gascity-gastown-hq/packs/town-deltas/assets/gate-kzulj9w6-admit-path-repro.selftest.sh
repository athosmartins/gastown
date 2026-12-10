#!/usr/bin/env bash
# gate-kzulj9w6-admit-path-repro.selftest.sh (ga-kzulj9w.6) — REPRODUZ o defeito: a admissão do gate gasta tempo em série com coisa que não decide nada.
#
# Medido no log vivo do dispatcher (10/12 12:00-16:41, 47 rodadas que admitiram; docs/research/ga-86aie91-ack-wait/segments.py): rodada mediana
# 233 s, média 273 s, ~12,7 admissões/h implícitas e ~10/h reais. Duas fatias dessa rodada são trabalho cujo resultado a rodada joga fora:
#   R1  `gc session peek` do baseline do ACK, ~35 s por admissão (medido: 34-35 s em 3 sessões vivas). O baseline só serve ao laço do Step 7b,
#       e esse laço NÃO roda quando a fila de nudges aceitou a tarefa (ga-86aie91: 1798 de 1800 admissões) — a rodada paga 35 s por um dado
#       que ninguém lê.
#   R2  a sonda de cota (`claude-quota-check.sh --quiet`, até 15 s por rodada). Medido em 09-10/12: 482 de 482 leituras do headroom saíram
#       `cota=ilegivel(fail-open)` — a sonda estoura o prazo SEMPRE (o scan dos transcritos leva ~140 s), então cada rodada espera 15 s para
#       obter "unknown", a mesma resposta que teria sem esperar.
#
# O que este teste prova (o texto REAL do dispatcher, extraído; bd/gc falsos):
#   R1  numa admissão em que a fila de nudges ACEITA a tarefa, o ramo de entrega NÃO chama `gc session peek` (zero chamadas).
#   R2  duas leituras seguidas de gate_quota_state com um verificador que nunca responde: a 2ª volta na hora (< 3 s) em vez de esperar o prazo
#       de novo, e as duas dizem "unknown" (o estado não muda, só o tempo).
# Exit 0 iff tudo vale. No HEAD anterior ao conserto FALHA em R1 (1 peek) e em R2 (a 2ª leitura leva ~15 s).
# Test seam: QG_KZULJ9W6_DISPATCHER aponta o teste para outro arquivo do dispatcher.
set -uo pipefail

SELF_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
DISPATCHER="${QG_KZULJ9W6_DISPATCHER:-$SELF_DIR/quality-gate-dispatcher.sh}"
HB=/bin/bash   # a casca para a qual o dispatcher é escrito (3.2 no mini)

PASS=0; FAIL=0
ok()  { echo "  ok $*"; PASS=$((PASS+1)); }
bad() { echo "  FAIL $*"; FAIL=$((FAIL+1)); }
eq()  { if [ "$2" = "$3" ]; then ok "$1 (=$2)"; else bad "$1: expected [$3], got [$2]"; fi; }

[ -r "$DISPATCHER" ] || { echo "FATAL: missing $DISPATCHER"; exit 2; }
command -v jq >/dev/null 2>&1 || { echo "FATAL: jq missing"; exit 2; }

ROOT="$(mktemp -d "${TMPDIR:-/tmp}/gate-kzulj9w6-repro.XXXXXX")"
trap '[ -n "${ROOT:-}" ] && rm -rf "$ROOT"' EXIT
mkdir -p "$ROOT/bin" "$ROOT/city/scripts" "$ROOT/city/.gc"

# função do dispatcher pelo NOME (do `nome() {` até o primeiro `}` sozinho na linha)
fn_text() { awk -v n="$1" '$0 ~ "^"n"\\(\\) \\{" {p=1} p {print} p && /^}$/ {exit}' "$DISPATCHER"; }

echo "== gate-kzulj9w6-admit-path-repro (ga-kzulj9w.6) =="

# ── R1 ─────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────
echo "── R1. a entrega que a fila aceita não paga o peek do baseline ──"
cat > "$ROOT/bin/gc" <<'EOF'
#!/bin/bash
echo "gc $*" >> "$FAKE_GC_LOG"
case "$*" in
  *"session peek"*) sleep 0.3; printf 'quiet\n' ;;
  *"session nudge"*|*"session submit"*) exit 0 ;;
esac
exit 0
EOF
chmod +x "$ROOT/bin/gc"
export FAKE_GC_LOG="$ROOT/gc.log"; : > "$FAKE_GC_LOG"

REGION="$ROOT/region.txt"
# do comentário do baseline até o relógio do orçamento de veredito: o trecho do loop do Step 7 que tira o baseline e entrega a tarefa
sed -n "/# ga-noxbv: snapshot the session.s terminal BEFORE the task is delivered/,/# ga-ufskhy 07\/10: the verdict budget clock/p" "$DISPATCHER" > "$REGION"
if [ ! -s "$REGION" ]; then
  bad "R1: não achei o trecho do baseline + entrega no dispatcher ($DISPATCHER) — a âncora mudou, o teste precisa seguir"
else
  UNIT="$ROOT/r1.sh"
  {
    echo 'set -euo pipefail'
    echo "export PATH=\"$ROOT/bin:\$PATH\" GC_CITY=\"$ROOT/city\""
    echo 'log() { :; }; warn() { echo "WARN $*" >> "$FAKE_GC_LOG"; }'
    echo 'GATE_NUDGE_TIMEOUT=""; GATE_E5_ACTIVE=0; GATE_E5_LIB_OK=0'
    echo 'REVIEW_TASKS=(); REVIEWER_PEEK_BASELINE=(); REVIEWER_ACKED=(); REVIEWER_TASK_EMBEDDED=(); REVIEWER_POINTER_OK=(); REVIEWER_NUDGE_SENT=(); REVIEWER_TEMPLATE=()'
    echo 'VERDICT_BEAD_IDS=(vb1); SESSION_IDS=(S1); i=1; SESSION_ID=S1; REVIEW_TASK="task"; VERDICT_BEAD_ID=vb1; BRANCH=b; BRANCH_SHA=abc; REQUIRED_REVIEWERS=1; SESSION_JSON="{}"'
    echo '_task_emb=1; _ptr_ok=1; _vb_assign_verified=1'
    fn_text gate_review_nudge_message; fn_text gate_nudge; fn_text gate_deliver_review_task
    # os ajudantes novos, quando o dispatcher os tem (o HEAD anterior não os tem: o trecho antigo não os chama)
    sed -n '/# SELFTEST-EXTRACT gate-peek-baseline: BEGIN/,/# SELFTEST-EXTRACT gate-peek-baseline: END/p' "$DISPATCHER"
    cat "$REGION"
    echo 'echo "NUDGE_SENT=${REVIEWER_NUDGE_SENT[0]:-unset}"'
  } > "$UNIT"
  # fn_text roda no shell do teste; o texto sai no arquivo, a execução é uma casca nova
  OUT="$("$HB" "$UNIT" 2>&1)" || bad "R1: a unidade abortou: $OUT"
  case "$OUT" in *"NUDGE_SENT=1"*) ok "R1: a fila aceitou a tarefa (REVIEWER_NUDGE_SENT=1)" ;; *) bad "R1: a entrega não foi aceita no cenário feliz: $OUT" ;; esac
  eq "R1: zero 'gc session peek' numa entrega aceita (o baseline só serve ao laço de ACK, que não roda aqui)" "$(grep -c 'session peek' "$FAKE_GC_LOG" || true)" "0"
fi

# ── R2 ─────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────
echo "── R2. a sonda de cota que nunca responde não é esperada de novo a cada rodada ──"
cat > "$ROOT/city/scripts/claude-quota-check.sh" <<'EOF'
#!/bin/bash
# nunca responde dentro do prazo: o scan real dos transcritos leva ~140 s
sleep 60
exit 0
EOF
chmod +x "$ROOT/city/scripts/claude-quota-check.sh"
QUNIT="$ROOT/r2.sh"
{
  echo 'set -uo pipefail'
  echo "export GC_CITY=\"$ROOT/city\" GATE_QUOTA_TIMEOUT_SECS=2"
  sed -n '/# SELFTEST-EXTRACT gate-quota-state: BEGIN/,/# SELFTEST-EXTRACT gate-quota-state: END/p' "$DISPATCHER"
  cat <<'EOF'
t0=$(date +%s); a=$(gate_quota_state); t1=$(date +%s); b=$(gate_quota_state); t2=$(date +%s)
echo "first=$a second=$b first_secs=$((t1 - t0)) second_secs=$((t2 - t1))"
EOF
} > "$QUNIT"
QOUT="$("$HB" "$QUNIT" 2>&1)"
echo "  (leituras: $QOUT)"
case "$QOUT" in *"first=unknown second=unknown"*) ok "R2: as duas leituras dizem 'unknown' (verificador que não respondeu = não sei, nunca 'ok')" ;; *) bad "R2: as leituras não foram unknown/unknown: $QOUT" ;; esac
_s2="$(printf '%s' "$QOUT" | sed -n 's/.*second_secs=\([0-9]*\).*/\1/p')"
if [ -n "$_s2" ] && [ "$_s2" -lt 3 ] 2>/dev/null; then ok "R2: a 2ª leitura voltou em ${_s2}s (< 3 s): o prazo do verificador não é pago de novo"; else bad "R2: a 2ª leitura levou ${_s2:-?}s — o prazo do verificador foi pago DE NOVO (uma rodada de admissão espera isso a cada vez)"; fi

echo
echo "gate-kzulj9w6-admit-path-repro: PASS=$PASS FAIL=$FAIL"
[ "$FAIL" -eq 0 ]
