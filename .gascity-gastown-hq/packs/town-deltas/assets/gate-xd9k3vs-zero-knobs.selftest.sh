#!/usr/bin/env bash
# gate-xd9k3vs-zero-knobs.selftest.sh — ga-xd9k3vs: um knob de segundos/idade que a doc diz «só inteiro >= 1, senão o padrão» não pode aceitar 00 / 000
#
# Contents: O BUG · O CONTRATO · Como roda · 0 compile-guard · 1 GATE_SESSION_LIST_TIMEOUT_SECS · 2 GATE_REMOTE_PENDING_MAX_AGE_SECS · 3 GATE_REMOTE_PENDING_CARRY_SECS · 4 irmãos da mesma classe · 5 o read direto do dispatcher
#
# O BUG (achado RARO do gate em ga-is8j8xp.2, run ga-83tijsst). `_gate_remote_pending_count` (gate-remote-reviewers.lib.sh) valida os três knobs com
# `case "$v" in ''|*[!0-9]*|0) v=<padrão> ;; esac`: só o 0 LITERAL volta ao padrão, então `00` e `000` passam. Medido com uma sonda: GATE_SESSION_LIST_TIMEOUT_SECS=00 vira
# `timeout -k 5 00` (= sem limite: um shim pendurado segura o pick até alguém matá-lo de fora) e GATE_REMOTE_PENDING_MAX_AGE_SECS=00 chega ao shim como 00, o que DESLIGA o modo watcher
# dele (leitura viva do Dolt). Gatilho: um operador digitando 00 no ambiente do dispatcher; nenhum plist põe esses knobs hoje.
#
# A CLASSE (o revisor citou UM ponto; a mesma linha existe em outros): o idioma `''|*[!0-9]*|0)` também guarda GATE_REMOTE_PENDING_CARRY_SECS (duas vezes: a leitura da carga e a poda
# de `gate_remote_note_spawn`), GATE_REMOTE_CLAUDE_SECS (`timeout -k 5 00` no login do Claude do nó) e GATE_REMOTE_PROBE_SECS (`timeout -k 5 00` no `list-running`), e o read direto do dispatcher
# (rollback GATE_VARIABLE_COUNT_VIA_TMUX=0) passa GATE_SESSION_LIST_TIMEOUT_SECS CRU para o `timeout`.
#
# O CONTRATO. O valor vale como NÚMERO DECIMAL, qualquer que seja a grafia (007 = 7; o bash leria 08 como octal dentro de $(( )), por isso nada aqui usa aritmética sem 10#):
#   · inteiro >= 1 → vale como veio (em decimal); vazio, texto, 0, 00, 000 → o padrão (30 s, 300 s, 420 s, 40 s, 30 s); nunca «sem limite» e nunca o modo desligado do shim.
#
# Como roda: as funções da lib são chamadas direto, com um `timeout` de MENTIRA que só registra o que recebeu (o prazo e o GC_SESSION_CACHE_MAX_AGE) e responde {"sessions":[]};
# o do dispatcher é extraído VERBATIM (`gc_json_or_unknown`, `_gate_variable_session_count`) e roda com um `timeout` e um `gc` que são funções de shell. Sem Dolt, sem rede, sem tmux.
# Sai 0 sse toda asserção vale. Cenários marcados RED reprovam na base. Bash 3.2.

set -uo pipefail

SELF_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
LIB="${GATE_REMOTE_LIB_UNDER_TEST:-$SELF_DIR/gate-remote-reviewers.lib.sh}"
GATE="${GATE_DISPATCHER_PATH:-$SELF_DIR/quality-gate-dispatcher.sh}"

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

# O relatório longo some do rabo da saída, e quem lê só o rabo (o `repro-lock.py` guarda as últimas 12 linhas, 200 colunas cada) precisa ver POR QUE falhou:
# cada falha entra também num resumo curto, e o resumo das 5 primeiras é impresso por último.
PASS=0
FAIL=0
RECAP="$TMP/recap.txt"; : > "$RECAP"
recap() { if [ "$(wc -l < "$RECAP" | tr -d ' ')" -lt 5 ]; then printf '%s\n' "$1" >> "$RECAP"; fi; return 0; }
ok()   { echo "  ✓ $*"; PASS=$((PASS+1)); }
fail() { echo "  ✗ $1"; FAIL=$((FAIL+1)); recap "${2:-${1:0:130}}"; }
eq()   { if [ "$2" = "$3" ]; then ok "$1 (=$2)"; else fail "$1: expected [$3], got [$2]" "${1:0:60} => expected [$3], got [$2]"; fi; }

# num <texto> — o valor como decimal, ou "?" se não for só dígitos (a grafia 00030 e 30 são o mesmo valor; o contrato é o número)
num() { case "${1:-}" in ''|*[!0-9]*) printf '?' ;; *) printf '%s' "$((10#$1))" ;; esac; }

echo "── 0. compile-guard ──"
for _f in "$LIB" "$GATE"; do
  [ -r "$_f" ] || { echo "FATAL: $_f not found" >&2; exit 2; }
  if bash -n "$_f" 2>/dev/null; then ok "$(basename "$_f"): bash -n clean"; else fail "$(basename "$_f"): bash -n FAILED"; fi
done
if /bin/bash -n "$LIB" 2>/dev/null; then ok "$(basename "$LIB"): system bash (3.2) -n clean"; else fail "$(basename "$LIB"): system bash (3.2) -n FAILED"; fi
command -v jq >/dev/null 2>&1 || { echo "FATAL: jq not on PATH" >&2; exit 2; }

# ── fixtures ───────────────────────────────────────────────────────────────────────────────────────────────────
# O `timeout` de mentira: registra o prazo ($3, depois de «-k 5»), o resto da linha e o MAX_AGE que o shim receberia, e responde uma lista de sessões vazia.
FAKEBIN="$TMP/bin"; mkdir -p "$FAKEBIN"
TLOG="$TMP/timeout.log"
cat > "$FAKEBIN/timeout" <<'SH'
#!/bin/sh
{ printf 'SECS=%s ARGS=' "$3"; shift 3; printf '%s ' "$@"; printf '\n'; } >> "${FAKE_TIMEOUT_LOG:-/dev/null}"
for a in "$@"; do case "$a" in GC_SESSION_CACHE_MAX_AGE=*) echo "MAXAGE=${a#*=}" >> "${FAKE_TIMEOUT_LOG:-/dev/null}" ;; esac; done
printf '{"sessions":[]}'
SH
chmod +x "$FAKEBIN/timeout"
SHIM="$TMP/shim.sh"; : > "$SHIM"        # só precisa ser LEGÍVEL: quem responde é o `timeout` de mentira
TPL=gate-reviewer-remote-mbp
NOW="$(date +%s)"

# libcall <KEY=VAL ...> -- <corpo> — roda <corpo> com a lib carregada, sob o ambiente dado; o `timeout` de mentira vai à frente do PATH
libcall() {
  local body="" ; local -a envs=()
  while [ $# -gt 0 ] && [ "$1" != "--" ]; do envs+=("$1"); shift; done
  [ "${1:-}" = "--" ] && shift; body="$1"
  : > "$TLOG"
  env PATH="$FAKEBIN:$PATH" FAKE_TIMEOUT_LOG="$TLOG" GATE_SESSION_LIST_SHIM="$SHIM" GC_CITY="$TMP/city" ${envs[@]+"${envs[@]}"} \
    bash -c 'set -uo pipefail; source "$0"; '"$body" "$LIB" 2>&1
}
secs_logged()   { sed -n 's/^SECS=\([^ ]*\) .*/\1/p' "$TLOG" | head -n 1; }
maxage_logged() { sed -n 's/^MAXAGE=//p' "$TLOG" | head -n 1; }
pend() { libcall "$@" -- '_gate_remote_pending_count '"$TPL"' "" "$(command -v timeout)"'; }

echo "── 1. GATE_SESSION_LIST_TIMEOUT_SECS: só inteiro >= 1; 0 em qualquer grafia volta a 30 s (RED na base para 00, 000, 0030) ──"
for _v in 00 000 0 abc ""; do
  pend GATE_SESSION_LIST_TIMEOUT_SECS="$_v" >/dev/null
  eq "GATE_SESSION_LIST_TIMEOUT_SECS=[$_v] → the shim read is bounded by the 30 s default" "$(num "$(secs_logged)")" "30"
done
pend GATE_SESSION_LIST_TIMEOUT_SECS=7 >/dev/null;    eq "(control) GATE_SESSION_LIST_TIMEOUT_SECS=7 → 7 s" "$(num "$(secs_logged)")" "7"
pend GATE_SESSION_LIST_TIMEOUT_SECS=007 >/dev/null;  eq "GATE_SESSION_LIST_TIMEOUT_SECS=007 → 7 s (decimal, not octal, not default)" "$(num "$(secs_logged)")" "7"
pend GATE_SESSION_LIST_TIMEOUT_SECS=0030 >/dev/null; eq "GATE_SESSION_LIST_TIMEOUT_SECS=0030 → 30 s" "$(num "$(secs_logged)")" "30"
pend >/dev/null;                                     eq "(control) unset → 30 s" "$(num "$(secs_logged)")" "30"

echo "── 2. GATE_REMOTE_PENDING_MAX_AGE_SECS: 00 não pode chegar ao shim (desligaria o modo watcher dele) (RED na base para 00, 000) ──"
for _v in 00 000 0 abc ""; do
  pend GATE_REMOTE_PENDING_MAX_AGE_SECS="$_v" >/dev/null
  eq "GATE_REMOTE_PENDING_MAX_AGE_SECS=[$_v] → the shim gets the 300 s default (watcher mode stays ON)" "$(num "$(maxage_logged)")" "300"
done
pend GATE_REMOTE_PENDING_MAX_AGE_SECS=120 >/dev/null;  eq "(control) GATE_REMOTE_PENDING_MAX_AGE_SECS=120 → 120" "$(num "$(maxage_logged)")" "120"
pend GATE_REMOTE_PENDING_MAX_AGE_SECS=0120 >/dev/null; eq "GATE_REMOTE_PENDING_MAX_AGE_SECS=0120 → 120" "$(num "$(maxage_logged)")" "120"
pend >/dev/null;                                       eq "(control) unset → 300" "$(num "$(maxage_logged)")" "300"

echo "── 3. GATE_REMOTE_PENDING_CARRY_SECS: a janela da carga do sweep; 00 volta a 420 s, não a «janela de 0 s» (RED na base para 00, 000) ──"
# uma spawn de 100 s atrás, fora do `list-running` e fora do cache (que a lista de mentira diz vazio): é UMA pendente enquanto a janela for >= 100 s
E100="$((NOW - 100)):$TPL:${TPL}-adhoc-aaaaaaaaaa"
for _v in 00 000 0 abc; do
  eq "CARRY_SECS=[$_v]: a 100 s old spawn is inside the 420 s default window → counted (1 pending)" "$(pend GATE_REMOTE_SWEEP_SPAWNS="$E100" GATE_REMOTE_PENDING_CARRY_SECS="$_v")" "1"
done
eq "(control) CARRY_SECS=060: the same spawn (100 s) is OUTSIDE a 60 s window → 0 pending" "$(pend GATE_REMOTE_SWEEP_SPAWNS="$E100" GATE_REMOTE_PENDING_CARRY_SECS=060)" "0"
eq "(control) CARRY_SECS=200: inside → 1" "$(pend GATE_REMOTE_SWEEP_SPAWNS="$E100" GATE_REMOTE_PENDING_CARRY_SECS=200)" "1"
# o mesmo knob na poda de gate_remote_note_spawn: com 00 a entrada de 100 s era podada como «vencida» (janela 0) e a carga do sweep perdia a spawn anterior
note() { libcall GATE_REMOTE_SWEEP_SPAWNS="$E100" "$@" -- 'gate_remote_note_spawn '"$TPL"' "{\"session_name\":\"'"${TPL}"'-adhoc-bbbbbbbbbb\"}" >/dev/null 2>&1; printf "%s" "${GATE_REMOTE_SWEEP_SPAWNS:-}"'; }
for _v in 00 000 0; do
  R="$(note GATE_REMOTE_PENDING_CARRY_SECS="$_v")"
  case "$R" in *adhoc-aaaaaaaaaa*adhoc-bbbbbbbbbb*) ok "note_spawn with CARRY_SECS=[$_v] keeps the 100 s old entry (420 s default window) and adds the new one" ;; *) fail "note_spawn with CARRY_SECS=[$_v] dropped the 100 s old entry: [$R]" "note_spawn CARRY_SECS=[$_v] pruned a 100 s entry: [${R:0:60}]" ;; esac
done
R="$(note GATE_REMOTE_PENDING_CARRY_SECS=060)"
case "$R" in *adhoc-aaaaaaaaaa*) fail "(control) note_spawn with CARRY_SECS=060 kept a 100 s old entry: [$R]" ;; *adhoc-bbbbbbbbbb*) ok "(control) note_spawn with CARRY_SECS=060 prunes the 100 s entry and keeps the new one" ;; *) fail "(control) note_spawn with CARRY_SECS=060 lost the NEW entry: [$R]" ;; esac

echo "── 4. irmãos da mesma classe: GATE_REMOTE_CLAUDE_SECS e GATE_REMOTE_PROBE_SECS (RED na base para 00, 000) ──"
# o login do Claude do nó: `timeout -k 5 <secs> python3 -I <bin> gate`. O bin só precisa ser legível; o `timeout` de mentira responde 0 e não imprime nada.
printf 'print("ok")\n' > "$TMP/hc.py"
for _v in 00 000 0; do
  libcall GATE_REMOTE_CLAUDE_SECS="$_v" GATE_REMOTE_CLAUDE_BIN="$TMP/hc.py" -- '_gate_remote_claude_state >/dev/null' >/dev/null
  eq "GATE_REMOTE_CLAUDE_SECS=[$_v] → the Claude gate is bounded by the 40 s default" "$(num "$(secs_logged)")" "40"
done
libcall GATE_REMOTE_CLAUDE_SECS=15 GATE_REMOTE_CLAUDE_BIN="$TMP/hc.py" -- '_gate_remote_claude_state >/dev/null' >/dev/null
eq "(control) GATE_REMOTE_CLAUDE_SECS=15 → 15 s" "$(num "$(secs_logged)")" "15"
# a sonda do nó (`list-running`): a config do host e o teto do template vêm de funções que o teste troca; só o prazo importa
printf '#!/bin/sh\nexit 0\n' > "$TMP/ssh"; chmod +x "$TMP/ssh"
probe_body='_gate_remote_host_facts() { printf "cap=4 rig=1 rel=1 host=hetzner"; }; _gate_remote_template_cap() { printf 4; }; gate_remote_node_state >/dev/null'
for _v in 00 000 0; do
  libcall GATE_REMOTE_PROBE_SECS="$_v" GATE_REMOTE_SSH_BIN="$TMP/ssh" -- "$probe_body" >/dev/null
  eq "GATE_REMOTE_PROBE_SECS=[$_v] → the list-running probe is bounded by the 30 s default" "$(num "$(grep 'list-running' "$TLOG" | sed -n 's/^SECS=\([^ ]*\) .*/\1/p' | head -n 1)")" "30"
done
libcall GATE_REMOTE_PROBE_SECS=12 GATE_REMOTE_SSH_BIN="$TMP/ssh" -- "$probe_body" >/dev/null
eq "(control) GATE_REMOTE_PROBE_SECS=12 → 12 s" "$(num "$(grep 'list-running' "$TLOG" | sed -n 's/^SECS=\([^ ]*\) .*/\1/p' | head -n 1)")" "12"

echo "── 5. o read direto do dispatcher (rollback GATE_VARIABLE_COUNT_VIA_TMUX=0) também não passa 00 cru ao timeout (RED na base para 00, 000) ──"
fn_src() { awk -v n="$1" '$0 ~ "^"n"\\(\\) *\\{"{f=1} f{print} f&&/^}$/{exit}' "$GATE"; }
FUNCS="$(fn_src gc_json_or_unknown)
$(fn_src _gate_variable_session_count)"
[ -n "$(fn_src gc_json_or_unknown)" ] && [ -n "$(fn_src _gate_variable_session_count)" ] || { echo "FATAL: could not extract the session-count functions from $GATE" >&2; exit 2; }
DLOG="$TMP/dispatcher-timeout.log"
direct() {   # direct <valor de GATE_SESSION_LIST_TIMEOUT_SECS | UNSET> → o prazo que chegou ao `timeout` ("" se o read nem chamou)
  : > "$DLOG"
  (
    export DLOG GC_CITY=test-city GATE_VARIABLE_COUNT_VIA_TMUX=0
    unset GC_VARIABLE_SESSION_COUNT_OVERRIDE GATE_SESSION_LIST_TIMEOUT_SECS 2>/dev/null || true
    [ "$1" = UNSET ] || export GATE_SESSION_LIST_TIMEOUT_SECS="$1"
    timeout() { printf '%s' "$1" >> "$DLOG"; shift; "$@"; }
    gc() { printf '{"sessions":[{"template":"wa-worker","state":"active"}]}'; }
    eval "$FUNCS"
    _gate_variable_session_count >/dev/null 2>&1
  )
  cat "$DLOG"
}
for _v in 00 000 0 abc ""; do
  eq "rollback read, GATE_SESSION_LIST_TIMEOUT_SECS=[$_v] → bounded by the 30 s default" "$(num "$(direct "$_v")")" "30"
done
eq "(control) rollback read, GATE_SESSION_LIST_TIMEOUT_SECS=9 → 9 s" "$(num "$(direct 9)")" "9"
eq "(control) rollback read, unset → 30 s" "$(num "$(direct UNSET)")" "30"

echo
echo "── resultado ──"
echo "PASS=$PASS FAIL=$FAIL"
if [ "$FAIL" -ne 0 ]; then echo "── primeiras falhas ──"; cat "$RECAP"; exit 1; fi
exit 0
