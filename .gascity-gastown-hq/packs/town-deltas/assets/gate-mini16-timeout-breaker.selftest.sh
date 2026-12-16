#!/usr/bin/env bash
# gate-mini16-timeout-breaker.selftest.sh (ga-cglcrnw) — depois de 2 TIMEOUTs seguidos de revisores do mini 16, o degrau do 16 sai de cena
#
# Contents: fixtures · 1 o 16 serve antes de qualquer TIMEOUT · 2 um TIMEOUT só não basta · 3 o 2º TIMEOUT tira o 16 do degrau e o log diz por quê
#
# Reproduz o achado de 06/12: com .gc/gate-remote-mini16.on ligada e o 16 falhando, cada revisão queimava 48-67 min (TIMEOUT 24+24) e o 2º despacho
# saiu 2 min depois do 1º TIMEOUT, de novo para o 16: a escolha só olhava VAGA (list-running + freio do provider), nunca como os revisores dele terminaram.
# Roda o ramo REAL de TIMEOUT da Fase C (bloco phase-c-timeout-close-fn do dispatcher, com `bd` de mentira) e depois a ESCOLHA real (a lib), cada um
# num processo próprio, como no gate: a Fase C e a admissão são varreduras diferentes, então o que uma deixa para a outra passa por arquivo.
# Sem Dolt, sem launchd, sem rede. Sai 0 sse toda asserção vale.

set -uo pipefail

SELF_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
CITY_SRC="$(cd "$SELF_DIR/../../.." && pwd)"
LIB="$SELF_DIR/gate-remote-reviewers.lib.sh"
DISPATCHER="$SELF_DIR/quality-gate-dispatcher.sh"
GUARD="$SELF_DIR/quality-gate-guard.sh"
M16T=gate-reviewer-remote-mini16

PASS=0
FAIL=0
ok()  { echo "  ✓ $*"; PASS=$((PASS+1)); }
bad() { echo "  ✗ $*"; FAIL=$((FAIL+1)); }

T="$(mktemp -d)"
trap 'rm -rf "$T"' EXIT

echo "== gate-mini16-timeout-breaker.selftest (ga-cglcrnw) =="

# ── fixtures ───────────────────────────────────────────────────────────────────────────────────────────────────
extract_block() { sed -n "/# SELFTEST-EXTRACT $2: BEGIN/,/# SELFTEST-EXTRACT $2: END/p" "$1" | sed '1d;$d'; }
# vazio (bloco não achado) → o arquivo de blocos fica sem ele e a asserção "o ramo rodou" reprova; falhou/ilegível → idem
{ extract_block "$DISPATCHER" vb-status-action-fn; extract_block "$GUARD" close-gate-verdict-fns; extract_block "$DISPATCHER" phase-c-timeout-close-fn; } > "$T/blocks.sh"

# A cidade de mentira: só o 16 na config (a bandeira dele ligada, a do Hetzner NÃO), o agent.toml real do template, um provider que sempre diz «vaga e freio aberto».
C="$T/city"; mkdir -p "$C/.gc" "$C/scripts" "$C/agents/$M16T"
cp "$CITY_SRC/agents/$M16T/agent.toml" "$C/agents/$M16T/agent.toml"
cat > "$C/.gc/session-ssh.json" <<'JSON'
{"hosts":{"mini16":{"ssh":"athos@mini-16","cap":3,"remote_root":"/Users/athos/gt-remote/bundle","remote_home":"/Users/athos","real_sessions_released_by":"mayor test","worktree_rigs":{"gate-reviewer":"gascity"},"admission":{"brake_mem_free_pct":20,"disk_min_gb":15,"browser_procs":["x.js"]}}}}
JSON
cat > "$C/scripts/gc-session-ssh" <<'SH'
#!/bin/sh
[ "$1" = gate ] && echo '{"admission":true,"cap":3,"host":"mini16","ok":true,"reason":"host com folga","slot_cap":null}'
exit 0
SH
chmod +x "$C/scripts/gc-session-ssh"
# ga-is8j8xp.2: o pick lê a lista de sessões (as pendentes contam contra o teto) antes de dizer `room`; esta cidade não tem sessão pendente
printf '#!/bin/sh\necho '"'"'{"sessions":[]}'"'"'\n' > "$C/scripts/gc-session-list-cached.sh"
: > "$C/.gc/gate-remote-mini16.on"

# O processo da Fase C: `bd` de mentira (a bead de veredito está ABERTA e o revisor dela é a sessão dada), os blocos reais do dispatcher e do guard, a lib carregada como no dispatcher.
cat > "$T/timeout-run.sh" <<'SH'
set -euo pipefail
GC_CITY="$1"; source "$2"; VERDICT_BEAD_IDS=("$3"); SESSION="$4"; PC_TIMEOUT_MIN=24
bd() { case " $* " in *" show "*) printf '{"id":"%s","status":"open","assignee":"%s","metadata":{"gc.session_name":"%s"}}\n' "${VERDICT_BEAD_IDS[0]}" "$SESSION" "$SESSION" ;; *) echo "$*" >> "$BD_LOG" ;; esac; return 0; }
log() { :; }; warn() { :; }
source "$T_BLOCKS"
SH
run_timeout() { env BD_LOG="$T/bd.log" T_BLOCKS="$T/blocks.sh" bash "$T/timeout-run.sh" "$C" "$LIB" "$1" "$2" >> "$T/run.out" 2>&1; }
# A admissão: outro processo, a lib real, o mesmo `set -euo pipefail` do dispatcher. Imprime "<template>|<porquê>".
pick() { env GC_CITY="$C" bash -c 'set -euo pipefail; source "$0"; gate_remote_pick_template; printf "%s|%s" "$GATE_REMOTE_PICK_TEMPLATE" "$GATE_REMOTE_PICK_WHY"' "$LIB" 2>&1; }
timed_out() { grep -q "label add $1 verdict:TIMEOUT" "$T/bd.log" 2>/dev/null; }

echo "── 1. no TIMEOUT yet: the 16 has room and serves ──"
R="$(pick)"
case "$R" in "$M16T|"*) ok "the 16 is picked (control: the step works before any failure)" ;; *) bad "the 16 is not picked with room and the flag on — got [$R]" ;; esac

echo "── 2. ONE TIMEOUT of a 16 reviewer is not enough ──"
run_timeout vb-run1 "$M16T-adhoc-Aa11Bb22Cc"; RC=$?
if [ "$RC" -eq 0 ] && timed_out vb-run1; then ok "the real Phase C TIMEOUT branch ran: vb-run1 got verdict:TIMEOUT"; else bad "the TIMEOUT branch did not run for vb-run1 (rc=$RC): $(tail -n 3 "$T/run.out" | tr '\n' ' ')"; fi
R="$(pick)"
case "$R" in "$M16T|"*) ok "1 TIMEOUT: the 16 still serves (N is 2, not 1)" ;; *) bad "1 TIMEOUT already took the 16 out — got [$R]" ;; esac

echo "── 3. the 2nd TIMEOUT in a row takes the 16 out, and the log says why ──"
run_timeout vb-run2 "$M16T-adhoc-Dd33Ee44Ff"; RC=$?
if [ "$RC" -eq 0 ] && timed_out vb-run2; then ok "the real Phase C TIMEOUT branch ran: vb-run2 got verdict:TIMEOUT"; else bad "the TIMEOUT branch did not run for vb-run2 (rc=$RC): $(tail -n 3 "$T/run.out" | tr '\n' ' ')"; fi
R="$(pick)"
case "$R" in "$M16T|"*) bad "2 TIMEOUTs in a row: the 16 is out of the step — got [$R]" ;; *) ok "2 TIMEOUTs in a row: the 16 is out of the step (picked ${R%%|*})" ;; esac
case "$R" in *cooldown*) ok "the log line says cooldown" ;; *) bad "the log line does not say cooldown — got [$R]" ;; esac

echo "passed $PASS, failed $FAIL"
[ "$FAIL" -eq 0 ]
