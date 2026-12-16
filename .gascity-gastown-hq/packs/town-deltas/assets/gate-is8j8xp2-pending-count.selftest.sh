#!/usr/bin/env bash
# gate-is8j8xp2-pending-count.selftest.sh — ga-is8j8xp.2 (fatia B de ga-is8j8xp): o pick do host remoto conta as sessões já atribuídas e ainda não iniciadas
#
# Contents: O BUG · O CONTRATO · Como roda · 0 compile-guard · 1 pendentes contam (RED na base) · 2 lista que não se lê é unknown (RED na base) · 3 o que NÃO conta (controles) · 4 tetos: RAM, template, Hetzner · 5 chave de desligar e chamadas
#
# O BUG. `gate_remote_node_state` (gate-remote-reviewers.lib.sh) decide «cabe» contando só o `list-running` do host (`total`, `rem`) contra o teto do host (`cap`), o teto do
# template e, no MBP, o `slot_cap` de RAM. Uma sessão que o gate acabou de atribuir e que o controlador ainda não iniciou ('start-pending' / 'creating') NÃO está no
# `list-running`: o 3º pick de uma rajada de admissões (rodadas leves, ~100 s uma da outra) ainda vê «room», o gate abre o revisor e o `start` do provider recusa na hora
# («host mbp está no teto: 2 de 2 sessões», que só conta o que RODA). A sessão fica 'start-pending' 5-25 min até o lease vencer e a Fase C só então a re-enfileira
# (dog-3, ga-is8j8xp, 14-15/12: 9 das 20 sessões do MBP jogadas fora em 24 h foram por teto; as outras foram saúde do MBP e deferred_by_wake_budget, que ESTE conserto não toca).
#
# O CONTRATO (o que este arquivo trava; a leitura vem do cache compartilhado de `gc session list`, a mesma lista da Fase C):
#   · as sessões do TEMPLATE do passo em 'creating' ou 'start-pending' (não fechadas) somam ao `total` e ao `rem`, e o teto do host, o do template e o `slot_cap` do MBP
#     valem contra a soma; uma pendente cujo nome já está no `list-running` conta UMA vez; sessão de outro template, ou em outro estado, não conta;
#   · TRÊS estados: lista lida com pendentes → soma; lista lida e sem pendentes → 0 (vale); lista que falhou ou não se lê (shim ausente, rc≠0, estouro de prazo, saída
#     que não é JSON, {"ok":false}, sem array `sessions`, saída vazia) → `unknown:` — nunca «room» e nunca «0 pendentes»;
#   · a leitura é do cache em modo watcher (GC_SESSION_CACHE_MAX_AGE > 0, TTL 30 como a contagem do teto local): o pick nunca espera uma leitura do Dolt; sem ssh a mais;
#   · só se lê quando a resposta pode mudar: nó que o `list-running` já diz cheio, e bandeira desligada, não leem a lista;
#   · GATE_REMOTE_COUNT_PENDING: ausente ou exatamente 1 = liga; qualquer outro valor (0, vazio, texto) = desliga (o comportamento de antes).
#
# Como roda: `gate_remote_pick_template` (a interface pública) com `gc-session-ssh`, `hetzner-claude.py` e o shim da lista de sessões de MENTIRA numa cidade descartável;
# GATE_SESSION_LIST_SHIM é a mesma costura que o dispatcher usa. Sem Dolt, sem rede, sem launchd. Sai 0 sse toda asserção vale. Cenários marcados RED reprovam na base.

set -uo pipefail

SELF_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
CITY_SRC="$(cd "$SELF_DIR/../../.." && pwd)"
LIB="${GATE_REMOTE_LIB_UNDER_TEST:-$SELF_DIR/gate-remote-reviewers.lib.sh}"
HZT=gate-reviewer-remote
MBPT=gate-reviewer-remote-mbp
HZ_TOML="$CITY_SRC/agents/$HZT/agent.toml"
MBP_TOML="$CITY_SRC/agents/$MBPT/agent.toml"

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

# O relatório longo some do rabo da saída, e quem lê só o rabo (o `repro-lock.py` guarda as últimas 12 linhas, 200 colunas cada) precisa ver POR QUE falhou:
# cada falha entra também num resumo curto, e o resumo das 5 primeiras é impresso por último.
PASS=0
FAIL=0
RECAP="$TMP/recap.txt"; : > "$RECAP"
recap() { if [ "$(wc -l < "$RECAP" | tr -d ' ')" -lt 5 ]; then printf '%s\n' "$1" >> "$RECAP"; fi; return 0; }
fail() { echo "  ✗ $1"; FAIL=$((FAIL+1)); recap "${2:-${1:0:130}}"; }
ok()  { echo "  ✓ $*"; PASS=$((PASS+1)); }
bad() { fail "$*"; }
eq()  { if [ "$2" = "$3" ]; then ok "$1 (=$2)"; else fail "$1: expected [$3], got [$2]" "${1:0:55} => expected [$3], got [$2]"; fi; }
has() { case "$2" in *"$3"*) ok "$1" ;; *) fail "$1 — [$3] not in [$2]" "${1:0:55} => [$3] not in the log line" ;; esac; }

echo "── 0. compile-guard ──"
if bash -n "$LIB" 2>/dev/null; then ok "$(basename "$LIB"): bash -n clean"; else bad "$(basename "$LIB"): bash -n FAILED"; fi
if /bin/bash -n "$LIB" 2>/dev/null; then ok "$(basename "$LIB"): system bash (3.2) -n clean"; else bad "$(basename "$LIB"): system bash (3.2) -n FAILED"; fi
for _f in "$HZ_TOML" "$MBP_TOML"; do [ -r "$_f" ] || { echo "FATAL: $_f not found" >&2; exit 2; }; done

# ── fixtures ───────────────────────────────────────────────────────────────────────────────────────────────────
TCAP_HZ="$(sed -n 's/^max_active_sessions *= *\([0-9][0-9]*\).*/\1/p' "$HZ_TOML" | head -n 1)"
TCAP_MBP="$(sed -n 's/^max_active_sessions *= *\([0-9][0-9]*\).*/\1/p' "$MBP_TOML" | head -n 1)"
case "$TCAP_HZ" in ''|*[!0-9]*|0|1) bad "the Hetzner template cap could not be read from $HZ_TOML (got [$TCAP_HZ])"; TCAP_HZ=4 ;; esac
case "$TCAP_MBP" in ''|*[!0-9]*|0|1) bad "the MBP template cap could not be read from $MBP_TOML (got [$TCAP_MBP])"; TCAP_MBP=4 ;; esac

# mkcity <dir> <cap do MBP> [cap do Hetzner] — cidade descartável: hosts hetzner e mbp na config, os agent.toml REAIS dos dois templates, o provider e o login do Claude de mentira. Nenhuma bandeira.
mkcity() {
  local c="$1" mcap="${2:-2}" hcap="${3:-4}"
  mkdir -p "$c/.gc" "$c/scripts" "$c/agents/$HZT" "$c/agents/$MBPT"
  cp "$HZ_TOML" "$c/agents/$HZT/agent.toml"
  cp "$MBP_TOML" "$c/agents/$MBPT/agent.toml"
  cat > "$c/.gc/session-ssh.json" <<JSON
{"default_host":"hetzner","hosts":{"hetzner":{"ssh":"hetzner-teste","cap":$hcap,"remote_root":"/r","remote_home":"/h","real_sessions_released_by":"mayor test","worktree_rigs":{"dog":"gascity","gate-reviewer":"gascity"}},"mbp":{"ssh":"athos@athoss-macbook-pro","cap":$mcap,"remote_root":"/Users/athos/gt-remote/bundle","remote_home":"/Users/athos","mini_home":"/Users/athos","presence_gate":true,"sleeps":true,"real_sessions_released_by":"mayor test","worktree_rigs":{"gate-reviewer":"gascity","wa-worker":"whatsapp_automation"}}}}
JSON
  # o provider: `gate mbp` = a regra de presença (FAKE_MBP_SLOT é o slot_cap de RAM); `list-running` por host (GC_SSH_HOST), as listas vêm de FAKE_MBP_LIST / FAKE_HZ_LIST
  cat > "$c/scripts/gc-session-ssh" <<'SH'
#!/bin/sh
echo "$*" >> "${FAKE_SSH_LOG:-/dev/null}"
if [ "$1" = gate ] && [ "${2:-}" = mbp ]; then
  echo "{\"cap\":4,\"host\":\"mbp\",\"mem_free_pct\":60,\"ok\":true,\"reason\":\"Athos fora e MBP saudavel\",\"slot_cap\":${FAKE_MBP_SLOT:-4}}"
  exit 0
fi
case "${GC_SSH_HOST:-}" in
  mbp)     printf '%b' "${FAKE_MBP_LIST:-}" ;;
  hetzner) printf '%b' "${FAKE_HZ_LIST:-}" ;;
  *)       echo "host '${GC_SSH_HOST:-}' is not in the config" >&2; exit 1 ;;
esac
SH
  chmod +x "$c/scripts/gc-session-ssh"
  printf 'print("ok")\n' > "$c/scripts/hetzner-claude.py"
}
flag_hz()  { : > "$1/.gc/gate-remote-reviewers.on"; }
flag_mbp() { : > "$1/.gc/gate-remote-mbp.on"; }

# o shim da lista de sessões de mentira: registra cada chamada (com o ambiente de cache que recebeu) e responde conforme FAKE_SHIM_MODE
SHIM="$TMP/shim.sh"
cat > "$SHIM" <<'SH'
#!/bin/sh
echo "MAX_AGE=${GC_SESSION_CACHE_MAX_AGE-unset} TTL=${GC_SESSION_CACHE_TTL-unset}" >> "${FAKE_SHIM_LOG:-/dev/null}"
case "${FAKE_SHIM_MODE:-list}" in
  list)       cat "${FAKE_SHIM_JSON:?FAKE_SHIM_JSON not set}" ;;
  fail)       echo "gc-session-list-cached: unknown - no cache inside max-age; no list served" >&2; exit 1 ;;
  garbage)    echo "Welcome to macOS - some banner" ;;
  okfalse)    echo '{"ok":false,"error":"dolt connection went away"}' ;;
  nosessions) echo '{"sessions":null}' ;;
  notarray)   echo '{"sessions":"none"}' ;;
  empty)      : ;;
  hang)       exec sleep 8 ;;
esac
SH
chmod +x "$SHIM"
SHIMLOG="$TMP/shim.log"; SSHLOG="$TMP/ssh.log"; SJ="$TMP/sessions.json"
shim_calls() { local n=0; [ -s "$SHIMLOG" ] && n="$(wc -l < "$SHIMLOG" | tr -d ' ')"; printf '%s' "$n"; }
reset_logs() { : > "$SHIMLOG"; : > "$SSHLOG"; }

# row <estado> <nome> [template] [closed] — uma linha de `gc session list --json`; sessions <linha>... → grava {"sessions":[...]} em $SJ
row() { printf '{"id":"s-%s","session_name":"%s","template":"%s","state":"%s","closed":%s}' "${2##*-}" "$2" "${3:-$MBPT}" "$1" "${4:-false}"; }
sessions() { local out="" r; for r in "$@"; do out="${out:+$out,}$r"; done; printf '{"sessions":[%s]}' "$out" > "$SJ"; }
N1=gate-reviewer-remote-mbp-adhoc-aaaaaaaaaa; N2=gate-reviewer-remote-mbp-adhoc-bbbbbbbbbb; N3=gate-reviewer-remote-mbp-adhoc-cccccccccc; N4=gate-reviewer-remote-mbp-adhoc-dddddddddd

# pick <cidade> [KEY=VAL ...] → "<template>|<kind>|<porquê>", sob o modo estrito do dispatcher. O último KEY=VAL de mesmo nome vence.
pick() {
  local city="$1"; shift
  ( env GC_CITY="$city" GATE_SESSION_LIST_SHIM="$SHIM" FAKE_SHIM_LOG="$SHIMLOG" FAKE_SSH_LOG="$SSHLOG" FAKE_SHIM_JSON="$SJ" "$@" \
      bash -c 'set -euo pipefail; source "$0"; gate_remote_pick_template; printf "%s|%s|%s" "$GATE_REMOTE_PICK_TEMPLATE" "$GATE_REMOTE_PICK_KIND" "$GATE_REMOTE_PICK_WHY"' "$LIB" 2>&1 )
}
tpl()  { printf '%s' "${1%%|*}"; }
kind() { local r="${1#*|}"; printf '%s' "${r%%|*}"; }
tk()   { printf '%s/%s' "$(tpl "$1")" "$(kind "$1")"; }

echo "── 1. RED na base: as sessões já atribuídas e ainda 'start-pending'/'creating' contam contra o teto do host ──"
C1="$TMP/c1"; mkcity "$C1" 2; flag_hz "$C1"; flag_mbp "$C1"; reset_logs
sessions "$(row start-pending "$N1")" "$(row start-pending "$N2")"
R="$(pick "$C1" FAKE_MBP_LIST=)"
eq "2 start-pending MBP sessions, list-running EMPTY, host cap 2 → the MBP is FULL, the Hetzner node takes the reviewer" "$(tk "$R")" "$HZT/node"
has "…and the log says the MBP is full by the count of 2 (the burst's 3rd pick sees 'full', not 'room')" "$R" "mbp full (node has 2 of 2 sessions"
sessions "$(row creating "$N1")" "$(row start-pending "$N2")"
R="$(pick "$C1" FAKE_MBP_LIST=)"
eq "1 creating + 1 start-pending (both are 'not started yet') → FULL as well" "$(tk "$R")" "$HZT/node"
sessions "$(row start-pending "$N2")"
R="$(pick "$C1" FAKE_MBP_LIST="$N1\n")"
eq "1 running (list-running) + 1 start-pending = 2 of cap 2 → FULL: the pending ones ADD to the running ones" "$(tk "$R")" "$HZT/node"
sessions "$(row start-pending "$N1")" "$(row start-pending "$N2")"
R="$(pick "$C1" FAKE_MBP_LIST="$N1\n")"
eq "N1 is BOTH running and listed start-pending (a stale list) + N2 pending = 2 distinct sessions of cap 2 → FULL, N1 counted ONCE" "$(tk "$R")" "$HZT/node"
R="$(/bin/bash -c 'export GC_CITY="$1" GATE_SESSION_LIST_SHIM="$2" FAKE_SHIM_JSON="$3" FAKE_MBP_LIST=; set -euo pipefail; source "$0"; gate_remote_pick_template; printf "%s/%s" "$GATE_REMOTE_PICK_TEMPLATE" "$GATE_REMOTE_PICK_KIND"' "$LIB" "$C1" "$SHIM" "$SJ" 2>&1)"
eq "/bin/bash (3.2) under set -euo pipefail: the same 2 pending → FULL → the Hetzner node" "$R" "$HZT/node"

echo "── 2. RED na base: a lista que não se lê é UNKNOWN — nunca «room» e nunca «0 pendentes» ──"
sessions   # {"sessions":[]} só para o modo list; os modos abaixo não leem o arquivo
for _m in fail garbage okfalse nosessions notarray empty; do
  reset_logs
  R="$(pick "$C1" FAKE_MBP_LIST= FAKE_SHIM_MODE=$_m)"
  if [ "$(tpl "$R")" = "$MBPT" ]; then bad "shim mode [$_m] → the MBP was PICKED although the session list could not be read (unknown must never be room)"; else ok "shim mode [$_m] → the MBP is NOT picked (unknown is not room)"; fi
  has "…the log line says the MBP is unknown because the session list could not be read" "$R" "mbp unknown (session list unreadable"
  eq "…and nothing remote is left to take it (the Hetzner step needs the same list) → local, kind=fallback" "$(tk "$R")" "gate-reviewer/fallback"
done
R="$(pick "$C1" FAKE_MBP_LIST= GATE_SESSION_LIST_SHIM="$TMP/does-not-exist.sh")"
eq "the shim script does not exist → the MBP is NOT picked" "$(tk "$R")" "gate-reviewer/fallback"; has "…and says why" "$R" "session list unreadable"
T0=$(date +%s); R="$(pick "$C1" FAKE_MBP_LIST= FAKE_SHIM_MODE=hang GATE_SESSION_LIST_TIMEOUT_SECS=1)"; T1=$(date +%s)
eq "a shim that HANGS (8 s) with GATE_SESSION_LIST_TIMEOUT_SECS=1 → not room" "$(tk "$R")" "gate-reviewer/fallback"; has "…says it timed out" "$R" "timed out"
if [ $((T1 - T0)) -le 7 ]; then ok "…and the pick waited $((T1 - T0))s for two steps, not the 8s the shim wanted each"; else bad "the shim read is not bounded: $((T1 - T0))s"; fi

echo "── 3. controles (passam antes e depois): o que NÃO conta, e a lista lida e vazia vale 0 ──"
C3="$TMP/c3"; mkcity "$C3" 2; flag_hz "$C3"; flag_mbp "$C3"; reset_logs
sessions
R="$(pick "$C3" FAKE_MBP_LIST=)"
eq "a list that was READ and has no pending session = 0 pending → room → the MBP" "$(tk "$R")" "$MBPT/node"
eq "…the MBP step asked the provider exactly what it asked before (list-running, then the presence gate): no ssh added" "$(tr '\n' ',' < "$SSHLOG")" "list-running,gate mbp,"
sessions "$(row start-pending "$N1")"
R="$(pick "$C3" FAKE_MBP_LIST=)"
eq "1 start-pending of cap 2 → still room (the 2nd of a burst is admitted) → the MBP" "$(tk "$R")" "$MBPT/node"
sessions "$(row start-pending gate-reviewer-adhoc-1 gate-reviewer)" "$(row start-pending gate-reviewer-adhoc-2 gate-reviewer)" "$(row start-pending gate-reviewer-remote-adhoc-3 "$HZT")" "$(row start-pending gate-reviewer-remote-mini16-adhoc-4 gate-reviewer-remote-mini16)"
R="$(pick "$C3" FAKE_MBP_LIST=)"
eq "pending sessions of OTHER templates (local, Hetzner, the 16) do not count against the MBP's host/template" "$(tk "$R")" "$MBPT/node"
sessions "$(row active "$N1")" "$(row asleep "$N2")" "$(row failed-create "$N3")" "$(row start-pending "$N4" "$MBPT" true)"
R="$(pick "$C3" FAKE_MBP_LIST=)"
eq "MBP-template sessions that are active/asleep/failed-create, or closed=true, are NOT 'not started yet' → room" "$(tk "$R")" "$MBPT/node"
sessions "$(row start-pending "$N1")"
R="$(pick "$C3" FAKE_MBP_LIST="$N1\n")"
eq "the one pending session is ALREADY in list-running (counted there): total 1 of cap 2, not 2 → room (no double count)" "$(tk "$R")" "$MBPT/node"

echo "── 4. RED na base: os três tetos valem contra running + pending ──"
C4="$TMP/c4"; mkcity "$C4" 4; flag_hz "$C4"; flag_mbp "$C4"
sessions "$(row start-pending "$N1")" "$(row start-pending "$N2")"
R="$(pick "$C4" FAKE_MBP_LIST= FAKE_MBP_SLOT=2)"
eq "RAM slot cap 2 (host cap 4, template cap $TCAP_MBP far above) + 2 pending → FULL by the RAM cap → the Hetzner node" "$(tk "$R")" "$HZT/node"; has "…and says it is the RAM cap" "$R" "RAM slot cap is 2"
sessions "$(row start-pending "$N1")"
R="$(pick "$C4" FAKE_MBP_LIST= FAKE_MBP_SLOT=2)"
eq "RAM slot cap 2 + 1 pending → still room (control)" "$(tk "$R")" "$MBPT/node"
C4b="$TMP/c4b"; mkcity "$C4b" $((TCAP_MBP + 20)); flag_hz "$C4b"; flag_mbp "$C4b"
_rows=""; _i=0; while [ "$_i" -lt "$TCAP_MBP" ]; do _i=$((_i + 1)); _rows="$_rows $(row start-pending "gate-reviewer-remote-mbp-adhoc-$(printf '%010d' "$_i")")"; done
# shellcheck disable=SC2086
sessions $_rows
R="$(pick "$C4b" FAKE_MBP_LIST= FAKE_MBP_SLOT=99)"
eq "$TCAP_MBP pending of the MBP template (host cap and RAM cap far above) → FULL by the TEMPLATE cap → the Hetzner node" "$(tk "$R")" "$HZT/node"; has "…and says which cap" "$R" "node has $TCAP_MBP of $TCAP_MBP $MBPT sessions"
C4c="$TMP/c4c"; mkcity "$C4c" 2 4; flag_hz "$C4c"   # só o Hetzner: o MBP nem tem bandeira
sessions "$(row start-pending gate-reviewer-remote-adhoc-0000000001 "$HZT")" "$(row start-pending gate-reviewer-remote-adhoc-0000000002 "$HZT")" "$(row start-pending gate-reviewer-remote-adhoc-0000000003 "$HZT")" "$(row start-pending gate-reviewer-remote-adhoc-0000000004 "$HZT")"
R="$(pick "$C4c" FAKE_HZ_LIST=)"
eq "the Hetzner step counts ITS template's pending too: 4 of host cap 4 → FULL → local" "$(tk "$R")" "gate-reviewer/fallback"; has "…and says full" "$R" "full (node has 4 of 4 sessions"
sessions "$(row start-pending gate-reviewer-remote-adhoc-0000000001 "$HZT")" "$(row start-pending gate-reviewer-remote-adhoc-0000000002 "$HZT")" "$(row start-pending gate-reviewer-remote-adhoc-0000000003 "$HZT")"
R="$(pick "$C4c" FAKE_HZ_LIST=)"
eq "3 pending of host cap 4 → still room → the Hetzner node (control)" "$(tk "$R")" "$HZT/node"

echo "── 5. a chave de desligar e as chamadas ──"
C5="$TMP/c5"; mkcity "$C5" 2; flag_hz "$C5"; flag_mbp "$C5"
sessions "$(row start-pending "$N1")" "$(row start-pending "$N2")"
reset_logs; R="$(pick "$C5" FAKE_MBP_LIST= GATE_REMOTE_COUNT_PENDING=1)"
eq "GATE_REMOTE_COUNT_PENDING=1 counts (2 pending → full)" "$(tk "$R")" "$HZT/node"
for _v in 0 off false ""; do
  reset_logs; R="$(pick "$C5" FAKE_MBP_LIST= GATE_REMOTE_COUNT_PENDING="$_v")"
  eq "GATE_REMOTE_COUNT_PENDING=[$_v] is OFF: the pending are not counted (the old behaviour) → the MBP" "$(tk "$R")" "$MBPT/node"
  eq "…and the session list is not even read" "$(shim_calls)" "0"
done
reset_logs; R="$(pick "$C5" FAKE_MBP_LIST= FAKE_SHIM_MODE=fail GATE_REMOTE_COUNT_PENDING=0)"
eq "switched OFF, a session list that cannot be read changes nothing → the MBP" "$(tk "$R")" "$MBPT/node"
C5b="$TMP/c5b"; mkcity "$C5b" 2; reset_logs; sessions "$(row start-pending "$N1")" "$(row start-pending "$N2")"
R="$(pick "$C5b" FAKE_MBP_LIST=)"
eq "every flag OFF → local, kind=inert" "$(tk "$R")" "gate-reviewer/inert"
eq "…and the session list is not read" "$(shim_calls)" "0"
C5c="$TMP/c5c"; mkcity "$C5c" 2; flag_mbp "$C5c"; reset_logs; sessions
R="$(pick "$C5c" FAKE_MBP_LIST="$N1\n$N2\n")"
eq "the node is already FULL by list-running (2 of 2): the session list is NOT read (it could only add)" "$(shim_calls)" "0"
eq "…and the pick is local (the Hetzner flag is off)" "$(tpl "$R")" "gate-reviewer"
C5d="$TMP/c5d"; mkcity "$C5d" 2; flag_mbp "$C5d"; reset_logs; sessions
R="$(pick "$C5d" FAKE_MBP_LIST=)"
eq "the MBP with room: ONE read of the session list for the one step that needed it" "$(shim_calls)" "1"
case "$(head -n 1 "$SHIMLOG")" in
  "MAX_AGE="[1-9]*" TTL="[3-9][0-9]*|"MAX_AGE="[1-9]*" TTL="[1-9][0-9][0-9]*) ok "…read in WATCHER mode (cache max-age > 0) with TTL >= 30 like the local cap count: the pick never waits on a Dolt read nor adds refreshes ($(head -n 1 "$SHIMLOG"))" ;;
  *) bad "the session list was not read in watcher mode with TTL >= 30: [$(head -n 1 "$SHIMLOG")]" ;;
esac

echo
if [ "$FAIL" -ne 0 ]; then
  echo "── the first failing assertions ──"
  sed 's/^/  ✗ /' "$RECAP" | cut -c1-150
fi
echo "gate-is8j8xp2-pending-count selftest: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
