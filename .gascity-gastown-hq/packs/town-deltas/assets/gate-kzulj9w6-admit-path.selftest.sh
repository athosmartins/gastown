#!/usr/bin/env bash
# gate-kzulj9w6-admit-path.selftest.sh (ga-kzulj9w.6) — a admissão do gate não gasta tempo em série com o que a rodada joga fora.
#
# O defeito está em gate-kzulj9w6-admit-path-repro.selftest.sh (travado, commit próprio). Este arquivo prova o conserto inteiro:
#
#   P  peek do baseline do ACK (gate_peek_baseline_eager / gate_peek_fingerprint / gate_peek_baseline_fill + o trecho REAL da entrega, extraído)
#      P1 fila aceita a tarefa → zero `gc session peek`, antes e depois do fill (o laço de ACK não roda; ninguém lê o baseline)
#      P2 chave de desligamento do pulo do ACK (GATE_ACK_SKIP=0, ou o arquivo .gc/gate-ack-skip.off) → o baseline é tirado ANTES da entrega (peek
#         antes do nudge, no log de chamadas), como sempre foi
#      P3 nudge E submit recusados → o trecho deixa o baseline vazio e o fill o tira, DEPOIS da tentativa, e ele não é vazio
#      P4 rodada mista (um slot aceito, um recusado) → o fill cobre os DOIS slots, cada um com o peek da SUA sessão
#      P5 baseline que já existe não é sobrescrito; array não declarado é rc 0 sem peek (bash 3.2 sob set -u)
#      P6 fiação estática no dispatcher vivo: o fill roda depois de "All N reviewer sessions spawned" e antes do estado de re-convocação; o trecho da
#         entrega não chama `session peek` direto; o `eager` é decidido antes do `gate_deliver_review_task ... send`
#   Q  sonda de cota (gate_quota_state, o bloco REAL extraído)
#      Q1 estados: 0 → ok, 2 → limited, 1 → unknown, verificador ausente → unknown; o seam GATE_QUOTA_OVERRIDE não consulta o verificador
#      Q2 um verificador que ESTOURA o prazo → unknown e grava o carimbo; a leitura seguinte (dentro do prazo de espera) → unknown SEM chamar o verificador
#      Q3 carimbo velho (> espera) → pergunta de novo; ok / limited APAGAM o carimbo (um verificador que volta é ouvido)
#      Q4 carimbo no futuro, lixo, vazio ou ilegível → pergunta (o estado inerte é o de sempre, nunca "pular"); zero à esquerda ("0900", época preenchida com zeros) é DECIMAL (10#): a função não morre (ga-naxxqkv)
#      Q5 carimbo jovem + verificador que diria limited → unknown (o custo declarado da espera; nunca ok, nunca limited vindo do carimbo)
#      Q6 GATE_QUOTA_BACKOFF_SECS=0 → pergunta toda vez; valor torto (oops, -1) → vale o padrão (900), não "sem espera" nem "espera para sempre"; GATE_QUOTA_TIMEOUT_SECS com zero em qualquer
#         grafia (00, 000) ou com unidade (1m) → vale o padrão (15): o prazo que o timeout(1) recebe é medido com um timeout falso
#      Q7 falha RÁPIDA do verificador (exit 1) não grava carimbo: só o prazo estourado (124) conta
#      Q8 `fresh` (a Phase C pergunta ao verificador com o carimbo da admissão jovem, e a resposta ainda grava ou limpa o carimbo); sem `fresh` (admissão, freio do E5) ou com outro argumento o carimbo vale
#      Q9 fiação estática: o único `$(gate_quota_limited …)` do dispatcher é o da Phase C e pede `fresh`
#      Q10 número de 19+ dígitos (o carimbo depois dos zeros à esquerda, o GATE_QUOTA_BACKOFF_SECS, o relógio) não é número: o carimbo e o relógio valem «pergunta» (um relógio assim não grava carimbo), o knob
#          vale o padrão, e nada disso faz ruído no stderr; 18 dígitos ainda valem; os zeros à esquerda não contam no tamanho (ga-65sruds); o knob com zeros à esquerda e 19+ caracteres vale o número que escreve,
#          19 zeros = 0 = sem espera, e zeros + 19 dígitos significativos voltam ao padrão (ga-fuxjvbl)
#   M  mutantes: cada guarda tem um que precisa deixar algo vermelho
#   S  bash -n em bash 5 e no /bin/bash 3.2 do mini
# Exit 0 iff tudo vale. QG_KZULJ9W6_DISPATCHER=<arquivo> roda contra outro dispatcher (o HEAD anterior ao ga-kzulj9w.6 fica vermelho em P1, P3 e Q2; o anterior ao ga-naxxqkv, em Q4, Q6, Q8 e Q9; o anterior ao ga-65sruds, em Q10; o anterior ao ga-fuxjvbl, em Q10 também).
set -uo pipefail

SELF_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
DISPATCHER="${QG_KZULJ9W6_DISPATCHER:-$SELF_DIR/quality-gate-dispatcher.sh}"
B3=/bin/bash   # 3.2 no mini; em outra máquina pode ser 5 — a bateria roda nos dois mesmo assim
B5="$(command -v bash)"

PASS=0; FAIL=0
ok()  { echo "  ok $*"; PASS=$((PASS+1)); }
bad() { echo "  FAIL $*"; FAIL=$((FAIL+1)); }
eq()  { if [ "$2" = "$3" ]; then ok "$1 (=$2)"; else bad "$1: expected [$3], got [$2]"; fi; }

[ -r "$DISPATCHER" ] || { echo "FATAL: missing $DISPATCHER"; exit 2; }
command -v python3 >/dev/null 2>&1 || { echo "FATAL: python3 missing"; exit 2; }

ROOT="$(mktemp -d "${TMPDIR:-/tmp}/gate-kzulj9w6.XXXXXX")"
trap '[ -n "${ROOT:-}" ] && rm -rf "$ROOT"' EXIT
mkdir -p "$ROOT/bin" "$ROOT/mut"
GCLOG="$ROOT/gc.log"

# ── os textos REAIS do dispatcher ─────────────────────────────────────────────────────────────────────────────────────────────────────
fn_text() { awk -v n="$1" '$0 ~ "^"n"\\(\\) \\{" {p=1} p {print} p && /^}$/ {exit}' "$DISPATCHER"; }
blk() { sed -n "/# SELFTEST-EXTRACT $1: BEGIN/,/# SELFTEST-EXTRACT $1: END/p" "$DISPATCHER"; }
BLK_Q="$ROOT/blk-q.txt";  blk gate-quota-state        > "$BLK_Q"
BLK_PB="$ROOT/blk-pb.txt"; blk gate-peek-baseline     > "$BLK_PB"
BLK_ACK="$ROOT/blk-ack.txt"; blk gate-ack-loop-needed-fn > "$BLK_ACK"
REGION="$ROOT/region.txt"
sed -n "/# ga-noxbv: snapshot the session.s terminal BEFORE the task is delivered/,/# ga-ufskhy 07\/10: the verdict budget clock/p" "$DISPATCHER" > "$REGION"
FNS="$ROOT/fns.txt"; { fn_text gate_review_nudge_message; fn_text gate_nudge; fn_text gate_deliver_review_task; } > "$FNS"

echo "== gate-kzulj9w6-admit-path.selftest (ga-kzulj9w.6) =="
for f in "$BLK_Q" "$BLK_PB" "$BLK_ACK" "$REGION" "$FNS"; do
  [ -s "$f" ] || { bad "bloco ausente no dispatcher: $(basename "$f") — a fiação não está lá ($DISPATCHER)"; echo "RESULT: PASS=$PASS FAIL=$FAIL"; exit 1; }
done

# gc falso: loga "<verbo> <sessão>" na ordem das chamadas; o nudge/submit respondem por sessão (FAKE_REFUSE_NUDGE / FAKE_REFUSE_SUBMIT: lista de sessões)
cat > "$ROOT/bin/gc" <<'EOF'
#!/bin/bash
verb=""; sid=""
args=("$@")
for ((k=0; k<${#args[@]}; k++)); do
  case "${args[k]}" in peek|nudge|submit) verb="${args[k]}"; sid="${args[k+1]:-}" ;; esac
done
[ -z "$verb" ] || echo "$verb $sid" >> "$FAKE_GC_LOG"
case "$verb" in
  peek)   printf 'quiet\n' ;;
  nudge)  case " ${FAKE_REFUSE_NUDGE:-} " in *" $sid "*) exit 1 ;; esac ;;
  submit) case " ${FAKE_REFUSE_SUBMIT:-} " in *" $sid "*) exit 1 ;; esac ;;
esac
exit 0
EOF
chmod +x "$ROOT/bin/gc"
export FAKE_GC_LOG="$GCLOG"
QUIET_CKS="$(printf 'quiet\n' | cksum | awk '{print $1}')"

# ── P: o trecho real da entrega + os ajudantes ───────────────────────────────────────────────────────────────────────────────────────
# peek_unit <shell> <pb-block> <region> <scenario-snippet> [ENV=val ...] → a saída do cenário; o log de chamadas fica em $GCLOG
peek_unit() {
  local sh="$1" pb="$2" region="$3" snippet="$4"; shift 4
  local u="$ROOT/peek-unit.$$.sh"
  {
    echo 'set -euo pipefail'
    echo "export PATH=\"$ROOT/bin:\$PATH\" GC_CITY=\"$ROOT/city\""
    echo 'log() { :; }; warn() { :; }'
    echo 'GATE_NUDGE_TIMEOUT=""; GATE_E5_ACTIVE=0; GATE_E5_LIB_OK=0'
    echo 'REVIEW_TASKS=(); REVIEWER_PEEK_BASELINE=(); REVIEWER_ACKED=(); REVIEWER_TASK_EMBEDDED=(); REVIEWER_POINTER_OK=(); REVIEWER_NUDGE_SENT=(); REVIEWER_TEMPLATE=()'
    echo 'VERDICT_BEAD_IDS=(); SESSION_IDS=(); BRANCH=b; BRANCH_SHA=abc; REQUIRED_REVIEWERS=2; SESSION_JSON="{}"; _vb_assign_verified=1'
    cat "$FNS" "$BLK_ACK" "$pb"
    echo 'deliver_slot() {'
    echo '  i="$1"; SESSION_ID="S$1"; REVIEW_TASK="task$1"; VERDICT_BEAD_ID="vb$1"; _task_emb=1; _ptr_ok="${PTR_OK:-1}"'
    echo '  VERDICT_BEAD_IDS+=("vb$1"); SESSION_IDS+=("S$1")'
    cat "$region"
    echo '}'
    echo 'show() { local k s=""; for k in "${!REVIEWER_PEEK_BASELINE[@]}"; do s="$s [$k]=${REVIEWER_PEEK_BASELINE[$k]:-}"; done; echo "$1 sent=${REVIEWER_NUDGE_SENT[*]:-} base:$s"; }'
    echo "$snippet"
  } > "$u"
  : > "$GCLOG"; mkdir -p "$ROOT/city/.gc"; rm -f "$ROOT/city/.gc/gate-ack-skip.off"
  env "$@" "$sh" "$u" 2>&1
  local rc=$?; rm -f "$u"; return $rc
}
peeks()  { grep -c '^peek ' "$GCLOG" 2>/dev/null || true; }
calls()  { tr '\n' ',' < "$GCLOG" | sed 's/,$//'; }

for SH in "$B3" "$B5"; do
  [ "$SH" != "$B3" ] || [ -x "$B3" ] || continue
  TAG="$($SH -c 'echo bash${BASH_VERSINFO[0]}')"
  echo "── P. peek do baseline ($TAG) ──"

  OUT="$(peek_unit "$SH" "$BLK_PB" "$REGION" 'deliver_slot 1; show after-deliver; gate_peek_baseline_fill; show after-fill')"
  eq "P1 fila aceita: zero peek (entrega + fill)" "$(peeks)" "0"
  case "$OUT" in *"after-deliver sent=1 base: [0]="*"after-fill sent=1 base: [0]="*) ok "P1 ($TAG): aceito (sent=1), baseline vazio antes e depois do fill — o laço de ACK não roda e ninguém o lê" ;; *) bad "P1 ($TAG): saída inesperada: $OUT" ;; esac

  OUT="$(peek_unit "$SH" "$BLK_PB" "$REGION" 'deliver_slot 1; show after-deliver; gate_peek_baseline_fill; show after-fill' GATE_ACK_SKIP=0)"
  eq "P2 chave GATE_ACK_SKIP=0: um peek" "$(peeks)" "1"
  eq "P2 chave GATE_ACK_SKIP=0: o peek vem ANTES do nudge (baseline = antes da tarefa)" "$(calls)" "peek S1,nudge S1"
  case "$OUT" in *"after-deliver sent=1 base: [0]=$QUIET_CKS"*) ok "P2 ($TAG): baseline do 'antes' presente logo após a entrega" ;; *) bad "P2 ($TAG): sem baseline após a entrega: $OUT" ;; esac
  # a mesma chave pelo arquivo (o seu `touch` roda dentro da unidade, depois de peek_unit limpar o arquivo)
  OUT="$(peek_unit "$SH" "$BLK_PB" "$REGION" 'touch "$GC_CITY/.gc/gate-ack-skip.off"; deliver_slot 1; show after-deliver')"
  eq "P2 arquivo .gc/gate-ack-skip.off: peek antes do nudge" "$(calls)" "peek S1,nudge S1"
  rm -f "$ROOT/city/.gc/gate-ack-skip.off"

  OUT="$(peek_unit "$SH" "$BLK_PB" "$REGION" 'deliver_slot 1; show after-deliver; gate_peek_baseline_fill; show after-fill' PTR_OK=0 FAKE_REFUSE_NUDGE=S1 FAKE_REFUSE_SUBMIT=S1)"
  eq "P3 nudge e submit recusados: o peek vem DEPOIS da tentativa, uma vez" "$(calls)" "nudge S1,submit S1,peek S1"
  case "$OUT" in *"after-deliver sent=0 base: [0]="*"after-fill sent=0 base: [0]=$QUIET_CKS"*) ok "P3 ($TAG): entrega recusada → baseline vazio na entrega, preenchido (não vazio) pelo fill" ;; *) bad "P3 ($TAG): saída inesperada: $OUT" ;; esac

  # P3b (ga-j63lcqf): nudge recusado mas o canal durável PROVADO (PTR_OK=1, o padrão do harness) → o laço de ACK não roda, então o fill não tira peek: o baseline fica vazio e ninguém o lê
  OUT="$(peek_unit "$SH" "$BLK_PB" "$REGION" 'deliver_slot 1; show after-deliver; gate_peek_baseline_fill; show after-fill' FAKE_REFUSE_NUDGE=S1 FAKE_REFUSE_SUBMIT=S1)"
  eq "P3b nudge recusado + canal durável provado: nenhum peek (o laço que o lê não roda)" "$(calls)" "nudge S1,submit S1"
  case "$OUT" in *"after-deliver sent=0 base: [0]="*"after-fill sent=0 base: [0]="*) ok "P3b ($TAG): recusado (sent=0) mas provado → baseline segue vazio depois do fill" ;; *) bad "P3b ($TAG): saída inesperada: $OUT" ;; esac

  OUT="$(peek_unit "$SH" "$BLK_PB" "$REGION" 'deliver_slot 1; deliver_slot 2; gate_peek_baseline_fill; show after-fill' PTR_OK=0 FAKE_REFUSE_NUDGE=S2 FAKE_REFUSE_SUBMIT=S2)"
  eq "P4 rodada mista: o fill cobre os dois slots, cada um com o peek da sua sessão" "$(calls)" "nudge S1,nudge S2,submit S2,peek S1,peek S2"
  case "$OUT" in *"base: [0]=$QUIET_CKS [1]=$QUIET_CKS"*) ok "P4 ($TAG): nenhum slot fica com baseline vazio quando o laço pode rodar (um baseline vazio daria ACK imediato)" ;; *) bad "P4 ($TAG): baseline vazio sobrando: $OUT" ;; esac

  OUT="$(peek_unit "$SH" "$BLK_PB" "$REGION" 'deliver_slot 1; REVIEWER_PEEK_BASELINE[0]=preset; gate_peek_baseline_fill; show after-fill' PTR_OK=0 FAKE_REFUSE_NUDGE=S1 FAKE_REFUSE_SUBMIT=S1)"
  case "$OUT" in *"base: [0]=preset"*) ok "P5 ($TAG): baseline que já existe não é sobrescrito" ;; *) bad "P5 ($TAG): baseline existente foi trocado: $OUT" ;; esac
  eq "P5 ($TAG): ...e não custa peek" "$(grep -c '^peek ' "$GCLOG" || true)" "0"

  OUT="$(peek_unit "$SH" "$BLK_PB" "$REGION" 'unset VERDICT_BEAD_IDS; gate_peek_baseline_fill; echo "rc=$?"')"
  case "$OUT" in *"rc=0"*) ok "P5 ($TAG): array não declarado: rc 0 sob set -u" ;; *) bad "P5 ($TAG): array não declarado derrubou o fill: $OUT" ;; esac
  eq "P5 ($TAG): array não declarado: zero peek" "$(peeks)" "0"
done

echo "── P6. fiação estática no dispatcher vivo ──"
L_ALL="$(grep -n 'log "All \$REQUIRED_REVIEWERS reviewer sessions spawned' "$DISPATCHER" | head -1 | cut -d: -f1)"
L_FILL="$(grep -n '^gate_peek_baseline_fill || true$' "$DISPATCHER" | head -1 | cut -d: -f1)"
L_RECONV="$(grep -n 'ga-4u16h: per-slot re-convene state (index-aligned' "$DISPATCHER" | head -1 | cut -d: -f1)"
if [ -n "$L_ALL" ] && [ -n "$L_FILL" ] && [ -n "$L_RECONV" ] && [ "$L_ALL" -lt "$L_FILL" ] && [ "$L_FILL" -lt "$L_RECONV" ]; then ok "P6: o fill roda depois de 'All N reviewer sessions spawned' ($L_ALL) e antes do estado de re-convocação ($L_RECONV): linha $L_FILL, coluna 0"; else bad "P6: o fill não está entre o log dos revisores ($L_ALL) e a re-convocação ($L_RECONV): $L_FILL"; fi
if grep -q 'session peek' "$REGION"; then bad "P6: o trecho da entrega ainda chama 'session peek' direto"; else ok "P6: o trecho da entrega não chama 'session peek' (só o ajudante, e só quando o laço de ACK vai ler)"; fi
L_EAGER="$(grep -n 'if gate_peek_baseline_eager; then _peek_base=' "$DISPATCHER" | head -1 | cut -d: -f1)"
L_SEND="$(grep -n 'gate_deliver_review_task "\$((i-1))" "\$SESSION_ID" "\$REVIEW_TASK" "\$i" "\$VERDICT_BEAD_ID" send' "$DISPATCHER" | head -1 | cut -d: -f1)"
if [ -n "$L_EAGER" ] && [ -n "$L_SEND" ] && [ "$L_EAGER" -lt "$L_SEND" ]; then ok "P6: a decisão do baseline antecipado ($L_EAGER) vem antes da entrega ($L_SEND)"; else bad "P6: a decisão do eager ($L_EAGER) não precede a entrega ($L_SEND)"; fi
grep -q 'REVIEWER_PEEK_BASELINE+=("\$_peek_base")' "$DISPATCHER" && ok "P6: o slot continua com seu lugar em REVIEWER_PEEK_BASELINE (alinhado com os outros arrays)" || bad "P6: REVIEWER_PEEK_BASELINE+=(\"\$_peek_base\") sumiu — os índices desalinham"

# ── Q: sonda de cota ───────────────────────────────────────────────────────────────────────────────────────────────────────────────
CITYQ="$ROOT/cityq"; QC="$CITYQ/scripts/claude-quota-check.sh"; STAMP="$CITYQ/.gc/runtime/gate-quota-timeout-at"; QCALLS="$ROOT/qcalls"; QMODE="$ROOT/qmode"
mkdir -p "$CITYQ/scripts" "$CITYQ/.gc/runtime"
cat > "$QC" <<'EOF'
#!/bin/bash
echo x >> "$QC_CALLS"
case "$(cat "$QC_MODE")" in
  ok) exit 0 ;;
  limited) exit 2 ;;
  err) exit 1 ;;
  t124) exit 124 ;;
  hang) sleep 30; exit 0 ;;
esac
exit 1
EOF
chmod +x "$QC"
# timeout(1) falso (só nos cenários que o põem no PATH): anota o prazo que recebeu e entrega ao de verdade
TLOG2="$ROOT/tlog2"; mkdir -p "$ROOT/tbin"
printf '#!/bin/bash\necho "$1" >> "%s"\nexec "%s" "$@"\n' "$TLOG2" "$(command -v timeout)" > "$ROOT/tbin/timeout"; chmod +x "$ROOT/tbin/timeout"
qreset() { rm -f "$STAMP" "$STAMP".* "$QCALLS"; : > "$QCALLS"; : > "$TLOG2"; printf '%s' "${1:-ok}" > "$QMODE"; }
qcount() { wc -l < "$QCALLS" | tr -d ' '; }
targ() { head -n 1 "$TLOG2" 2>/dev/null; }
# q_unit <shell> <block> <snippet> [ENV=val ...]
q_unit() {
  local sh="$1" blk="$2" snippet="$3"; shift 3
  local u="$ROOT/q-unit.$$.sh"
  { echo 'set -uo pipefail'; echo "export GC_CITY=\"$CITYQ\" QC_CALLS=\"$QCALLS\" QC_MODE=\"$QMODE\""; cat "$blk"; echo "$snippet"; } > "$u"
  env "$@" "$sh" "$u" 2>&1
  local rc=$?; rm -f "$u"; return $rc
}
NOW="$(date +%s)"

for SH in "$B3" "$B5"; do
  TAG="$($SH -c 'echo bash${BASH_VERSINFO[0]}')"
  echo "── Q. sonda de cota ($TAG) ──"
  qreset ok;      eq "Q1 ($TAG) exit 0 → ok"       "$(q_unit "$SH" "$BLK_Q" 'gate_quota_state')" "ok"
  qreset limited; eq "Q1 ($TAG) exit 2 → limited"  "$(q_unit "$SH" "$BLK_Q" 'gate_quota_state')" "limited"
  qreset err;     eq "Q1 ($TAG) exit 1 → unknown"  "$(q_unit "$SH" "$BLK_Q" 'gate_quota_state')" "unknown"
  qreset ok; mv "$QC" "$QC.off"; eq "Q1 ($TAG) verificador ausente → unknown" "$(q_unit "$SH" "$BLK_Q" 'gate_quota_state')" "unknown"; mv "$QC.off" "$QC"
  qreset err; eq "Q1 ($TAG) seam GATE_QUOTA_OVERRIDE=2 → limited, sem consultar o verificador" "$(q_unit "$SH" "$BLK_Q" 'gate_quota_state' GATE_QUOTA_OVERRIDE=2)" "limited"
  eq "Q1 ($TAG) seam: zero chamadas ao verificador" "$(qcount)" "0"

  qreset hang
  OUT="$(q_unit "$SH" "$BLK_Q" 'a=$(gate_quota_state); b=$(gate_quota_state); echo "$a $b"' GATE_QUOTA_TIMEOUT_SECS=1)"
  eq "Q2 ($TAG) verificador que estoura o prazo: unknown nas duas leituras" "$OUT" "unknown unknown"
  eq "Q2 ($TAG) ...e o verificador foi chamado UMA vez (a 2ª leitura não o espera de novo)" "$(qcount)" "1"
  [ -s "$STAMP" ] && ok "Q2 ($TAG): o carimbo do estouro foi gravado" || bad "Q2 ($TAG): sem carimbo depois do estouro"
  case "$(cat "$STAMP" 2>/dev/null)" in ''|*[!0-9]*) bad "Q2 ($TAG): o carimbo não é um número: $(cat "$STAMP" 2>/dev/null)" ;; *) ok "Q2 ($TAG): o carimbo é um número (época)" ;; esac

  qreset t124
  OUT="$(q_unit "$SH" "$BLK_Q" 'a=$(gate_quota_state); b=$(gate_quota_state); echo "$a $b"')"
  eq "Q2 ($TAG) exit 124 do verificador conta como prazo estourado: unknown unknown" "$OUT" "unknown unknown"
  eq "Q2 ($TAG) exit 124: uma chamada só" "$(qcount)" "1"

  qreset ok; echo "$((NOW - 1000))" > "$STAMP"
  eq "Q3 ($TAG) carimbo velho (> 900 s): pergunta de novo e ouve ok" "$(q_unit "$SH" "$BLK_Q" 'gate_quota_state')" "ok"
  [ ! -e "$STAMP" ] && ok "Q3 ($TAG): ok apagou o carimbo (o verificador que volta é ouvido)" || bad "Q3 ($TAG): o carimbo sobrou depois de um ok"
  qreset limited; echo "$((NOW - 1000))" > "$STAMP"
  eq "Q3 ($TAG) carimbo velho + verificador limited → limited" "$(q_unit "$SH" "$BLK_Q" 'gate_quota_state')" "limited"
  [ ! -e "$STAMP" ] && ok "Q3 ($TAG): limited apagou o carimbo" || bad "Q3 ($TAG): o carimbo sobrou depois de um limited"

  qreset ok; echo "$((NOW + 5000))" > "$STAMP"
  eq "Q4 ($TAG) carimbo no FUTURO (relógio andou para trás): pergunta" "$(q_unit "$SH" "$BLK_Q" 'gate_quota_state')" "ok"
  qreset ok; echo "abc" > "$STAMP"
  eq "Q4 ($TAG) carimbo com lixo: pergunta" "$(q_unit "$SH" "$BLK_Q" 'gate_quota_state')" "ok"
  qreset ok; echo "0900" > "$STAMP"
  eq "Q4 ($TAG) carimbo 0900 (zero à esquerda com 9: octal inválido, a função morria): pergunta" "$(q_unit "$SH" "$BLK_Q" 'gate_quota_state')" "ok"
  qreset ok; echo "000$((NOW - 10))" > "$STAMP"
  eq "Q4 ($TAG) época jovem preenchida com zeros: lida como decimal, unknown" "$(q_unit "$SH" "$BLK_Q" 'gate_quota_state')" "unknown"
  eq "Q4 ($TAG) ...sem perguntar ao verificador" "$(qcount)" "0"
  qreset ok; : > "$STAMP"
  eq "Q4 ($TAG) carimbo vazio: pergunta" "$(q_unit "$SH" "$BLK_Q" 'gate_quota_state')" "ok"
  qreset ok; echo "$((NOW - 10))" > "$STAMP"; chmod 000 "$STAMP"
  if [ -r "$STAMP" ]; then echo "  (skip Q4 ilegível: este usuário lê arquivo sem permissão)"; else eq "Q4 ($TAG) carimbo ilegível: pergunta" "$(q_unit "$SH" "$BLK_Q" 'gate_quota_state')" "ok"; fi
  chmod 644 "$STAMP" 2>/dev/null || true

  qreset limited; echo "$((NOW - 10))" > "$STAMP"
  eq "Q5 ($TAG) carimbo jovem: unknown (nunca ok, nunca limited vindo do carimbo)" "$(q_unit "$SH" "$BLK_Q" 'gate_quota_state')" "unknown"
  eq "Q5 ($TAG) ...sem perguntar ao verificador" "$(qcount)" "0"

  qreset ok; echo "$((NOW - 10))" > "$STAMP"
  eq "Q6 ($TAG) GATE_QUOTA_BACKOFF_SECS=0: pergunta toda vez" "$(q_unit "$SH" "$BLK_Q" 'gate_quota_state' GATE_QUOTA_BACKOFF_SECS=0)" "ok"
  qreset ok; echo "$((NOW - 100))" > "$STAMP"
  eq "Q6 ($TAG) GATE_QUOTA_BACKOFF_SECS=oops: vale o padrão (900) → pula" "$(q_unit "$SH" "$BLK_Q" 'gate_quota_state' GATE_QUOTA_BACKOFF_SECS=oops)" "unknown"
  qreset ok; echo "$((NOW - 100))" > "$STAMP"
  eq "Q6 ($TAG) GATE_QUOTA_BACKOFF_SECS=-1: vale o padrão (900) → pula" "$(q_unit "$SH" "$BLK_Q" 'gate_quota_state' GATE_QUOTA_BACKOFF_SECS=-1)" "unknown"
  qreset ok
  eq "Q6 ($TAG) GATE_QUOTA_TIMEOUT_SECS=abc: vale o padrão (15) — o verificador roda e responde ok" "$(q_unit "$SH" "$BLK_Q" 'gate_quota_state' GATE_QUOTA_TIMEOUT_SECS=abc)" "ok"
  qreset ok
  eq "Q6 ($TAG) GATE_QUOTA_TIMEOUT_SECS=0: vale o padrão (15), não 'sem prazo'" "$(q_unit "$SH" "$BLK_Q" 'gate_quota_state' GATE_QUOTA_TIMEOUT_SECS=0)" "ok"
  for _v in 00 000 1m; do   # o verificador responde ok em qualquer dos casos: o que muda é o prazo que o timeout(1) recebeu ("00" = sem prazo para ele; "1m" = 60 s)
    qreset ok; q_unit "$SH" "$BLK_Q" 'gate_quota_state' PATH="$ROOT/tbin:$PATH" GATE_QUOTA_TIMEOUT_SECS=$_v >/dev/null
    eq "Q6 ($TAG) GATE_QUOTA_TIMEOUT_SECS=$_v: o timeout(1) recebe o padrão (15)" "$(targ)" "15"
  done

  qreset err
  q_unit "$SH" "$BLK_Q" 'gate_quota_state >/dev/null; gate_quota_state >/dev/null' >/dev/null
  eq "Q7 ($TAG) falha rápida (exit 1) duas vezes: o verificador é chamado 2 vezes" "$(qcount)" "2"
  [ ! -e "$STAMP" ] && ok "Q7 ($TAG): falha rápida não grava carimbo" || bad "Q7 ($TAG): exit 1 gravou carimbo (só o prazo estourado conta)"

  qreset limited; echo "$((NOW - 10))" > "$STAMP"
  eq "Q8 ($TAG) gate_quota_limited fresh, carimbo jovem + limited: pergunta e diz 1" "$(q_unit "$SH" "$BLK_Q" 'gate_quota_limited fresh')" "1"
  eq "Q8 ($TAG) ...uma pergunta" "$(qcount)" "1"
  [ ! -e "$STAMP" ] && ok "Q8 ($TAG): o limited apagou o carimbo (a admissão ouve a notícia)" || bad "Q8 ($TAG): o carimbo sobrou depois de um limited pedido com fresh"
  qreset t124; echo "$((NOW - 10))" > "$STAMP"; q_unit "$SH" "$BLK_Q" 'gate_quota_limited fresh' >/dev/null
  if [ "$(cat "$STAMP" 2>/dev/null || echo 0)" -gt "$((NOW - 10))" ] 2>/dev/null; then ok "Q8 ($TAG): o prazo estourado pedido com fresh renova o carimbo"; else bad "Q8 ($TAG): o carimbo não foi renovado pelo estouro pedido com fresh"; fi
  qreset limited; echo "$((NOW - 10))" > "$STAMP"
  eq "Q8 ($TAG) sem fresh (admissão, freio do E5): o carimbo vale, 0" "$(q_unit "$SH" "$BLK_Q" 'gate_quota_limited')" "0"
  eq "Q8 ($TAG) ...sem perguntar" "$(qcount)" "0"
  eq "Q8 ($TAG) outro argumento que não fresh é ignorado: o carimbo vale, 0" "$(q_unit "$SH" "$BLK_Q" 'gate_quota_limited quick')" "0"
  eq "Q8 ($TAG) ...sem perguntar" "$(qcount)" "0"

  # ga-65sruds: 19+ dígitos não é número (q_unit junta o stderr à saída: o ruído do `[` apareceria como diferença)
  qreset ok; echo 9223372036854775808 > "$STAMP"
  eq "Q10 ($TAG) carimbo de 19 dígitos que estouram int64: pergunta, sem ruído" "$(q_unit "$SH" "$BLK_Q" 'gate_quota_state')" "ok"
  qreset ok; printf '000000000000000000%s\n' "$((NOW - 10))" > "$STAMP"
  eq "Q10 ($TAG) carimbo de 28 caracteres (18 zeros + época jovem): os zeros à esquerda não contam, unknown" "$(q_unit "$SH" "$BLK_Q" 'gate_quota_state')" "unknown"
  eq "Q10 ($TAG) ...sem perguntar ao verificador" "$(qcount)" "0"
  qreset ok; echo "$((NOW - 10))" > "$STAMP"
  eq "Q10 ($TAG) GATE_QUOTA_BACKOFF_SECS com 19 dígitos que estouram int64: vale o padrão (900) → pula, sem ruído" "$(q_unit "$SH" "$BLK_Q" 'gate_quota_state' GATE_QUOTA_BACKOFF_SECS=9223372036854775808)" "unknown"
  # ga-fuxjvbl: o knob conta como o carimbo: os zeros à esquerda são grafia (19+ caracteres com zeros valem o número escrito; 19 zeros = 0 = sem espera)
  qreset ok; echo "$((NOW - 1000))" > "$STAMP"
  eq "Q10 ($TAG) GATE_QUOTA_BACKOFF_SECS=0000000000000001800 (19 caracteres, vale 1800): carimbo de 1000 s é jovem → pula" "$(q_unit "$SH" "$BLK_Q" 'gate_quota_state' GATE_QUOTA_BACKOFF_SECS=0000000000000001800)" "unknown"
  qreset ok; echo "$((NOW - 10))" > "$STAMP"
  eq "Q10 ($TAG) GATE_QUOTA_BACKOFF_SECS com 19 zeros (= 0, sem espera): pergunta, sem ruído" "$(q_unit "$SH" "$BLK_Q" 'gate_quota_state' GATE_QUOTA_BACKOFF_SECS=0000000000000000000)" "ok"
  qreset t124
  eq "Q10 ($TAG) relógio de 19 dígitos que estouram int64 + prazo estourado: unknown" "$(q_unit "$SH" "$BLK_Q" 'date() { printf "%s\n" 9223372036854775808; }; gate_quota_state')" "unknown"
  [ ! -e "$STAMP" ] && ok "Q10 ($TAG): um relógio assim não grava carimbo" || bad "Q10 ($TAG): o relógio ilegível gravou carimbo: $(cat "$STAMP")"
done

echo "── Q9. fiação estática da Phase C (ga-naxxqkv) ──"
eq "Q9: o dispatcher tem UM só \$(gate_quota_limited …) (o freio do E5 mora noutro arquivo)" "$(grep -c '\$(gate_quota_limited' "$DISPATCHER" || true)" "1"
if grep -q '^        PC_QLIM=\$(gate_quota_limited fresh)$' "$DISPATCHER"; then ok "Q9: a Phase C pergunta com fresh (o carimbo é da admissão)"; else bad "Q9: a Phase C não pede fresh: um limited real fica invisível a ela por até GATE_QUOTA_BACKOFF_SECS"; fi

# ── M: mutantes ────────────────────────────────────────────────────────────────────────────────────────────────────────────────────
echo "── M. mutantes (cada um precisa deixar algo vermelho) ──"
mutate() {   # mutate <src> <dst> <old> <new> → rc 0 iff <old> aparece EXATAMENTE uma vez (mutante vazio é bug do teste)
  OLD="$3" NEW="$4" SRC="$1" DST="$2" python3 -I - <<'PYEOF'
import os, sys
s = open(os.environ['SRC']).read(); o = os.environ['OLD']
if s.count(o) != 1:
    sys.stderr.write("mutant pattern found %d times: %r\n" % (s.count(o), o)); sys.exit(3)
open(os.environ['DST'], 'w').write(s.replace(o, os.environ['NEW']))
PYEOF
}
caught() { if [ "$2" != "0" ]; then ok "mutante pego: $1"; else bad "mutante SOBREVIVEU: $1"; fi; }

# cenários curtos que devolvem rc != 0 quando ALGUMA asserção do grupo falha (o mutante foi notado)
sc_peek() { # <pb> <region> → rc 0 só se P1, P2, P3, P4, P5 todos valem no 3.2
  local pb="$1" rg="$2" out
  out="$(peek_unit "$B3" "$pb" "$rg" 'deliver_slot 1; gate_peek_baseline_fill' )" || return 9
  [ "$(peeks)" = "0" ] || return 1
  out="$(peek_unit "$B3" "$pb" "$rg" 'deliver_slot 1; gate_peek_baseline_fill' GATE_ACK_SKIP=0)" || return 9
  [ "$(calls)" = "peek S1,nudge S1" ] || return 2
  out="$(peek_unit "$B3" "$pb" "$rg" 'deliver_slot 1; gate_peek_baseline_fill; show x' PTR_OK=0 FAKE_REFUSE_NUDGE=S1 FAKE_REFUSE_SUBMIT=S1)" || return 9
  [ "$(calls)" = "nudge S1,submit S1,peek S1" ] || return 3
  case "$out" in *"[0]=$QUIET_CKS"*) ;; *) return 3 ;; esac
  out="$(peek_unit "$B3" "$pb" "$rg" 'deliver_slot 1; deliver_slot 2; gate_peek_baseline_fill' PTR_OK=0 FAKE_REFUSE_NUDGE=S2 FAKE_REFUSE_SUBMIT=S2)" || return 9
  [ "$(calls)" = "nudge S1,nudge S2,submit S2,peek S1,peek S2" ] || return 4
  out="$(peek_unit "$B3" "$pb" "$rg" 'deliver_slot 1; REVIEWER_PEEK_BASELINE[0]=preset; gate_peek_baseline_fill; show x' PTR_OK=0 FAKE_REFUSE_NUDGE=S1 FAKE_REFUSE_SUBMIT=S1)" || return 9
  case "$out" in *"[0]=preset"*) ;; *) return 5 ;; esac
  # ga-j63lcqf: refused + durable channel proven (PTR_OK=1, the harness default) → no peek
  out="$(peek_unit "$B3" "$pb" "$rg" 'deliver_slot 1; gate_peek_baseline_fill' FAKE_REFUSE_NUDGE=S1 FAKE_REFUSE_SUBMIT=S1)" || return 9
  [ "$(calls)" = "nudge S1,submit S1" ] || return 6
  return 0
}
sc_peek "$BLK_PB" "$REGION" && ok "controle: os cenários P passam no texto real (a base dos mutantes)" || bad "controle: os cenários P falham no texto real (rc $?)"

mp() { # <name> <old> <new> [pb|region]
  local which="${4:-pb}"
  if [ "$which" = pb ]; then mutate "$BLK_PB" "$ROOT/mut/$1" "$2" "$3" || { bad "mutante $1 é vazio"; return 1; }; sc_peek "$ROOT/mut/$1" "$REGION"; else mutate "$REGION" "$ROOT/mut/$1" "$2" "$3" || { bad "mutante $1 é vazio"; return 1; }; sc_peek "$BLK_PB" "$ROOT/mut/$1"; fi
}
r=0; mp pm1 'if gate_peek_baseline_eager; then _peek_base=$(gate_peek_fingerprint "$SESSION_ID"); fi' '_peek_base=$(gate_peek_fingerprint "$SESSION_ID")' region || r=$?; caught "o trecho tira o peek sempre (o comportamento antigo: 35 s por admissão)" "$r"
r=0; mp pm2 '( VERDICT_BEAD_IDS=(x); REVIEWER_ACKED=(0); REVIEWER_NUDGE_SENT=(1); gate_ack_loop_needed )' 'return 1' || r=$?; caught "eager nunca (a chave de desligamento deixa de antecipar o baseline)" "$r"
r=0; mp pm3 '( VERDICT_BEAD_IDS=(x); REVIEWER_ACKED=(0); REVIEWER_NUDGE_SENT=(1); gate_ack_loop_needed )' 'return 0' || r=$?; caught "eager sempre (peek antes de toda entrega)" "$r"
r=0; mp pm4 '  gate_ack_loop_needed || return 0
' '  return 0
' || r=$?; caught "o fill nunca preenche (slot recusado fica com baseline vazio: ACK falso imediato)" "$r"
r=0; mp pm5 '  gate_ack_loop_needed || return 0
' '' || r=$?; caught "o fill ignora a decisão do laço (peek mesmo quando ninguém lê)" "$r"
r=0; mp pm6 '    [ -z "${REVIEWER_PEEK_BASELINE[$_pb]:-}" ] || continue
' '' || r=$?; caught "o fill sobrescreve baseline que já existe" "$r"
r=0; mp pm7 'for _pb in "${!VERDICT_BEAD_IDS[@]}"; do' 'for _pb in 0; do' || r=$?; caught "o fill cobre só o slot 0" "$r"
r=0; mp pm8 '"${SESSION_IDS[$_pb]:-}"' '"S1"' || r=$?; caught "o fill espia sempre a sessão 1" "$r"
# cota
sc_quota() { # <block> → rc 0 só se Q2, Q3, Q4 (futuro, lixo, 0900), Q5, Q6 (0, 00, 1m), Q7, Q8, o clear do limited e Q10 (19+ dígitos) valem no 3.2
  local b="$1" o
  qreset hang; o="$(q_unit "$B3" "$b" 'a=$(gate_quota_state); b=$(gate_quota_state); echo "$a $b"' GATE_QUOTA_TIMEOUT_SECS=1)"; [ "$o" = "unknown unknown" ] && [ "$(qcount)" = "1" ] && [ -s "$STAMP" ] || return 2
  qreset t124; o="$(q_unit "$B3" "$b" 'a=$(gate_quota_state); b=$(gate_quota_state); echo "$a $b"')"; [ "$o" = "unknown unknown" ] && [ "$(qcount)" = "1" ] || return 2
  qreset ok; echo "$((NOW - 1000))" > "$STAMP"; o="$(q_unit "$B3" "$b" 'gate_quota_state')"; [ "$o" = "ok" ] && [ ! -e "$STAMP" ] || return 3
  qreset limited; echo "$((NOW - 1000))" > "$STAMP"; o="$(q_unit "$B3" "$b" 'gate_quota_state')"; [ "$o" = "limited" ] && [ ! -e "$STAMP" ] || return 3
  qreset ok; echo "$((NOW + 5000))" > "$STAMP"; o="$(q_unit "$B3" "$b" 'gate_quota_state')"; [ "$o" = "ok" ] || return 4
  qreset ok; echo "abc" > "$STAMP"; o="$(q_unit "$B3" "$b" 'gate_quota_state')"; [ "$o" = "ok" ] || return 4
  qreset limited; echo "$((NOW - 10))" > "$STAMP"; o="$(q_unit "$B3" "$b" 'gate_quota_state')"; [ "$o" = "unknown" ] && [ "$(qcount)" = "0" ] || return 5
  qreset ok; echo "$((NOW - 10))" > "$STAMP"; o="$(q_unit "$B3" "$b" 'gate_quota_state' GATE_QUOTA_BACKOFF_SECS=0)"; [ "$o" = "ok" ] || return 6
  qreset ok; echo "$((NOW - 100))" > "$STAMP"; o="$(q_unit "$B3" "$b" 'gate_quota_state' GATE_QUOTA_BACKOFF_SECS=oops)"; [ "$o" = "unknown" ] || return 6
  qreset ok; o="$(q_unit "$B3" "$b" 'gate_quota_state' GATE_QUOTA_TIMEOUT_SECS=abc)"; [ "$o" = "ok" ] || return 6
  qreset err; q_unit "$B3" "$b" 'gate_quota_state >/dev/null; gate_quota_state >/dev/null' >/dev/null; [ "$(qcount)" = "2" ] && [ ! -e "$STAMP" ] || return 7
  # ga-naxxqkv: zero à esquerda é decimal; fresh pergunta e ainda grava / limpa; sem fresh (ou outro argumento) o carimbo vale; zero e unidade no prazo caem no padrão
  qreset ok; echo 0900 > "$STAMP"; o="$(q_unit "$B3" "$b" 'gate_quota_state')"; [ "$o" = "ok" ] || return 4
  qreset ok; echo "000$((NOW - 10))" > "$STAMP"; o="$(q_unit "$B3" "$b" 'gate_quota_state')"; [ "$o" = "unknown" ] && [ "$(qcount)" = "0" ] || return 4
  qreset limited; echo "$((NOW - 10))" > "$STAMP"; o="$(q_unit "$B3" "$b" 'gate_quota_limited fresh')"; [ "$o" = "1" ] && [ "$(qcount)" = "1" ] && [ ! -e "$STAMP" ] || return 8
  qreset ok; echo "$((NOW - 10))" > "$STAMP"; o="$(q_unit "$B3" "$b" 'gate_quota_limited fresh')"; [ "$o" = "0" ] && [ ! -e "$STAMP" ] || return 8
  qreset t124; echo "$((NOW - 10))" > "$STAMP"; q_unit "$B3" "$b" 'gate_quota_limited fresh' >/dev/null; [ "$(cat "$STAMP" 2>/dev/null || echo 0)" -gt "$((NOW - 10))" ] 2>/dev/null || return 8
  qreset limited; echo "$((NOW - 10))" > "$STAMP"; o="$(q_unit "$B3" "$b" 'gate_quota_limited')"; [ "$o" = "0" ] && [ "$(qcount)" = "0" ] || return 9
  qreset limited; echo "$((NOW - 10))" > "$STAMP"; o="$(q_unit "$B3" "$b" 'gate_quota_limited quick')"; [ "$o" = "0" ] && [ "$(qcount)" = "0" ] || return 9
  for _v in 00 000 1m; do qreset ok; q_unit "$B3" "$b" 'gate_quota_state' PATH="$ROOT/tbin:$PATH" GATE_QUOTA_TIMEOUT_SECS=$_v >/dev/null; [ "$(targ)" = "15" ] || return 6; done
  # ga-65sruds: 19+ dígitos não é número; q_unit junta o stderr à saída, então o ruído do `[` faria $o diferir
  qreset ok; echo 9223372036854775808 > "$STAMP"; o="$(q_unit "$B3" "$b" 'gate_quota_state')"; [ "$o" = "ok" ] || return 10
  qreset ok; : > "$STAMP"; o="$(q_unit "$B3" "$b" 'gate_quota_state')"; [ "$o" = "ok" ] || return 10
  qreset ok; printf '000000000000000000%s\n' "$((NOW - 10))" > "$STAMP"; o="$(q_unit "$B3" "$b" 'gate_quota_state')"; [ "$o" = "unknown" ] && [ "$(qcount)" = "0" ] || return 10
  qreset ok; echo 999999999999999989 > "$STAMP"; o="$(q_unit "$B3" "$b" 'date() { printf "%s\n" 999999999999999999; }; gate_quota_state')"; [ "$o" = "unknown" ] && [ "$(qcount)" = "0" ] || return 10
  qreset ok; echo "$((NOW - 10))" > "$STAMP"; o="$(q_unit "$B3" "$b" 'gate_quota_state' GATE_QUOTA_BACKOFF_SECS=9223372036854775808)"; [ "$o" = "unknown" ] && [ "$(qcount)" = "0" ] || return 11
  qreset ok; echo "$((NOW - 1000))" > "$STAMP"; o="$(q_unit "$B3" "$b" 'gate_quota_state' GATE_QUOTA_BACKOFF_SECS=1800)"; [ "$o" = "unknown" ] && [ "$(qcount)" = "0" ] || return 11
  qreset ok; echo "$((NOW - 10000))" > "$STAMP"; o="$(q_unit "$B3" "$b" 'gate_quota_state' GATE_QUOTA_BACKOFF_SECS=999999999999999999)"; [ "$o" = "unknown" ] && [ "$(qcount)" = "0" ] || return 11
  qreset t124; o="$(q_unit "$B3" "$b" 'date() { printf "%s\n" 9223372036854775808; }; gate_quota_state')"; [ "$o" = "unknown" ] && [ ! -e "$STAMP" ] || return 12
  qreset ok; echo "$((NOW - 10))" > "$STAMP"; o="$(q_unit "$B3" "$b" 'date() { printf "%s\n" 99999999999999999999; }; gate_quota_state')"; [ "$o" = "ok" ] || return 12
  # ga-fuxjvbl: os zeros à esquerda do knob são grafia: vale o número escrito, e só os dígitos significativos contam no teto
  qreset ok; echo "$((NOW - 1000))" > "$STAMP"; o="$(q_unit "$B3" "$b" 'gate_quota_state' GATE_QUOTA_BACKOFF_SECS=0000000000000001800)"; [ "$o" = "unknown" ] && [ "$(qcount)" = "0" ] || return 13
  qreset ok; echo "$((NOW - 100))" > "$STAMP"; o="$(q_unit "$B3" "$b" 'gate_quota_state' GATE_QUOTA_BACKOFF_SECS=0000000000000000030)"; [ "$o" = "ok" ] || return 13
  qreset ok; echo "$((NOW - 10))" > "$STAMP"; o="$(q_unit "$B3" "$b" 'gate_quota_state' GATE_QUOTA_BACKOFF_SECS=0000000000000000000)"; [ "$o" = "ok" ] || return 13
  qreset ok; echo "$((NOW - 10))" > "$STAMP"; o="$(q_unit "$B3" "$b" 'gate_quota_state' GATE_QUOTA_BACKOFF_SECS=00)"; [ "$o" = "ok" ] || return 13
  qreset ok; echo "$((NOW - 1000))" > "$STAMP"; o="$(q_unit "$B3" "$b" 'gate_quota_state' GATE_QUOTA_BACKOFF_SECS=0999999999999999999)"; [ "$o" = "unknown" ] && [ "$(qcount)" = "0" ] || return 13
  qreset ok; echo "$((NOW - 1000))" > "$STAMP"; o="$(q_unit "$B3" "$b" 'gate_quota_state' GATE_QUOTA_BACKOFF_SECS=0009999999999999999999)"; [ "$o" = "ok" ] || return 13
  return 0
}
qpat() { local n="$1" s=""; while [ "$n" -gt 0 ]; do s="$s?"; n=$((n-1)); done; printf '%s' "$s"; }   # n pontos de interrogação: o `case` casa «n ou mais caracteres»
sc_quota "$BLK_Q" && ok "controle: os cenários Q passam no texto real (a base dos mutantes)" || bad "controle: os cenários Q falham no texto real (rc $?)"
mq() { mutate "$BLK_Q" "$ROOT/mut/$1" "$2" "$3" || { bad "mutante $1 é vazio"; return 1; }; sc_quota "$ROOT/mut/$1"; }
r=0; mq qm1 '[ "$_then" -le "$_now" ] && [ $(( _now - 10#$_then )) -lt "$_qb" ]' '[ $(( _now - 10#$_then )) -lt "$_qb" ]' || r=$?; caught "carimbo no futuro vale (relógio que anda para trás desliga a sonda por horas)" "$r"
r=0; mq qm2 '    124)
' '    1240)
' || r=$?; caught "o prazo estourado não grava carimbo (a espera de 15 s volta a cada rodada)" "$r"
r=0; mq qm3 "    0) rm -f \"\$_qf\" 2>/dev/null || true; printf 'ok' ;;" "    0) printf 'ok' ;;" || r=$?; caught "ok não apaga o carimbo" "$r"
r=0; mq qm4 "    2) rm -f \"\$_qf\" 2>/dev/null || true; printf 'limited' ;;" "    2) printf 'limited' ;;" || r=$?; caught "limited não apaga o carimbo" "$r"
r=0; mq qm5 "then printf 'unknown'; return 0; fi ;;" "then printf 'ok'; return 0; fi ;;" || r=$?; caught "a espera responde ok (um não-sei vira 'não limitado')" "$r"
r=0; mq qm6 '    124)
' '    1|124)
' || r=$?; caught "falha rápida (exit 1) também grava carimbo" "$r"
r=0; mq qm8 "      ''|*[!0-9]*|$(qpat 19)*) ;;" "      ''|*[!0-9]*|$(qpat 19)*) printf 'unknown'; return 0 ;;" || r=$?; caught "carimbo com lixo pula a sonda" "$r"
r=0; mq qm9 "  case \"\$_qt\" in *[!0-9]*) _qt=15 ;; *[1-9]*) ;; *) _qt=15 ;; esac" ':' || r=$?; caught "valor torto em GATE_QUOTA_TIMEOUT_SECS passa direto ao timeout" "$r"
r=0; mq qm10 "    ''|*[!0-9]*) _qb=900 ;;" "    ''|*[!0-9]*) ;;" || r=$?; caught "valor torto em GATE_QUOTA_BACKOFF_SECS passa direto à conta" "$r"
# ga-naxxqkv
r=0; mq qm11 '$(( _now - 10#$_then ))' '$(( _now - _then ))' || r=$?; caught "o carimbo volta a ser lido com zero à esquerda como octal (0900 mata a função)" "$r"
r=0; mq qm12 'if [ "${1:-}" != fresh ] && [ -n "$_now" ] && [ -r "$_qf" ]; then' 'if [ -n "$_now" ] && [ -r "$_qf" ]; then' || r=$?; caught "fresh é ignorado (a Phase C volta a ler o carimbo da admissão)" "$r"
r=0; mq qm13 '[ "$(gate_quota_state "${1:-}")" = "limited" ]' '[ "$(gate_quota_state)" = "limited" ]' || r=$?; caught "gate_quota_limited não repassa o argumento" "$r"
r=0; mq qm14 '[ "$(gate_quota_state "${1:-}")" = "limited" ]' '[ "$(gate_quota_state fresh)" = "limited" ]' || r=$?; caught "gate_quota_limited sempre fresh (o freio do E5 paga 15 s a cada pergunta enquanto o verificador não responde)" "$r"
r=0; mq qm15 '*[1-9]*) ;; *) _qt=15 ;; esac' '*[1-9]*) ;; *) ;; esac' || r=$?; caught "00 / 000 chegam ao timeout(1) (zero em qualquer grafia = sem prazo)" "$r"
r=0; mq qm16 'case "$_qt" in *[!0-9]*) _qt=15 ;; *[1-9]*) ;;' 'case "$_qt" in *[1-9]*) ;;' || r=$?; caught "1m chega ao timeout(1) (60 s: texto com dígito não é número)" "$r"
r=0; mq qm17 '[ "${1:-}" != fresh ]' '[ -z "${1:-}" ]' || r=$?; caught "qualquer argumento vale como fresh" "$r"
r=0; mq qm18 'if [ -n "$_now" ] && mkdir -p "${_qf%/*}"' 'if [ "${1:-}" != fresh ] && [ -n "$_now" ] && mkdir -p "${_qf%/*}"' || r=$?; caught "o estouro pedido com fresh não renova o carimbo" "$r"
r=0; mq qm19 "    2) rm -f \"\$_qf\" 2>/dev/null || true; printf 'limited' ;;" "    2) [ \"\${1:-}\" = fresh ] || rm -f \"\$_qf\" 2>/dev/null || true; printf 'limited' ;;" || r=$?; caught "o limited pedido com fresh não limpa o carimbo" "$r"
# ga-65sruds: um mutante por decisão do teto de tamanho (19+ dígitos); «frouxo / apertado por um» são os vizinhos da fronteira de 18 dígitos
r=0; mq qm20 "      ''|*[!0-9]*|$(qpat 19)*) ;;" "      ''|*[!0-9]*) ;;" || r=$?; caught "carimbo de 19+ dígitos chega ao [ (ruído no stderr)" "$r"
r=0; mq qm21 "      ''|*[!0-9]*|$(qpat 19)*) ;;" "      ''|*[!0-9]*|$(qpat 20)*) ;;" || r=$?; caught "teto do carimbo frouxo por um: 19 dígitos que estouram int64 ainda passam" "$r"
r=0; mq qm22 "      ''|*[!0-9]*|$(qpat 19)*) ;;" "      ''|*[!0-9]*|$(qpat 18)*) ;;" || r=$?; caught "teto do carimbo apertado por um: época de 18 dígitos vira ilegível" "$r"
r=0; mq qm23 '_sig=${_then#"${_then%%[!0]*}"}' '_sig=$_then' || r=$?; caught "o teto conta os zeros à esquerda (carimbo decimal jovem e comprido vira ilegível)" "$r"
r=0; mq qm24 "      ''|*[!0-9]*|$(qpat 19)*) ;;" "      *[!0-9]*|$(qpat 19)*) ;;" || r=$?; caught "carimbo vazio chega ao [ (ruído)" "$r"
r=0; mq qm25 "      ''|*[!0-9]*|$(qpat 19)*) ;;" "      ''|$(qpat 19)*) ;;" || r=$?; caught "carimbo com lixo chega ao [ (ruído)" "$r"
r=0; mq qm26 "       case \"\$_qb\" in '') _qb=0 ;; $(qpat 19)*) _qb=900 ;; esac ;;" "       case \"\$_qb\" in '') _qb=0 ;; esac ;;" || r=$?; caught "GATE_QUOTA_BACKOFF_SECS de 19+ dígitos passa à conta (ruído, e deixa de valer o padrão)" "$r"
r=0; mq qm27 "       case \"\$_qb\" in '') _qb=0 ;; $(qpat 19)*) _qb=900 ;; esac ;;" "       case \"\$_qb\" in '') _qb=0 ;; $(qpat 20)*) _qb=900 ;; esac ;;" || r=$?; caught "teto do knob frouxo por um: 19 dígitos que estouram int64 ainda passam" "$r"
r=0; mq qm28 "       case \"\$_qb\" in '') _qb=0 ;; $(qpat 19)*) _qb=900 ;; esac ;;" "       case \"\$_qb\" in '') _qb=0 ;; $(qpat 18)*) _qb=900 ;; esac ;;" || r=$?; caught "teto do knob apertado por um: 18 dígitos viram o padrão" "$r"
r=0; mq qm32 "    *) _qb=\${_qb#\"\${_qb%%[!0]*}\"}" "    *) _qb=\$_qb" || r=$?; caught "knob sem tirar os zeros à esquerda: o 19-caracteres com zeros volta ao padrão (ga-fuxjvbl)" "$r"
r=0; mq qm33 "    ''|*[!0-9]*) _qb=900 ;;" "    ''|*[!0-9]*|$(qpat 19)*) _qb=900 ;;" || r=$?; caught "teto do knob olha a grafia: os zeros à esquerda contam no tamanho (o defeito do ga-fuxjvbl)" "$r"
r=0; mq qm34 "       case \"\$_qb\" in '') _qb=0 ;; $(qpat 19)*) _qb=900 ;; esac ;;" "       case \"\$_qb\" in $(qpat 19)*) _qb=900 ;; esac ;;" || r=$?; caught "knob só de zeros (depois de tirá-los, vazio) chega vazio ao [ (ruído)" "$r"
r=0; mq qm35 "       case \"\$_qb\" in '') _qb=0 ;; $(qpat 19)*) _qb=900 ;; esac ;;" "       case \"\$_qb\" in '') _qb=900 ;; $(qpat 19)*) _qb=900 ;; esac ;;" || r=$?; caught "knob só de zeros vale o padrão em vez de 0 (sem espera)" "$r"
r=0; mq qm29 "  case \"\$_now\" in ''|*[!0-9]*|$(qpat 19)*) _now=\"\" ;; esac" "  case \"\$_now\" in ''|*[!0-9]*) _now=\"\" ;; esac" || r=$?; caught "relógio de 19+ dígitos vale (grava carimbo ilegível e faz ruído)" "$r"
r=0; mq qm30 "  case \"\$_now\" in ''|*[!0-9]*|$(qpat 19)*) _now=\"\" ;; esac" "  case \"\$_now\" in ''|*[!0-9]*|$(qpat 20)*) _now=\"\" ;; esac" || r=$?; caught "teto do relógio frouxo por um: 19 dígitos que estouram int64 ainda valem" "$r"
r=0; mq qm31 "  case \"\$_now\" in ''|*[!0-9]*|$(qpat 19)*) _now=\"\" ;; esac" "  case \"\$_now\" in ''|*[!0-9]*|$(qpat 18)*) _now=\"\" ;; esac" || r=$?; caught "teto do relógio apertado por um: relógio de 18 dígitos vira ilegível" "$r"

# ── S: sintaxe ─────────────────────────────────────────────────────────────────────────────────────────────────────────────────────
echo "── S. sintaxe ──"
"$B5" -n "$DISPATCHER" && ok "bash -n (bash 5) no dispatcher" || bad "bash -n (bash 5) falhou"
"$B3" -n "$DISPATCHER" && ok "bash -n (/bin/bash) no dispatcher" || bad "bash -n (/bin/bash) falhou"

echo
echo "gate-kzulj9w6-admit-path: PASS=$PASS FAIL=$FAIL"
[ "$FAIL" -eq 0 ]
