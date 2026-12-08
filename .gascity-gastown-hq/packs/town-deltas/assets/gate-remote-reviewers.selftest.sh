#!/usr/bin/env bash
# gate-remote-reviewers.selftest.sh (ga-2hd02v.1.9) — o gate abre o revisor no nó Hetzner primeiro e no mini só se o nó não puder
#
# Contents: 0 compile-guard · 1 flag (3 estados) · 2 nó (room/full/unready/unknown) · 2f o MBP entre o 16 e o Hetzner (ga-2wsr0pn) · 3 Bash 3.2 · 4 dispatcher (carga, spawn node-first,
# re-convocação, ponteiro desligado no slot remoto) · 5 template/prompt/nomes · 5d o template do MBP · 5b o `decide()` do atalho · 6 mutantes
#
# Prova a ESCOLHA e a COSTURA, com `gc`, `bd` e o `gc-session-ssh` de mentira: nada abre sessão, nada fala com o nó. NÃO prova que um
# revisor do nó termina uma revisão nem que o veredito bate com o do local: isso só se mede com o nó ligado (runbook, "Provar").
# Roda sem Dolt, sem launchd, sem rede. Sai 0 sse toda asserção vale.

set -uo pipefail

SELF_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
CITY_SRC="$(cd "$SELF_DIR/../../.." && pwd)"
LIB="$SELF_DIR/gate-remote-reviewers.lib.sh"
DISPATCHER="${DISPATCHER_UNDER_TEST:-$SELF_DIR/quality-gate-dispatcher.sh}"
LOCAL_PROMPT="$CITY_SRC/agents/gate-reviewer/prompt.template.md"
REMOTE_PROMPT="$CITY_SRC/agents/gate-reviewer-remote/prompt.template.md"
REMOTE_TOML="$CITY_SRC/agents/gate-reviewer-remote/agent.toml"
M16T=gate-reviewer-remote-mini16
MINI16_TOML="$CITY_SRC/agents/$M16T/agent.toml"
MINI16_PROMPT="$CITY_SRC/agents/$M16T/prompt.template.md"
MBPT=gate-reviewer-remote-mbp
MBP_TOML="$CITY_SRC/agents/$MBPT/agent.toml"
MBP_PROMPT="$CITY_SRC/agents/$MBPT/prompt.template.md"

PASS=0
FAIL=0
ok()  { echo "  ✓ $*"; PASS=$((PASS+1)); }
bad() { echo "  ✗ $*"; FAIL=$((FAIL+1)); }
eq()  { if [ "$2" = "$3" ]; then ok "$1 (=$2)"; else bad "$1: expected [$3], got [$2]"; fi; }
has() { case "$2" in *"$3"*) ok "$1" ;; *) bad "$1 — [$3] not in [$2]" ;; esac; }
hasF() { if grep -qF -- "$2" "$1"; then ok "$3"; else bad "$3 — not found: $2"; fi; }

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

echo "── 0. compile-guard ──"
for _f in "$LIB" "$DISPATCHER"; do
  if bash -n "$_f" 2>/dev/null; then ok "$(basename "$_f"): bash -n clean"; else bad "$(basename "$_f"): bash -n FAILED"; fi
  if /bin/bash -n "$_f" 2>/dev/null; then ok "$(basename "$_f"): system bash -n clean"; else bad "$(basename "$_f"): system bash -n FAILED"; fi
done

# ── fixtures ───────────────────────────────────────────────────────────────────────────────────────────────────
# mkcity <dir>: a throwaway city with a good host config, the real agent.toml, a fake provider and NO flag.
mkcity() {
  local c="$1"
  mkdir -p "$c/.gc" "$c/scripts" "$c/agents/gate-reviewer-remote"
  cp "$REMOTE_TOML" "$c/agents/gate-reviewer-remote/agent.toml"
  cat > "$c/.gc/session-ssh.json" <<'JSON'
{"default_host":"hetzner","hosts":{"hetzner":{"ssh":"hetzner-teste","cap":4,"remote_root":"/r","remote_home":"/h","real_sessions_released_by":"mayor test","worktree_rigs":{"dog":"gascity","gate-reviewer":"gascity"}}}}
JSON
  cat > "$c/scripts/gc-session-ssh" <<'SH'
#!/bin/sh
echo "$*" >> "${FAKE_SSH_LOG:-/dev/null}"
if [ "$1" = gate ] && [ "${2:-}" = mbp ]; then  # `gate mbp`: a regra de presenca do MBP (ga-2wsr0pn); FAKE_MBP_GATE_MODE escolhe a resposta. So a regra de presenca devolve slot_cap numerico (o freio do 16 e o host sem regra devolvem null)
  case "${FAKE_MBP_GATE_MODE:-ok}" in
    ok)        echo '{"cap":4,"host":"mbp","mem_free_pct":60,"ok":true,"reason":"Athos fora e MBP saudavel","slot_cap":4}' ;;
    slot1)     echo '{"cap":4,"host":"mbp","mem_free_pct":60,"ok":true,"reason":"Athos fora e MBP saudavel","slot_cap":1}' ;;
    slot2)     echo '{"cap":4,"host":"mbp","mem_free_pct":60,"ok":true,"reason":"Athos fora e MBP saudavel","slot_cap":2}' ;;
    slot9)     echo '{"cap":4,"host":"mbp","mem_free_pct":60,"ok":true,"reason":"Athos fora e MBP saudavel","slot_cap":9}' ;;
    athos)     echo '{"cap":4,"host":"mbp","ok":false,"reason":"Athos esta no MBP (presenca=em_uso, motivo=teclado)","slot_cap":null}'; exit 1 ;;
    norule)    echo '{"cap":4,"host":"mbp","ok":true,"reason":"este host nao tem regra de presenca","slot_cap":null}' ;;
    slot0)     echo '{"cap":4,"host":"mbp","ok":true,"reason":"Athos fora e MBP saudavel","slot_cap":0}' ;;
    slotfrac)  echo '{"cap":4,"host":"mbp","ok":true,"reason":"Athos fora e MBP saudavel","slot_cap":1.5}' ;;
    slottext)  echo '{"cap":4,"host":"mbp","ok":true,"reason":"Athos fora e MBP saudavel","slot_cap":"4"}' ;;
    otherhost) echo '{"cap":4,"host":"hetzner","mem_free_pct":60,"ok":true,"reason":"Athos fora e MBP saudavel","slot_cap":4}' ;;
    okrc1)     echo '{"cap":4,"host":"mbp","ok":true,"reason":"Athos fora e MBP saudavel","slot_cap":4}'; exit 1 ;;   # tudo certo MENOS o rc: so o codigo de saida o distingue de `ok`
    falserc0)  echo '{"cap":4,"host":"mbp","ok":false,"reason":"x","slot_cap":null}' ;;
    rc2)       echo '{"ok":null,"reason":"dry-run: nao consultei a presenca","slot_cap":null}'; exit 2 ;;
    garbage)   echo "Welcome to macOS" ;;
    empty)     : ;;
    hang)      exec sleep 8 ;;
  esac
  exit 0
fi
if [ "$1" = gate ]; then  # `gate <host>`: o freio do mini 16 (ga-o3jae1a); FAKE_GATE_MODE escolhe a resposta
  case "${FAKE_GATE_MODE:-ok}" in
    ok)      echo '{"admission":true,"cap":3,"host":"mini16","ok":true,"reason":"host com folga","slot_cap":null}' ;;
    brake)   echo '{"admission":true,"cap":3,"host":"mini16","ok":false,"reason":"freio: job de navegador rodando com memoria livre 17% < 20%","slot_cap":null}'; exit 1 ;;
    noadm)   echo '{"cap":3,"host":"mini16","ok":true,"reason":"este host nao tem regra de presenca","slot_cap":null}' ;;
    okrc1)   echo '{"admission":true,"ok":true}'; exit 1 ;;
    rc2)     echo '{"admission":true,"ok":null,"reason":"dry-run"}'; exit 2 ;;
    garbage) echo "Welcome to macOS" ;;
    empty)   : ;;
    hang)    exec sleep 8 ;;
  esac
  exit 0
fi
case "${FAKE_SSH_MODE:-room}" in
  room)    echo dog-remote-adhoc-aaaaaaaaaa ;;
  empty)   : ;;
  full4)   printf 'dog-remote-adhoc-1\nwa-worker-remote-2\nx-3\ny-4\n' ;;
  revn)    i=0; while [ "$i" -lt "${FAKE_REV_N:-0}" ]; do i=$((i + 1)); printf 'gate-reviewer-remote-adhoc-%010d\n' "$i"; done ;;
  byhost)  # the real provider: GC_SSH_HOST names ONE host (a host that is not in the config is refused); without it EVERY host of the config answers
    case "${GC_SSH_HOST:-}" in
      hetzner) printf 'dog-remote-adhoc-1\n' ;;
      mbp)     [ -z "${FAKE_MBP_DOWN:-}" ] || { echo "ssh: connect to host athoss-macbook-pro: Operation timed out" >&2; exit 1; }
               if [ -n "${FAKE_MBP_LIST+x}" ]; then printf '%b' "$FAKE_MBP_LIST"; else printf 'wa-worker-remote-mbp-1\nwa-worker-remote-mbp-2\n'; fi ;;
      mini16)  [ -z "${FAKE_M16_DOWN:-}" ] || { echo "ssh: connect to host mini-16: Operation timed out" >&2; exit 1; }; printf '%b' "${FAKE_M16_LIST:-}" ;;
      '')      printf 'dog-remote-adhoc-1\nwa-worker-remote-mbp-1\nwa-worker-remote-mbp-2\n' ;;
      *)       echo "host '$GC_SSH_HOST' is not in the config" >&2; exit 1 ;;
    esac ;;
  down)    echo "ssh: connect to host hetzner-teste port 22: Operation timed out" >&2; exit 1 ;;
  garbage) echo "Welcome to Ubuntu 24.04 - some banner" ;;
  partial) echo dog-remote-adhoc-aaaaaaaaaa; echo "second host unreachable" >&2; exit 1 ;;
  hang)    exec sleep 8 ;;
esac
SH
  chmod +x "$c/scripts/gc-session-ssh"
  # `hetzner-claude.py gate` de mentira (ga-2hd02v.7): o modo vem de FAKE_CLAUDE_MODE (padrão ok) e cada chamada deixa seus argumentos em FAKE_CLAUDE_LOG. ASCII de propósito.
  cat > "$c/scripts/hetzner-claude.py" <<'PY'
import os, sys, time
mode, log = os.environ.get("FAKE_CLAUDE_MODE", "ok"), os.environ.get("FAKE_CLAUDE_LOG")
if log:
    open(log, "a").write(" ".join(sys.argv[1:]) + "\n")
out = {"ok": ("ok", 0),
       "quota": ("blocked: quota: sem cota: You've hit your weekly limit - resets Oct 22, 4pm (UTC) (renova em 2026-10-22T16:00:00Z)", 1),
       "loggedout": ("blocked: logged-out: servidor sem login (claude auth status: loggedIn=false)", 1),
       "expired": ("blocked: expired: login nao vale: Not logged in", 1),
       "unreachable": ("blocked: unreachable: ssh nao chegou ao servidor", 1),
       "unknown": ("blocked: unknown: erro interno: OSError", 1),
       "garbage": ("Welcome to Ubuntu 24.04 - some banner", 0),
       "okrc1": ("ok", 1),
       "okmore": ("ok, mas nao tenho certeza", 0),
       "rc2": ("", 2),
       "empty": ("", 0)}
if mode == "hang":  # um gate que demora e, se esperarem por ele, acaba dizendo ok: só o prazo da lib impede o remoto
    time.sleep(8)
    print("ok")
    sys.exit(0)
if mode == "crash":
    raise RuntimeError("bug futuro")
text, rc = out[mode]
if text:
    print(text)
sys.exit(rc)
PY
}
flag_on()  { : > "$1/.gc/gate-remote-reviewers.on"; }
flag16()   { : > "$1/.gc/gate-remote-mini16.on"; }
# add_mini16 <city>: o bloco `mini16` como o instalador o grava (ga-svly3kb.2.2.1 + o freio) e o agent.toml do template do 16; a bandeira NÃO entra (flag16)
add_mini16() { cfg_edit "$1" "d['hosts']['mini16']={'ssh':'athos@mini-16','cap':3,'remote_root':'/Users/athos/gt-remote/bundle','remote_home':'/Users/athos','real_sessions_released_by':'mayor test','worktree_rigs':{'gate-reviewer':'gascity'},'admission':{'brake_mem_free_pct':20,'disk_min_gb':15,'browser_procs':['x.js']}}"
  mkdir -p "$1/agents/$M16T"; cp "$MINI16_TOML" "$1/agents/$M16T/agent.toml"; }
flagmbp()  { : > "$1/.gc/gate-remote-mbp.on"; }
# add_mbp_rev <city>: the `mbp` block as the live config will hold it for the reviewer (ga-2wsr0pn): a laptop with the presence rule, cap 4, `gate-reviewer` in worktree_rigs (the role the start needs) and the release stamp;
# plus the agent.toml of the MBP template. The flag does NOT come with it (flagmbp). Unlike add_mbp (below: a block with no rigs and no stamp), this one is READY.
add_mbp_rev() { cfg_edit "$1" "d['hosts']['mbp']={'ssh':'athos@athoss-macbook-pro','cap':4,'remote_root':'/Users/athos/gt-remote/bundle','remote_home':'/Users/athos','mini_home':'/Users/athos','path_extra':['/opt/homebrew/bin'],'session_env':{'path':['/usr/bin','/bin'],'claude':'/Users/athos/.local/bin/claude'},'presence_gate':True,'sleeps':True,'guard_layer':'session','real_sessions_released_by':'mayor test','worktree_rigs':{'gate-reviewer':'gascity','wa-worker':'whatsapp_automation'}}"
  mkdir -p "$1/agents/$MBPT"; cp "$MBP_TOML" "$1/agents/$MBPT/agent.toml" 2>/dev/null || bad "add_mbp_rev: the MBP template $MBP_TOML cannot be copied (the dispatcher's set -e would abort the whole suite here)"; }
# add_mbp <city>: the `mbp` block in the shape docs/runbooks/gc-session-ssh.md gives it (the one that entered the live config on 8/11 22:53 BRT): a laptop that
# sleeps, with NO worktree_rigs and NO real_sessions_released_by, so any fact read from it instead of from the default host says `unready`.
add_mbp() { cfg_edit "$1" "d['hosts']['mbp']={'ssh':'athos@athoss-macbook-pro','cap':2,'remote_root':'/Users/athos/gt-remote/bundle','remote_home':'/Users/athos','mini_home':'/Users/athos','path_extra':['/opt/homebrew/bin'],'session_env':{'path':['/usr/bin','/bin'],'claude':'/Users/athos/.local/bin/claude'},'presence_gate':True,'sleeps':True,'gui_agent':True}"; }
cfg_edit() { python3 -I - "$1/.gc/session-ssh.json" "$2" <<'PY'
import json, sys
p, expr = sys.argv[1], sys.argv[2]
d = json.load(open(p)); h = d["hosts"]["hetzner"]
exec(expr)
json.dump(d, open(p, "w"))
PY
}

# pick <lib> <city> [KEY=VAL ...] → "<template>|<kind>|<why>" run under the dispatcher's own strict mode.
pick() {
  local lib="$1" city="$2"; shift 2
  ( env GC_CITY="$city" "$@" bash -c 'set -euo pipefail; source "$0"; gate_remote_pick_template; printf "%s|%s|%s" "$GATE_REMOTE_PICK_TEMPLATE" "$GATE_REMOTE_PICK_KIND" "$GATE_REMOTE_PICK_WHY"' "$lib" 2>&1 )
}
tpl()  { printf '%s' "${1%%|*}"; }
kind() { local r="${1#*|}"; printf '%s' "${r%%|*}"; }

C="$TMP/city"; mkcity "$C"

echo "── 1. the flag: on / off / UNREADABLE (three states, only 'on' looks at the node) ──"
R="$(pick "$LIB" "$C")";                                   eq "no flag → local" "$(tpl "$R")" "gate-reviewer"; eq "…and says nothing (inert)" "$(kind "$R")" "inert"
flag_on "$C"
R="$(pick "$LIB" "$C")";                                   eq "flag on + node has room → the REMOTE template" "$(tpl "$R")" "gate-reviewer-remote"; eq "…kind=node" "$(kind "$R")" "node"
rm -f "$C/.gc/gate-remote-reviewers.on"; ln -s "$TMP/nowhere" "$C/.gc/gate-remote-reviewers.on"
R="$(pick "$LIB" "$C")";                                   eq "flag is a broken link (cannot tell) → local" "$(tpl "$R")" "gate-reviewer"; eq "…kind=fallback, not inert (the log must say it)" "$(kind "$R")" "fallback"; has "…and names the cause" "$R" "UNREADABLE"
rm -f "$C/.gc/gate-remote-reviewers.on"; flag_on "$C"
if [ "$(id -u)" != "0" ]; then
  chmod 000 "$C/.gc/gate-remote-reviewers.on"
  R="$(pick "$LIB" "$C")";                                 eq "flag exists but cannot be read → local, kind=fallback" "$(tpl "$R")/$(kind "$R")" "gate-reviewer/fallback"
  chmod 644 "$C/.gc/gate-remote-reviewers.on"
else ok "(running as root: the chmod 000 case is not meaningful, skipped)"; fi
C2="$TMP/city-nogc"; mkcity "$C2"; flag_on "$C2"; rm -f "$C2/.gc/gate-remote-reviewers.on"; mv "$C2/.gc" "$C2/.gc.away"
R="$(pick "$LIB" "$C2")";                                  eq "the .gc folder cannot be seen → local, kind=fallback" "$(tpl "$R")/$(kind "$R")" "gate-reviewer/fallback"
R="$(pick "$LIB" "" GATE_REMOTE_FLAG_FILE="")";            eq "GC_CITY empty and no override → local, kind=fallback" "$(tpl "$R")/$(kind "$R")" "gate-reviewer/fallback"

echo "── 2. the node: room / full / unready / UNKNOWN (unknown is never room) ──"
SSHLOG="$TMP/ssh.log"; : > "$SSHLOG"
R="$(pick "$LIB" "$C" FAKE_SSH_MODE=room FAKE_SSH_LOG="$SSHLOG")"; eq "one session on the node (cap 4) → room → remote" "$(tpl "$R")" "gate-reviewer-remote"
eq "the question asked is exactly 'list-running'" "$(cat "$SSHLOG")" "list-running"
R="$(pick "$LIB" "$C" FAKE_SSH_MODE=empty)";   eq "empty list with rc 0 = nobody there = room" "$(tpl "$R")" "gate-reviewer-remote"
R="$(pick "$LIB" "$C" FAKE_SSH_MODE=full4)";   eq "4 of 4 sessions on the node → local" "$(tpl "$R")/$(kind "$R")" "gate-reviewer/fallback"; has "…and says full" "$R" "full"
# The TEMPLATE cap is read from the real agent.toml, not written here: the Mayor moves it (2 → 3 in ga-yjrg7n6 → 7 in b4146d8f1, 01/11) and the copy of the
# number that lived in this file turned the suite red when he did (3 assertions, untouched since 29/10). The host cap is raised far above it, so only the
# template cap can answer `full`.
TCAP="$(sed -n 's/^max_active_sessions *= *\([0-9][0-9]*\).*/\1/p' "$REMOTE_TOML" | head -n 1)"
case "$TCAP" in ''|*[!0-9]*|0|1) bad "the template cap could not be read from $REMOTE_TOML (got [$TCAP])"; TCAP=3 ;; esac
mkcity "$TMP/capc"; flag_on "$TMP/capc"; cfg_edit "$TMP/capc" "h.__setitem__('cap',$((TCAP + 20)))"
R="$(pick "$LIB" "$TMP/capc" FAKE_SSH_MODE=revn FAKE_REV_N=$((TCAP - 1)))"; eq "$((TCAP - 1)) of $TCAP remote reviewers (host far from full) → still room → remote (ga-yjrg7n6: at the old cap, 2 of 2 → local)" "$(tpl "$R")/$(kind "$R")" "gate-reviewer-remote/node"
R="$(pick "$LIB" "$TMP/capc" FAKE_SSH_MODE=revn FAKE_REV_N=$TCAP)";     eq "$TCAP of $TCAP remote reviewers (host far from full) → local by the TEMPLATE cap" "$(tpl "$R")/$(kind "$R")" "gate-reviewer/fallback"; has "…and says which cap" "$R" "node has $TCAP of $TCAP gate-reviewer-remote sessions"
R="$(pick "$LIB" "$C" FAKE_SSH_MODE=down)";    eq "host unreachable (rc 1) → local, NOT room" "$(tpl "$R")" "gate-reviewer"; has "…says unknown" "$R" "unknown"
R="$(pick "$LIB" "$C" FAKE_SSH_MODE=partial)"; eq "partial list + rc 1 (one host answered, another did not) → local" "$(tpl "$R")" "gate-reviewer"
R="$(pick "$LIB" "$C" FAKE_SSH_MODE=garbage)"; eq "a line that is not a session name → local" "$(tpl "$R")" "gate-reviewer"
T0=$(date +%s)
R="$(pick "$LIB" "$C" FAKE_SSH_MODE=hang GATE_REMOTE_PROBE_SECS=1)"; T1=$(date +%s)
eq "a probe that hangs → local" "$(tpl "$R")" "gate-reviewer"; has "…says it timed out" "$R" "timed out"
if [ $((T1 - T0)) -le 5 ]; then ok "…and the dispatcher waited $((T1 - T0))s, not the 8s the probe wanted"; else bad "the probe was not bounded: $((T1 - T0))s"; fi
case "$(sed -n 's/^GATE_REMOTE_PROBE_SECS="\${GATE_REMOTE_PROBE_SECS:-\([0-9]*\)}"/\1/p' "$LIB")" in 30) ok "default probe bound is 30 s" ;; *) bad "default probe bound changed or unreadable" ;; esac
rm -f "$C/scripts/gc-session-ssh"
R="$(pick "$LIB" "$C")";                       eq "the provider script is missing → local" "$(tpl "$R")" "gate-reviewer"; has "…says unknown" "$R" "unknown"
mkcity "$TMP/city-b"; flag_on "$TMP/city-b"; C="$TMP/city-b"
# the host config: every unreadable cap is unknown, never an invented one
for _case in "d['hosts']['hetzner'].pop('cap')|cap missing" "h.__setitem__('cap','4')|cap is text" "h.__setitem__('cap',-1)|cap negative" "h.__setitem__('cap',1.5)|cap fractional" \
             "d.__setitem__('hosts',{})|no hosts" "d.__setitem__('hosts',[1])|hosts is not an object" "d.__setitem__('default_host','nope')|default host not in config" \
             "d['hosts'].__setitem__('other',dict(h)); d.pop('default_host')|two hosts, no default_host and no GC_SSH_HOST (with a default_host it is decided: section 2c)"; do
  mkcity "$TMP/c3"; flag_on "$TMP/c3"; cfg_edit "$TMP/c3" "${_case%%|*}"
  R="$(pick "$LIB" "$TMP/c3")"; eq "config: ${_case##*|} → local" "$(tpl "$R")/$(kind "$R")" "gate-reviewer/fallback"
done
mkcity "$TMP/c3"; flag_on "$TMP/c3"; cfg_edit "$TMP/c3" "d['hosts'].__setitem__('other',dict(h))"
R="$(pick "$LIB" "$TMP/c3" GC_SSH_HOST=hetzner)"; eq "…but two hosts WITH GC_SSH_HOST naming one → that host's cap decides → remote" "$(tpl "$R")" "gate-reviewer-remote"
mkcity "$TMP/c3"; flag_on "$TMP/c3"; printf '{not json' > "$TMP/c3/.gc/session-ssh.json"
R="$(pick "$LIB" "$TMP/c3")";                  eq "config is not JSON → local" "$(tpl "$R")" "gate-reviewer"
mkcity "$TMP/c3"; flag_on "$TMP/c3"; rm -f "$TMP/c3/.gc/session-ssh.json"
R="$(pick "$LIB" "$TMP/c3")";                  eq "config is missing → local" "$(tpl "$R")" "gate-reviewer"
mkcity "$TMP/c3"; flag_on "$TMP/c3"; cfg_edit "$TMP/c3" "h.pop('real_sessions_released_by')"
R="$(pick "$LIB" "$TMP/c3")";                  eq "host without real_sessions_released_by → local" "$(tpl "$R")/$(kind "$R")" "gate-reviewer/fallback"; has "…says unready (the start would be refused)" "$R" "unready"
mkcity "$TMP/c3"; flag_on "$TMP/c3"; cfg_edit "$TMP/c3" "h['worktree_rigs'].pop('gate-reviewer')"
R="$(pick "$LIB" "$TMP/c3")";                  eq "host whose worktree_rigs has no gate-reviewer → local, no spawn attempted" "$(tpl "$R")/$(kind "$R")" "gate-reviewer/fallback"; has "…says unready" "$R" "unready"
mkcity "$TMP/c3"; flag_on "$TMP/c3"; rm -f "$TMP/c3/agents/gate-reviewer-remote/agent.toml"
R="$(pick "$LIB" "$TMP/c3")";                  eq "template agent.toml missing (cap not read) → local" "$(tpl "$R")" "gate-reviewer"
mkcity "$TMP/c3"; flag_on "$TMP/c3"; sed -i.bak 's/^max_active_sessions *=.*/max_active_sessions = 0/' "$TMP/c3/agents/gate-reviewer-remote/agent.toml"
R="$(pick "$LIB" "$TMP/c3")";                  eq "template max_active_sessions = 0 → local" "$(tpl "$R")" "gate-reviewer"
mkdir -p "$TMP/nobin"; for _t in jq sed head dirname sh env; do ln -sf "$(command -v "$_t")" "$TMP/nobin/$_t"; done; ln -sf /bin/bash "$TMP/nobin/bash"
R="$(pick "$LIB" "$C" PATH="$TMP/nobin")";     eq "no timeout/gtimeout on the PATH → local (the probe is never run unbounded)" "$(tpl "$R")" "gate-reviewer"; has "…says so" "$R" "timeout"

echo "── 2b. the node's Claude login: only a positive 'ok' sends a reviewer to the node (ga-2hd02v.7) ──"
# 20/10: the node's account hit its weekly limit; every reviewer sent there sat 18 min on the limit modal with no verdict. The lib never asked: room on the node was enough.
CLOG="$TMP/claude.log"; : > "$CLOG"; mkcity "$TMP/c5"; flag_on "$TMP/c5"; C5="$TMP/c5"
R="$(pick "$LIB" "$C5" FAKE_CLAUDE_LOG="$CLOG")";                   eq "login ok + room → the REMOTE template" "$(tpl "$R")/$(kind "$R")" "gate-reviewer-remote/node"
eq "the question asked is exactly 'gate'" "$(cat "$CLOG")" "gate"
for _m in quota loggedout expired; do
  R="$(pick "$LIB" "$C5" FAKE_CLAUDE_MODE=$_m)";                    eq "login $_m (measured) → local, kind=fallback" "$(tpl "$R")/$(kind "$R")" "gate-reviewer/fallback"; has "…says unready (a reviewer sent there would sit on the modal)" "$R" "unready"
done
R="$(pick "$LIB" "$C5" FAKE_CLAUDE_MODE=quota)";                    has "…and carries the gate's own words (the log is how the Mayor sees why)" "$R" "weekly limit"
for _m in unreachable unknown garbage okrc1 okmore rc2 empty crash; do
  R="$(pick "$LIB" "$C5" FAKE_CLAUDE_MODE=$_m)";                    eq "the gate could not tell ($_m) → local, NOT room" "$(tpl "$R")/$(kind "$R")" "gate-reviewer/fallback"; has "…says unknown" "$R" "unknown"
done
T0=$(date +%s)
R="$(pick "$LIB" "$C5" FAKE_CLAUDE_MODE=hang GATE_REMOTE_CLAUDE_SECS=1)"; T1=$(date +%s)
eq "a gate that hangs → local" "$(tpl "$R")" "gate-reviewer"; has "…says it timed out" "$R" "timed out"
if [ $((T1 - T0)) -le 5 ]; then ok "…and the dispatcher waited $((T1 - T0))s, not the 8s the gate wanted"; else bad "the Claude gate was not bounded: $((T1 - T0))s"; fi
case "$(sed -n 's/^GATE_REMOTE_CLAUDE_SECS="\${GATE_REMOTE_CLAUDE_SECS:-\([0-9]*\)}"/\1/p' "$LIB")" in 40) ok "default Claude gate bound is 40 s" ;; *) bad "default Claude gate bound changed or unreadable" ;; esac
R="$(pick "$LIB" "$C5" GATE_REMOTE_CLAUDE_SECS=abc FAKE_CLAUDE_MODE=quota)"; has "a bound that is not a number falls back to the default (the gate still runs; 'timeout abc' would make it unknown)" "$R" "unready"
rm -f "$C5/scripts/hetzner-claude.py"
R="$(pick "$LIB" "$C5")";                                           eq "the gate script is missing → local, NOT room" "$(tpl "$R")" "gate-reviewer"; has "…says unknown" "$R" "unknown"
mkcity "$TMP/c6"; : > "$CLOG"
R="$(pick "$LIB" "$TMP/c6" FAKE_CLAUDE_MODE=quota FAKE_CLAUDE_LOG="$CLOG")"; eq "flag OFF: the Claude gate is not even asked (inert stays inert)" "$(kind "$R")/$(wc -c < "$CLOG" | tr -d ' ')" "inert/0"
mkcity "$TMP/c5"; flag_on "$TMP/c5"; : > "$CLOG"
R="$(pick "$LIB" "$C5" FAKE_SSH_MODE=full4 FAKE_CLAUDE_LOG="$CLOG")"; eq "node full: the Claude gate is not asked (no ssh for an answer that cannot change)" "$(wc -c < "$CLOG" | tr -d ' ')" 0
R="$(env GC_CITY="$C5" FAKE_CLAUDE_MODE=quota /bin/bash -c 'set -euo pipefail; source "$0"; gate_remote_pick_template; printf "%s" "$GATE_REMOTE_PICK_TEMPLATE"' "$LIB" 2>&1)"
eq "/bin/bash (3.2) under set -euo pipefail: a blocked login picks local" "$R" "gate-reviewer"

echo "── 2c. several hosts: the default host serves the reviewer (ga-v8p1tx.1.4) ──"
# 8/11 22:53 BRT: the `mbp` block entered the live session-ssh.json (ga-w7qwl1.2, still in shadow). The lib read "two hosts and no GC_SSH_HOST" as ambiguous, so from
# 9/11 02:05Z no reviewer went to the node for five days while it sat idle (measured on the node: last remote reviewer 09/11 02:04:45Z, none after). The provider
# routes `gate-reviewer-remote-adhoc-<10>` (the name asks for no host) to default_host; the lib has to answer for that SAME host and ask the probe about that host only.
# The config edits are named once: section 6 replays the same scenarios against mutants of the lib.
EDIT_CAP3="h.__setitem__('cap',3)"
EDIT_DEFAULT_MBP="d.__setitem__('default_host','mbp'); h.pop('worktree_rigs'); d['hosts']['mbp'].update({'cap':4,'real_sessions_released_by':'mayor test','worktree_rigs':{'gate-reviewer':'gascity'}})"
EDIT_NO_DEFAULT="d.pop('default_host')"
EDIT_BOGUS_DEFAULT="d.__setitem__('default_host','nope')"
EDIT_BAD_NAME="d['hosts']['bad host']=dict(h); d.__setitem__('default_host','bad host')"
mkcity "$TMP/m1"; flag_on "$TMP/m1"; add_mbp "$TMP/m1"
R="$(pick "$LIB" "$TMP/m1")";  eq "the live shape since 8/11 (hetzner + mbp, default_host=hetzner, no GC_SSH_HOST), the node has room → the REMOTE template" "$(tpl "$R")/$(kind "$R")" "gate-reviewer-remote/node"
mkcity "$TMP/m1b"; flag_on "$TMP/m1b"; add_mbp "$TMP/m1b"; cfg_edit "$TMP/m1b" "$EDIT_CAP3"
R="$(pick "$LIB" "$TMP/m1b" FAKE_SSH_MODE=byhost)"; eq "the probe asks about the default host ONLY: its 1 session plus the MBP's 2 would fill a cap of 3 if both counted, and must not" "$(tpl "$R")/$(kind "$R")" "gate-reviewer-remote/node"
mkcity "$TMP/m2"; flag_on "$TMP/m2"; add_mbp "$TMP/m2"; cfg_edit "$TMP/m2" "$EDIT_DEFAULT_MBP"
R="$(pick "$LIB" "$TMP/m2" FAKE_SSH_MODE=byhost)"; eq "default_host=mbp (it sorts AFTER hetzner, which here is unready): facts and probe are the DEFAULT host's, not the first key's" "$(tpl "$R")/$(kind "$R")" "gate-reviewer-remote/node"
mkcity "$TMP/m3"; flag_on "$TMP/m3"; add_mbp "$TMP/m3"; cfg_edit "$TMP/m3" "$EDIT_NO_DEFAULT"
R="$(pick "$LIB" "$TMP/m3")";  eq "two hosts and NO default_host: nobody says which host serves the reviewer → local, not a guess" "$(tpl "$R")/$(kind "$R")" "gate-reviewer/fallback"; has "…says unknown" "$R" "unknown"
mkcity "$TMP/m4"; flag_on "$TMP/m4"; add_mbp "$TMP/m4"; cfg_edit "$TMP/m4" "$EDIT_BOGUS_DEFAULT"
R="$(pick "$LIB" "$TMP/m4")";  eq "two hosts and a default_host that is not in the config → local" "$(tpl "$R")/$(kind "$R")" "gate-reviewer/fallback"; has "…says unknown" "$R" "unknown"
R="$(pick "$LIB" "$TMP/m1" GC_SSH_HOST=mbp FAKE_SSH_MODE=byhost)"; eq "GC_SSH_HOST=mbp overrides the default: the MBP block has no worktree_rigs for gate-reviewer → local (the node's room is not lent to it)" "$(tpl "$R")/$(kind "$R")" "gate-reviewer/fallback"; has "…says unready" "$R" "unready"
mkcity "$TMP/m5"; flag_on "$TMP/m5"; add_mbp "$TMP/m5"; cfg_edit "$TMP/m5" "$EDIT_BAD_NAME"
R="$(pick "$LIB" "$TMP/m5" FAKE_SSH_MODE=byhost)"; eq "a default host whose name is not a plain token → local, refused as config (the name would go into GC_SSH_HOST and a space splits the facts line)" "$(tpl "$R")/$(kind "$R")" "gate-reviewer/fallback"; has "…and says why, not 'node probe failed'" "$R" "host config unreadable or ambiguous"
# `$` in a regex also matches before a TRAILING newline (jq/Oniguruma, like Python's re): the name "hetzner\n" would pass a ^...$ check, its facts would be read from the
# key "hetzner\n" and the probe (a command substitution drops the newline) would ask about "hetzner", another host. The name check anchors with \A ... \z.
EDIT_NEWLINE_NAME="d['hosts']['hetzner\\n']=dict(h); d.__setitem__('default_host','hetzner\\n')"
mkcity "$TMP/m5b"; flag_on "$TMP/m5b"; add_mbp "$TMP/m5b"; cfg_edit "$TMP/m5b" "$EDIT_NEWLINE_NAME"
R="$(pick "$LIB" "$TMP/m5b" FAKE_SSH_MODE=byhost)"; eq "a default host whose name ENDS in a newline is not a plain token either → local, refused as config" "$(tpl "$R")/$(kind "$R")" "gate-reviewer/fallback"; has "…and says why" "$R" "host config unreadable or ambiguous"
mkcity "$TMP/m6"; flag_on "$TMP/m6"; cfg_edit "$TMP/m6" "$EDIT_NO_DEFAULT"
R="$(pick "$LIB" "$TMP/m6")";  eq "ONE host and no default_host (the shape before the MBP): that only host serves the reviewer → remote" "$(tpl "$R")/$(kind "$R")" "gate-reviewer-remote/node"

echo "── 2d. the mini 16 first, behind its OWN flag (ga-o3jae1a) ──"
# The 16 (host `mini16`, template gate-reviewer-remote-mini16) is tried BEFORE the Hetzner node, only with .gc/gate-remote-mini16.on. What decides is the PROVIDER's `gate mini16` (the brake:
# a browser job running with little free memory, low disk); it must answer ok AND say it evaluated the brake (`admission`), or the 16 is not room and the next step down takes the reviewer.
Q="$TMP/q1"; mkcity "$Q"; flag_on "$Q"; add_mini16 "$Q"; : > "$SSHLOG"
R="$(pick "$LIB" "$Q" FAKE_SSH_LOG="$SSHLOG" FAKE_SSH_MODE=byhost)"; eq "the 16 is in the config but its flag is ABSENT → the Hetzner node, as before" "$(tpl "$R")/$(kind "$R")" "gate-reviewer-remote/node"
eq "…and the 16 is never even asked (inert stays inert: one question, the Hetzner list)" "$(cat "$SSHLOG")" "list-running"
flag16 "$Q"; : > "$SSHLOG"; : > "$CLOG"
R="$(pick "$LIB" "$Q" FAKE_SSH_LOG="$SSHLOG" FAKE_SSH_MODE=byhost FAKE_CLAUDE_LOG="$CLOG")"; eq "flag on + room + the brake open → the MINI16 template, kind=node" "$(tpl "$R")/$(kind "$R")" "$M16T/node"
has "…the log line names the 16" "$R" "mini16"
has "…it asked the 16's gate" "$(cat "$SSHLOG")" "gate mini16"
eq "…and the Hetzner Claude login gate was NOT asked for the 16 (the brake takes its place)" "$(wc -c < "$CLOG" | tr -d ' ')" "0"
for _m in brake noadm okrc1 rc2 garbage empty; do
  R="$(pick "$LIB" "$Q" FAKE_SSH_MODE=byhost FAKE_GATE_MODE=$_m)"; eq "the 16's gate says [$_m] → NOT room: the Hetzner node takes the reviewer" "$(tpl "$R")/$(kind "$R")" "gate-reviewer-remote/node"
done
R="$(pick "$LIB" "$Q" FAKE_SSH_MODE=byhost FAKE_GATE_MODE=brake)"; has "…the brake's own words reach the log (that is how the Mayor sees why)" "$R" "freio: job de navegador"
R="$(pick "$LIB" "$Q" FAKE_SSH_MODE=byhost FAKE_GATE_MODE=noadm)"; has "…an ok that does not say it evaluated the brake is UNKNOWN, not room" "$R" "unknown"
T0=$(date +%s); R="$(pick "$LIB" "$Q" FAKE_SSH_MODE=byhost FAKE_GATE_MODE=hang GATE_REMOTE_PROBE_SECS=1)"; T1=$(date +%s)
eq "a gate that hangs → Hetzner" "$(tpl "$R")" "gate-reviewer-remote"; has "…says it timed out" "$R" "timed out"; [ $((T1 - T0)) -le 5 ] && ok "…and the dispatcher waited $((T1 - T0))s, not the 8s the gate wanted" || bad "the 16's gate was not bounded: $((T1 - T0))s"
M16CAP="$(sed -n 's/^max_active_sessions *= *\([0-9][0-9]*\).*/\1/p' "$MINI16_TOML" | head -n 1)"; eq "the 16's template cap is ONE reviewer at a time (the bead's step 1)" "$M16CAP" "1"
R="$(pick "$LIB" "$Q" FAKE_SSH_MODE=byhost FAKE_M16_LIST='gate-reviewer-remote-mini16-adhoc-aaaaaaaaaa\n')"; eq "1 of 1 reviewers on the 16 (the template cap) → Hetzner" "$(tpl "$R")/$(kind "$R")" "gate-reviewer-remote/node"; has "…and says full" "$R" "full"
R="$(pick "$LIB" "$Q" FAKE_SSH_MODE=byhost FAKE_M16_LIST='dog-remote-mini16-1\nwa-worker-remote-mini16-2\nx-3\n')"; eq "3 of 3 sessions on the 16 (the HOST cap, other roles count) → Hetzner" "$(tpl "$R")/$(kind "$R")" "gate-reviewer-remote/node"
R="$(pick "$LIB" "$Q" FAKE_SSH_MODE=byhost FAKE_M16_LIST='dog-remote-mini16-1\n')"; eq "1 session of another role on the 16 does not use the reviewer's slot → the 16" "$(tpl "$R")" "$M16T"
R="$(pick "$LIB" "$Q" FAKE_SSH_MODE=byhost FAKE_M16_DOWN=1)"; eq "the 16 does not answer (rc 1) → Hetzner: unknown is never room" "$(tpl "$R")/$(kind "$R")" "gate-reviewer-remote/node"; has "…says unknown" "$R" "unknown"
mkcity "$TMP/q2"; add_mini16 "$TMP/q2"; flag16 "$TMP/q2"
R="$(pick "$LIB" "$TMP/q2" FAKE_SSH_MODE=byhost)"; eq "ONLY the 16's flag on (the two flags are independent) → the 16" "$(tpl "$R")/$(kind "$R")" "$M16T/node"
R="$(pick "$LIB" "$TMP/q2" FAKE_SSH_MODE=byhost FAKE_GATE_MODE=brake)"; eq "only the 16's flag on and the brake holds → local, kind=fallback (the log must say the 16 was tried)" "$(tpl "$R")/$(kind "$R")" "gate-reviewer/fallback"; has "…and why" "$R" "freio"
mkcity "$TMP/q3"; add_mini16 "$TMP/q3"; flag_on "$TMP/q3"; ln -s "$TMP/nowhere" "$TMP/q3/.gc/gate-remote-mini16.on"
R="$(pick "$LIB" "$TMP/q3" FAKE_SSH_MODE=byhost)"; eq "the 16's flag is a broken link (cannot tell) → Hetzner" "$(tpl "$R")/$(kind "$R")" "gate-reviewer-remote/node"; has "…and the log says that flag is UNREADABLE" "$R" "UNREADABLE"
mkcity "$TMP/q7"; flag_on "$TMP/q7"; add_mini16 "$TMP/q7"; : > "$SSHLOG"
R="$(pick "$LIB" "$TMP/q7" GATE_REMOTE_FLAG_FILE="$TMP/q7/.gc/gate-remote-reviewers.on" FAKE_SSH_LOG="$SSHLOG" FAKE_SSH_MODE=byhost)"; eq "the Hetzner flag override file never turns the 16 on (the 16 has its own file)" "$(tpl "$R")" "gate-reviewer-remote"
eq "…and the 16 was never asked" "$(grep -c "^gate" "$SSHLOG" | tr -d " ")" "0"
mkcity "$TMP/q4"; flag_on "$TMP/q4"; flag16 "$TMP/q4"
R="$(pick "$LIB" "$TMP/q4" FAKE_SSH_MODE=byhost)"; eq "flag on but the 16 is not in the config (and has no template file) → Hetzner" "$(tpl "$R")/$(kind "$R")" "gate-reviewer-remote/node"
mkcity "$TMP/q5"; flag_on "$TMP/q5"; flag16 "$TMP/q5"; add_mini16 "$TMP/q5"; cfg_edit "$TMP/q5" "d['hosts']['mini16'].pop('real_sessions_released_by')"
R="$(pick "$LIB" "$TMP/q5" FAKE_SSH_MODE=byhost)"; eq "the 16 without real_sessions_released_by (the start would be refused) → Hetzner" "$(tpl "$R")/$(kind "$R")" "gate-reviewer-remote/node"; has "…says unready" "$R" "unready"
mkcity "$TMP/q6"; flag_on "$TMP/q6"; flag16 "$TMP/q6"; add_mini16 "$TMP/q6"; rm -f "$TMP/q6/agents/$M16T/agent.toml"
R="$(pick "$LIB" "$TMP/q6" FAKE_SSH_MODE=byhost)"; eq "the 16's template agent.toml missing (cap not read) → Hetzner" "$(tpl "$R")/$(kind "$R")" "gate-reviewer-remote/node"
R="$(env GC_CITY="$Q" FAKE_SSH_MODE=byhost /bin/bash -c 'set -euo pipefail; source "$0"; gate_remote_pick_template; printf "%s" "$GATE_REMOTE_PICK_TEMPLATE"' "$LIB" 2>&1)"
eq "/bin/bash (3.2) under set -euo pipefail: the 16 is picked" "$R" "$M16T"

echo "── 2e. the 16's circuit breaker: 2 bad outcomes in a row take it out of the step for 2 h (ga-cglcrnw) ──"
# The dispatcher feeds the breaker (`gate_remote_mini16_note <ok|timeout|unlinked> <bead> <name>...`) and the pick reads its cooldown file. The end-to-end TIMEOUT repro (the real Phase C branch, then the real pick) is gate-mini16-timeout-breaker.selftest.sh.
GUARD="$SELF_DIR/quality-gate-guard.sh"; B16ENV=""; N1="$M16T-adhoc-Aa11Bb22Cc"; N2="$M16T-adhoc-Dd33Ee44Ff"
bc()  { mkcity "$TMP/$1"; add_mini16 "$TMP/$1"; flag16 "$TMP/$1"; printf '%s' "$TMP/$1"; }   # a fresh city, the 16 on, its brake open
b16() { local lib="$1" city="$2"; shift 2; env GC_CITY="$city" ${B16ENV:-} bash -c 'set -euo pipefail; source "$0"; gate_remote_mini16_note "$@"; echo END' "$lib" "$@" 2>&1; }
cdf() { printf '%s/.gc/gate-remote-mini16.cooldown' "$1"; }
ldg() { printf '%s/.gc/gate-remote-mini16.outcomes' "$1"; }
dln() { cut -d' ' -f1 "$(cdf "$1")" 2>/dev/null; }
C="$(bc e1)"; b16 "$LIB" "$C" timeout vb-1 "$N1" >/dev/null
[ ! -e "$(cdf "$C")" ] && ok "1 bad outcome: no cooldown (N is 2)" || bad "1 bad outcome already wrote a cooldown"
R="$(b16 "$LIB" "$C" unlinked vb-2 "" "$M16T")"
has "the 2nd (identity-unlinked, named by its AUTHOR, no link) trips: the warning says so" "$R" "mini16 breaker TRIPPED: 2 bad outcomes in a row"; has "…and the call ended well under set -e" "$R" "END"
DL="$(dln "$C")"; NOW="$(date +%s)"; [ -n "$DL" ] && [ "$DL" -gt $((NOW + 7100)) ] && [ "$DL" -le $((NOW + 7200)) ] && ok "…the cooldown file's deadline is 2 h ahead" || bad "deadline off: [$DL] now [$NOW]"
has "…and its reason travels in the file" "$(cat "$(cdf "$C")")" "2 in a row, last unlinked on vb-2"
: > "$SSHLOG"; R="$(pick "$LIB" "$C" FAKE_SSH_LOG="$SSHLOG" FAKE_SSH_MODE=byhost)"
eq "cooldown, Hetzner flag off: the pick leaves the 16 for the local reviewer, kind=fallback" "$(tpl "$R")/$(kind "$R")" "gate-reviewer/fallback"
has "…the log line gives the minutes left and the reason" "$R" "mini16 cooldown (120 min left: 2 in a row, last unlinked on vb-2"
eq "…and nobody was asked anything (no ssh to a machine that is failing)" "$(wc -c < "$SSHLOG" | tr -d ' ')" "0"
flag_on "$C"; R="$(pick "$LIB" "$C" FAKE_SSH_LOG="$SSHLOG" FAKE_SSH_MODE=byhost)"
eq "cooldown, Hetzner flag on: the Hetzner node takes the reviewer" "$(tpl "$R")/$(kind "$R")" "gate-reviewer-remote/node"; has "…the log line still opens with the 16's cooldown" "$R" "mini16 cooldown ("
eq "…and the 16's brake was not asked" "$(grep -c '^gate' "$SSHLOG" | tr -d ' ')" "0"
C="$(bc e2)"; b16 "$LIB" "$C" timeout vb-1 "$N1" >/dev/null; b16 "$LIB" "$C" ok vb-2 "$N2" >/dev/null; b16 "$LIB" "$C" timeout vb-3 "$N1" >/dev/null
[ ! -e "$(cdf "$C")" ] && ok "timeout, ok, timeout: an ok in the middle resets the count (IN A ROW)" || bad "an ok in the middle did not reset the count"
C="$(bc e3)"; b16 "$LIB" "$C" timeout vb-1 "$N1" >/dev/null; b16 "$LIB" "$C" timeout vb-1 "$N1" >/dev/null
{ [ ! -e "$(cdf "$C")" ] && [ "$(wc -l < "$(ldg "$C")" | tr -d ' ')" = 1 ]; } && ok "the same verdict bead seen twice counts once (the collect re-reads it every sweep)" || bad "the same bead counted twice"
C="$(bc e4)"; i=0; for nm in gate-reviewer-remote-adhoc-0123456789 gate-reviewer-adhoc-0123456789 "${M16T}x" "$M16T-a;b" "" dog-remote-mini16-1; do
  i=$((i + 1)); b16 "$LIB" "$C" timeout "vb-n$i" "$nm" >/dev/null; b16 "$LIB" "$C" timeout "vb-m$i" "$nm" >/dev/null; done
{ [ ! -e "$(ldg "$C")" ] && [ ! -e "$(cdf "$C")" ]; } && ok "reviewers that are not the 16's (Hetzner, local, lookalike, another role on the 16) and names that cannot be read (unsafe, empty) leave NO ledger line and no cooldown" || bad "a non-16 name left a trace: $(ls "$C/.gc")"
C="$(bc e5)"; b16 "$LIB" "$C" explode vb-1 "$N1" >/dev/null; b16 "$LIB" "$C" timeout "vb 1" "$N1" >/dev/null; b16 "$LIB" "$C" timeout vb-1 >/dev/null; b16 "$LIB" "$C" >/dev/null
[ ! -e "$(ldg "$C")" ] && ok "an unknown outcome word, a bead id with a space, too few arguments, none: nothing is written" || bad "bad arguments wrote the ledger"
C="$(bc e6)"; B16ENV="GATE_REMOTE_MINI16_BREAKER_N=3 GATE_REMOTE_MINI16_COOLDOWN_SECS=60"; b16 "$LIB" "$C" timeout vb-1 "$N1" >/dev/null; b16 "$LIB" "$C" timeout vb-2 "$N2" >/dev/null
[ ! -e "$(cdf "$C")" ] && ok "N=3: two bad outcomes are not enough" || bad "N=3 tripped at two"
b16 "$LIB" "$C" timeout vb-3 "$N1" >/dev/null; DL="$(dln "$C")"; NOW="$(date +%s)"; [ -n "$DL" ] && [ "$DL" -gt "$NOW" ] && [ "$DL" -le $((NOW + 60)) ] && ok "…the third trips, for the 60 s asked" || bad "N=3/60 s: deadline [$DL] now [$NOW]"
C="$(bc e7)"; B16ENV="GATE_REMOTE_MINI16_BREAKER_N=abc GATE_REMOTE_MINI16_COOLDOWN_SECS=0"; b16 "$LIB" "$C" timeout vb-1 "$N1" >/dev/null; b16 "$LIB" "$C" timeout vb-2 "$N2" >/dev/null; B16ENV=""
DL="$(dln "$C")"; NOW="$(date +%s)"; [ -n "$DL" ] && [ "$DL" -gt $((NOW + 7100)) ] && ok "N and seconds that are not integers >= 1 fall back to 2 and 2 h" || bad "bad knobs: deadline [${DL:-none}]"
C="$(bc e8)"; b16 "$LIB" "$C" timeout vb-1 "$N1" >/dev/null; b16 "$LIB" "$C" timeout vb-2 "$N2" >/dev/null; printf '%s old reason\n' $(( $(date +%s) - 5 )) > "$(cdf "$C")"
eq "deadline passed: the 16 is asked again and serves (half-open)" "$(tpl "$(pick "$LIB" "$C" FAKE_SSH_MODE=byhost)")" "$M16T"
R="$(b16 "$LIB" "$C" timeout vb-3 "$N1")"; has "…and ONE more bad outcome trips it again at once (the count survives the wait)" "$R" "TRIPPED: 3 bad outcomes in a row"
eq "…out again" "$(tpl "$(pick "$LIB" "$C" FAKE_SSH_MODE=byhost)")" "gate-reviewer"
R="$(b16 "$LIB" "$C" ok vb-4 "$N2")"; has "a 16 reviewer that delivers closes the breaker" "$R" "mini16 breaker CLOSED"
{ [ ! -e "$(cdf "$C")" ] && [ "$(tpl "$(pick "$LIB" "$C" FAKE_SSH_MODE=byhost)")" = "$M16T" ]; } && ok "…the cooldown file is gone and the 16 serves again" || bad "the cooldown file survived an ok"
C="$(bc e9)"; for spec in "empty:" "garbage:no deadline here" "negative:-5 x" "huge:99999999999999999999 x"; do
  printf '%s' "${spec#*:}" > "$(cdf "$C")"; R="$(pick "$LIB" "$C" FAKE_SSH_MODE=byhost)"
  eq "a cooldown file that cannot be read [${spec%%:*}]: the 16 stays OUT, it is not 'empty'" "$(tpl "$R")" "gate-reviewer"; has "…and the log says unknown" "$R" "mini16 unknown (cooldown"; done
C="$(bc e10)"; mkdir "$(cdf "$C")"; R="$(pick "$LIB" "$C" FAKE_SSH_MODE=byhost)"; eq "the cooldown path is a directory: the 16 stays out" "$(tpl "$R")" "gate-reviewer"; has "…and the log says it is not a readable file" "$R" "not a readable file"
C="$(bc e11)"; ln -s "$TMP/nowhere" "$(cdf "$C")"; R="$(pick "$LIB" "$C" FAKE_SSH_MODE=byhost)"; eq "the cooldown path is a broken link: the 16 stays out" "$(tpl "$R")" "gate-reviewer"; has "…and the log says broken link" "$R" "broken link"
C="$(bc e12)"; mkdir "$(ldg "$C")"; R="$(b16 "$LIB" "$C" timeout vb-1 "$N1")"; has "the ledger cannot be read (a directory): said out loud, nothing recorded" "$R" "is unreadable"; has "…and the call still ends well" "$R" "END"
R="$(B16ENV="GATE_REMOTE_MINI16_OUTCOMES_FILE=$TMP/no/such/dir/x" b16 "$LIB" "$C" timeout vb-1 "$N1")"; has "the ledger cannot be written: said out loud" "$R" "cannot write"
R="$(env -u GC_CITY bash -c 'set -euo pipefail; source "$0"; gate_remote_mini16_note timeout vb-1 "$1"; echo END' "$LIB" "$N1" 2>&1)"; has "no GC_CITY and no override: said out loud, nothing recorded" "$R" "no path for its state files"
C="$(bc e13)"; R="$(env GC_CITY="$C" bash -c 'set -euo pipefail; warn() { echo "W:$*"; }; source "$0"; gate_remote_mini16_note timeout vb-a "$1"; gate_remote_mini16_note timeout vb-b "$1"' "$LIB" "$N1" 2>&1)"; has "inside the dispatcher the breaker's lines go through its own warn" "$R" "W:mini16 breaker TRIPPED"
C="$(bc e14)"; R="$(env GC_CITY="$C" FAKE_SSH_MODE=byhost /bin/bash -c 'set -euo pipefail; source "$0"; gate_remote_mini16_note timeout vb-a "$1" 2>/dev/null; gate_remote_mini16_note timeout vb-b "$1" 2>/dev/null; gate_remote_pick_template; printf "%s" "$GATE_REMOTE_PICK_TEMPLATE"' "$LIB" "$N1" 2>&1)"
eq "/bin/bash (3.2) under set -euo pipefail: two bad outcomes take the 16 out" "$R" "gate-reviewer"
# An identity that cannot be read is not "not the 16" (gate-fix 1): nothing is counted and the log SAYS so; a readable name that is not the 16's stays silent (the common case), and so does an `ok`.
C="$(bc e15)"; for nm in gate-reviewer-remote-adhoc-0123456789 gate-reviewer-adhoc-0123456789 "${M16T}x" dog-remote-mini16-1; do
  eq "a readable name that is not the 16's [$nm]: nothing said, the call just ends" "$(b16 "$LIB" "$C" timeout vb-q "$nm")" "END"; done
for nm in "" "$M16T-a;b" "$M16T x"; do for w in timeout unlinked; do R="$(b16 "$LIB" "$C" "$w" vb-u "$nm")"
  has "$w, a name that cannot be read [${nm:-empty}]: said out loud" "$R" "reviewer identity is unreadable"; has "…and says it was NOT counted" "$R" "NOT counted"; done; done
eq "an ok whose name cannot be read stays silent (it only fails to close the breaker)" "$(b16 "$LIB" "$C" ok vb-u "")" "END"
eq "an unreadable name next to a readable one that is not the 16's: silent (the readable one answers)" "$(b16 "$LIB" "$C" timeout vb-v "" gate-reviewer-adhoc-0123456789)" "END"
{ [ ! -e "$(ldg "$C")" ] && [ ! -e "$(cdf "$C")" ]; } && ok "…and none of those wrote a ledger line or a cooldown" || bad "a name that cannot be read left a trace: $(ls "$C/.gc")"
eq "an unreadable name next to the 16's own: counted, nothing to say" "$(b16 "$LIB" "$C" timeout vb-w "$M16T-a;b" "$N1")" "END"; eq "…and it is in the ledger" "$(grep -c ' vb-w timeout' "$(ldg "$C")")" "1"
# A leading zero is decimal (gate-fix 2): the shell would read 08 as octal and abort the caller, and 0600 as 384; 00 is a zero like 0.
C="$(bc e16)"; B16ENV="GATE_REMOTE_MINI16_COOLDOWN_SECS=08"; b16 "$LIB" "$C" timeout vb-1 "$N1" >/dev/null; R="$(b16 "$LIB" "$C" timeout vb-2 "$N2")"; B16ENV=""
has "SECS=08 (decimal, not octal): the 2nd bad outcome trips" "$R" "TRIPPED"; has "…the call ends well under set -e (no octal abort)" "$R" "END"; has "…and says 8s, not 08s" "$R" "for 8s"
C="$(bc e17)"; B16ENV="GATE_REMOTE_MINI16_COOLDOWN_SECS=0600"; b16 "$LIB" "$C" timeout vb-1 "$N1" >/dev/null; b16 "$LIB" "$C" timeout vb-2 "$N2" >/dev/null; B16ENV=""
DL="$(dln "$C")"; NOW="$(date +%s)"; [ -n "$DL" ] && [ "$DL" -gt $((NOW + 500)) ] && [ "$DL" -le $((NOW + 600)) ] && ok "SECS=0600 is 600 s (octal would be 384)" || bad "SECS=0600: deadline [${DL:-none}] now [$NOW]"
C="$(bc e18)"; B16ENV="GATE_REMOTE_MINI16_COOLDOWN_SECS=00"; b16 "$LIB" "$C" timeout vb-1 "$N1" >/dev/null; b16 "$LIB" "$C" timeout vb-2 "$N2" >/dev/null; B16ENV=""
DL="$(dln "$C")"; NOW="$(date +%s)"; [ -n "$DL" ] && [ "$DL" -gt $((NOW + 7100)) ] && ok "SECS=00 is a zero like 0: it falls back to 2 h" || bad "SECS=00: deadline [${DL:-none}] now [$NOW]"
C="$(bc e19)"; B16ENV="GATE_REMOTE_MINI16_BREAKER_N=00"; b16 "$LIB" "$C" timeout vb-1 "$N1" >/dev/null; B16ENV=""
[ ! -e "$(cdf "$C")" ] && ok "N=00 is a zero like 0: one bad outcome does not trip (it falls back to 2)" || bad "N=00 tripped at one bad outcome"
C="$(bc e20)"; printf '0%s hand-written\n' $(( $(date +%s) + 300 )) > "$(cdf "$C")"; R="$(pick "$LIB" "$C" FAKE_SSH_MODE=byhost)"
has "a cooldown deadline with a leading zero (a file written by hand) is read as decimal: the minutes left are right" "$R" "mini16 cooldown (5 min left: hand-written"; eq "…and the 16 stays out" "$(tpl "$R")" "gate-reviewer"
# The dispatcher's three hooks, run from the REAL blocks (SELFTEST-EXTRACT) with `bd` and the breaker faked: who is told what.
xb() { sed -n "/# SELFTEST-EXTRACT $2: BEGIN/,/# SELFTEST-EXTRACT $2: END/p" "$1" | sed '1d;$d'; }
xb "$DISPATCHER" gate-verdict-identity-link-fn > "$TMP/idl.fn"; { xb "$DISPATCHER" vb-status-action-fn; xb "$GUARD" close-gate-verdict-fns; xb "$DISPATCHER" phase-c-timeout-close-fn; } > "$TMP/tmo.fn"
cat > "$TMP/idl.sh" <<'SH'
set -euo pipefail
GC_CITY=/x; VBJ="$1"; AUTHOR="$2"
bd() { case " $* " in *" show "*) printf '%s' "$VBJ" ;; *" comments "*) printf '[{"author":"%s","text":"VERDICT: PASS"}]' "$AUTHOR" ;; esac; return 0; }
warn() { :; }; gate_remote_mini16_note() { echo "NOTE $*" >> "$NOTELOG"; }
source "$3"; gate_check_verdict_identity_link vb-9
SH
cat > "$TMP/tmo.sh" <<'SH'
set -euo pipefail
GC_CITY=/x; VERDICT_BEAD_IDS=(vb-t); PC_TIMEOUT_MIN=24; VBJ="$1"
bd() { case " $* " in *" show "*) printf '%s' "$VBJ" ;; esac; return 0; }
log() { :; }; warn() { :; }; gate_remote_mini16_note() { echo "NOTE $*" >> "$NOTELOG"; }
source "$3"
SH
told() { : > "$TMP/note.log"; env NOTELOG="$TMP/note.log" bash "$TMP/$1.sh" "$2" "$3" "$TMP/$1.fn" >/dev/null 2>&1; cat "$TMP/note.log"; }
L1='{"assignee":"S1","metadata":{"gc.session_name":"S1"},"labels":[]}'
eq "identity link, the link matches the author: the breaker is told ok, with the linked name" "$(told idl "$L1" S1)" "NOTE ok vb-9 S1"
eq "…the author is not the linked name: told unlinked, with both names" "$(told idl "$L1" A2)" "NOTE unlinked vb-9 S1 A2"
eq "…no durable link at all: told unlinked, with an empty linked name and the author" "$(told idl '{"labels":[]}' A2)" "NOTE unlinked vb-9  A2"
eq "…already flagged: not told again (the label stops the second look)" "$(told idl '{"assignee":"S1","labels":["verdict:identity-unlinked"]}' A2)" ""
eq "TIMEOUT park: the breaker is told the reviewer's linked session (metadata.gc.session_name first: the order gate_check_verdict_identity_link reads)" "$(told tmo '{"status":"open","assignee":"S1","metadata":{"gc.session_name":"S2"}}' x)" "NOTE timeout vb-t S2"
eq "…and falls back to the assignee when metadata.gc.session_name is empty" "$(told tmo '{"status":"open","assignee":"S1","metadata":{"gc.session_name":""}}' x)" "NOTE timeout vb-t S1"
eq "…and when the metadata has no session name at all" "$(told tmo '{"status":"open","assignee":"S1"}' x)" "NOTE timeout vb-t S1"
eq "…both empty: the breaker is STILL told, with an empty name (the lib is what says the identity is unreadable: no silent skip at the hook)" "$(told tmo '{"status":"open","assignee":"","metadata":{}}' x)" "NOTE timeout vb-t "
eq "…a verdict bead that is already closed is no TIMEOUT: nobody is told" "$(told tmo '{"status":"closed","assignee":"S1"}' x)" ""

echo "── 2f. the MBP between the 16 and the Hetzner node, behind its OWN flag and the provider's presence rule (ga-2wsr0pn) ──"
# The MBP (host `mbp`, template gate-reviewer-remote-mbp) is tried AFTER the 16 and BEFORE the Hetzner node, only with .gc/gate-remote-mbp.on. What decides is the PROVIDER's `gate mbp`: the Athos's rule (he is away AND the MBP is healthy, the one
# mbp-run.sh --check applies to the builders). It must answer ok WITH a numeric slot_cap (only the presence rule returns one; a host without the rule, or with the 16's brake, says ok with a null), or the MBP is not room and the next step takes the reviewer.
MBPCAP="$(sed -n 's/^max_active_sessions *= *\([0-9][0-9]*\).*/\1/p' "$MBP_TOML" 2>/dev/null | head -n 1)"; eq "the MBP template's cap is FOUR reviewers at a time (the bead: up to 4, the host cap)" "$MBPCAP" "4"
M1="$TMP/w1"; mkcity "$M1"; flag_on "$M1"; add_mbp_rev "$M1"; : > "$SSHLOG"
R="$(pick "$LIB" "$M1" FAKE_SSH_LOG="$SSHLOG" FAKE_SSH_MODE=byhost FAKE_MBP_LIST=)"; eq "the MBP is in the config but its flag is ABSENT → the Hetzner node, as before" "$(tpl "$R")/$(kind "$R")" "gate-reviewer-remote/node"
eq "…and the MBP is never even asked (inert stays inert: one question, the Hetzner list)" "$(cat "$SSHLOG")" "list-running"
flagmbp "$M1"; : > "$SSHLOG"; : > "$CLOG"
R="$(pick "$LIB" "$M1" FAKE_SSH_LOG="$SSHLOG" FAKE_SSH_MODE=byhost FAKE_MBP_LIST= FAKE_CLAUDE_LOG="$CLOG")"; eq "flag on + room + the Athos away → the MBP template, kind=node" "$(tpl "$R")/$(kind "$R")" "$MBPT/node"
has "…the log line names the MBP" "$R" "mbp has room"
has "…it asked the MBP's gate (the presence rule)" "$(cat "$SSHLOG")" "gate mbp"
eq "…and the Hetzner Claude login gate was NOT asked (the presence rule takes its place)" "$(wc -c < "$CLOG" | tr -d ' ')" "0"
for _m in athos norule slot0 slotfrac slottext otherhost okrc1 falserc0 rc2 garbage empty; do
  R="$(pick "$LIB" "$M1" FAKE_SSH_MODE=byhost FAKE_MBP_LIST= FAKE_MBP_GATE_MODE=$_m)"; eq "the MBP's gate says [$_m] → NOT room: the Hetzner node takes the reviewer" "$(tpl "$R")/$(kind "$R")" "gate-reviewer-remote/node"
done
R="$(pick "$LIB" "$M1" FAKE_SSH_MODE=byhost FAKE_MBP_LIST= FAKE_MBP_GATE_MODE=otherhost)"; has "…an ok that is about ANOTHER host (the answer to a question nobody asked) is not understood: unknown" "$R" "mbp unknown"
R="$(pick "$LIB" "$M1" FAKE_SSH_MODE=byhost FAKE_MBP_LIST= FAKE_MBP_GATE_MODE=athos)"; has "…the Athos's presence reaches the log (that is how the Mayor sees why the MBP sat idle)" "$R" "Athos esta no MBP"
R="$(pick "$LIB" "$M1" FAKE_SSH_MODE=byhost FAKE_MBP_LIST= FAKE_MBP_GATE_MODE=norule)"; has "…an ok that carries no slot_cap (a host without the presence rule) is UNKNOWN, not room" "$R" "unknown"
T0=$(date +%s); R="$(pick "$LIB" "$M1" FAKE_SSH_MODE=byhost FAKE_MBP_LIST= FAKE_MBP_GATE_MODE=hang GATE_REMOTE_PROBE_SECS=1)"; T1=$(date +%s)
eq "a presence gate that hangs → Hetzner" "$(tpl "$R")" "gate-reviewer-remote"; has "…says it timed out" "$R" "timed out"; [ $((T1 - T0)) -le 5 ] && ok "…and the dispatcher waited $((T1 - T0))s, not the 8s the gate wanted" || bad "the MBP's gate was not bounded: $((T1 - T0))s"
R="$(pick "$LIB" "$M1" FAKE_SSH_MODE=byhost FAKE_MBP_LIST='gate-reviewer-remote-mbp-adhoc-aaaaaaaaaa\ngate-reviewer-remote-mbp-adhoc-bbbbbbbbbb\ngate-reviewer-remote-mbp-adhoc-cccccccccc\n')"
eq "3 of 4 reviewers on the MBP (host cap 4: 3 < 4) → still room → the MBP" "$(tpl "$R")" "$MBPT"
mkcity "$TMP/w2"; flag_on "$TMP/w2"; add_mbp_rev "$TMP/w2"; flagmbp "$TMP/w2"; cfg_edit "$TMP/w2" "d['hosts']['mbp']['cap']=24"
R="$(pick "$LIB" "$TMP/w2" FAKE_SSH_MODE=byhost FAKE_MBP_GATE_MODE=slot9 FAKE_MBP_LIST='gate-reviewer-remote-mbp-adhoc-aaaaaaaaaa\ngate-reviewer-remote-mbp-adhoc-bbbbbbbbbb\ngate-reviewer-remote-mbp-adhoc-cccccccccc\ngate-reviewer-remote-mbp-adhoc-dddddddddd\n')"
eq "4 of 4 reviewers on the MBP (host cap and RAM cap far above: only the TEMPLATE cap can say full) → Hetzner" "$(tpl "$R")/$(kind "$R")" "gate-reviewer-remote/node"; has "…and says which cap" "$R" "node has 4 of 4 gate-reviewer-remote-mbp sessions"
R="$(pick "$LIB" "$M1" FAKE_SSH_MODE=byhost FAKE_MBP_LIST='wa-worker-remote-mbp-1\nwa-worker-remote-mbp-2\nwa-worker-remote-mbp-3\nwa-worker-remote-mbp-4\n')"
eq "4 builders on the MBP (the HOST cap 4: other roles count) → Hetzner" "$(tpl "$R")" "gate-reviewer-remote"; has "…and says full" "$R" "full"
R="$(pick "$LIB" "$M1" FAKE_SSH_MODE=byhost FAKE_MBP_LIST='wa-worker-remote-mbp-1\n')"; eq "1 builder on the MBP does not use the reviewer's slot → the MBP" "$(tpl "$R")" "$MBPT"
R="$(pick "$LIB" "$M1" FAKE_SSH_MODE=byhost FAKE_MBP_GATE_MODE=slot2 FAKE_MBP_LIST='wa-worker-remote-mbp-1\nwa-worker-remote-mbp-2\n')"
eq "2 live sessions against a RAM slot cap of 2 (host cap 4 and template cap 4 far from it) → Hetzner" "$(tpl "$R")/$(kind "$R")" "gate-reviewer-remote/node"; has "…and says it is the RAM cap" "$R" "RAM slot cap"
R="$(pick "$LIB" "$M1" FAKE_SSH_MODE=byhost FAKE_MBP_GATE_MODE=slot2 FAKE_MBP_LIST='wa-worker-remote-mbp-1\n')"; eq "1 live session against a RAM slot cap of 2 → the MBP" "$(tpl "$R")" "$MBPT"
R="$(pick "$LIB" "$M1" FAKE_SSH_MODE=byhost FAKE_MBP_GATE_MODE=slot9 FAKE_MBP_LIST='wa-worker-remote-mbp-1\nwa-worker-remote-mbp-2\nwa-worker-remote-mbp-3\nwa-worker-remote-mbp-4\n')"; eq "a RAM slot cap above the host cap never raises it (4 live of cap 4) → Hetzner" "$(tpl "$R")" "gate-reviewer-remote"
R="$(pick "$LIB" "$M1" FAKE_SSH_MODE=byhost FAKE_MBP_DOWN=1)"; eq "the MBP does not answer (rc 1) → Hetzner: unknown is never room" "$(tpl "$R")/$(kind "$R")" "gate-reviewer-remote/node"; has "…says unknown" "$R" "unknown"
mkcity "$TMP/w3"; add_mbp_rev "$TMP/w3"; flagmbp "$TMP/w3"
R="$(pick "$LIB" "$TMP/w3" FAKE_SSH_MODE=byhost FAKE_MBP_LIST=)"; eq "ONLY the MBP's flag on (the flags are independent) → the MBP" "$(tpl "$R")/$(kind "$R")" "$MBPT/node"
R="$(pick "$LIB" "$TMP/w3" FAKE_SSH_MODE=byhost FAKE_MBP_LIST= FAKE_MBP_GATE_MODE=athos)"; eq "only the MBP's flag on and the Athos is there → local, kind=fallback (the log must say the MBP was tried)" "$(tpl "$R")/$(kind "$R")" "gate-reviewer/fallback"; has "…and why" "$R" "Athos esta no MBP"
mkcity "$TMP/w4"; flag_on "$TMP/w4"; add_mbp_rev "$TMP/w4"; ln -s "$TMP/nowhere" "$TMP/w4/.gc/gate-remote-mbp.on"
R="$(pick "$LIB" "$TMP/w4" FAKE_SSH_MODE=byhost FAKE_MBP_LIST=)"; eq "the MBP's flag is a broken link (cannot tell) → Hetzner" "$(tpl "$R")/$(kind "$R")" "gate-reviewer-remote/node"; has "…and the log says that flag is UNREADABLE" "$R" "mbp flag UNREADABLE"
mkcity "$TMP/w5"; flag_on "$TMP/w5"; add_mbp_rev "$TMP/w5"; : > "$SSHLOG"
R="$(pick "$LIB" "$TMP/w5" GATE_REMOTE_FLAG_FILE="$TMP/w5/.gc/gate-remote-reviewers.on" FAKE_SSH_LOG="$SSHLOG" FAKE_SSH_MODE=byhost FAKE_MBP_LIST=)"; eq "the Hetzner flag override file never turns the MBP on (the MBP has its own file)" "$(tpl "$R")" "gate-reviewer-remote"
eq "…and the MBP was never asked" "$(grep -c "^gate" "$SSHLOG" | tr -d " ")" "0"
mkcity "$TMP/w6"; flag_on "$TMP/w6"; flagmbp "$TMP/w6"
R="$(pick "$LIB" "$TMP/w6" FAKE_SSH_MODE=byhost)"; eq "flag on but the MBP is not in the config (and has no template file) → Hetzner" "$(tpl "$R")/$(kind "$R")" "gate-reviewer-remote/node"
mkcity "$TMP/w7"; flag_on "$TMP/w7"; add_mbp_rev "$TMP/w7"; flagmbp "$TMP/w7"; cfg_edit "$TMP/w7" "d['hosts']['mbp'].pop('real_sessions_released_by')"
R="$(pick "$LIB" "$TMP/w7" FAKE_SSH_MODE=byhost FAKE_MBP_LIST=)"; eq "the MBP without real_sessions_released_by (the start would be refused) → Hetzner" "$(tpl "$R")/$(kind "$R")" "gate-reviewer-remote/node"; has "…says unready" "$R" "mbp unready"
mkcity "$TMP/w8"; flag_on "$TMP/w8"; add_mbp_rev "$TMP/w8"; flagmbp "$TMP/w8"; cfg_edit "$TMP/w8" "d['hosts']['mbp']['worktree_rigs'].pop('gate-reviewer')"
R="$(pick "$LIB" "$TMP/w8" FAKE_SSH_MODE=byhost FAKE_MBP_LIST=)"; eq "the MBP whose worktree_rigs has no gate-reviewer (the start would exit 13) → Hetzner" "$(tpl "$R")/$(kind "$R")" "gate-reviewer-remote/node"; has "…says unready" "$R" "mbp unready"
mkcity "$TMP/w9"; flag_on "$TMP/w9"; add_mbp_rev "$TMP/w9"; flagmbp "$TMP/w9"; rm -f "$TMP/w9/agents/$MBPT/agent.toml"
R="$(pick "$LIB" "$TMP/w9" FAKE_SSH_MODE=byhost FAKE_MBP_LIST=)"; eq "the MBP's template agent.toml missing (cap not read) → Hetzner" "$(tpl "$R")/$(kind "$R")" "gate-reviewer-remote/node"; has "…says unknown" "$R" "mbp unknown"
mkcity "$TMP/w10"; flag_on "$TMP/w10"; add_mini16 "$TMP/w10"; flag16 "$TMP/w10"; add_mbp_rev "$TMP/w10"; flagmbp "$TMP/w10"
R="$(pick "$LIB" "$TMP/w10" FAKE_SSH_MODE=byhost FAKE_MBP_LIST=)"; eq "the 16 and the MBP both on, both with room → the 16 FIRST (the chain is 16 → MBP → Hetzner → local)" "$(tpl "$R")" "$M16T"
R="$(pick "$LIB" "$TMP/w10" FAKE_SSH_MODE=byhost FAKE_MBP_LIST= FAKE_M16_LIST='gate-reviewer-remote-mini16-adhoc-aaaaaaaaaa\n')"; eq "the 16 is full → the MBP takes the reviewer, before the Hetzner node" "$(tpl "$R")/$(kind "$R")" "$MBPT/node"
case "$R" in *"mini16 full ("*"mbp has room"*) ok "…and the log line carries the 16's reason first, then the MBP's choice" ;; *) bad "the log line lost the 16's reason or its order: $R" ;; esac
R="$(pick "$LIB" "$TMP/w10" FAKE_SSH_MODE=byhost FAKE_MBP_LIST= FAKE_GATE_MODE=brake FAKE_MBP_GATE_MODE=athos)"; eq "the 16's brake holds and the Athos is on the MBP → the Hetzner node" "$(tpl "$R")/$(kind "$R")" "gate-reviewer-remote/node"
case "$R" in *"mini16 unready"*"mbp unready (Athos esta no MBP"*"node has room"*) ok "…and the line carries the 16's reason, the MBP's, then the node's, in that order" ;; *) bad "the three reasons are not all there, in order: $R" ;; esac
R="$(env GC_CITY="$M1" FAKE_SSH_MODE=byhost FAKE_MBP_LIST= /bin/bash -c 'set -euo pipefail; source "$0"; gate_remote_pick_template; printf "%s" "$GATE_REMOTE_PICK_TEMPLATE"' "$LIB" 2>&1)"
eq "/bin/bash (3.2) under set -euo pipefail: the MBP is picked" "$R" "$MBPT"

echo "── 2g. the MBP's circuit breaker: 3 bad outcomes in a row (a reviewer that DIED, a TIMEOUT, an identity-unlinked) take it out of the step for 2 h (ga-oonv3sa) ──"
# O gêmeo do 2e, com o desfecho a mais que o modo de falha de 08/12 pede: `dead` = o revisor do MBP que morreu antes de entregar (a sessão que nasce morta não vira TIMEOUT por 24+ min: com o MBP ligado e o 16 em cooldown o gate ficou 6 min com 0 revisões).
# Os 3 desfechos do 16 chegam pelo MESMO gancho do dispatcher (gate_remote_mini16_note repassa ao do MBP); `dead` vem do re-spawn do slot (testado abaixo com o bloco REAL). O fim-a-fim de verdade (o MBP falhando ao vivo) é do mini 64.
BM1="$MBPT-adhoc-Aa11Bb22Cc"; BM2="$MBPT-adhoc-Dd33Ee44Ff"; BMENV=""
bmc() { mkcity "$TMP/$1"; flag_on "$TMP/$1"; add_mbp_rev "$TMP/$1"; flagmbp "$TMP/$1"; printf '%s' "$TMP/$1"; }   # a fresh city, the MBP on and with room
bmn() { local lib="$1" city="$2"; shift 2; env GC_CITY="$city" ${BMENV:-} bash -c 'set -euo pipefail; source "$0"; gate_remote_mbp_note "$@"; echo END' "$lib" "$@" 2>&1; }
bcf() { printf '%s/.gc/gate-remote-mbp.cooldown' "$1"; }
bld() { printf '%s/.gc/gate-remote-mbp.outcomes' "$1"; }
bdl() { cut -d' ' -f1 "$(bcf "$1")" 2>/dev/null; }
mpick() { pick "$1" "$2" FAKE_SSH_MODE=byhost FAKE_MBP_LIST= ${3:+"$3"}; }   # the pick with the MBP having room
C="$(bmc g1)"; bmn "$LIB" "$C" dead vb-1 "$BM1" >/dev/null; bmn "$LIB" "$C" timeout vb-2 "$BM2" >/dev/null
[ ! -e "$(bcf "$C")" ] && ok "2 bad outcomes (a death and a TIMEOUT): no cooldown (N is 3)" || bad "2 bad outcomes already wrote a cooldown"
R="$(bmn "$LIB" "$C" unlinked vb-3 "" "$MBPT")"
has "the 3rd (identity-unlinked, named by its AUTHOR, no link) trips: the warning says so" "$R" "mbp breaker TRIPPED: 3 bad outcomes in a row"; has "…and the call ended well under set -e" "$R" "END"
DL="$(bdl "$C")"; NOW="$(date +%s)"; [ -n "$DL" ] && [ "$DL" -gt $((NOW + 7100)) ] && [ "$DL" -le $((NOW + 7200)) ] && ok "…the cooldown file's deadline is 2 h ahead" || bad "deadline off: [$DL] now [$NOW]"
has "…and its reason travels in the file" "$(cat "$(bcf "$C")")" "3 in a row, last unlinked on vb-3"
: > "$SSHLOG"; R="$(mpick "$LIB" "$C" FAKE_SSH_LOG="$SSHLOG")"
eq "cooldown: the pick leaves the MBP for the Hetzner node (kind=node)" "$(tpl "$R")/$(kind "$R")" "gate-reviewer-remote/node"
has "…the log line gives the minutes left and the reason" "$R" "mbp cooldown (120 min left: 3 in a row, last unlinked on vb-3"
eq "…and the MBP's gate was NOT asked (no ssh to a laptop that is failing)" "$(grep -c '^gate' "$SSHLOG" | tr -d ' ')" "0"
C="$(bmc g2)"; bmn "$LIB" "$C" dead vb-1 "$BM1" >/dev/null; bmn "$LIB" "$C" dead vb-2 "$BM2" >/dev/null; bmn "$LIB" "$C" ok vb-3 "$BM1" >/dev/null; bmn "$LIB" "$C" dead vb-4 "$BM2" >/dev/null
[ ! -e "$(bcf "$C")" ] && ok "dead, dead, ok, dead: an ok in the middle resets the count (IN A ROW)" || bad "an ok in the middle did not reset the count"
C="$(bmc g3)"; for i in 1 2 3; do bmn "$LIB" "$C" dead vb-1 "$BM1" >/dev/null; done
{ [ ! -e "$(bcf "$C")" ] && [ "$(wc -l < "$(bld "$C")" | tr -d ' ')" = 1 ]; } && ok "the same verdict bead seen three times counts once (the collect re-reads it every sweep)" || bad "the same bead counted more than once"
C="$(bmc g4)"; i=0; for nm in gate-reviewer-remote-adhoc-0123456789 gate-reviewer-adhoc-0123456789 "${MBPT}x" "$M16T-adhoc-Aa11Bb22Cc" dog-remote-mbp-1; do
  i=$((i + 1)); bmn "$LIB" "$C" timeout "vb-n$i" "$nm" >/dev/null; bmn "$LIB" "$C" timeout "vb-m$i" "$nm" >/dev/null; bmn "$LIB" "$C" dead "vb-d$i" "$nm" >/dev/null; done
{ [ ! -e "$(bld "$C")" ] && [ ! -e "$(bcf "$C")" ]; } && ok "reviewers that are not the MBP's (Hetzner, local, lookalike, the 16's, another role on the MBP) leave NO ledger line and no cooldown" || bad "a non-MBP name left a trace: $(ls "$C/.gc")"
C="$(bmc g5)"; for nm in "" "$BM1;x" "$MBPT x"; do for w in timeout unlinked dead; do
  eq "a name that cannot be read [${nm:-empty}], $w: not counted, and silent here (the 16's hook, called with the same arguments, is the one that says so)" "$(bmn "$LIB" "$C" "$w" vb-u "$nm")" "END"; done; done
[ ! -e "$(bld "$C")" ] && ok "…and none of those wrote a ledger line" || bad "an unreadable name was recorded"
eq "an unreadable name next to the MBP's own: counted, nothing to say" "$(bmn "$LIB" "$C" timeout vb-w "$BM1;x" "$BM2")" "END"; eq "…and it is in the ledger" "$(grep -c ' vb-w timeout' "$(bld "$C")")" "1"
C="$(bmc g6)"; bmn "$LIB" "$C" explode vb-1 "$BM1" >/dev/null; bmn "$LIB" "$C" timeout "vb 1" "$BM1" >/dev/null; bmn "$LIB" "$C" timeout vb-1 >/dev/null; bmn "$LIB" "$C" >/dev/null
[ ! -e "$(bld "$C")" ] && ok "an unknown outcome word, a bead id with a space, too few arguments, none: nothing is written" || bad "bad arguments wrote the ledger"
C="$(bmc g7)"; BMENV="GATE_REMOTE_MBP_BREAKER_N=2 GATE_REMOTE_MBP_COOLDOWN_SECS=60"; bmn "$LIB" "$C" dead vb-1 "$BM1" >/dev/null; bmn "$LIB" "$C" dead vb-2 "$BM2" >/dev/null; BMENV=""
DL="$(bdl "$C")"; NOW="$(date +%s)"; [ -n "$DL" ] && [ "$DL" -gt "$NOW" ] && [ "$DL" -le $((NOW + 60)) ] && ok "N=2, 60 s: the second trips, for the 60 s asked" || bad "N=2/60 s: deadline [${DL:-none}] now [$NOW]"
C="$(bmc g8)"; BMENV="GATE_REMOTE_MBP_BREAKER_N=abc GATE_REMOTE_MBP_COOLDOWN_SECS=0"; for i in 1 2 3; do bmn "$LIB" "$C" dead "vb-$i" "$BM1" >/dev/null; done; BMENV=""
DL="$(bdl "$C")"; NOW="$(date +%s)"; [ -n "$DL" ] && [ "$DL" -gt $((NOW + 7100)) ] && ok "N and seconds that are not integers >= 1 fall back to 3 and 2 h" || bad "bad knobs: deadline [${DL:-none}]"
C="$(bmc g9)"; BMENV="GATE_REMOTE_MBP_BREAKER_N=00"; bmn "$LIB" "$C" dead vb-1 "$BM1" >/dev/null; BMENV=""
[ ! -e "$(bcf "$C")" ] && ok "N=00 is a zero like 0: one bad outcome does not trip (it falls back to 3)" || bad "N=00 tripped at one bad outcome"
C="$(bmc g10)"; BMENV="GATE_REMOTE_MBP_COOLDOWN_SECS=08"; for i in 1 2 3; do R="$(bmn "$LIB" "$C" dead "vb-$i" "$BM1")"; done; BMENV=""
has "SECS=08 (decimal, not octal): the 3rd trips and says 8s" "$R" "for 8s"; has "…and the call ends well under set -e (no octal abort)" "$R" "END"
C="$(bmc g11)"; BMENV="GATE_REMOTE_MBP_COOLDOWN_SECS=0600"; for i in 1 2 3; do bmn "$LIB" "$C" dead "vb-$i" "$BM1" >/dev/null; done; BMENV=""
DL="$(bdl "$C")"; NOW="$(date +%s)"; [ -n "$DL" ] && [ "$DL" -gt $((NOW + 500)) ] && [ "$DL" -le $((NOW + 600)) ] && ok "SECS=0600 is 600 s (octal would be 384)" || bad "SECS=0600: deadline [${DL:-none}] now [$NOW]"
C="$(bmc g12)"; BMENV="GATE_REMOTE_MBP_COOLDOWN_SECS=00"; for i in 1 2 3; do bmn "$LIB" "$C" dead "vb-$i" "$BM1" >/dev/null; done; BMENV=""
DL="$(bdl "$C")"; NOW="$(date +%s)"; [ -n "$DL" ] && [ "$DL" -gt $((NOW + 7100)) ] && ok "SECS=00 is a zero like 0: it falls back to 2 h" || bad "SECS=00: deadline [${DL:-none}] now [$NOW]"
C="$(bmc g13)"; for i in 1 2 3; do bmn "$LIB" "$C" dead "vb-$i" "$BM1" >/dev/null; done; printf '%s old reason\n' $(( $(date +%s) - 5 )) > "$(bcf "$C")"
eq "deadline passed: the MBP is asked again and serves (half-open)" "$(tpl "$(mpick "$LIB" "$C")")" "$MBPT"
R="$(bmn "$LIB" "$C" dead vb-4 "$BM2")"; has "…and ONE more bad outcome trips it again at once (the count survives the wait)" "$R" "TRIPPED: 4 bad outcomes in a row"
eq "…out again" "$(tpl "$(mpick "$LIB" "$C")")" "gate-reviewer-remote"
R="$(bmn "$LIB" "$C" ok vb-5 "$BM1")"; has "an MBP reviewer that delivers closes the breaker" "$R" "mbp breaker CLOSED"
{ [ ! -e "$(bcf "$C")" ] && [ "$(tpl "$(mpick "$LIB" "$C")")" = "$MBPT" ]; } && ok "…the cooldown file is gone and the MBP serves again" || bad "the cooldown file survived an ok"
C="$(bmc g14)"; for spec in "empty:" "garbage:no deadline here" "negative:-5 x" "huge:99999999999999999999 x"; do
  printf '%s' "${spec#*:}" > "$(bcf "$C")"; R="$(mpick "$LIB" "$C")"
  eq "a cooldown file that cannot be read [${spec%%:*}]: the MBP stays OUT, it is not 'empty'" "$(tpl "$R")" "gate-reviewer-remote"; has "…and the log says unknown" "$R" "mbp unknown ("; done
C="$(bmc g15)"; mkdir "$(bcf "$C")"; R="$(mpick "$LIB" "$C")"; eq "the cooldown path is a directory: the MBP stays out" "$(tpl "$R")" "gate-reviewer-remote"; has "…and the log says it is not a readable file" "$R" "not a readable file"
C="$(bmc g16)"; ln -s "$TMP/nowhere" "$(bcf "$C")"; R="$(mpick "$LIB" "$C")"; eq "the cooldown path is a broken link: the MBP stays out" "$(tpl "$R")" "gate-reviewer-remote"; has "…and the log says broken link" "$R" "broken link"
C="$(bmc g17)"; mkdir "$(bld "$C")"; R="$(bmn "$LIB" "$C" dead vb-1 "$BM1")"; has "the ledger cannot be read (a directory): said out loud, nothing recorded" "$R" "is unreadable"; has "…and the call still ends well" "$R" "END"
R="$(BMENV="GATE_REMOTE_MBP_OUTCOMES_FILE=$TMP/no/such/dir/x" bmn "$LIB" "$C" dead vb-1 "$BM1")"; has "the ledger cannot be written: said out loud" "$R" "cannot write"
R="$(env -u GC_CITY bash -c 'set -euo pipefail; source "$0"; gate_remote_mbp_note dead vb-1 "$1"; echo END' "$LIB" "$BM1" 2>&1)"; has "no GC_CITY and no override: said out loud, nothing recorded" "$R" "no path for its state files"
C="$(bmc g18)"; R="$(env GC_CITY="$C" bash -c 'set -euo pipefail; warn() { echo "W:$*"; }; source "$0"; for i in 1 2 3; do gate_remote_mbp_note dead "vb-$i" "$1"; done' "$LIB" "$BM1" 2>&1)"; has "inside the dispatcher the breaker's lines go through its own warn" "$R" "W:mbp breaker TRIPPED"
C="$(bmc g19)"; R="$(env GC_CITY="$C" FAKE_SSH_MODE=byhost FAKE_MBP_LIST= /bin/bash -c 'set -euo pipefail; source "$0"; for i in 1 2 3; do gate_remote_mbp_note dead "vb-$i" "$1" 2>/dev/null; done; gate_remote_pick_template; printf "%s" "$GATE_REMOTE_PICK_TEMPLATE"' "$LIB" "$BM1" 2>&1)"
eq "/bin/bash (3.2) under set -euo pipefail: three bad outcomes take the MBP out" "$R" "gate-reviewer-remote"
C="$(bmc g20)"; for i in 1 2 3; do env GC_CITY="$C" bash -c 'set -euo pipefail; source "$0"; gate_remote_mini16_note timeout "vb-$1" "$2"' "$LIB" "$i" "$BM1" >/dev/null 2>&1; done
{ [ -e "$(bcf "$C")" ] && [ ! -e "$(ldg "$C")" ] && [ ! -e "$(cdf "$C")" ]; } && ok "the 16's hook feeds the MBP's breaker (3 TIMEOUTs of MBP reviewers trip it) and does NOT touch the 16's own files" || bad "the 16's hook did not feed the MBP breaker: $(ls "$C/.gc")"
C="$(bmc g21)"; for i in 1 2 3; do b16 "$LIB" "$C" timeout "vb-$i" "$N1" >/dev/null; done
{ [ ! -e "$(bld "$C")" ] && [ ! -e "$(bcf "$C")" ] && [ -e "$(cdf "$C")" ]; } && ok "reviewers of the 16 trip the 16's breaker and leave the MBP's files alone" || bad "a 16 outcome touched the MBP's breaker: $(ls "$C/.gc")"
C="$(bmc g22)"; add_mini16 "$C"; flag16 "$C"; b16 "$LIB" "$C" timeout vb-1 "$N1" >/dev/null; b16 "$LIB" "$C" timeout vb-2 "$N2" >/dev/null
R="$(mpick "$LIB" "$C")"; eq "the 16 in cooldown, the MBP healthy: the MBP serves" "$(tpl "$R")/$(kind "$R")" "$MBPT/node"; has "…and the 16's reason travels first" "$R" "mini16 cooldown ("
# o gancho `dead` do re-spawn do slot, rodado a partir do respawn_reviewer_slot REAL (extraído pelo texto) com o disjuntor falso: que template avisa o quê
sed -n '/^respawn_reviewer_slot() {$/,/^}$/p' "$DISPATCHER" > "$TMP/rsp.fn"
cat > "$TMP/rsp.sh" <<'SH'
set -uo pipefail
GC_CITY=/x; BRANCH=b; GATE_REMOTE_LIB_OK=1; VERDICT_BEAD_IDS=(vb-t); SESSION_IDS=(S1); REVIEWER_TEMPLATE=("$1")
log() { :; }; warn() { :; }; gate_bounded_spawn() { echo '{}'; }; gate_remote_pick_template() { GATE_REMOTE_PICK_KIND=inert; }
gate_remote_mbp_note() { echo "NOTE $*" >> "$NOTELOG"; }
[ "$2" = 1 ] || unset -f gate_remote_mbp_note
source "$3"; respawn_reviewer_slot 0 >/dev/null 2>&1 || true
SH
rdead() { : > "$TMP/note.log"; env NOTELOG="$TMP/note.log" bash "$TMP/rsp.sh" "$1" "${2:-1}" "$TMP/rsp.fn" >/dev/null 2>&1; cat "$TMP/note.log"; }
eq "a slot that ran on the MBP and died: the breaker is told dead, with the verdict bead and the TEMPLATE (the session id carries no name)" "$(rdead "$MBPT")" "NOTE dead vb-t $MBPT"
eq "…a slot that ran on the 16: the hook fires with ITS template (the note itself ignores what is not the MBP's)" "$(rdead "$M16T")" "NOTE dead vb-t $M16T"
eq "…a LOCAL slot that died: nobody is told" "$(rdead gate-reviewer)" ""
eq "…without the breaker loaded (the declare -F guard) the re-convene still goes on and nothing is told" "$(rdead "$MBPT" 0)" ""
cat > "$TMP/rsp2.sh" <<'SH'
set -uo pipefail
GC_CITY="$1"; BRANCH=b; GATE_REMOTE_LIB_OK=1; SESSION_IDS=(S1); REVIEWER_TEMPLATE=("$2")
log() { :; }; warn() { :; }; gate_bounded_spawn() { echo '{}'; }
source "$3"; source "$4"
for i in 1 2 3; do VERDICT_BEAD_IDS=("vb-$i"); respawn_reviewer_slot 0 >/dev/null 2>&1 || true; done
SH
C="$(bmc g23)"; bash "$TMP/rsp2.sh" "$C" "$MBPT" "$LIB" "$TMP/rsp.fn" >/dev/null 2>&1
[ -e "$(bcf "$C")" ] && ok "end to end: three MBP slots that died (the REAL re-convene feeding the REAL breaker) take the MBP out" || bad "three dead MBP slots did not trip the breaker: $(ls "$C/.gc")"
C="$(bmc g24)"; bash "$TMP/rsp2.sh" "$C" gate-reviewer "$LIB" "$TMP/rsp.fn" >/dev/null 2>&1
[ ! -e "$(bld "$C")" ] && ok "…three LOCAL slots that died leave the MBP's ledger alone" || bad "a local slot's death was recorded against the MBP"

echo "── 3. Bash 3.2 under the dispatcher's own strict mode ──"
mkcity "$TMP/c4"; flag_on "$TMP/c4"
R="$(env GC_CITY="$TMP/c4" /bin/bash -c 'set -euo pipefail; source "$0"; gate_remote_pick_template; printf "%s" "$GATE_REMOTE_PICK_TEMPLATE"' "$LIB" 2>&1)"
eq "/bin/bash (3.2 on macOS) sources the lib and picks remote under set -euo pipefail" "$R" "gate-reviewer-remote"
R="$(env GC_CITY="$TMP/c4" FAKE_SSH_MODE=full4 /bin/bash -c 'set -euo pipefail; source "$0"; gate_remote_pick_template; printf "%s" "$GATE_REMOTE_PICK_TEMPLATE"' "$LIB" 2>&1)"
eq "…and picks local when the node is full" "$R" "gate-reviewer"

echo "── 4. the dispatcher: load block, node-first spawn, re-convene, no pointer for a node slot ──"
LOADBLK="$(sed -n '/# SELFTEST-EXTRACT remote-lib-load: BEGIN/,/# SELFTEST-EXTRACT remote-lib-load: END/p' "$DISPATCHER")"
if [ -z "$LOADBLK" ]; then bad "remote-lib-load block not found in the dispatcher"; else
  ok "located the lib-load block"
  mkdir -p "$TMP/lc/packs/town-deltas/assets"
  eq "lib present → GATE_REMOTE_LIB_OK=1" "$(GC_CITY="$TMP/lc" bash -c 'set -euo pipefail; cp "$1" "$GC_CITY/packs/town-deltas/assets/"; eval "$2"; echo $GATE_REMOTE_LIB_OK' _ "$LIB" "$LOADBLK" 2>&1)" "1"
  rm -f "$TMP/lc/packs/town-deltas/assets/gate-remote-reviewers.lib.sh"
  eq "lib ABSENT → GATE_REMOTE_LIB_OK=0 and the dispatcher lives" "$(GC_CITY="$TMP/lc" bash -c 'set -euo pipefail; eval "$1"; echo $GATE_REMOTE_LIB_OK' _ "$LOADBLK" 2>&1)" "0"
  printf 'false\n' > "$TMP/lc/packs/town-deltas/assets/gate-remote-reviewers.lib.sh"
  eq "lib whose top level FAILS → 0 and the dispatcher lives (set -e)" "$(GC_CITY="$TMP/lc" bash -c 'set -euo pipefail; eval "$1"; echo "$GATE_REMOTE_LIB_OK"' _ "$LOADBLK" 2>&1)" "0"
  printf 'x=(\n' > "$TMP/lc/packs/town-deltas/assets/gate-remote-reviewers.lib.sh"
  eq "lib with a syntax error → 0" "$(GC_CITY="$TMP/lc" bash -c 'set -euo pipefail; eval "$1"; echo "$GATE_REMOTE_LIB_OK"' _ "$LOADBLK" 2>&1 | tail -n1)" "0"
fi

# Load the dispatcher's real functions (the same way the g3m45n selftest does) and put mocks around them.
GATE_DISPATCHER_LIB_ONLY=1 source "$DISPATCHER" || { echo "FATAL: could not source the dispatcher in lib-only mode"; exit 1; }
for _fn in gate_deliver_review_task gate_review_nudge_message respawn_reviewer_slot capture_spawn_err_tail gate_bounded_spawn; do
  type "$_fn" >/dev/null 2>&1 || { echo "FATAL: $_fn is not defined by the dispatcher"; exit 1; }
done
# The dispatcher hard-wires GC_CITY to the live city, which does not carry this lib until it is deployed. Load the lib under test directly.
# shellcheck disable=SC1090
source "$LIB"
LOGF="$TMP/dispatcher.log"; : > "$LOGF"
log()  { printf 'LOG %s\n' "$*" >> "$LOGF"; }
warn() { printf 'WARN %s\n' "$*" >> "$LOGF"; }
err()  { printf 'ERR %s\n' "$*" >> "$LOGF"; }

SPAWNLOG="$TMP/spawn.calls"
MOCK_NODE=ok       # ok | fail | empty | timeout
MOCK_LOCAL=ok      # ok | fail
gc() {
  [ "${1:-}" = "--city" ] && shift 2
  case "${1:-} ${2:-}" in
    "session new")
      local _tpl="${3:-}"
      printf '%s\n' "$_tpl" >> "$SPAWNLOG"
      case "$_tpl" in
        gate-reviewer-remote|gate-reviewer-remote-mini16|gate-reviewer-remote-mbp)
          case "$MOCK_NODE" in
            ok)      echo '{"session_id":"ga-NODE","session_name":"gate-reviewer-remote-adhoc-0123456789"}'; return 0 ;;
            fail)    echo "gc session new: host hetzner is at its cap" >&2; return 1 ;;
            empty)   return 0 ;;
            timeout) echo "spawn_timeout: 'gc session new' passed 150s (exit=124)" >&2; return 124 ;;
          esac ;;
        gate-reviewer)
          if [ "$MOCK_LOCAL" = "ok" ]; then echo '{"session_id":"ga-LOCAL","session_name":"gate-reviewer-LOCAL"}'; return 0; fi
          echo "gc session new: boom" >&2; return 1 ;;
      esac ;;
    "session wake"|"session pin") return 0 ;;
    "session peek") echo "peek"; return 0 ;;
  esac
  return 0
}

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
gate_nudge() { printf '%s' "${2:-}" > "$NUDGED/$1"; return 0; }   # the message handed to the queue, per session id

BRANCH="fix/ga-demo"; BRANCH_SHA="0123456789abcdef0123456789abcdef01234567"; REQUIRED_REVIEWERS=1
make_task() { printf 'QUALITY GATE REVIEW — You are reviewer %s of 1 for branch: %s\nlens: CORRECTNESS\n' "$1" "$BRANCH"; head -c 3000 /dev/zero | tr '\0' 'd'; printf '\nbd -C "x" close "%s"\n' "$2"; }
TASK="$(make_task 1 vb0)"
write_comments() { jq -n --arg t "$1" '[{"id":"c1","issue_id":"vb","author":"gate","text":$t,"created_at":"2026-10-10T00:00:00Z"}]' > "$COMMENTS_FILE"; }

echo "  · 4a. the node slot is never sent a pointer"
REVIEWER_POINTER_OK=(1 1 1); REVIEWER_NUDGE_SENT=(0 0 0); REVIEWER_TEMPLATE=("gate-reviewer-remote" "gate-reviewer")
rm -f "$NUDGED"/*
gate_deliver_review_task 0 sidR "$TASK" 1 vb0 send
gate_deliver_review_task 1 sidL "$TASK" 1 vb1 send
gate_deliver_review_task 2 sidU "$TASK" 1 vb2 send
cmp -s "$NUDGED/sidR" <(printf '%s' "$TASK") && ok "remote slot with POINTER_OK=1: the nudge is the FULL task, byte for byte" || bad "remote slot got something other than the full task: $(head -c 80 "$NUDGED/sidR")"
case "$(cat "$NUDGED/sidL")" in "QUALITY GATE REVIEW — POINTER"*) ok "local slot with POINTER_OK=1: still a pointer (nothing changed for it)" ;; *) bad "local slot lost its pointer: $(head -c 80 "$NUDGED/sidL")" ;; esac
case "$(cat "$NUDGED/sidU")" in "QUALITY GATE REVIEW — POINTER"*) ok "a slot nobody filled (template empty) keeps the old pointer behaviour" ;; *) bad "unfilled slot changed behaviour: $(head -c 80 "$NUDGED/sidU")" ;; esac
rm -f "$NUDGED"/*; REVIEWER_POINTER_OK=(1); REVIEWER_NUDGE_SENT=(0); REVIEWER_TEMPLATE=("gate-reviewer-remote")
gate_deliver_review_task 0 sidR "$TASK" 1 vb0 retry
cmp -s "$NUDGED/sidR" <(printf '%s' "$TASK") && ok "…and the ACK-retry path to a node slot sends the full task too" || bad "retry to a node slot sent a pointer"
rm -f "$NUDGED"/*; REVIEWER_POINTER_OK=(1); REVIEWER_NUDGE_SENT=(0); REVIEWER_TEMPLATE=("$M16T")
gate_deliver_review_task 0 sidR "$TASK" 1 vb0 send
cmp -s "$NUDGED/sidR" <(printf '%s' "$TASK") && ok "a slot on the 16 is sent the FULL task too (it reads no bead comment: same shim, no pointer)" || bad "a slot on the 16 got a pointer: $(head -c 80 "$NUDGED/sidR")"
rm -f "$NUDGED"/*; REVIEWER_POINTER_OK=(1); REVIEWER_NUDGE_SENT=(0); REVIEWER_TEMPLATE=("$MBPT")
gate_deliver_review_task 0 sidR "$TASK" 1 vb0 send
cmp -s "$NUDGED/sidR" <(printf '%s' "$TASK") && ok "a slot on the MBP is sent the FULL task too (the same shim: it reads no bead comment, so a pointer would leave it with no task to review)" || bad "a slot on the MBP got a pointer: $(head -c 80 "$NUDGED/sidR")"

echo "  · 4b. Step 7 spawn: the real block, extracted"
SPAWNBLK="$(sed -n '/# SELFTEST-EXTRACT reviewer-spawn-node-first: BEGIN/,/# SELFTEST-EXTRACT reviewer-spawn-node-first: END/p' "$DISPATCHER")"
[ -n "$SPAWNBLK" ] && ok "located the node-first spawn block" || bad "node-first spawn block not found"
# run_spawn <city> [flag-on] — runs the block as slot i=1 under -e/-u (as the dispatcher does) and prints "sid|template|calls|log"
run_spawn() {
  local city="$1"; : > "$SPAWNLOG"; : > "$LOGF"; REVIEWER_TEMPLATE=(); SESSION_ID=""; SESSION_JSON=""
  ( set -eu
    GC_CITY="$city"; GATE_REMOTE_LIB_OK="${LIBOK:-1}"; i=1
    eval "$SPAWNBLK"
    printf '%s|%s' "$SESSION_ID" "${REVIEWER_TEMPLATE[0]:-}" ) > "$TMP/spawn.out" 2>"$TMP/spawn.err"
  local rc=$?
  printf '%s|calls=%s|rc=%s' "$(cat "$TMP/spawn.out")" "$(tr '\n' ',' < "$SPAWNLOG")" "$rc"
}
SC="$TMP/sc"; mkcity "$SC"; MOCK_NODE=ok; MOCK_LOCAL=ok; LIBOK=1
export FAKE_SSH_MODE=room
R="$(run_spawn "$SC")";           eq "flag off: ONE spawn, local, template slot untouched" "$R" "ga-LOCAL||calls=gate-reviewer,|rc=0"
flag_on "$SC"
R="$(run_spawn "$SC")";           eq "flag on + room + node spawns: ONE spawn, on the node, slot remembers it" "$R" "ga-NODE|gate-reviewer-remote|calls=gate-reviewer-remote,|rc=0"
has "…and the log names the choice" "$(cat "$LOGF")" "remote reviewer first"
MOCK_NODE=fail
R="$(run_spawn "$SC")";           eq "node spawn FAILS: falls back to local in the same step, slot stays local" "$R" "ga-LOCAL||calls=gate-reviewer-remote,gate-reviewer,|rc=0"
has "…and says so (warn)" "$(grep '^WARN' "$LOGF")" "falling back to the local reviewer"
MOCK_NODE=empty
R="$(run_spawn "$SC")";           eq "node spawn returns nothing: falls back to local" "$R" "ga-LOCAL||calls=gate-reviewer-remote,gate-reviewer,|rc=0"
MOCK_NODE=timeout
R="$(run_spawn "$SC")";           eq "node spawn TIMES OUT (outcome unknown): falls back to local (a stray node session idles out; never two reviewers for the slot)" "$R" "ga-LOCAL||calls=gate-reviewer-remote,gate-reviewer,|rc=0"
# ga-n4ql4ur: Step 0b-1 admitted this run on the node's room while the LOCAL ceiling was full (GATE_NODE_ADMITTED=1). If the node then gives no
# session the reviewer opens local above that ceiling: never a run without a reviewer, but the log must say it (a verdict timeout on a reviewer
# held in start-pending would otherwise read as a bad review). An ordinary run, or one whose node spawn works, gets no such line.
MOCK_NODE=fail
R="$(GATE_NODE_ADMITTED=1 run_spawn "$SC")"; eq "admitted on the node's room + node spawn FAILS: still falls back to local (never a run without a reviewer)" "$R" "ga-LOCAL||calls=gate-reviewer-remote,gate-reviewer,|rc=0"
has "…and the WARN says the run opens local above the local ceiling (ga-n4ql4ur)" "$(grep '^WARN' "$LOGF")" "above the local ceiling"
R="$(run_spawn "$SC")"
case "$(grep '^WARN' "$LOGF")" in *ga-n4ql4ur*) bad "an ordinary run (not admitted on the node's room) got the ga-n4ql4ur warning" ;; *) ok "…an ordinary run (GATE_NODE_ADMITTED unset) gets no such warning" ;; esac
MOCK_NODE=ok
R="$(GATE_NODE_ADMITTED=1 run_spawn "$SC")"; eq "admitted on the node's room + node spawn WORKS: the node's session, as intended" "$R" "ga-NODE|gate-reviewer-remote|calls=gate-reviewer-remote,|rc=0"
case "$(grep '^WARN' "$LOGF")" in *ga-n4ql4ur*) bad "the warning fired although the node took the reviewer" ;; *) ok "…and no warning (the node took it)" ;; esac
MOCK_NODE=ok; MOCK_LOCAL=fail
R="$(run_spawn "$SC")";           eq "node spawn works, local would not: the slot is the node's" "$R" "ga-NODE|gate-reviewer-remote|calls=gate-reviewer-remote,|rc=0"
MOCK_NODE=fail
R="$(run_spawn "$SC")";           eq "both fail: no session (the dispatcher's own abort path takes over), rc 0 from the block" "$R" "||calls=gate-reviewer-remote,gate-reviewer,|rc=0"
MOCK_NODE=ok; MOCK_LOCAL=ok
FAKE_SSH_MODE=full4 R="$(FAKE_SSH_MODE=full4 run_spawn "$SC")"; eq "node full: straight to local, the node spawn is never attempted" "$R" "ga-LOCAL||calls=gate-reviewer,|rc=0"
has "…and the log says why (full)" "$(cat "$LOGF")" "full"
R="$(FAKE_SSH_MODE=down run_spawn "$SC")"; eq "node unreachable: straight to local" "$R" "ga-LOCAL||calls=gate-reviewer,|rc=0"
LIBOK=0
R="$(run_spawn "$SC")";           eq "lib NOT loaded (flag on): local only, the old path" "$R" "ga-LOCAL||calls=gate-reviewer,|rc=0"
LIBOK=1
rm -f "$SC/.gc/gate-remote-reviewers.on"
R="$(run_spawn "$SC")";           eq "flag removed again: local only, the log stays silent about the node" "$R" "ga-LOCAL||calls=gate-reviewer,|rc=0"
eq "…(no remote-reviewer line in the log)" "$(grep -c 'remote reviewer\|Reviewer 1:' "$LOGF" | tr -d ' ')" "0"
SC16="$TMP/sc16"; mkcity "$SC16"; add_mini16 "$SC16"; flag16 "$SC16"; MOCK_NODE=ok; MOCK_LOCAL=ok
R="$(FAKE_SSH_MODE=byhost run_spawn "$SC16")"; eq "the 16's flag on + room: ONE spawn, of the 16's template, and the slot remembers it" "$R" "ga-NODE|$M16T|calls=$M16T,|rc=0"
MOCK_NODE=fail
R="$(FAKE_SSH_MODE=byhost run_spawn "$SC16")"; eq "the 16's spawn FAILS: falls back to local in the same step (never a run without a reviewer)" "$R" "ga-LOCAL||calls=$M16T,gate-reviewer,|rc=0"
MOCK_NODE=ok
SCM="$TMP/scm"; mkcity "$SCM"; add_mbp_rev "$SCM"; flagmbp "$SCM"
R="$(FAKE_SSH_MODE=byhost FAKE_MBP_LIST= run_spawn "$SCM")"; eq "the MBP's flag on + room: ONE spawn, of the MBP's template, and the slot remembers it" "$R" "ga-NODE|$MBPT|calls=$MBPT,|rc=0"
MOCK_NODE=fail
R="$(FAKE_SSH_MODE=byhost FAKE_MBP_LIST= run_spawn "$SCM")"; eq "the MBP's spawn FAILS: falls back to local in the same step (never a run without a reviewer)" "$R" "ga-LOCAL||calls=$MBPT,gate-reviewer,|rc=0"
MOCK_NODE=ok
unset FAKE_SSH_MODE

echo "  · 4c. re-convene (respawn_reviewer_slot, the real function)"
RC_="$TMP/rc"; mkcity "$RC_"; GC_CITY="$RC_"; export FAKE_SSH_MODE=room
run_respawn() { # $1=prev template of slot 0 ("" = local)  → "sid|template|calls|nudge-bytes"
  : > "$SPAWNLOG"; : > "$LOGF"; : > "$BD_ASSIGN_FILE"; rm -f "$NUDGED"/*; write_comments "$TASK"
  VERDICT_BEAD_IDS=(vb0); SESSION_IDS=(ga-old); REVIEW_TASKS=("$TASK"); REVIEWER_NUDGE_SENT=(1); REVIEWER_POINTER_OK=(1); REVIEWER_TASK_EMBEDDED=(1)
  REVIEWER_ACKED=(1); REVIEWER_PEEK_BASELINE=(x); REVIEWER_TEMPLATE=("$1")
  respawn_reviewer_slot 0 >/dev/null 2>&1; local rc=$?
  local sid="${SESSION_IDS[0]}" nb=0
  [ -f "$NUDGED/$sid" ] && nb="$(wc -c < "$NUDGED/$sid" | tr -d ' ')"
  printf '%s|%s|calls=%s|nudge=%s|rc=%s' "$sid" "${REVIEWER_TEMPLATE[0]:-}" "$(tr '\n' ',' < "$SPAWNLOG")" "$nb" "$rc"
}
TASKLEN="$(printf '%s' "$TASK" | wc -c | tr -d ' ')"
MOCK_NODE=ok; MOCK_LOCAL=ok; GATE_REMOTE_LIB_OK=1
R="$(run_respawn "")";            has "flag off: the replacement is local" "$R" "ga-LOCAL|gate-reviewer|calls=gate-reviewer,"
case "$R" in *"nudge=$TASKLEN|"*) bad "flag off: the local replacement got the FULL task instead of the pointer" ;; *) ok "…and it keeps the pointer (task proven on the bead)" ;; esac
flag_on "$RC_"
R="$(run_respawn "")";            has "flag on + room, slot was local: the replacement goes to the node" "$R" "ga-NODE|gate-reviewer-remote|calls=gate-reviewer-remote,"
has "…and gets the FULL task (no pointer to a bead the node cannot read)" "$R" "nudge=$TASKLEN|"
R="$(run_respawn "gate-reviewer-remote")"; has "slot was on the node and died: the replacement is LOCAL even with room on the node" "$R" "ga-LOCAL|gate-reviewer|calls=gate-reviewer,|"
has "…and says why" "$(cat "$LOGF")" "ran on the node and died"
R="$(run_respawn "$M16T")";                has "slot was on the 16 and died: the replacement is LOCAL even with room on the node" "$R" "ga-LOCAL|gate-reviewer|calls=gate-reviewer,|"
GC_CITY="$SC16"; R="$(FAKE_SSH_MODE=byhost run_respawn "")"; GC_CITY="$RC_"
has "slot was local and the 16 has room: the replacement goes to the 16, with the FULL task" "$R" "ga-NODE|$M16T|calls=$M16T,"; has "…whole task, no pointer" "$R" "nudge=$TASKLEN|"
R="$(run_respawn "$MBPT")";                has "slot was on the MBP and died: the replacement is LOCAL even with room on the node" "$R" "ga-LOCAL|gate-reviewer|calls=gate-reviewer,|"
GC_CITY="$SCM"; R="$(FAKE_SSH_MODE=byhost FAKE_MBP_LIST= run_respawn "")"; GC_CITY="$RC_"
has "slot was local and the MBP has room: the replacement goes to the MBP, with the FULL task" "$R" "ga-NODE|$MBPT|calls=$MBPT,"; has "…whole task, no pointer" "$R" "nudge=$TASKLEN|"
MOCK_NODE=fail
R="$(run_respawn "")";            has "node spawn fails on re-convene: falls back to local" "$R" "ga-LOCAL|gate-reviewer|calls=gate-reviewer-remote,gate-reviewer,"
MOCK_NODE=ok; MOCK_LOCAL=fail; GATE_REMOTE_LIB_OK=1
R="$(run_respawn "gate-reviewer-remote")"; has "local spawn fails too: rc 1, slot unchanged (old id kept)" "$R" "ga-old|gate-reviewer-remote|calls=gate-reviewer,|nudge=0|rc=1"
MOCK_LOCAL=ok; GATE_REMOTE_LIB_OK=0
R="$(run_respawn "")";            has "lib not loaded: local replacement" "$R" "ga-LOCAL|gate-reviewer|calls=gate-reviewer,"
GATE_REMOTE_LIB_OK=1; unset FAKE_SSH_MODE

echo "  · 4d. static guards on the dispatcher text"
CODE_SPAWNS="$(grep -n 'session new[[:space:]]\+gate-reviewer[[:space:]]*\\' "$DISPATCHER" | wc -l | tr -d ' ')"
eq "exactly three LOCAL 'session new gate-reviewer' call sites remain (respawn, first spawn, retry loop)" "$CODE_SPAWNS" "3"
NODE_SPAWNS="$(grep -n 'session new "\$GATE_REMOTE_PICK_TEMPLATE"' "$DISPATCHER" | wc -l | tr -d ' ')"
eq "exactly two node spawn sites (Step 7 and re-convene), both through gate_bounded_spawn and both opening the template the PICK chose (Hetzner or the 16)" "$NODE_SPAWNS" "2"
eq "…and no spawn names the Hetzner template directly (it would skip the 16 even when the pick chose it)" "$(grep -c 'session new "\$GATE_REMOTE_TEMPLATE"' "$DISPATCHER" | tr -d ' ')" "0"
eq "…both capture stderr to a file, none mutes it" "$(grep -A4 'session new "\$GATE_REMOTE_PICK_TEMPLATE"' "$DISPATCHER" | grep -c '2>"\$_')" "2"
eq "…and the slot remembers the PICKED template, never the global one (REVIEWER_TEMPLATE and the re-convene's _rs_tpl)" "$(grep -c '\(REVIEWER_TEMPLATE\[\$((i - 1))\]\|_rs_tpl\)="\$GATE_REMOTE_PICK_TEMPLATE"' "$DISPATCHER" | tr -d ' ')" "2"
eq "the review task is rendered ONCE per slot, before the template is chosen (one text for both templates)" "$(grep -c 'REVIEW_TASK=\$(gate_render_review_task' "$DISPATCHER" | tr -d ' ')" "1"
RENDER_LN="$(grep -n 'REVIEW_TASK=\$(gate_render_review_task' "$DISPATCHER" | head -1 | cut -d: -f1)"
PICK_LN="$(grep -n 'gate_remote_pick_template || true' "$DISPATCHER" | tail -n 1 | cut -d: -f1)"
[ -n "$RENDER_LN" ] && [ -n "$PICK_LN" ] && [ "$RENDER_LN" -lt "$PICK_LN" ] && ok "…the render line ($RENDER_LN) comes before the Step 7 pick ($PICK_LN): the pick cannot change the text" || bad "render/pick order is not what the byte-identity rests on"
eq "the E5 extra reviewer and the refino dispatcher never mention the node (always local)" "$(cat "$SELF_DIR/gate-e5-second-reviewer.lib.sh" "$SELF_DIR/refino-gate-dispatcher.sh" 2>&1 | grep -c 'GATE_REMOTE\|gate_remote\|No such file' | tr -d ' ')" "0"
hasF "$DISPATCHER" 'the flag file exists but gate-remote-reviewers.lib.sh is NOT loaded' "flag on + lib missing is announced in the log (E5 precedent), not silent"

echo "── 5. the template: agent.toml, prompt, names ──"
get() { sed -n "s/^$1 *= *\"\{0,1\}\([^\"]*\)\"\{0,1\} *\$/\1/p" "$REMOTE_TOML" | head -n1; }
case "$(get max_active_sessions)" in
  ''|*[!0-9]*) bad "max_active_sessions is not a number in the template" ;;
  *) if [ "$(get max_active_sessions)" -ge 2 ]; then ok "max_active_sessions >= 2 (never 1: crew-session-dedup would read 1 as a singleton and kill the second session; the value itself is the Mayor's: 3 in ga-yjrg7n6, 7 on 01/11)"
     else bad "max_active_sessions < 2: crew-session-dedup would read the template as a singleton and kill the second session"; fi ;;
esac
eq "min_active_sessions = 0 (no standing session: the slot is released when the review is done)" "$(get min_active_sessions)" "0"
eq "provider = claude-headless" "$(get provider)" "claude-headless"
eq "wake_mode = fresh" "$(get wake_mode)" "fresh"
eq "idle_timeout = 10m (returns the node slot)" "$(get idle_timeout)" "10m"
CITY_TOML="$CITY_SRC/city.toml"
RM="$(sed -n 's/^remote_match *= *"\([^"]*\)".*/\1/p' "$CITY_TOML" "$CITY_SRC/docs/runbooks/gc-session-ssh.md" | head -n1)"
RM_SRC="city.toml or gc-session-ssh.md (the hybrid [session] block is not committed to city.toml yet)"
[ -n "$RM" ] && ok "remote_match is readable (=$RM, from $RM_SRC)" || bad "remote_match not found in city.toml nor in gc-session-ssh.md: the name rule below cannot be checked"
case "gate-reviewer-remote-adhoc-0123456789" in *"$RM"*) [ -n "$RM" ] && ok "the engine's session name for this template carries remote_match, so the hybrid provider sends it to the node" ;; *) bad "the session name would NOT be routed to the node" ;; esac
RX="$(sed -n 's/^IDENTITY_PATTERN=//p' "$CITY_SRC/docs/runbooks/gc-session-ssh.md" | head -n1)"
python3 -I - "$RX" <<'PY' && ok "the shim's canonical identity_pattern accepts gate-reviewer-remote-adhoc-<10> and refuses the local reviewer's name" || bad "identity_pattern does not fit the node reviewer's name"
import re, sys
rx = re.compile(sys.argv[1])
sys.exit(0 if rx.fullmatch("gate-reviewer-remote-adhoc-0123456789") and not rx.fullmatch("gate-reviewer-adhoc-0123456789") else 1)
PY
blk() { awk '/^## Mandatory dimension: THE THIRD STATE/{p=1;print;next} /^## /{p=0} p' "$1" | sed -e :a -e '/^\n*$/{$d;N;ba' -e '}'; }
LB="$(blk "$LOCAL_PROMPT" | shasum | cut -d' ' -f1)"; RB="$(blk "$REMOTE_PROMPT" | shasum | cut -d' ' -f1)"
[ -n "$(blk "$LOCAL_PROMPT")" ] && ok "the local prompt still has the THIRD STATE block (the reference)" || bad "cannot find the THIRD STATE block in the local prompt"
eq "the remote prompt's THIRD STATE block is the local one, byte for byte (edit both or neither)" "$RB" "$LB"
PT="$(cat "$REMOTE_PROMPT")"
has "the remote prompt tells the reviewer to deliver by bd comment" "$PT" "bd -C"
has "…and to close the verdict bead" "$PT" "close"
has "…and knows label commands come back rc 77" "$PT" "rc 77"
for _bad in 'drain-ack && exit' 'sleep 15' '{{'; do  # the shim refuses drain-ack; the nudge wakes the session; the node has no use for template actions
  case "$PT" in *"$_bad"*) bad "the remote prompt contains [$_bad]" ;; *) ok "the remote prompt has no [$_bad]" ;; esac
done
eq "the pool-prompt skill-mention scan lists the remote template" "$(grep -c 'gate-reviewer-remote' "$SELF_DIR/pool-prompt-skill-mention.selftest.sh" | tr -d ' ')" "1"

echo "── 5c. the 16's template: agent.toml, prompt, names (ga-o3jae1a) ──"
g16() { sed -n "s/^$1 *= *\"\{0,1\}\([^\"]*\)\"\{0,1\} *\$/\1/p" "$MINI16_TOML" | head -n1; }
eq "min_active_sessions = 0 (no standing session: the 16's slot is released when the review is done)" "$(g16 min_active_sessions)" "0"
eq "provider = claude-headless" "$(g16 provider)" "claude-headless"
eq "wake_mode = fresh" "$(g16 wake_mode)" "fresh"
eq "idle_timeout = 10m (returns the 16's slot)" "$(g16 idle_timeout)" "10m"
case "gate-reviewer-remote-mini16-adhoc-0123456789" in *"$RM"*) [ -n "$RM" ] && ok "the engine's name for the 16's template carries remote_match, so the hybrid provider sends it to a remote host" ;; *) bad "the 16's session name would NOT be routed remotely" ;; esac
python3 -I - "$CITY_SRC/scripts/mini16-install.py" <<'PY16' && ok "the 16 shim's identity_pattern accepts gate-reviewer-remote-mini16-adhoc-<10> and refuses the Hetzner reviewer's name and the local one" || bad "the 16's identity_pattern does not fit its reviewer's name"
import re, sys
rx = re.compile(re.search(r'^IDENTITY_PATTERN = r"(.*)"$', open(sys.argv[1], encoding="utf-8").read(), re.M).group(1))
sys.exit(0 if rx.fullmatch("gate-reviewer-remote-mini16-adhoc-0123456789") and not rx.fullmatch("gate-reviewer-remote-adhoc-0123456789") and not rx.fullmatch("gate-reviewer-adhoc-0123456789") else 1)
PY16
eq "the 16's prompt THIRD STATE block is the local one, byte for byte (edit all three or none)" "$(blk "$MINI16_PROMPT" | shasum | cut -d' ' -f1)" "$LB"
PT16="$(cat "$MINI16_PROMPT")"
has "the 16's prompt tells the reviewer to deliver by bd comment" "$PT16" "bd -C"; has "…knows label commands come back rc 77" "$PT16" "rc 77"
has "…and knows the pull codes (a repeated comment duplicates the verdict)" "$PT16" "125 = o mini 64 pegou o pedido"
has "…and forbids git push on this host (it would go out with the owner's credential)" "$PT16" "git push"
for _bad in 'drain-ack && exit' 'sleep 15' '{{'; do case "$PT16" in *"$_bad"*) bad "the 16's prompt contains [$_bad]" ;; *) ok "the 16's prompt has no [$_bad]" ;; esac; done
case " $(sed -n 's/^POOL_TEMPLATES=.*:-\(.*\)}"$/\1/p' "$SELF_DIR/pool-prompt-skill-mention.selftest.sh") " in *" $M16T "*) ok "the skill-mention scan lists the 16's template (strict rule for a pool agent nobody watches)" ;; *) bad "the 16's template is not in the skill-mention strict list" ;; esac

echo "── 5d. the MBP's template: agent.toml, prompt, names, the shim's identity (ga-2wsr0pn) ──"
gmb() { sed -n "s/^$1 *= *\"\{0,1\}\([^\"]*\)\"\{0,1\} *\$/\1/p" "$MBP_TOML" 2>/dev/null | head -n1; }
eq "min_active_sessions = 0 (no standing session: the MBP's slot is released when the review is done)" "$(gmb min_active_sessions)" "0"
eq "provider = claude-headless" "$(gmb provider)" "claude-headless"
eq "wake_mode = fresh" "$(gmb wake_mode)" "fresh"
eq "idle_timeout = 10m (returns the MBP's slot)" "$(gmb idle_timeout)" "10m"
eq "max_active_sessions = 4 (up to four reviews at once, the host cap; never 1: crew-session-dedup would read 1 as a singleton)" "$(gmb max_active_sessions)" "4"
case "gate-reviewer-remote-mbp-adhoc-0123456789" in *"$RM"*) [ -n "$RM" ] && ok "the engine's name for the MBP's template carries remote_match, so the hybrid provider sends it to a remote host" ;; *) bad "the MBP's session name would NOT be routed remotely" ;; esac
python3 -I - "$CITY_SRC/scripts/mbp-proof.py" <<'PYMBP' && ok "the MBP shim's identity_pattern accepts the MBP reviewer (adhoc-<10> and the template) and still the wa-worker, and refuses every other host's reviewer, the local one and a dog" || bad "the MBP's identity_pattern does not fit its reviewer's name (or opened too wide)"
import importlib.util, re, sys
sp = importlib.util.spec_from_file_location("mbp_proof", sys.argv[1]); M = importlib.util.module_from_spec(sp); sp.loader.exec_module(M)   # o padrão é montado em pedaços: lê o que o install GRAVA, não o texto da fonte
rx = re.compile(M.wrapper_config()["identity_pattern"])
good = ("gate-reviewer-remote-mbp-adhoc-0123456789", "gate-reviewer-remote-mbp", "wa-worker-remote-mbp-1", "remote-test-remote-mbp-1")
bad = ("gate-reviewer-remote-adhoc-0123456789", "gate-reviewer-remote-mini16-adhoc-0123456789", "gate-reviewer-adhoc-0123456789", "dog-remote-mbp-adhoc-0123456789", "gate-reviewer-remote-mbp-adhoc-012345678",
       "gate-reviewer-remote-mbp-adhoc-01234567890", "gate-reviewer-remote-mbp-adhoc-0123456789x", "gate-reviewer-remote-mbp-1", "wa-worker-remote-mbp-adhoc-0123456789")
sys.exit(0 if all(rx.fullmatch(g) for g in good) and not any(rx.fullmatch(b) for b in bad) else 1)
PYMBP
eq "the MBP's prompt THIRD STATE block is the local one, byte for byte (edit all four or none)" "$(blk "$MBP_PROMPT" 2>/dev/null | shasum | cut -d' ' -f1)" "$LB"
PTM="$(cat "$MBP_PROMPT" 2>/dev/null || true)"   # a missing prompt must show up as failed assertions below, not abort the suite (the dispatcher's set -e)
has "the MBP's prompt tells the reviewer to deliver by bd comment" "$PTM" "bd -C"; has "…knows label commands come back rc 77" "$PTM" "rc 77"
has "…and knows the pull codes (a repeated comment duplicates the verdict)" "$PTM" "125 = o mini 64 pegou o pedido"
has "…and says whose machine this is (the Athos's own notebook: nothing outside the worktree is the reviewer's)" "$PTM" "notebook do Athos"
has "…and that the session drops to background priority when he comes back (the review gets slow, it is not stuck)" "$PTM" "prioridade de fundo"
has "…and forbids git push on this host (it would go out with the owner's credential)" "$PTM" "git push"
for _bad in 'drain-ack && exit' 'sleep 15' '{{'; do case "$PTM" in *"$_bad"*) bad "the MBP's prompt contains [$_bad]" ;; *) ok "the MBP's prompt has no [$_bad]" ;; esac; done
case " $(sed -n 's/^POOL_TEMPLATES=.*:-\(.*\)}"$/\1/p' "$SELF_DIR/pool-prompt-skill-mention.selftest.sh") " in *" $MBPT "*) ok "the skill-mention scan lists the MBP's template (strict rule for a pool agent nobody watches)" ;; *) bad "the MBP's template is not in the skill-mention strict list" ;; esac
eq "the work-order registry has the MBP prompt's reviewed line (the lint would flag its bd list otherwise)" "$(grep -c "^reviewed.*agents/$MBPT/prompt.template.md" "$SELF_DIR/scripts/work-order.registry.tsv" | tr -d ' ')" "1"

echo "── 5b. the node shim lets the verdict through (the REAL task text, run through the shim's own decide()) ──"
# Policy only (nothing runs): the commands the dispatcher really renders, through the shim's own decide(), as a node reviewer.
SHIMCITY="$TMP/shimcity"; mkdir -p "$SHIMCITY/.beads"; printf '{"prefix":"ga-","path":"."}\n' > "$SHIMCITY/.beads/routes.jsonl"
SHIMTASK="$(bash -c 'source "$1"; gate_render_review_task 1 1 fix/ga-demo someone gascity 0123456789abcdef0123456789abcdef01234567 CORRECTNESS a.sh "1 file" hdr diff "$2" ga-vb-demo bead' _ "$SELF_DIR/gate-review-task.lib.sh" "$SHIMCITY" 2>/dev/null)"
if [ -z "$SHIMTASK" ]; then bad "could not render the review task text"; else
  printf '%s' "$SHIMTASK" > "$TMP/shim-task.txt"
  python3 -I - "$CITY_SRC/scripts/remote-shim-wrapper.py" "$CITY_SRC/docs/runbooks/gc-session-ssh.md" "$SHIMCITY" "$TMP/shim-task.txt" "$TMP" <<'PY' > "$TMP/shim-check.out" 2>&1
import importlib.util, json, os, re, shlex, sys
wrapper, runbook, city, taskf, tmp = sys.argv[1:6]
spec = importlib.util.spec_from_file_location("rsw", wrapper); rsw = importlib.util.module_from_spec(spec); spec.loader.exec_module(rsw)
rx = re.search(r"^IDENTITY_PATTERN=(.*)$", open(runbook, encoding="utf-8").read(), re.M).group(1)
cfgp = os.path.join(tmp, "shim-config.json")
json.dump({"city": city, "identity_pattern": rx, "log": os.path.join(tmp, "shim.log"), "bin_dirs": ["/usr/bin"]}, open(cfgp, "w"))
cfg = rsw.load_config(cfgp)
SESSION = "gate-reviewer-remote-adhoc-0123456789"
ENV = {"GC_ALIAS": SESSION, "GC_AGENT": "gate-reviewer-remote", "GC_SESSION_NAME": SESSION, "GC_TEMPLATE": "gate-reviewer-remote"}

def verdict(argv, env=ENV):
    try:
        rsw.decide(cfg, "bd" if argv[0] == "bd" else argv[0], argv[1:], dict(env)); return "accepted"
    except rsw.Refused as e:
        return f"refused rc={e.rc}"
def say(ok, what): print(("OK  " if ok else "BAD ") + what)

task = open(taskf, encoding="utf-8").read()
sec = task.split("record your verdict with EXACTLY these bash commands:", 1)[1].split("Run those commands and then exit", 1)[0]
def parse(sec):
    out, fail = [], False
    for ln in sec.splitlines():
        if ln.startswith("# If FAIL"): fail = True; continue
        if ln.startswith("# If PASS"): continue
        out.append(ln[2:] if fail and ln.startswith("# ") else ln)
    cmds, cur = [], []
    for t in shlex.split("\n".join(out)):
        if t == "bd" and cur: cmds.append(cur); cur = []
        cur.append(t)
    if cur: cmds.append(cur)
    return cmds
def label_keys(cmds):  # (operação chave) de cada `bd label` que o texto manda o revisor gravar: é o que o nó recusa
    return sorted({f"{c[4]} {c[-1]}" for c in cmds if (c[3] if c[1] == "-C" else c[1]) == "label"})
LOCKED = ["add verdict:FAIL", "add verdict:PASS", "remove verdict:pending"]
cmds = parse(sec)
say(len(cmds) == 7, f"found 7 verdict commands in the task text (2 labels + comment + close for PASS, label + comment + close for FAIL; got {len(cmds)})")
# ga-6auslu: as 3 chaves de rótulo são recusadas no nó DE PROPÓSITO (um `label add` em bead alheia forja veredito: o bd não confere dono e o dispatcher lê PASS antes de FAIL).
# Chave nova no texto = decisão nova (regra com checagem de dono no wrapper, ou a escrita passa para o lado do mini) ANTES de ligar os revisores do nó.
say(label_keys(cmds) == LOCKED, f"the label keys the task tells the reviewer to write are exactly {LOCKED} (got {label_keys(cmds)}): a new key needs a decision before the node reviewers are turned on")
say(label_keys(parse(sec + '\nbd -C "x" label add ga-vb-demo "gate:reviewed"\n')) != LOCKED, "control: a NEW label key appended to the task text IS seen by the lock above (the check can fail)")
for c in cmds:
    kind = c[3] if c[1] == "-C" else c[1]
    sub = c[4] if kind == "label" else ""
    r = verdict(c)
    if kind == "label":   say(r == "refused rc=77", f"label {sub} {c[-1]} -> {r} (the prompt says: rc 77 is expected, do not retry)")
    elif kind == "comment": say(r == "accepted", f"comment {c[5][:14]!r}… ({len(c[5])} chars, {c[5].count(chr(10))+1} lines) -> {r}")
    elif kind == "close": say(r == "accepted", f"close -> {r}")
    else: say(False, f"unexpected command in the verdict section: {c[:4]}")
for argv, want, what in [
    (["bd", "list", "--assignee", SESSION, "--label", "type:quality-gate-verdict", "--json", "--limit", "5"], "accepted", "the prompt's first-turn lookup"),
    (["bd", "show", "ga-vb-demo", "--include-comments"], "refused rc=77", "bd show --include-comments (why the task is never a pointer on the node)"),
    (["gc", "runtime", "drain-ack"], "refused rc=77", "gc runtime drain-ack (why the remote prompt has no drain-ack)"),
]:
    r = verdict(argv); say(r == want, f"{what}: {r}")
r = verdict(["bd", "close", "ga-vb-demo"], {**ENV, "GC_SESSION_NAME": "gate-reviewer-adhoc-0123456789"}); say(r == "refused rc=77", f"a LOCAL reviewer's name -> {r}")
r = verdict(["bd", "close", "ga-vb-demo"]); say(r == "accepted", "…and the node reviewer's own identity can close")
PY
  while IFS= read -r _l; do
    case "$_l" in "OK  "*) ok "${_l#OK  }" ;; "BAD "*) bad "${_l#BAD }" ;; *) bad "shim check output: $_l" ;; esac
  done < "$TMP/shim-check.out"
  [ -s "$TMP/shim-check.out" ] || bad "the shim check printed nothing"
fi

echo "── 6. mutants: each rule must fail when it is removed ──"
mutate_lib() { # $1=name $2=old $3=new → path of the mutated lib, or empty when 'old' is not in the lib (a mutation that mutated nothing proves nothing)
  python3 -I - "$LIB" "$TMP/mut-$1.lib.sh" "$2" "$3" <<'PY' || return 1
import sys
src, dst, old, new = sys.argv[1:5]
s = open(src, encoding="utf-8").read()
if old not in s: sys.exit(f"mutation target not found: {old!r}")
open(dst, "w", encoding="utf-8").write(s.replace(old, new, 1))
PY
  printf '%s' "$TMP/mut-$1.lib.sh"
}
killed() { # $1=label $2=lib-path-or-empty $3=scenario-result-under-mutant $4=value that means 'survived'
  if [ -z "$2" ]; then bad "mutant '$1': the mutation did not apply"; return; fi
  if [ "$3" = "$4" ]; then bad "mutant '$1' SURVIVED (the suite does not notice the rule is gone)"; else ok "mutant '$1' killed"; fi
}
MC="$TMP/mc"
m_scen() { # <fake-mode> [city-edit]  → template picked by the given lib (global MLIB)
  mkcity "$MC"; flag_on "$MC"; [ -n "${2:-}" ] && cfg_edit "$MC" "$2"; tpl "$(pick "$MLIB" "$MC" FAKE_SSH_MODE="$1")"
}
MLIB="$(mutate_lib probe-rc 'if [ "$rc" -ne 0 ]; then' 'if false; then')";            killed "an unreachable node counts as room" "$MLIB" "$(m_scen down)" "gate-reviewer"
MLIB="$(mutate_lib capread "*) printf 'unknown:host config unreadable or ambiguous (cap not read)'; return 0 ;;" '*) facts="cap=999 rig=1 rel=1" ;;')"
killed "an unreadable host cap is assumed to be huge" "$MLIB" "$(m_scen room "d.__setitem__('hosts',{})")" "gate-reviewer"
MLIB="$(mutate_lib garbage '*[!A-Za-z0-9_.-]*) printf '"'"'unknown:node probe returned a line that is not a session name'"'"'; return 0 ;;' '*[!A-Za-z0-9_.-]*) : ;;')"
killed "banner text on stdout is counted as a session" "$MLIB" "$(m_scen garbage)" "gate-reviewer"
MLIB="$(mutate_lib flagunread '    *) GATE_REMOTE_PICK_KIND="fallback"; GATE_REMOTE_PICK_WHY="remote-reviewer flag UNREADABLE - local reviewer"; return 0 ;;' '    *) : ;;')"
if [ -n "$MLIB" ]; then
  mkcity "$MC"; rm -f "$MC/.gc/gate-remote-reviewers.on"; ln -s "$TMP/nowhere" "$MC/.gc/gate-remote-reviewers.on"
  killed "an unreadable flag is read as 'on'" "$MLIB" "$(tpl "$(pick "$MLIB" "$MC")")" "gate-reviewer"
else killed "an unreadable flag is read as 'on'" "" "" ""; fi

# o login do Claude do nó (ga-2hd02v.7): cada regra tem que reprovar quando some
m_claude() { # <FAKE_CLAUDE_MODE> [extra KEY=VAL] → template escolhido pela lib MLIB com o nó com vaga
  mkcity "$MC"; flag_on "$MC"; tpl "$(pick "$MLIB" "$MC" FAKE_CLAUDE_MODE="$1" ${2:+"$2"})"
}
MLIB="$(mutate_lib cl-blocked "blocked:*) printf 'unready:node Claude login not usable (%s)' \"\${cg#blocked:}\" ;;" "blocked:*) printf 'room' ;;")"
killed "a blocked Claude login (quota) counts as room" "$MLIB" "$(m_claude quota)" "gate-reviewer"
MLIB="$(mutate_lib cl-unknown "*) printf 'unknown:node Claude login unreadable (%s)' \"\${cg#unknown:}\" ;;" "*) printf 'room' ;;")"
killed "a gate that could not tell (banner on stdout) counts as room" "$MLIB" "$(m_claude garbage)" "gate-reviewer"
MLIB="$(mutate_lib cl-rc '0:ok) printf '"'"'ok'"'"' ;;' '*:ok) printf '"'"'ok'"'"' ;;')"
killed "the gate's exit code is ignored (the line 'ok' with rc 1)" "$MLIB" "$(m_claude okrc1)" "gate-reviewer"
MLIB="$(mutate_lib cl-empty '0:ok) printf '"'"'ok'"'"' ;;' '0:*) printf '"'"'ok'"'"' ;;')"
killed "a gate that said nothing (rc 0, empty) counts as ok" "$MLIB" "$(m_claude empty)" "gate-reviewer"
MLIB="$(mutate_lib cl-timeout 'raw="$("$tbin" -k 5 "$secs" "$py" -I "$bin" gate 2>/dev/null </dev/null)"' 'raw="$("$py" -I "$bin" gate 2>/dev/null </dev/null)"')"
killed "the Claude gate runs unbounded" "$MLIB" "$(m_claude hang GATE_REMOTE_CLAUDE_SECS=1)" "gate-reviewer"

# o teto do próprio template: sem ele só o cap do host limita os revisores remotos (o selftest o fixava em 3 e ficou vermelho quando virou 7: ver TCAP, seção 2)
m_cap() { mkcity "$MC"; flag_on "$MC"; cfg_edit "$MC" "h.__setitem__('cap',$((TCAP + 20)))"; tpl "$(pick "$MLIB" "$MC" FAKE_SSH_MODE=revn FAKE_REV_N="$TCAP")"; }
MLIB="$(mutate_lib tcap 'if [ "$rem" -ge "$tcap" ]; then' 'if false; then')"
killed "the template's own cap is ignored (only the host cap limits the remote reviewers)" "$MLIB" "$(m_cap)" "gate-reviewer"

# vários hosts (ga-v8p1tx.1.4): cada regra da escolha do host tem que reprovar quando some. O 4º argumento é a resposta CERTA do cenário (a do lib sem mutação).
m_multi() { # <modo do provider> [edição python da config] [KEY=VAL] → "template|kind|porquê" escolhido pela lib MLIB na cidade de dois hosts (hetzner + mbp)
  mkcity "$MC"; flag_on "$MC"; add_mbp "$MC"; [ -n "${2:-}" ] && cfg_edit "$MC" "$2"; pick "$MLIB" "$MC" FAKE_SSH_MODE="$1" ${3:+"$3"}
}
killed_alive() { # como `killed`, mais um controle: sob a lib mutada a cidade simples (1 host, com room) ainda escolhe o nó; senão ela está quebrada e o "kill" não prova nada (kill vazio)
  if [ -n "$2" ]; then
    mkcity "$MC"; flag_on "$MC"
    [ "$(tpl "$(pick "$2" "$MC")")" = "gate-reviewer-remote" ] || { bad "mutant '$1' is dead on arrival (the plain one-host city does not pick the node under it): its kill proves nothing"; return; }
  fi
  killed "$@"
}
MLIB="$(mutate_lib host-ambiguous '         elif ($dh|type) == "string" then $dh' '         elif ($dh|type) == "string" and ($hs|length) == 1 then $dh')"
killed_alive "two hosts are read as ambiguous even with a default_host (the 9/11 outage)" "$MLIB" "$(tpl "$(m_multi room)")" "gate-reviewer-remote"
MLIB="$(mutate_lib probe-unrestricted 'raw="$(GC_SSH_HOST="$host" "$tbin" -k 5 "$secs" "$ssh_bin" list-running 2>/dev/null)"' 'raw="$("$tbin" -k 5 "$secs" "$ssh_bin" list-running 2>/dev/null)"')"
killed_alive "the probe is not restricted to the default host (the MBP's sessions count against the node's cap)" "$MLIB" "$(tpl "$(m_multi byhost "$EDIT_CAP3")")" "gate-reviewer-remote"
MLIB="$(mutate_lib first-key '         elif ($dh|type) == "string" then $dh' '         elif ($dh|type) == "string" then ($hs|keys[0])')"
killed_alive "the first host of the config is used instead of the default_host" "$MLIB" "$(tpl "$(m_multi byhost "$EDIT_DEFAULT_MBP")")" "gate-reviewer-remote"
MLIB="$(mutate_lib guess-first '         elif $dh == null then (if ($hs|length) == 1 then ($hs|keys[0]) else "" end)' '         elif $dh == null then ($hs|keys[0])')"
killed_alive "two hosts and no default_host: the first one is guessed" "$MLIB" "$(tpl "$(m_multi room "$EDIT_NO_DEFAULT")")" "gate-reviewer"
MLIB="$(mutate_lib bogus-default '        else ($hs[$hn] // null) as $h' '        else ($hs[$hn] // ($hs|to_entries[0].value)) as $h')"
killed_alive "a default_host that is not in the config falls back to the first host" "$MLIB" "$(tpl "$(m_multi room "$EDIT_BOGUS_DEFAULT")")" "gate-reviewer"
MLIB="$(mutate_lib env-ignored '         elif $e != "" then $e' '         elif false then $e')"
killed_alive "GC_SSH_HOST no longer overrides the default_host" "$MLIB" "$(tpl "$(m_multi byhost "" GC_SSH_HOST=mbp)")" "gate-reviewer"
MLIB="$(mutate_lib name-unchecked '      | if ($hn|test("\\A[A-Za-z0-9_.-]+\\z")|not) then empty' '      | if ($hn == "") then empty')"
killed_alive "a host name that is not a plain token is accepted (and split by the facts line)" "$MLIB" "$(m_multi byhost "$EDIT_BAD_NAME")" "gate-reviewer|fallback|unknown (host config unreadable or ambiguous (cap not read)) - local reviewer"
MLIB="$(mutate_lib anchor-loose 'test("\\A[A-Za-z0-9_.-]+\\z")' 'test("^[A-Za-z0-9_.-]+$")')"
killed_alive "the name check anchors with ^...\$ (a trailing newline slips through)" "$MLIB" "$(tpl "$(m_multi byhost "$EDIT_NEWLINE_NAME")")" "gate-reviewer"
MLIB="$(mutate_lib single-host '         elif $dh == null then (if ($hs|length) == 1 then ($hs|keys[0]) else "" end)' '         elif $dh == null then ""')"
killed_alive "one host and no default_host is read as ambiguous (the config before the MBP)" "$MLIB" "$(m_scen room "$EDIT_NO_DEFAULT")" "gate-reviewer-remote"

# o degrau do mini 16 (ga-o3jae1a): cada regra tem que reprovar quando some. O 4º argumento é a resposta CERTA do cenário; `killed16` ainda confere que, sob o mutante, a cidade boa continua escolhendo o 16 (senão o kill não prova nada).
m16() { # [KEY=VAL ...] → "template|kind|porquê" escolhido pela lib MLIB numa cidade com os DOIS degraus ligados
  mkcity "$MC"; flag_on "$MC"; add_mini16 "$MC"; flag16 "$MC"; pick "$MLIB" "$MC" FAKE_SSH_MODE=byhost "$@"
}
killed16() {
  if [ -n "$2" ] && [ "$(tpl "$(m16)")" != "$M16T" ]; then bad "mutant '$1' is dead on arrival (the good city no longer picks the 16 under it): its kill proves nothing"; return; fi
  killed "$@"
}
MLIB="$(mutate_lib m16-noadm '    0:true/true) printf '"'"'room'"'"' ;;' '    0:true/*) printf '"'"'room'"'"' ;;')"
killed16 "an ok that does not say it evaluated the brake counts as room" "$MLIB" "$(tpl "$(m16 FAKE_GATE_MODE=noadm)")" "gate-reviewer-remote"
MLIB="$(mutate_lib m16-rc '    0:true/true) printf '"'"'room'"'"' ;;' '    *:true/true) printf '"'"'room'"'"' ;;')"
killed16 "the gate's exit code is ignored (ok true with rc 1)" "$MLIB" "$(tpl "$(m16 FAKE_GATE_MODE=okrc1)")" "gate-reviewer-remote"
MLIB="$(mutate_lib m16-unknown "    *) printf 'unknown:the 16 gate answer was not understood (rc=%s)' \"\$rc\" ;;" "    *) printf 'room' ;;")"
killed16 "an answer nobody understood (banner on stdout) counts as room" "$MLIB" "$(tpl "$(m16 FAKE_GATE_MODE=garbage)")" "gate-reviewer-remote"
MLIB="$(mutate_lib m16-brake "    1:false/*) printf 'unready:%s' \"\${why:-no reason given}\" ;;" "    1:false/*) printf 'room' ;;")"
killed16 "the brake's refusal counts as room" "$MLIB" "$(tpl "$(m16 FAKE_GATE_MODE=brake)")" "gate-reviewer-remote"
MLIB="$(mutate_lib m16-nogate 'if [ -n "${GATE_REMOTE_ADMISSION:-}" ]; then' 'if false; then')"
killed16 "the 16 is not asked for its brake (the Hetzner Claude login stands in)" "$MLIB" "$(tpl "$(m16 FAKE_GATE_MODE=brake)")" "gate-reviewer-remote"
MLIB="$(mutate_lib m16-host 'GC_SSH_HOST="$GATE_REMOTE_MINI16_HOST" GATE_REMOTE_ADMISSION=1' 'GC_SSH_HOST="" GATE_REMOTE_ADMISSION=1')"
killed16 "the 16 is judged by the default host's list and facts (an unreachable 16 reads as room)" "$MLIB" "$(tpl "$(m16 FAKE_M16_DOWN=1)")" "gate-reviewer-remote"
MLIB="$(mutate_lib m16-tpl 'GATE_REMOTE_TEMPLATE="$GATE_REMOTE_MINI16_TEMPLATE" GATE_REMOTE_AGENT_TOML=""' 'GATE_REMOTE_AGENT_TOML=""')"
killed16 "the 16 is judged by the Hetzner template's cap and name (one reviewer already there still reads as room)" "$MLIB" "$(tpl "$(m16 FAKE_M16_LIST='gate-reviewer-remote-mini16-adhoc-aaaaaaaaaa\n')")" "gate-reviewer-remote"
MLIB="$(mutate_lib m16-tcap 'if [ "$rem" -ge "$tcap" ]; then' 'if false; then')"
killed16 "the 16 template's own cap is ignored (only the host cap limits it)" "$MLIB" "$(tpl "$(m16 FAKE_M16_LIST='gate-reviewer-remote-mini16-adhoc-aaaaaaaaaa\n')")" "gate-reviewer-remote"
MLIB="$(mutate_lib m16-flagleak 'local f="${1-${GATE_REMOTE_FLAG_FILE:-}}" b=' 'local f="${1:-${GATE_REMOTE_FLAG_FILE:-}}" b=')"
if [ -n "$MLIB" ]; then mkcity "$MC"; flag_on "$MC"; add_mini16 "$MC"; killed "the Hetzner flag override file leaks into the 16's flag" "$MLIB" "$(tpl "$(pick "$MLIB" "$MC" GATE_REMOTE_FLAG_FILE="$MC/.gc/gate-remote-reviewers.on" FAKE_SSH_MODE=byhost)")" "gate-reviewer-remote"; else killed "the Hetzner flag override file leaks into the 16's flag" "" "" ""; fi
MLIB="$(mutate_lib m16-flag 'm16f="$(gate_remote_flag_state "${GATE_REMOTE_MINI16_FLAG_FILE:-}" gate-remote-mini16.on)" || m16f="unreadable"' 'm16f=on')"
if [ -n "$MLIB" ]; then mkcity "$MC"; flag_on "$MC"; add_mini16 "$MC"; killed "the 16 is asked even though its flag is absent" "$MLIB" "$(tpl "$(pick "$MLIB" "$MC" FAKE_SSH_MODE=byhost)")" "gate-reviewer-remote"; else killed "the 16 is asked even though its flag is absent" "" "" ""; fi
MLIB="$(mutate_lib m16-fallback '[ "$GATE_REMOTE_PICK_KIND" != "inert" ] || GATE_REMOTE_PICK_KIND="fallback"' ': ')"
if [ -n "$MLIB" ]; then mkcity "$MC"; add_mini16 "$MC"; flag16 "$MC"; killed "a tried-and-failed 16 stays inert (the log says nothing about it)" "$MLIB" "$(kind "$(pick "$MLIB" "$MC" FAKE_SSH_MODE=byhost FAKE_GATE_MODE=brake)")" "fallback"; else killed "a tried-and-failed 16 stays inert (the log says nothing about it)" "" "" ""; fi

# o degrau do MBP (ga-2wsr0pn): cada regra reprova quando some. `killedm` compara a resposta INTEIRA (template|kind|porquê) sob o mutante com a da lib boa no mesmo cenário, e confere que sob o mutante a cidade boa ainda escolhe o MBP (senão o kill não prova nada).
mmbw() { # <lib> [KEY=VAL ...] → "template|kind|porquê" escolhido pela lib dada numa cidade com a bandeira do Hetzner e a do MBP ligadas (o 16 não está na config)
  local lib="$1"; shift; mkcity "$MC"; flag_on "$MC"; add_mbp_rev "$MC"; flagmbp "$MC"
  [ -z "${MMB_CAP:-}" ] || cfg_edit "$MC" "d['hosts']['mbp']['cap']=$MMB_CAP"   # MMB_CAP: o cap do host acima do teto do template, para só o TETO DO TEMPLATE poder dizer cheio
  pick "$lib" "$MC" FAKE_SSH_MODE=byhost FAKE_MBP_LIST= "$@"
}
killedm() { # <rótulo> <lib mutada> [KEY=VAL ...]
  local label="$1" lib="$2"; shift 2
  if [ -n "$lib" ] && [ "$(tpl "$(mmbw "$lib")")" != "$MBPT" ]; then bad "mutant '$label' is dead on arrival (the good city no longer picks the MBP under it): its kill proves nothing"; return; fi
  killed "$label" "$lib" "$([ -z "$lib" ] || mmbw "$lib" "$@")" "$(mmbw "$LIB" "$@")"
}
MBP4='gate-reviewer-remote-mbp-adhoc-aaaaaaaaaa\ngate-reviewer-remote-mbp-adhoc-bbbbbbbbbb\ngate-reviewer-remote-mbp-adhoc-cccccccccc\ngate-reviewer-remote-mbp-adhoc-dddddddddd\n'; MBP2='wa-worker-remote-mbp-1\nwa-worker-remote-mbp-2\n'
MLIB="$(mutate_lib mb-noslot "printf 'unknown:the MBP gate said ok with no numeric slot_cap (only the presence rule gives one)'; return 0 ;; esac" 'slots=999 ;; esac')"
killedm "an ok with no numeric slot_cap (a host without the presence rule) counts as room" "$MLIB" FAKE_MBP_GATE_MODE=norule
killedm "a slot_cap of 0 counts as room" "$MLIB" FAKE_MBP_GATE_MODE=slot0
killedm "a slot_cap that is text counts as room" "$MLIB" FAKE_MBP_GATE_MODE=slottext
killedm "a fractional slot_cap (1.5) counts as room (the digit check is what refuses it)" "$MLIB" FAKE_MBP_GATE_MODE=slotfrac
MLIB="$(mutate_lib mb-host ' and (.host == $h)' '')"
killedm "an ok that is about another host counts as room (the host of the answer is never checked)" "$MLIB" FAKE_MBP_GATE_MODE=otherhost
MLIB="$(mutate_lib mb-rc '    0:true/*)' '    *:true/*)')"
killedm "the gate's exit code is ignored (ok true with rc 1)" "$MLIB" FAKE_MBP_GATE_MODE=okrc1
MLIB="$(mutate_lib mb-unknown "    *) printf 'unknown:the MBP gate answer was not understood (rc=%s)' \"\$rc\" ;;" "    *) printf 'room' ;;")"
killedm "an answer nobody understood (banner on stdout) counts as room" "$MLIB" FAKE_MBP_GATE_MODE=garbage
killedm "an empty answer (rc 0, nothing printed) counts as room" "$MLIB" FAKE_MBP_GATE_MODE=empty
killedm "ok false with rc 0 (a contradiction) counts as room" "$MLIB" FAKE_MBP_GATE_MODE=falserc0
MLIB="$(mutate_lib mb-athos "    1:false/*) printf 'unready:%s' \"\${why:-the MBP gave no reason}\" ;;" "    1:false/*) printf 'room' ;;")"
killedm "the refusal (the Athos is on the MBP) counts as room" "$MLIB" FAKE_MBP_GATE_MODE=athos
MLIB="$(mutate_lib mb-nogate 'if [ -n "${GATE_REMOTE_PRESENCE:-}" ]; then' 'if false; then')"
killedm "the MBP is not asked for presence (the Hetzner Claude login stands in)" "$MLIB" FAKE_MBP_GATE_MODE=athos
MLIB="$(mutate_lib mb-slotcap 'if [ "$live" -ge "$slots" ]; then printf '"'"'full:node has %s sessions and the RAM slot cap is %s'"'"' "$live" "$slots"; return 0; fi' ': ')"
killedm "the RAM slot cap is ignored (only the host cap limits the MBP)" "$MLIB" FAKE_MBP_GATE_MODE=slot2 FAKE_MBP_LIST="$MBP2"
MLIB="$(mutate_lib mb-live 'if [ "$live" -ge "$slots" ]; then' 'if [ "$live" -gt "$slots" ]; then')"
killedm "the RAM slot cap lets one session too many in (> instead of >=)" "$MLIB" FAKE_MBP_GATE_MODE=slot2 FAKE_MBP_LIST="$MBP2"
MLIB="$(mutate_lib mb-tcap 'if [ "$rem" -ge "$tcap" ]; then' 'if false; then')"
MMB_CAP=24 killedm "the MBP template's own cap is ignored (only the host cap limits it)" "$MLIB" FAKE_MBP_GATE_MODE=slot9 FAKE_MBP_LIST="$MBP4"
MLIB="$(mutate_lib mb-tpl 'GATE_REMOTE_TEMPLATE="$GATE_REMOTE_MBP_TEMPLATE" GATE_REMOTE_AGENT_TOML="" GC_SSH_HOST=' 'GATE_REMOTE_AGENT_TOML="" GC_SSH_HOST=')"
MMB_CAP=24 killedm "the MBP is judged by the Hetzner template's cap and name (reviewers already there still read as room)" "$MLIB" FAKE_MBP_GATE_MODE=slot9 FAKE_MBP_LIST="$MBP4"
MLIB="$(mutate_lib mb-reason '  m16why="${m16why}${mbpwhy}"' '  : ')"
killedm "the MBP's reason is lost when the Hetzner node serves (the log stops saying why the MBP sat idle)" "$MLIB" FAKE_MBP_GATE_MODE=athos
MLIB="$(mutate_lib mb-admission 'GATE_REMOTE_ADMISSION="" GATE_REMOTE_PRESENCE=1' 'GATE_REMOTE_PRESENCE=1')"
killedm "an inherited GATE_REMOTE_ADMISSION (the 16's brake) takes the MBP's question (its ok has no admission key: unknown instead of room)" "$MLIB" GATE_REMOTE_ADMISSION=1 FAKE_MBP_GATE_MODE=ok
MLIB="$(mutate_lib mb-flag 'mbpf="$(gate_remote_flag_state "${GATE_REMOTE_MBP_FLAG_FILE:-}" gate-remote-mbp.on)" || mbpf="unreadable"' 'mbpf=on')"
if [ -n "$MLIB" ]; then mkcity "$MC"; flag_on "$MC"; add_mbp_rev "$MC"; killed "the MBP is asked even though its flag is absent" "$MLIB" "$(tpl "$(pick "$MLIB" "$MC" FAKE_SSH_MODE=byhost FAKE_MBP_LIST=)")" "gate-reviewer-remote"; else killed "the MBP is asked even though its flag is absent" "" "" ""; fi
MLIB="$(mutate_lib mb-flagunread '    *) mbpwhy="mbp flag UNREADABLE; " ;;' '    *) GATE_REMOTE_PICK_TEMPLATE="$GATE_REMOTE_MBP_TEMPLATE"; GATE_REMOTE_PICK_KIND="node"; GATE_REMOTE_PICK_WHY="x"; return 0 ;;')"
if [ -n "$MLIB" ]; then mkcity "$MC"; flag_on "$MC"; add_mbp_rev "$MC"; rm -f "$MC/.gc/gate-remote-mbp.on"; ln -s "$TMP/nowhere" "$MC/.gc/gate-remote-mbp.on"
  killed "an unreadable MBP flag is read as on" "$MLIB" "$(tpl "$(pick "$MLIB" "$MC" FAKE_SSH_MODE=byhost FAKE_MBP_LIST=)")" "gate-reviewer-remote"; else killed "an unreadable MBP flag is read as on" "" "" ""; fi
# a cadeia: o MBP vem DEPOIS do 16 e ANTES do Hetzner, e a razão do 16 viaja com a escolha do MBP
mmb16() { # <lib> [KEY=VAL ...] → o 16 (cheio) e o MBP (com vaga) ligados: "template|kind|porquê"
  local lib="$1"; shift; mkcity "$MC"; flag_on "$MC"; add_mini16 "$MC"; flag16 "$MC"; add_mbp_rev "$MC"; flagmbp "$MC"; pick "$lib" "$MC" FAKE_SSH_MODE=byhost FAKE_MBP_LIST= FAKE_M16_LIST='gate-reviewer-remote-mini16-adhoc-aaaaaaaaaa\n' "$@"
}
MLIB="$(mutate_lib mb-16why '          GATE_REMOTE_PICK_WHY="${m16why}mbp has room - remote reviewer first"' '          GATE_REMOTE_PICK_WHY="mbp has room - remote reviewer first"')"
if [ -n "$MLIB" ]; then killed "the 16's reason is lost when the MBP serves the reviewer" "$MLIB" "$(mmb16 "$MLIB")" "$(mmb16 "$LIB")"; else killed "the 16's reason is lost when the MBP serves the reviewer" "" "" ""; fi

# o disjuntor do 16 (ga-cglcrnw): cada regra reprova quando some. `kept`/`out` = o 16 continua no degrau ou saiu depois do cenário; o 4º argumento de `killed` é a resposta de quem SOBREVIVEU (= a da lib boa).
bscen() { # <lib> <cenário> → kept | out, a escolha da lib dada numa cidade NOVA (mktemp: roda em $(...), um contador se perderia) depois do cenário
  local lib="$1" c; c="$(mktemp -d "$TMP/bm.XXXXXX")"; mkcity "$c"; add_mini16 "$c"; flag16 "$c"
  case "$2" in
    two)     b16 "$lib" "$c" timeout vb-1 "$N1" >/dev/null; b16 "$lib" "$c" timeout vb-2 "$N2" >/dev/null ;;
    reset)   b16 "$lib" "$c" timeout vb-1 "$N1" >/dev/null; b16 "$lib" "$c" ok vb-2 "$N2" >/dev/null; b16 "$lib" "$c" timeout vb-3 "$N1" >/dev/null ;;
    other)   b16 "$lib" "$c" timeout vb-1 gate-reviewer-remote-adhoc-0123456789 >/dev/null; b16 "$lib" "$c" timeout vb-2 gate-reviewer-remote-adhoc-0123456789 >/dev/null ;;
    dup)     b16 "$lib" "$c" timeout vb-1 "$N1" >/dev/null; b16 "$lib" "$c" timeout vb-1 "$N1" >/dev/null ;;
    expired) b16 "$lib" "$c" timeout vb-1 "$N1" >/dev/null; b16 "$lib" "$c" timeout vb-2 "$N2" >/dev/null; printf '%s x\n' $(( $(date +%s) - 5 )) > "$(cdf "$c")" ;;
    garbage) printf 'no deadline' > "$(cdf "$c")" ;;
    closed)  b16 "$lib" "$c" timeout vb-1 "$N1" >/dev/null; b16 "$lib" "$c" timeout vb-2 "$N2" >/dev/null; b16 "$lib" "$c" ok vb-3 "$N1" >/dev/null ;;
    badn)    B16ENV="GATE_REMOTE_MINI16_BREAKER_N=abc"; b16 "$lib" "$c" timeout vb-1 "$N1" >/dev/null; b16 "$lib" "$c" timeout vb-2 "$N2" >/dev/null; B16ENV="" ;;
    zero)    B16ENV="GATE_REMOTE_MINI16_COOLDOWN_SECS=0"; b16 "$lib" "$c" timeout vb-1 "$N1" >/dev/null; b16 "$lib" "$c" timeout vb-2 "$N2" >/dev/null; B16ENV="" ;;
    zero00)  B16ENV="GATE_REMOTE_MINI16_COOLDOWN_SECS=00"; b16 "$lib" "$c" timeout vb-1 "$N1" >/dev/null; b16 "$lib" "$c" timeout vb-2 "$N2" >/dev/null; B16ENV="" ;;
    n00)     B16ENV="GATE_REMOTE_MINI16_BREAKER_N=00"; b16 "$lib" "$c" timeout vb-1 "$N1" >/dev/null; B16ENV="" ;;
    oct600)  B16ENV="GATE_REMOTE_MINI16_COOLDOWN_SECS=0600"; b16 "$lib" "$c" timeout vb-1 "$N1" >/dev/null; b16 "$lib" "$c" timeout vb-2 "$N2" >/dev/null; B16ENV=""
             if [ "$(( $(dln "$c") - $(date +%s) ))" -gt 500 ]; then echo long; else echo short; fi; return 0 ;;   # o prazo gravado: 600 s (decimal) ou 384 (octal)
    hand)    printf '0%s hand-written\n' $(( $(date +%s) + 300 )) > "$(cdf "$c")"
             case "$(pick "$lib" "$c" FAKE_SSH_MODE=byhost)" in *"min left"*) echo held ;; *) echo lost ;; esac; return 0 ;;   # o prazo escrito à mão com zero à esquerda segura o 16 e diz os minutos
  esac
  if [ "$(tpl "$(pick "$lib" "$c" FAKE_SSH_MODE=byhost)")" = "$M16T" ]; then echo kept; else echo out; fi
}
killedb() { # <label> <lib> <cenário> <resposta da lib boa>: a lib mutada que já não serve a cidade sem desfechos não prova nada
  if [ -n "$2" ] && [ "$(bscen "$2" none)" != kept ]; then bad "mutant '$1' is dead on arrival (the good city no longer picks the 16 under it): its kill proves nothing"; return; fi
  killed "$1" "$2" "$([ -z "$2" ] || bscen "$2" "$3")" "$4"
}
MLIB="$(mutate_lib b-thr '[ "$streak" -ge "$lim" ] || return 0' '[ "$streak" -gt "$lim" ] || return 0')"; killedb "the breaker needs N+1 bad outcomes, not N" "$MLIB" two out
MLIB="$(mutate_lib b-reset '$3 == "ok" { n = 0; next }' '$3 == "ok" { next }')"; killedb "an ok in the middle does not reset the count" "$MLIB" reset kept
MLIB="$(mutate_lib b-name '"$GATE_REMOTE_MINI16_TEMPLATE"|"$GATE_REMOTE_MINI16_TEMPLATE"-*) return 0 ;;' '*) return 0 ;;')"; killedb "any reviewer counts against the 16" "$MLIB" other kept
MLIB="$(mutate_lib b-dup '      0) return 0 ;;' '      0) : ;;')"; killedb "the same verdict bead counts every sweep" "$MLIB" dup kept
MLIB="$(mutate_lib b-expiry '[ "$now" -lt "$dn" ] || return 0' '[ "$now" -lt "$dn" ] || true')"; killedb "an expired cooldown still holds the 16 out" "$MLIB" expired kept
MLIB="$(mutate_lib b-unknown "printf 'unknown:cooldown file has no deadline'; return 0 ;; esac" 'return 0 ;; esac')"; killedb "a cooldown file with no readable deadline reads as no cooldown" "$MLIB" garbage out
MLIB="$(mutate_lib b-close 'if rm -f "$cf" 2>/dev/null; then' 'if true; then')"; killedb "an ok leaves the cooldown file standing" "$MLIB" closed kept
MLIB="$(mutate_lib b-skip 'if [ -n "$m16c" ]; then' 'if false; then')"; killedb "the pick never looks at the cooldown" "$MLIB" two out
MLIB="$(mutate_lib b-n 'case "$lim" in '"''"'|*[!0-9]*) lim=2 ;; *) [ "$lim" -ge 1 ] || lim=2 ;; esac' ': ')"; killedb "a bad N never trips the breaker" "$MLIB" badn out
MLIB="$(mutate_lib b-secs 'case "$secs" in '"''"'|*[!0-9]*) secs=7200 ;; *) secs=$((10#$secs)); [ "$secs" -ge 1 ] || secs=7200 ;; esac' ': ')"; killedb "0 seconds of cooldown expire at once" "$MLIB" zero out
# zero à esquerda é decimal e 00 é zero (gate-fix 2): cada regra reprova quando some
MLIB="$(mutate_lib b-n00 '*) [ "$lim" -ge 1 ] || lim=2 ;; esac' '*) : ;; esac')"; killedb "N=00 passes the digit check and trips on the first bad outcome" "$MLIB" n00 kept
MLIB="$(mutate_lib b-secs00 'secs=$((10#$secs)); [ "$secs" -ge 1 ] || secs=7200 ;; esac' 'secs=$((10#$secs)) ;; esac')"; killedb "SECS=00 is a cooldown that expires at once" "$MLIB" zero00 out
MLIB="$(mutate_lib b-oct 'secs=$((10#$secs));' 'secs=$secs;')"; killedb "SECS=0600 is read as octal (384 s; 08 would abort the caller)" "$MLIB" oct600 long
MLIB="$(mutate_lib b-dl 'dn=$((10#$dl))' 'dn=$dl')"; killedb "a hand-written deadline with a leading zero is read as octal" "$MLIB" hand held
# identidade que não se lê não é «não é do 16» (gate-fix 1): `loud`/`quiet` = o log do disjuntor disse, ou não, que não a lê; o 5º argumento é a resposta da lib boa
bsay() { # <lib> <desfecho> <nome>... → loud | quiet
  local lib="$1" c; c="$(mktemp -d "$TMP/bs.XXXXXX")"; mkdir -p "$c/.gc"; shift
  case "$(b16 "$lib" "$c" "$1" vb-m "${@:2}")" in *"reviewer identity is unreadable"*) echo loud ;; *) echo quiet ;; esac
}
killedu() { # <label> <lib> <desfecho> <nome> <resposta da lib boa>: a lib mutada que já não serve a cidade sem desfechos não prova nada
  if [ -n "$2" ] && [ "$(bscen "$2" none)" != kept ]; then bad "mutant '$1' is dead on arrival (the good city no longer picks the 16 under it): its kill proves nothing"; return; fi
  killed "$1" "$2" "$([ -z "$2" ] || bsay "$2" "$3" "$4")" "$5"
}
MLIB="$(mutate_lib b-unk-rc "''|*[!A-Za-z0-9_.-]*) return 2 ;;" "''|*[!A-Za-z0-9_.-]*) return 1 ;;")"; killedu "a name that cannot be read is 'not the 16' again, in silence" "$MLIB" timeout "" loud
MLIB="$(mutate_lib b-unk-star '0) hit=1 ;; 1) known=1 ;; esac' '0) hit=1 ;; *) known=1 ;; esac')"; killedu "a name that cannot be read counts as a readable one" "$MLIB" timeout "" loud
MLIB="$(mutate_lib b-unk-say 'if [ "$known" = 0 ] && [ "$what" != ok ]; then' 'if false; then')"; killedu "an identity that cannot be read is not said out loud" "$MLIB" unlinked "" loud
MLIB="$(mutate_lib b-unk-ok 'if [ "$known" = 0 ] && [ "$what" != ok ]; then' 'if [ "$known" = 0 ]; then')"; killedu "an ok whose name cannot be read is said out loud on every sweep" "$MLIB" ok "" quiet
MLIB="$(mutate_lib b-unk-known '1) known=1 ;; esac' '1) : ;; esac')"; killedu "a readable name that is not the 16's is said out loud (every Hetzner/local TIMEOUT)" "$MLIB" timeout gate-reviewer-adhoc-0123456789 quiet

# o disjuntor do MBP (ga-oonv3sa): cada regra reprova quando some. As âncoras são do GÊMEO do MBP (a 1ª ocorrência de um texto igual ao do 16 seria a do 16). `kept`/`out` = o MBP continua no degrau ou saiu depois do cenário;
# o 4º argumento de `killed` é a resposta de quem SOBREVIVEU (= a da lib boa).
bscenm() { # <lib> <cenário> → kept | out (long|short, held|lost nos de prazo): a escolha da lib dada numa cidade NOVA (com o MBP com vaga) depois do cenário
  local lib="$1" c i; c="$(mktemp -d "$TMP/bq.XXXXXX")"; mkcity "$c"; flag_on "$c"; add_mbp_rev "$c"; flagmbp "$c"
  case "$2" in
    three)   bmn "$lib" "$c" dead vb-1 "$BM1" >/dev/null; bmn "$lib" "$c" timeout vb-2 "$BM2" >/dev/null; bmn "$lib" "$c" unlinked vb-3 "" "$MBPT" >/dev/null ;;
    reset)   bmn "$lib" "$c" dead vb-1 "$BM1" >/dev/null; bmn "$lib" "$c" dead vb-2 "$BM2" >/dev/null; bmn "$lib" "$c" ok vb-3 "$BM1" >/dev/null; bmn "$lib" "$c" dead vb-4 "$BM2" >/dev/null ;;
    other)   for i in 1 2 3; do bmn "$lib" "$c" timeout "vb-$i" gate-reviewer-remote-adhoc-0123456789 >/dev/null; done ;;
    unread)  for i in 1 2 3; do bmn "$lib" "$c" timeout "vb-$i" "" >/dev/null; done ;;
    dup)     for i in 1 2 3; do bmn "$lib" "$c" dead vb-1 "$BM1" >/dev/null; done ;;
    deads)   for i in 1 2 3; do bmn "$lib" "$c" dead "vb-$i" "$BM1" >/dev/null; done ;;
    expired) for i in 1 2 3; do bmn "$lib" "$c" dead "vb-$i" "$BM1" >/dev/null; done; printf '%s x\n' $(( $(date +%s) - 5 )) > "$(bcf "$c")" ;;
    garbage) printf 'no deadline' > "$(bcf "$c")" ;;
    closed)  for i in 1 2 3; do bmn "$lib" "$c" dead "vb-$i" "$BM1" >/dev/null; done; bmn "$lib" "$c" ok vb-4 "$BM2" >/dev/null ;;
    badn)    BMENV="GATE_REMOTE_MBP_BREAKER_N=abc"; for i in 1 2 3; do bmn "$lib" "$c" dead "vb-$i" "$BM1" >/dev/null; done; BMENV="" ;;
    zero)    BMENV="GATE_REMOTE_MBP_COOLDOWN_SECS=0"; for i in 1 2 3; do bmn "$lib" "$c" dead "vb-$i" "$BM1" >/dev/null; done; BMENV="" ;;
    zero00)  BMENV="GATE_REMOTE_MBP_COOLDOWN_SECS=00"; for i in 1 2 3; do bmn "$lib" "$c" dead "vb-$i" "$BM1" >/dev/null; done; BMENV="" ;;
    n00)     BMENV="GATE_REMOTE_MBP_BREAKER_N=00"; bmn "$lib" "$c" dead vb-1 "$BM1" >/dev/null; BMENV="" ;;
    oct600)  BMENV="GATE_REMOTE_MBP_COOLDOWN_SECS=0600"; for i in 1 2 3; do bmn "$lib" "$c" dead "vb-$i" "$BM1" >/dev/null; done; BMENV=""
             if [ "$(( $(bdl "$c") - $(date +%s) ))" -gt 500 ]; then echo long; else echo short; fi; return 0 ;;   # o prazo gravado: 600 s (decimal) ou 384 (octal)
    hand)    printf '0%s hand-written\n' $(( $(date +%s) + 300 )) > "$(bcf "$c")"
             case "$(mpick "$lib" "$c")" in *"min left"*) echo held ;; *) echo lost ;; esac; return 0 ;;   # o prazo escrito à mão com zero à esquerda segura o MBP e diz os minutos
    hook16)  for i in 1 2 3; do env GC_CITY="$c" bash -c 'set -euo pipefail; source "$0"; gate_remote_mini16_note timeout "vb-$1" "$2"' "$lib" "$i" "$BM1" >/dev/null 2>&1; done ;;
  esac
  if [ "$(tpl "$(mpick "$lib" "$c")")" = "$MBPT" ]; then echo kept; else echo out; fi
}
killedbm() { # <label> <lib> <cenário> <resposta da lib boa>: a lib mutada que já não serve a cidade sem desfechos não prova nada
  if [ -n "$2" ] && [ "$(bscenm "$2" none)" != kept ]; then bad "mutant '$1' is dead on arrival (the good city no longer picks the MBP under it): its kill proves nothing"; return; fi
  killed "$1" "$2" "$([ -z "$2" ] || bscenm "$2" "$3")" "$4"
}
MLIB="$(mutate_lib m-thr '[ "$lim" -le "$streak" ] || return 0' '[ "$lim" -lt "$streak" ] || return 0')"; killedbm "the MBP breaker needs N+1 bad outcomes, not N" "$MLIB" three out
MLIB="$(mutate_lib m-reset '$3 == "ok" { n = 0; next } $3 == "timeout" || $3 == "unlinked" || $3 == "dead" { n++ }' '$3 == "ok" { next } $3 == "timeout" || $3 == "unlinked" || $3 == "dead" { n++ }')"; killedbm "an ok in the middle does not reset the MBP's count" "$MLIB" reset kept
MLIB="$(mutate_lib m-name '"$GATE_REMOTE_MBP_TEMPLATE"|"$GATE_REMOTE_MBP_TEMPLATE"-*) return 0 ;;' '*) return 0 ;;')"; killedbm "any reviewer counts against the MBP" "$MLIB" other kept
MLIB="$(mutate_lib m-hit '  [ "$hit" = 1 ] || return 0' '  : ')"; killedbm "an outcome with no MBP name in it counts anyway" "$MLIB" other kept
MLIB="$(mutate_lib m-unread 'case "$ir" in 0) hit=1 ;; esac' 'case "$ir" in 0|2) hit=1 ;; esac')"; killedbm "a name that cannot be read counts as the MBP's" "$MLIB" unread kept
MLIB="$(mutate_lib m-dup $'      0) return 0 ;;\n      1) : ;;\n      *) _gate_remote_mini16_say "mbp breaker: $of is unreadable' $'      0) : ;;\n      1) : ;;\n      *) _gate_remote_mini16_say "mbp breaker: $of is unreadable')"; killedbm "the same verdict bead counts every sweep" "$MLIB" dup kept
MLIB="$(mutate_lib m-expiry '[ "$dn" -gt "$now" ] || return 0' '[ "$dn" -gt "$now" ] || true')"; killedbm "an expired cooldown still holds the MBP out" "$MLIB" expired kept
MLIB="$(mutate_lib m-unknown "printf 'unknown:the MBP cooldown file has no deadline'; return 0 ;; esac" 'return 0 ;; esac')"; killedbm "a cooldown file with no readable deadline reads as no cooldown" "$MLIB" garbage out
MLIB="$(mutate_lib m-close 'if rm -f "$cf" 2>/dev/null; then _gate_remote_mini16_say "mbp breaker CLOSED' 'if true; then _gate_remote_mini16_say "mbp breaker CLOSED')"; killedbm "an ok leaves the MBP's cooldown file standing" "$MLIB" closed kept
MLIB="$(mutate_lib m-skip 'if [ -n "$mbpc" ]; then mbps="$mbpc"; else' 'if false; then mbps="$mbpc"; else')"; killedbm "the pick never looks at the MBP's cooldown" "$MLIB" three out
MLIB="$(mutate_lib m-dead-case 'case "$what" in ok|timeout|unlinked|dead) : ;; *) return 0 ;; esac' 'case "$what" in ok|timeout|unlinked) : ;; *) return 0 ;; esac')"; killedbm "a reviewer that DIED is not a bad outcome (the word is refused)" "$MLIB" deads out
MLIB="$(mutate_lib m-dead-awk '$3 == "timeout" || $3 == "unlinked" || $3 == "dead" { n++ }' '$3 == "timeout" || $3 == "unlinked" { n++ }')"; killedbm "a reviewer that DIED is written but never counted" "$MLIB" deads out
MLIB="$(mutate_lib m-n 'case "$lim" in '"''"'|*[!0-9]*) lim=3 ;; *) [ "$lim" -gt 0 ] || lim=3 ;; esac' ': ')"; killedbm "a bad N never trips the MBP breaker" "$MLIB" badn out
MLIB="$(mutate_lib m-n00 '[ "$lim" -gt 0 ] || lim=3' ': ')"; killedbm "N=00 trips the MBP breaker on the first bad outcome" "$MLIB" n00 kept
MLIB="$(mutate_lib m-secs 'case "$secs" in '"''"'|*[!0-9]*) secs=7200 ;; *) secs=$(( 10#$secs )); [ "$secs" -gt 0 ] || secs=7200 ;; esac' ': ')"; killedbm "0 seconds of MBP cooldown expire at once" "$MLIB" zero out
MLIB="$(mutate_lib m-secs00 '[ "$secs" -gt 0 ] || secs=7200' ': ')"; killedbm "SECS=00 is an MBP cooldown that expires at once" "$MLIB" zero00 out
MLIB="$(mutate_lib m-oct 'secs=$(( 10#$secs ));' 'secs=$secs;')"; killedbm "SECS=0600 is read as octal for the MBP (384 s; 08 would abort the caller)" "$MLIB" oct600 long
MLIB="$(mutate_lib m-dl 'dn=$(( 10#$dl ))' 'dn=$dl')"; killedbm "a hand-written MBP deadline with a leading zero is read as octal" "$MLIB" hand held
MLIB="$(mutate_lib m-hook16 'declare -F gate_remote_mbp_note >/dev/null 2>&1 && { gate_remote_mbp_note "$@" || true; }' ': ')"; killedbm "the 16's hook no longer feeds the MBP's breaker" "$MLIB" hook16 out
MLIB="$(mutate_lib m-cdw 'full:*|unready:*|unknown:*|cooldown:*) mbpwhy=' 'full:*|unready:*|unknown:*) mbpwhy=')"
if [ -n "$MLIB" ]; then C="$(bmc gmc)"; for i in 1 2 3; do bmn "$MLIB" "$C" dead "vb-$i" "$BM1" >/dev/null; done
  case "$(mpick "$MLIB" "$C")" in *"mbp cooldown ("*) _r=said ;; *) _r=silent ;; esac; killed "the log stops saying the MBP sat out for a cooldown" "$MLIB" "$_r" said; else killed "the log stops saying the MBP sat out for a cooldown" "" "" ""; fi
# o gancho `dead` do dispatcher (o re-spawn do slot que rodou no MBP e morreu): cada regra reprova quando some
mutate_disp() { # $1=name $2=old $3=new → path of the mutated dispatcher, or empty when 'old' is not in it
  python3 -I - "$DISPATCHER" "$TMP/mut-$1.disp.sh" "$2" "$3" <<'PY' || return 1
import sys
src, dst, old, new = sys.argv[1:5]
s = open(src, encoding="utf-8").read()
if old not in s: sys.exit(f"mutation target not found: {old!r}")
open(dst, "w", encoding="utf-8").write(s.replace(old, new, 1))
PY
  printf '%s' "$TMP/mut-$1.disp.sh"
}
dscen() { # <dispatcher> → tripped | clean: três slots do MBP que morreram, com o re-spawn deste dispatcher e a lib boa
  local c; c="$(bmc "gd$RANDOM")"; sed -n '/^respawn_reviewer_slot() {$/,/^}$/p' "$1" > "$TMP/rsp.mut.fn"; bash "$TMP/rsp2.sh" "$c" "$MBPT" "$LIB" "$TMP/rsp.mut.fn" >/dev/null 2>&1
  if [ -e "$(bcf "$c")" ]; then echo tripped; else echo clean; fi
}
MD="$(mutate_disp d-dead 'gate_remote_mbp_note dead "${VERDICT_BEAD_IDS[$_idx]:-}" "${REVIEWER_TEMPLATE[$_idx]:-}" || true' ': ')"; killed "the re-convene of a dead MBP slot never tells the breaker" "$MD" "$([ -z "$MD" ] || dscen "$MD")" tripped
MD="$(mutate_disp d-id '"${VERDICT_BEAD_IDS[$_idx]:-}" "${REVIEWER_TEMPLATE[$_idx]:-}" || true' '"${VERDICT_BEAD_IDS[$_idx]:-}" "${SESSION_IDS[$_idx]:-}" || true')"; killed "the dead slot is named by its session id, which carries no template" "$MD" "$([ -z "$MD" ] || dscen "$MD")" tripped
MD="$(mutate_disp d-bead 'gate_remote_mbp_note dead "${VERDICT_BEAD_IDS[$_idx]:-}"' 'gate_remote_mbp_note dead ""')"; killed "the dead slot is recorded with no verdict bead (every death would be the same bead)" "$MD" "$([ -z "$MD" ] || dscen "$MD")" tripped
dispatcher_ok="$(dscen "$DISPATCHER")"; eq "the real dispatcher's re-convene trips the MBP breaker (control for the three mutants above)" "$dispatcher_ok" "tripped"

echo
echo "gate-remote-reviewers selftest: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
