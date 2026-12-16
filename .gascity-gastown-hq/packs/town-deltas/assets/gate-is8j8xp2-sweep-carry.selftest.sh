#!/usr/bin/env bash
# gate-is8j8xp2-sweep-carry.selftest.sh — ga-is8j8xp.2: a «carga do sweep» — as sessões remotas que ESTE sweep abriu e o cache de `gc session list` ainda não mostra
#
# Contents: O porquê · O contrato · 0 compile-guard · 1 o que este sweep abriu conta (RED) · 2 o que NÃO conta (controles) · 3 carga ilegível é unknown · 4 gate_remote_note_spawn · 5 a carga atravessa o exec · 6 os dois pontos do dispatcher · 7 mutantes
#
# O PORQUÊ. gate-is8j8xp2-pending-count.selftest.sh (travado) prova a leitura do cache compartilhado de `gc session list`. Esse cache tem JANELA CEGA: o pick o aceita com até GATE_REMOTE_PENDING_MAX_AGE_SECS (300 s) de idade, e a lista
# dentro dele pode ser ainda mais velha (um refresh leva 13-79 s na máquina carregada). O ga-byzxcno.1 chama isso de «lacuna residual por desenho» para o teto LOCAL, onde uma rodada de excesso se tolera; para o teto do HOST REMOTO o excesso
# É o bug (start recusado, 5-25 min parados). E a rajada que o causa são rodadas LEVES de ~100 s (GATE_MAX_ADMITS_PER_SWEEP=3, 1 revisor por run), que cabem inteiras dentro da janela cega. O que ESTE sweep abriu o dispatcher sabe na hora
# (o JSON do `gc session new`), então o anota: `gate_remote_note_spawn <template> <json>` exporta GATE_REMOTE_SWEEP_SPAWNS="<epoch>:<template>:<nome> ...", que o `exec bash "$0"` da rodada seguinte herda.
#
# O CONTRATO.
#   · uma entrada da carga conta como pendente do passo quando: é do TEMPLATE do passo, tem no máximo GATE_REMOTE_PENDING_CARRY_SECS (padrão 420) de idade, o nome NÃO está no `list-running` (já conta lá) e NÃO consta da lista do cache
#     em estado nenhum (se o cache a conhece, é ele quem diz o que ela é: pendente conta pelo cache, uma vez; ativa ou fechada não conta);
#   · carga que não se lê (entrada malformada, relógio mudo) é `unknown:`, nunca «0 pendentes»; sem carga, o comportamento é o do cache; GATE_REMOTE_COUNT_PENDING desligado ignora a carga;
#   · `gate_remote_note_spawn` só anota nome e template que são fichas simples [A-Za-z0-9_.-]; o que não anota, diz; nunca aborta quem chama (`set -e`); poda o velho e guarda poucas entradas;
#   · o dispatcher a chama nos DOIS pontos que abrem revisor remoto (Step 7 e re-convocação), só depois de um spawn de nó que devolveu sessão, e a chamada não pode derrubá-lo.
#
# Como roda: igual ao gate-is8j8xp2-pending-count.selftest.sh (cidade descartável, provider/shim de mentira, `gate_remote_pick_template` como interface), mais os blocos REAIS do dispatcher extraídos para a seção 6.
# Sai 0 sse toda asserção vale.

set -uo pipefail

SELF_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
CITY_SRC="$(cd "$SELF_DIR/../../.." && pwd)"
LIB="${GATE_REMOTE_LIB_UNDER_TEST:-$SELF_DIR/gate-remote-reviewers.lib.sh}"
DISPATCHER="${DISPATCHER_UNDER_TEST:-$SELF_DIR/quality-gate-dispatcher.sh}"
HZT=gate-reviewer-remote
M16T=gate-reviewer-remote-mini16
MBPT=gate-reviewer-remote-mbp
HZ_TOML="$CITY_SRC/agents/$HZT/agent.toml"
MBP_TOML="$CITY_SRC/agents/$MBPT/agent.toml"

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
PASS=0
FAIL=0
RECAP="$TMP/recap.txt"; : > "$RECAP"
recap() { if [ "$(wc -l < "$RECAP" | tr -d ' ')" -lt 5 ]; then printf '%s\n' "$1" >> "$RECAP"; fi; return 0; }
fail() { echo "  ✗ $1"; FAIL=$((FAIL+1)); recap "${2:-${1:0:130}}"; }
ok()  { echo "  ✓ $*"; PASS=$((PASS+1)); }
bad() { fail "$*"; }
eq()  { if [ "$2" = "$3" ]; then ok "$1 (=$2)"; else fail "$1: expected [$3], got [$2]" "${1:0:55} => expected [$3], got [$2]"; fi; }
has() { case "$2" in *"$3"*) ok "$1" ;; *) fail "$1 — [$3] not in [$2]" "${1:0:55} => [$3] not in the output" ;; esac; }
hasnt() { case "$2" in *"$3"*) fail "$1 — [$3] is in [$2]" "${1:0:55} => [$3] must not be in the output" ;; *) ok "$1" ;; esac; }

echo "── 0. compile-guard ──"
for _f in "$LIB" "$DISPATCHER"; do
  if bash -n "$_f" 2>/dev/null; then ok "$(basename "$_f"): bash -n clean"; else bad "$(basename "$_f"): bash -n FAILED"; fi
  if /bin/bash -n "$_f" 2>/dev/null; then ok "$(basename "$_f"): system bash (3.2) -n clean"; else bad "$(basename "$_f"): system bash (3.2) -n FAILED"; fi
done
for _f in "$HZ_TOML" "$MBP_TOML"; do [ -r "$_f" ] || { echo "FATAL: $_f not found" >&2; exit 2; }; done

# ── fixtures (as gate-is8j8xp2-pending-count.selftest.sh: a throwaway city, a fake provider, a fake session-list shim) ──
mkcity() { # <dir> <cap do MBP> [cap do Hetzner]
  local c="$1" mcap="${2:-2}" hcap="${3:-4}"
  mkdir -p "$c/.gc" "$c/scripts" "$c/agents/$HZT" "$c/agents/$MBPT"
  cp "$HZ_TOML" "$c/agents/$HZT/agent.toml"
  cp "$MBP_TOML" "$c/agents/$MBPT/agent.toml"
  cat > "$c/.gc/session-ssh.json" <<JSON
{"default_host":"hetzner","hosts":{"hetzner":{"ssh":"hetzner-teste","cap":$hcap,"remote_root":"/r","remote_home":"/h","real_sessions_released_by":"mayor test","worktree_rigs":{"dog":"gascity","gate-reviewer":"gascity"}},"mbp":{"ssh":"athos@athoss-macbook-pro","cap":$mcap,"remote_root":"/Users/athos/gt-remote/bundle","remote_home":"/Users/athos","mini_home":"/Users/athos","presence_gate":true,"sleeps":true,"real_sessions_released_by":"mayor test","worktree_rigs":{"gate-reviewer":"gascity","wa-worker":"whatsapp_automation"}}}}
JSON
  cat > "$c/scripts/gc-session-ssh" <<'SH'
#!/bin/sh
if [ "$1" = gate ] && [ "${2:-}" = mbp ]; then
  echo '{"cap":4,"host":"mbp","mem_free_pct":60,"ok":true,"reason":"Athos fora e MBP saudavel","slot_cap":9}'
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
SHIM="$TMP/shim.sh"
cat > "$SHIM" <<'SH'
#!/bin/sh
case "${FAKE_SHIM_MODE:-list}" in
  list) cat "${FAKE_SHIM_JSON:?FAKE_SHIM_JSON not set}" ;;
  fail) echo "gc-session-list-cached: unknown - no cache inside max-age; no list served" >&2; exit 1 ;;
  garbage) echo "Welcome to macOS - some banner" ;;
esac
SH
chmod +x "$SHIM"
SJ="$TMP/sessions.json"
row() { printf '{"id":"s-%s","session_name":"%s","template":"%s","state":"%s","closed":%s}' "${2##*-}" "$2" "${3:-$MBPT}" "$1" "${4:-false}"; }
sessions() { local out="" r; for r in "$@"; do out="${out:+$out,}$r"; done; printf '{"sessions":[%s]}' "$out" > "$SJ"; }
N1=gate-reviewer-remote-mbp-adhoc-aaaaaaaaaa; N2=gate-reviewer-remote-mbp-adhoc-bbbbbbbbbb
ent() { printf '%s:%s:%s' "$(( $(date +%s) - $1 ))" "$2" "$3"; }   # <idade em s> <template> <nome> → uma entrada da carga

# pick_with <lib> <cidade> [KEY=VAL ...] → "<template>|<kind>|<porquê>", sob o modo estrito do dispatcher
pick_with() {
  local lib="$1" city="$2"; shift 2
  ( env GC_CITY="$city" GATE_SESSION_LIST_SHIM="$SHIM" FAKE_SHIM_JSON="$SJ" "$@" \
      bash -c 'set -euo pipefail; source "$0"; gate_remote_pick_template; printf "%s|%s|%s" "$GATE_REMOTE_PICK_TEMPLATE" "$GATE_REMOTE_PICK_KIND" "$GATE_REMOTE_PICK_WHY"' "$lib" 2>&1 )
}
pick() { pick_with "$LIB" "$@"; }
tpl()  { printf '%s' "${1%%|*}"; }
kind() { local r="${1#*|}"; printf '%s' "${r%%|*}"; }
tk()   { printf '%s/%s' "$(tpl "$1")" "$(kind "$1")"; }

echo "── 1. RED: o que ESTE sweep abriu conta, mesmo com o cache sem saber dele ──"
C1="$TMP/c1"; mkcity "$C1" 2; flag_hz "$C1"; flag_mbp "$C1"; sessions
R="$(pick "$C1" FAKE_MBP_LIST= GATE_REMOTE_SWEEP_SPAWNS="$(ent 20 "$MBPT" "$N1") $(ent 5 "$MBPT" "$N2")")"
eq "2 MBP spawns made by THIS sweep (20 s and 5 s ago), the cache knows nothing, list-running empty, host cap 2 → the MBP is FULL" "$(tk "$R")" "$HZT/node"
has "…and the log says full by the count of 2" "$R" "mbp full (node has 2 of 2 sessions"
sessions "$(row start-pending "$N2")"
R="$(pick "$C1" FAKE_MBP_LIST= GATE_REMOTE_SWEEP_SPAWNS="$(ent 20 "$MBPT" "$N1")")"
eq "1 spawn of this sweep (blind to the cache) + 1 pending the cache DOES show = 2 of cap 2 → FULL: the two sources add" "$(tk "$R")" "$HZT/node"
C1h="$TMP/c1h"; mkcity "$C1h" 2 4; flag_hz "$C1h"; sessions
R="$(pick "$C1h" FAKE_HZ_LIST= GATE_REMOTE_SWEEP_SPAWNS="$(ent 30 "$HZT" gate-reviewer-remote-adhoc-0000000001) $(ent 25 "$HZT" gate-reviewer-remote-adhoc-0000000002) $(ent 20 "$HZT" gate-reviewer-remote-adhoc-0000000003) $(ent 10 "$HZT" gate-reviewer-remote-adhoc-0000000004)")"
eq "the Hetzner step reads the carry too: 4 spawns of its template, host cap 4 → FULL → local" "$(tk "$R")" "gate-reviewer/fallback"

C1c="$TMP/c1c"; mkcity "$C1c" 1; flag_hz "$C1c"; flag_mbp "$C1c"
R="$(pick "$C1c" FAKE_MBP_LIST= GATE_REMOTE_SWEEP_SPAWNS="$(ent 20 "$MBPT" "$N1")")"
eq "(host cap 1) ONE spawn of this sweep, unknown to the cache, is enough: the 2nd MBP pick of the burst sees FULL" "$(tk "$R")" "$HZT/node"

echo "── 2. controles (passam antes e depois): o que NÃO conta ──"
C2="$TMP/c2"; mkcity "$C2" 1; flag_hz "$C2"; flag_mbp "$C2"; sessions
C2b="$TMP/c2b"; mkcity "$C2b" 2; flag_hz "$C2b"; flag_mbp "$C2b"
sessions
R="$(pick "$C2b" FAKE_MBP_LIST= GATE_REMOTE_SWEEP_SPAWNS="$(ent 20 "$MBPT" "$N1")")"
eq "1 carried spawn of cap 2 → still room (the 2nd of a burst is admitted)" "$(tk "$R")" "$MBPT/node"
R="$(pick "$C2b" FAKE_MBP_LIST="$N1\n" GATE_REMOTE_SWEEP_SPAWNS="$(ent 20 "$MBPT" "$N1")")"
eq "the carried session is ALREADY in list-running (it started): counted there once → 1 of cap 2 → room" "$(tk "$R")" "$MBPT/node"
sessions "$(row start-pending "$N1")"
R="$(pick "$C2b" FAKE_MBP_LIST= GATE_REMOTE_SWEEP_SPAWNS="$(ent 20 "$MBPT" "$N1")")"
eq "the carried session is ALSO listed start-pending by the cache: counted ONCE → 1 of cap 2 → room" "$(tk "$R")" "$MBPT/node"
sessions "$(row active "$N1")"
R="$(pick "$C2" FAKE_MBP_LIST= GATE_REMOTE_SWEEP_SPAWNS="$(ent 20 "$MBPT" "$N1")")"
eq "(host cap 1) the cache knows the carried session and says ACTIVE (not running on the host, not pending): the cache wins → not counted → room" "$(tk "$R")" "$MBPT/node"
sessions
R="$(pick "$C2" FAKE_MBP_LIST= GATE_REMOTE_SWEEP_SPAWNS="$(ent 600 "$MBPT" "$N1")")"
eq "(host cap 1) a carried spawn 600 s old is past the default 420 s window: the cache is trusted again → room" "$(tk "$R")" "$MBPT/node"
R="$(pick "$C2" FAKE_MBP_LIST= GATE_REMOTE_SWEEP_SPAWNS="$(ent 100 "$MBPT" "$N1")" GATE_REMOTE_PENDING_CARRY_SECS=60)"
eq "(host cap 1) GATE_REMOTE_PENDING_CARRY_SECS=60: a spawn 100 s old is out of the window → room" "$(tk "$R")" "$MBPT/node"
R="$(pick "$C2" FAKE_MBP_LIST= GATE_REMOTE_SWEEP_SPAWNS="$(ent 30 "$MBPT" "$N1")" GATE_REMOTE_PENDING_CARRY_SECS=60)"
eq "(host cap 1) …and one 30 s old is inside it → FULL" "$(tk "$R")" "$HZT/node"
R="$(pick "$C2" FAKE_MBP_LIST= GATE_REMOTE_SWEEP_SPAWNS="$(ent 20 "$M16T" gate-reviewer-remote-mini16-adhoc-0000000001) $(ent 20 "$HZT" gate-reviewer-remote-adhoc-0000000009)")"
eq "(host cap 1) carried spawns of OTHER templates (the 16, the Hetzner node) do not count against the MBP → room" "$(tk "$R")" "$MBPT/node"
R="$(pick "$C2" FAKE_MBP_LIST= GATE_REMOTE_COUNT_PENDING=0 GATE_REMOTE_SWEEP_SPAWNS="$(ent 20 "$MBPT" "$N1")")"
eq "(host cap 1) GATE_REMOTE_COUNT_PENDING=0 switches the carry off with the rest → the MBP" "$(tk "$R")" "$MBPT/node"
R="$(pick "$C2" FAKE_MBP_LIST= GATE_REMOTE_SWEEP_SPAWNS="")"
eq "(host cap 1) an empty carry is no carry → room" "$(tk "$R")" "$MBPT/node"

echo "── 3. RED: a carga que não se lê é UNKNOWN, e o cache que não se lê continua UNKNOWN com carga ──"
for _bad in "garbage" "abc:$MBPT:$N1" "123::$N1" "123:$MBPT:" "123:$MBPT" "123:$MBPT:a;b" "$(date +%s):$MBPT:$N1:x" "99999999999999999999:$MBPT:$N1"; do
  R="$(pick "$C2" FAKE_MBP_LIST= GATE_REMOTE_SWEEP_SPAWNS="$(ent 20 "$MBPT" "$N2") $_bad")"
  if [ "$(tpl "$R")" = "$MBPT" ]; then bad "malformed carry entry [$_bad] → the MBP was PICKED (a carry that cannot be read must be unknown, never room)"; else ok "malformed carry entry [$_bad] → the MBP is NOT picked"; fi
  has "…the log line says the pending sessions could not be read" "$R" "mbp unknown (pending sessions unreadable"
done
R="$(pick "$C2" FAKE_MBP_LIST= FAKE_SHIM_MODE=fail GATE_REMOTE_SWEEP_SPAWNS="$(ent 20 "$MBPT" "$N1")")"
if [ "$(tpl "$R")" = "$MBPT" ]; then bad "an unreadable cache WITH a carry still picked the MBP"; else ok "an unreadable session list with a carry → the MBP is NOT picked (the carry never replaces the cache)"; fi
has "…and says the session list is the problem" "$R" "session list unreadable"

echo "── 4. gate_remote_note_spawn: só anota ficha simples, diz o que não anota, nunca aborta ──"
CHILD="$TMP/child.sh"; printf 'printf "%%s" "${GATE_REMOTE_SWEEP_SPAWNS-<unset>}"\n' > "$CHILD"
cat > "$TMP/note.sh" <<'SH'
set -euo pipefail
source "$LIB"
rc=0; gate_remote_note_spawn "$@" || rc=$?
printf 'rc=%s var=[' "$rc"; bash "$CHILD"; printf ']'
SH
noted() { local t="$1" j="$2" out; shift 2; out="$(env LIB="${NLIB:-$LIB}" CHILD="$CHILD" "$@" bash "$TMP/note.sh" "$t" "$j" 2>"$TMP/note.err")"; printf '%s err=[%s]' "$out" "$(tr '\n' ' ' < "$TMP/note.err")"; }
J1="{\"session_id\":\"ga-X\",\"session_name\":\"$N1\"}"
R="$(noted "$MBPT" "$J1")"
case "$R" in "rc=0 var=[$(date +%s | cut -c1-7)"*":$MBPT:$N1] err=[]") ok "a good spawn is noted as <epoch>:<template>:<name> and EXPORTED (a child process sees it): $R" ;; *) bad "the spawn was not noted as <epoch>:<template>:<name>: [$R]" ;; esac
R="$(noted "$MBPT" "{\"session_name\":\"$N2\"}" GATE_REMOTE_SWEEP_SPAWNS="$(ent 10 "$MBPT" "$N1")")"
case "$R" in "rc=0 var=[$(date +%s | cut -c1-7)"*":$MBPT:$N1 "*":$MBPT:$N2] err=[]") ok "a 2nd spawn is APPENDED after the first, in order" ;; *) bad "the 2nd spawn was not appended after the 1st: [$R]" ;; esac
for _j in '{}' '{"session_id":"ga-X"}' 'not json' '' '[]' '"str"' '{"session_name":""}' '{"session_name":"a b"}' '{"session_name":"a;rm -rf /"}' '{"session_name":"$(x)"}' '{"session_name":["x"]}'; do
  R="$(noted "$MBPT" "$_j")"
  case "$R" in
    "rc=0 var=[<unset>] err=["*"NOT noted"*"]") ok "JSON [$_j] → nothing noted, rc 0, and the log says so" ;;
    *) bad "JSON [$_j]: expected rc=0, nothing noted and a 'NOT noted' line, got [$R]" ;;
  esac
done
for _t in '' 'a b' 'a;b' 'a/b' "a'b" '$(x)'; do
  R="$(noted "$_t" "$J1")"
  case "$R" in "rc=0 var=[<unset>] err=["*"]") ok "template [$_t] is not a plain token → nothing noted, rc 0" ;; *) bad "template [$_t]: expected rc=0 and nothing noted, got [$R]" ;; esac
done
R="$(env LIB="$LIB" bash -c 'set -euo pipefail; source "$LIB"; gate_remote_note_spawn; gate_remote_note_spawn "" ""; gate_remote_note_spawn x; echo survived' 2>&1)"
has "called with no/empty arguments under set -euo pipefail: rc 0, the caller survives" "$R" "survived"
OLD="$(ent 5000 "$MBPT" "$N1")"
R="$(noted "$MBPT" "{\"session_name\":\"$N2\"}" GATE_REMOTE_SWEEP_SPAWNS="$OLD")"
hasnt "an entry older than the window is dropped when a new one is noted" "$R" "$N1"
has "…and the new one is kept" "$R" ":$MBPT:$N2] err=[]"
R="$(noted "$MBPT" "{\"session_name\":\"$N2\"}" GATE_REMOTE_SWEEP_SPAWNS="garbage $(ent 10 "$MBPT" "$N1")")"
hasnt "a malformed old entry is dropped when a new one is noted" "$R" "garbage"
_many=""; _i=0; while [ "$_i" -lt 30 ]; do _i=$((_i + 1)); _many="${_many:+$_many }$(ent $((40 - _i)) "$MBPT" "gate-reviewer-remote-mbp-adhoc-$(printf '%010d' "$_i")")"; done
R="$(noted "$MBPT" "{\"session_name\":\"$N2\"}" GATE_REMOTE_SWEEP_SPAWNS="$_many")"
_n="$(printf '%s' "${R#*var=[}" | sed 's/\] err=.*//' | tr ' ' '\n' | grep -c ':')"
if [ "$_n" -le 12 ] && [ "$_n" -ge 2 ]; then ok "30 young entries + 1 new: the carry is capped ($_n entries kept, at most 12)"; else bad "the carry is not capped: $_n entries"; fi
has "…and the newest is the one just noted (last)" "$R" ":$MBPT:$N2] err=[]"
has "…the newest of the old ones is kept" "$R" "0000000030"
hasnt "…and the OLDEST of them is the one that was dropped" "$R" "adhoc-0000000001 "

echo "── 5. a carga atravessa o exec do re-exec do sweep ──"
cat > "$TMP/round1.sh" <<'SH'
set -euo pipefail
source "$LIB"
gate_remote_note_spawn "$MBPT" "{\"session_name\":\"$N1\"}"
gate_remote_note_spawn "$MBPT" "{\"session_name\":\"$N2\"}"
exec "$BASHBIN" "$TMP/round2.sh"
SH
cat > "$TMP/round2.sh" <<'SH'
set -euo pipefail
source "$LIB"
gate_remote_pick_template
printf '%s/%s|%s' "$GATE_REMOTE_PICK_TEMPLATE" "$GATE_REMOTE_PICK_KIND" "$GATE_REMOTE_PICK_WHY"
SH
C5="$TMP/c5"; mkcity "$C5" 2; flag_hz "$C5"; flag_mbp "$C5"; sessions
R="$(env LIB="$LIB" TMP="$TMP" MBPT="$MBPT" N1="$N1" N2="$N2" BASHBIN=bash GC_CITY="$C5" GATE_SESSION_LIST_SHIM="$SHIM" FAKE_SHIM_JSON="$SJ" FAKE_MBP_LIST= bash "$TMP/round1.sh" 2>&1)"
case "$R" in "$HZT/node|"*"mbp full (node has 2 of 2 sessions"*) ok "round 1 notes 2 MBP spawns and execs; round 2 (a new process, the cache blind to both) sees the MBP FULL" ;; *) bad "the carry did not cross the exec: [$R]" ;; esac
R="$(env LIB="$LIB" TMP="$TMP" MBPT="$MBPT" N1="$N1" N2="$N2" BASHBIN=/bin/bash GC_CITY="$C5" GATE_SESSION_LIST_SHIM="$SHIM" FAKE_SHIM_JSON="$SJ" FAKE_MBP_LIST= /bin/bash "$TMP/round1.sh" 2>&1)"
case "$R" in "$HZT/node|"*"mbp full (node has 2 of 2 sessions"*) ok "…the same with BOTH rounds under /bin/bash (3.2) and set -euo pipefail" ;; *) bad "under /bin/bash 3.2 the carry did not cross the exec: [$R]" ;; esac
C5b="$TMP/c5b"; mkcity "$C5b" 2; flag_hz "$C5b"; flag_mbp "$C5b"
R="$(env LIB="$LIB" TMP="$TMP" MBPT="$MBPT" N1="$N1" N2="$N2" GC_CITY="$C5b" GATE_SESSION_LIST_SHIM="$SHIM" FAKE_SHIM_JSON="$SJ" FAKE_MBP_LIST= bash -c 'source "$LIB"; gate_remote_pick_template; printf "%s/%s" "$GATE_REMOTE_PICK_TEMPLATE" "$GATE_REMOTE_PICK_KIND"' 2>&1)"
eq "a NEW sweep (no inherited carry) trusts the cache alone: the MBP has room again" "$R" "$MBPT/node"

echo "── 6. o dispatcher: os DOIS pontos que abrem revisor remoto anotam o spawn, e a anotação nunca o derruba ──"
eq "exactly two call sites of gate_remote_note_spawn in the dispatcher (Step 7 and re-convene)" "$(grep -c 'gate_remote_note_spawn "\$GATE_REMOTE_PICK_TEMPLATE"' "$DISPATCHER" | tr -d ' ')" "2"
eq "…and no call without the guard that keeps a failing note from aborting under set -e" "$(grep 'gate_remote_note_spawn "\$GATE_REMOTE_PICK_TEMPLATE"' "$DISPATCHER" | grep -c '|| true')" "2"
GATE_DISPATCHER_LIB_ONLY=1 source "$DISPATCHER" || { echo "FATAL: could not source the dispatcher in lib-only mode"; exit 1; }
set +e
for _fn in respawn_reviewer_slot capture_spawn_err_tail gate_bounded_spawn; do type "$_fn" >/dev/null 2>&1 || { echo "FATAL: $_fn is not defined by the dispatcher"; exit 1; }; done
LOGF="$TMP/dispatcher.log"; : > "$LOGF"
log()  { printf 'LOG %s\n' "$*" >> "$LOGF"; }
warn() { printf 'WARN %s\n' "$*" >> "$LOGF"; }
err()  { printf 'ERR %s\n' "$*" >> "$LOGF"; }
SPAWNLOG="$TMP/spawn.calls"; NOTELOG="$TMP/note.calls"; BRANCH="fix/ga-demo"; BRANCH_SHA="0123456789abcdef0123456789abcdef01234567"; REQUIRED_REVIEWERS=1
MOCK_NODE=ok; MOCK_PICK=node; MOCK_NOTE_RC=0
gc() {
  [ "${1:-}" = "--city" ] && shift 2
  case "${1:-} ${2:-}" in
    "session new")
      printf '%s\n' "${3:-}" >> "$SPAWNLOG"
      case "${3:-}" in
        gate-reviewer-remote|gate-reviewer-remote-mini16|gate-reviewer-remote-mbp)
          case "$MOCK_NODE" in
            ok)   echo "{\"session_id\":\"ga-NODE\",\"session_name\":\"$N1\"}"; return 0 ;;
            fail) echo "gc session new: host is at its cap" >&2; return 1 ;;
          esac ;;
        gate-reviewer) echo '{"session_id":"ga-LOCAL","session_name":"gate-reviewer-LOCAL"}'; return 0 ;;
      esac ;;
    "session wake"|"session pin") return 0 ;;
  esac
  return 0
}
gate_remote_pick_template() {
  case "$MOCK_PICK" in
    node)     GATE_REMOTE_PICK_KIND=node;     GATE_REMOTE_PICK_TEMPLATE="$MBPT"; GATE_REMOTE_PICK_WHY="mock: room" ;;
    fallback) GATE_REMOTE_PICK_KIND=fallback; GATE_REMOTE_PICK_TEMPLATE=gate-reviewer; GATE_REMOTE_PICK_WHY="mock: full" ;;
    inert)    GATE_REMOTE_PICK_KIND=inert;    GATE_REMOTE_PICK_TEMPLATE=gate-reviewer; GATE_REMOTE_PICK_WHY="mock: off" ;;
  esac
  return 0
}
gate_remote_note_spawn() { printf '%s|%s\n' "$1" "$2" >> "$NOTELOG"; return "$MOCK_NOTE_RC"; }
SPAWNBLK="$(sed -n '/# SELFTEST-EXTRACT reviewer-spawn-node-first: BEGIN/,/# SELFTEST-EXTRACT reviewer-spawn-node-first: END/p' "$DISPATCHER")"
[ -n "$SPAWNBLK" ] && ok "located the node-first spawn block" || bad "node-first spawn block not found"
run_spawn() { # [bloco] → "<session id>|<rc>|<calls to note_spawn>"  (o bloco é o do dispatcher, ou o de um dispatcher mutado)
  local blk="${1:-$SPAWNBLK}"
  : > "$SPAWNLOG"; : > "$NOTELOG"; : > "$LOGF"; REVIEWER_TEMPLATE=(); SESSION_ID=""; SESSION_JSON=""
  ( set -eu
    GC_CITY="$TMP/none"; GATE_REMOTE_LIB_OK=1; i=1
    eval "$blk"
    printf '%s' "$SESSION_ID" ) > "$TMP/spawn.out" 2>"$TMP/spawn.err"
  local rc=$?
  printf '%s|rc=%s|notes=%s' "$(cat "$TMP/spawn.out")" "$rc" "$(tr '\n' ',' < "$NOTELOG")"
}
MOCK_NODE=ok; MOCK_PICK=node; MOCK_NOTE_RC=0
R="$(run_spawn)"; case "$R" in "ga-NODE|rc=0|notes=$MBPT|{\"session_id\":\"ga-NODE\",\"session_name\":\"$N1\"},") ok "Step 7: a node spawn that returned a session is noted ONCE, with the picked template and the spawn JSON" ;; *) bad "Step 7 node spawn: [$R]" ;; esac
MOCK_NODE=fail
R="$(run_spawn)"; eq "Step 7: the node spawn FAILS (falls back to local): nothing is noted" "$R" "ga-LOCAL|rc=0|notes="
MOCK_NODE=ok; MOCK_PICK=fallback
R="$(run_spawn)"; eq "Step 7: the pick says fallback (local reviewer): nothing is noted" "$R" "ga-LOCAL|rc=0|notes="
MOCK_PICK=inert
R="$(run_spawn)"; eq "Step 7: the pick is inert (flag off): nothing is noted" "$R" "ga-LOCAL|rc=0|notes="
MOCK_PICK=node; MOCK_NOTE_RC=7
R="$(run_spawn)"; eq "Step 7: a note that FAILS (rc 7) under set -e does not abort the block nor lose the session" "$R" "ga-NODE|rc=0|notes=$MBPT|{\"session_id\":\"ga-NODE\",\"session_name\":\"$N1\"},"
MOCK_NOTE_RC=0; unset -f gate_remote_note_spawn
R="$(run_spawn)"; eq "Step 7: a lib WITHOUT the function (version skew) does not abort the block either" "$R" "ga-NODE|rc=0|notes="
gate_remote_note_spawn() { printf '%s|%s\n' "$1" "$2" >> "$NOTELOG"; return "$MOCK_NOTE_RC"; }
BD_ASSIGN_FILE="$TMP/assign"; : > "$BD_ASSIGN_FILE"; COMMENTS_FILE="$TMP/comments.json"; echo '[]' > "$COMMENTS_FILE"
bd() {
  local _t _prev="" _bead="" _assignee="" _upd=0 _show=0 _cm=0
  for _t in "$@"; do
    [ "$_prev" = "update" ] && _bead="$_t"; [ "$_prev" = "show" ] && _bead="$_t"; [ "$_prev" = "--assignee" ] && _assignee="$_t"
    [ "$_t" = "update" ] && _upd=1; [ "$_t" = "show" ] && _show=1; [ "$_t" = "comments" ] && _cm=1
    _prev="$_t"
  done
  if [ "$_cm" = "1" ]; then cat "$COMMENTS_FILE"; return 0; fi
  if [ "$_upd" = "1" ] && [ -n "$_bead" ] && [ -n "$_assignee" ]; then echo "$_bead $_assignee" >> "$BD_ASSIGN_FILE"; return 0; fi
  if [ "$_show" = "1" ] && [ -n "$_bead" ]; then echo "{\"assignee\":\"$(awk -v b="$_bead" '$1==b{v=$2} END{print v}' "$BD_ASSIGN_FILE")\"}"; return 0; fi
  return 0
}
NUDGED="$TMP/nudged"; mkdir -p "$NUDGED"
gate_nudge() { printf '%s' "${2:-}" > "$NUDGED/$1"; return 0; }
TASK="$(printf 'QUALITY GATE REVIEW — You are reviewer 1 of 1 for branch: fix/ga-demo\nlens: CORRECTNESS\n'; head -c 3000 /dev/zero | tr '\0' 'd'; printf '\nbd -C "x" close "vb0"\n')"
jq -n --arg t "$TASK" '[{"id":"c1","issue_id":"vb","author":"gate","text":$t,"created_at":"2026-10-10T00:00:00Z"}]' > "$COMMENTS_FILE"
run_respawn() { # → "<new session id>|rc=<rc>|notes=..."
  : > "$SPAWNLOG"; : > "$NOTELOG"; : > "$LOGF"
  VERDICT_BEAD_IDS=(vb0); SESSION_IDS=(ga-old); REVIEW_TASKS=("$TASK"); REVIEWER_NUDGE_SENT=(1); REVIEWER_POINTER_OK=(1); REVIEWER_TASK_EMBEDDED=(1)
  REVIEWER_ACKED=(1); REVIEWER_PEEK_BASELINE=(x); REVIEWER_TEMPLATE=("")
  GC_CITY="$TMP/none"; GATE_REMOTE_LIB_OK=1
  respawn_reviewer_slot 0 >/dev/null 2>&1; local rc=$?
  printf '%s|rc=%s|notes=%s' "${SESSION_IDS[0]}" "$rc" "$(tr '\n' ',' < "$NOTELOG")"
}
MOCK_NODE=ok; MOCK_PICK=node; MOCK_NOTE_RC=0
R="$(run_respawn)"; case "$R" in "ga-NODE|rc=0|notes=$MBPT|{\"session_id\":\"ga-NODE\",\"session_name\":\"$N1\"},") ok "re-convene: a node replacement is noted ONCE, with the picked template and the spawn JSON" ;; *) bad "re-convene node spawn: [$R]" ;; esac
MOCK_NODE=fail
R="$(run_respawn)"; eq "re-convene: the node spawn FAILS (falls back to local): nothing is noted" "$R" "ga-LOCAL|rc=0|notes="
MOCK_NODE=ok; MOCK_PICK=fallback
R="$(run_respawn)"; eq "re-convene: the pick says fallback: nothing is noted" "$R" "ga-LOCAL|rc=0|notes="
MOCK_PICK=node; MOCK_NOTE_RC=7
R="$(run_respawn)"; case "$R" in "ga-NODE|rc=0|notes="*) ok "re-convene: a note that FAILS (rc 7) does not abort the replacement" ;; *) bad "re-convene with a failing note: [$R]" ;; esac

echo "── 7. mutantes: cada regra do conserto tem de reprovar quando é removida ──"
# Cada mutante tira UMA regra do código (a lib, ou o dispatcher) e roda um cenário que a exige. O cenário primeiro roda na lib REAL e tem de dar o resultado certo (o controle: sem ele, um mutante
# «morto» pode estar morto por outra razão); na lib mutada tem de dar outro. Uma mutação cujo alvo não está no código não prova nada e falha.
mutate() { # <nome> <arquivo-fonte> <velho> <novo> → caminho do arquivo mutado, ou NADA se <velho> não existe
  python3 -I - "$2" "$TMP/mut-$1.sh" "$3" "$4" <<'PY' || return 1
import sys
src, dst, old, new = sys.argv[1:5]
s = open(src, encoding="utf-8").read()
if old not in s:
    sys.exit("mutation target not found: " + repr(old[:90]))
open(dst, "w", encoding="utf-8").write(s.replace(old, new, 1))
PY
  printf '%s' "$TMP/mut-$1.sh"
}
kill_check() { # <rótulo> <cenário> <lib mutada> <resultado certo>
  local label="$1" fn="$2" mlib="$3" want="$4" real="" got=""
  if [ -z "$mlib" ]; then bad "mutant '$label': the mutation did not apply (its target is not in the code)"; return 0; fi
  real="$($fn "$LIB")"
  if [ "$real" != "$want" ]; then bad "mutant '$label': the scenario's control is wrong under the REAL code: expected [$want], got [$real]"; return 0; fi
  got="$($fn "$mlib")"
  if [ "$got" = "$want" ]; then bad "mutant '$label' SURVIVED (the suite does not notice the rule is gone): [$got]"; else ok "mutant '$label' killed ([$got] instead of [$want])"; fi
  return 0
}
TCAP_MBP="$(sed -n 's/^max_active_sessions *= *\([0-9][0-9]*\).*/\1/p' "$MBP_TOML" | head -n 1)"
S2="$TMP/s2"; mkcity "$S2" 2;  flag_hz "$S2"; flag_mbp "$S2"            # teto do host 2
S1="$TMP/s1"; mkcity "$S1" 1;  flag_hz "$S1"; flag_mbp "$S1"            # teto do host 1
ST="$TMP/st"; mkcity "$ST" 24; flag_hz "$ST"; flag_mbp "$ST"            # teto do host muito acima: só o do template ($TCAP_MBP) diz cheio
s_dedupe_running() { sessions "$(row start-pending "$N1")"; tk "$(pick_with "$1" "$S2" FAKE_MBP_LIST="$N1\n")"; }
s_creating()       { sessions "$(row creating "$N1")" "$(row start-pending "$N2")"; tk "$(pick_with "$1" "$S2" FAKE_MBP_LIST=)"; }
s_closed()         { sessions "$(row start-pending "$N1" "$MBPT" true)"; tk "$(pick_with "$1" "$S1" FAKE_MBP_LIST=)"; }
s_other_tpl()      { sessions "$(row start-pending gate-reviewer-adhoc-1 gate-reviewer)"; tk "$(pick_with "$1" "$S1" FAKE_MBP_LIST=)"; }
s_unreadable()     { tk "$(pick_with "$1" "$S2" FAKE_MBP_LIST= FAKE_SHIM_MODE=garbage)"; }
s_shim_rc()        { tk "$(pick_with "$1" "$S2" FAKE_MBP_LIST= FAKE_SHIM_MODE=fail)"; }
s_sum_total()      { sessions "$(row start-pending "$N1")" "$(row start-pending "$N2")"; tk "$(pick_with "$1" "$S2" FAKE_MBP_LIST=)"; }
s_sum_rem()        { local rows="" i=0; while [ "$i" -lt "$TCAP_MBP" ]; do i=$((i + 1)); rows="$rows $(row start-pending "gate-reviewer-remote-mbp-adhoc-$(printf '%010d' "$i")")"; done
                     # shellcheck disable=SC2086
                     sessions $rows; tk "$(pick_with "$1" "$ST" FAKE_MBP_LIST=)"; }
s_killswitch()     { sessions "$(row start-pending "$N1")" "$(row start-pending "$N2")"; tk "$(pick_with "$1" "$S2" FAKE_MBP_LIST= GATE_REMOTE_COUNT_PENDING=0)"; }
s_carry_sum()      { sessions; tk "$(pick_with "$1" "$S2" FAKE_MBP_LIST= GATE_REMOTE_SWEEP_SPAWNS="$(ent 20 "$MBPT" "$N1") $(ent 5 "$MBPT" "$N2")")"; }
s_carry_running()  { sessions; tk "$(pick_with "$1" "$S2" FAKE_MBP_LIST="$N1\n" GATE_REMOTE_SWEEP_SPAWNS="$(ent 20 "$MBPT" "$N1")")"; }
s_carry_cache()    { sessions "$(row start-pending "$N1")"; tk "$(pick_with "$1" "$S2" FAKE_MBP_LIST= GATE_REMOTE_SWEEP_SPAWNS="$(ent 20 "$MBPT" "$N1")")"; }
s_carry_active()   { sessions "$(row active "$N1")"; tk "$(pick_with "$1" "$S1" FAKE_MBP_LIST= GATE_REMOTE_SWEEP_SPAWNS="$(ent 20 "$MBPT" "$N1")")"; }
s_carry_old()      { sessions; tk "$(pick_with "$1" "$S1" FAKE_MBP_LIST= GATE_REMOTE_SWEEP_SPAWNS="$(ent 600 "$MBPT" "$N1")")"; }
s_carry_tpl()      { sessions; tk "$(pick_with "$1" "$S1" FAKE_MBP_LIST= GATE_REMOTE_SWEEP_SPAWNS="$(ent 20 "$M16T" gate-reviewer-remote-mini16-adhoc-0000000001)")"; }
s_carry_malformed() { sessions; tk "$(pick_with "$1" "$S2" FAKE_MBP_LIST= GATE_REMOTE_SWEEP_SPAWNS="$(ent 20 "$MBPT" "$N2") garbage")"; }
w_prune()          { local r; r="$(NLIB="$1" noted "$MBPT" "{\"session_name\":\"$N2\"}" GATE_REMOTE_SWEEP_SPAWNS="$(ent 5000 "$MBPT" "$N1")")"; case "$r" in *"$N1"*) echo kept-the-expired ;; *) echo pruned ;; esac; }
w_cap()            { local many="" i=0 r n; while [ "$i" -lt 30 ]; do i=$((i + 1)); many="${many:+$many }$(ent $((40 - i)) "$MBPT" "gate-reviewer-remote-mbp-adhoc-$(printf '%010d' "$i")")"; done
                     r="$(NLIB="$1" noted "$MBPT" "{\"session_name\":\"$N2\"}" GATE_REMOTE_SWEEP_SPAWNS="$many")"; n="$(printf '%s' "${r#*var=[}" | sed 's/\] err=.*//' | tr ' ' '\n' | grep -c ':')"
                     if [ "$n" -le 12 ]; then echo capped; else echo uncapped; fi; }
w_name()           { local r; r="$(NLIB="$1" noted "$MBPT" '{"session_name":"a b"}')"; case "$r" in "rc=0 var=[<unset>]"*) echo refused ;; *) echo accepted ;; esac; }
w_export()         { local r; r="$(NLIB="$1" noted "$MBPT" "{\"session_name\":\"$N1\"}")"; case "$r" in "rc=0 var=[<unset>]"*) echo not-exported ;; *) echo exported ;; esac; }

# a contagem do cache (o contrato travado em gate-is8j8xp2-pending-count.selftest.sh): cada regra do código que a faz
MLIB="$(mutate m-dedupe-running "$LIB" 'select(. as $x | ($r | any(. == $x)) | not)] | unique | length) as $named' 'select(true)] | unique | length) as $named')"
kill_check "a pending session already in list-running is counted a 2nd time" s_dedupe_running "$MLIB" "$MBPT/node"
MLIB="$(mutate m-creating "$LIB" 'select(.state == "creating" or .state == "start-pending")' 'select(.state == "start-pending")')"
kill_check "'creating' is not read as 'not started yet'" s_creating "$MLIB" "$HZT/node"
MLIB="$(mutate m-closed "$LIB" 'select(.closed != true)' 'select(true)')"
kill_check "a CLOSED pending session still counts" s_closed "$MLIB" "$MBPT/node"
MLIB="$(mutate m-template "$LIB" 'select((.template == $t) or (.agent_name == $t))' 'select(true)')"
kill_check "pending sessions of ANY template count against this host" s_other_tpl "$MLIB" "$MBPT/node"
MLIB="$(mutate m-unreadable-zero "$LIB" "''|*[!0-9]*) printf 'unknown:session list unreadable (the cache shim answered, but not with a session list)' ;;" "''|*[!0-9]*) printf '0' ;;")"
kill_check "a shim answer that is not a session list reads as 0 pending" s_unreadable "$MLIB" "gate-reviewer/fallback"
MLIB="$(mutate m-rc-zero "$LIB" $'*) printf \'unknown:session list unreadable (the cache shim said rc=%s)\' "$rc"; return 0 ;;' $'*) printf \'0\'; return 0 ;;')"
kill_check "a shim that fails (rc 1) reads as 0 pending" s_shim_rc "$MLIB" "gate-reviewer/fallback"
MLIB="$(mutate m-sum-total "$LIB" 'total=$((total + pend)); rem=$((rem + pend))' 'rem=$((rem + pend))')"
kill_check "the pending are not added to the host total (the host cap and the RAM slot cap never see them)" s_sum_total "$MLIB" "$HZT/node"
MLIB="$(mutate m-sum-rem "$LIB" 'total=$((total + pend)); rem=$((rem + pend))' 'total=$((total + pend))')"
kill_check "the pending are not added to the template count (the template cap never sees them)" s_sum_rem "$MLIB" "$HZT/node"
MLIB="$(mutate m-killswitch "$LIB" 'if [ "${GATE_REMOTE_COUNT_PENDING-1}" = "1" ]; then' 'if true; then')"
kill_check "GATE_REMOTE_COUNT_PENDING=0 does not switch the count off" s_killswitch "$MLIB" "$MBPT/node"
# a carga do sweep
MLIB="$(mutate m-carry-sum "$LIB" '| $named + $anon + $blind' '| $named + $anon')"
kill_check "the carry is read but never added" s_carry_sum "$MLIB" "$HZT/node"
MLIB="$(mutate m-carry-running "$LIB" '($r | any(. == $x)) or ($listed | any(. == $x))' '($listed | any(. == $x))')"
kill_check "a carried session that is already in list-running is counted again" s_carry_running "$MLIB" "$MBPT/node"
MLIB="$(mutate m-carry-cache "$LIB" '($r | any(. == $x)) or ($listed | any(. == $x))' '($r | any(. == $x))')"
kill_check "a carried session the cache lists as pending is counted twice" s_carry_cache "$MLIB" "$MBPT/node"
kill_check "a carried session the cache lists as ACTIVE still counts (the cache does not win)" s_carry_active "$MLIB" "$MBPT/node"
MLIB="$(mutate m-carry-age "$LIB" '      [ $(( now - 10#$ep )) -le "$cwin" ] || continue' '      true')"
kill_check "a carried spawn never expires" s_carry_old "$MLIB" "$MBPT/node"
MLIB="$(mutate m-carry-tpl "$LIB" '[ "$et" = "$tpl" ] || continue' 'true')"
kill_check "the carry of ANOTHER template counts against this one" s_carry_tpl "$MLIB" "$MBPT/node"
MLIB="$(mutate m-carry-malformed "$LIB" $'[ -n "$f" ] || { printf \'unknown:pending sessions unreadable (GATE_REMOTE_SWEEP_SPAWNS has a malformed entry)\'; return 0; }' '[ -n "$f" ] || continue')"
kill_check "a malformed carry entry is skipped instead of making the count unknown" s_carry_malformed "$MLIB" "gate-reviewer/fallback"
# o escritor
MLIB="$(mutate m-w-prune "$LIB" $'    [ $(( now - 10#$ep )) -le "$cwin" ] || continue\n    kept=' $'    kept=')"
kill_check "gate_remote_note_spawn keeps the expired entries" w_prune "$MLIB" "pruned"
MLIB="$(mutate m-w-cap "$LIB" 'tail -n 11' 'tail -n 999')"
kill_check "gate_remote_note_spawn does not cap the carry" w_cap "$MLIB" "capped"
MLIB="$(mutate m-w-name "$LIB" $'\'\'|*[!A-Za-z0-9_.-]*) _gate_remote_mini16_say "pending carry: the $tpl spawn came back' $'\'\') _gate_remote_mini16_say "pending carry: the $tpl spawn came back')"
kill_check "gate_remote_note_spawn accepts a name that is not a plain token" w_name "$MLIB" "refused"
MLIB="$(mutate m-w-export "$LIB" '  export GATE_REMOTE_SWEEP_SPAWNS' '  :')"
kill_check "gate_remote_note_spawn does not EXPORT (the next round never sees the carry)" w_export "$MLIB" "exported"
# o dispatcher: o gancho do Step 7 (o da re-convocação é guardado pela contagem estática da seção 6)
MD="$(mutate m-hook7 "$DISPATCHER" '        gate_remote_note_spawn "$GATE_REMOTE_PICK_TEMPLATE" "$SESSION_JSON" || true' '        :')"
if [ -z "$MD" ]; then bad "mutant 'the Step 7 hook is removed': the mutation did not apply"; else
  MBLK="$(sed -n '/# SELFTEST-EXTRACT reviewer-spawn-node-first: BEGIN/,/# SELFTEST-EXTRACT reviewer-spawn-node-first: END/p' "$MD")"
  MOCK_NODE=ok; MOCK_PICK=node; MOCK_NOTE_RC=0
  R_GOOD="$(run_spawn)"; R_MUT="$(run_spawn "$MBLK")"
  if [ "$R_GOOD" != "$R_MUT" ] && [ "$R_MUT" = "ga-NODE|rc=0|notes=" ]; then ok "mutant 'the Step 7 hook is removed' killed (no note: [$R_MUT])"; else bad "mutant 'the Step 7 hook is removed' SURVIVED: good=[$R_GOOD] mutant=[$R_MUT]"; fi
fi

echo
if [ "$FAIL" -ne 0 ]; then
  echo "── the first failing assertions ──"
  sed 's/^/  ✗ /' "$RECAP" | cut -c1-150
fi
echo "gate-is8j8xp2-sweep-carry selftest: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
