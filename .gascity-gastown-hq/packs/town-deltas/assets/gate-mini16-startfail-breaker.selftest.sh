#!/usr/bin/env bash
# gate-mini16-startfail-breaker.selftest.sh (ga-grgi631) — um revisor do mini 16 que FALHA AO SUBIR conta no disjuntor na hora, sem esperar o TIMEOUT
#
# Contents: fixtures · 1 o 16 serve · 2 uma falha de início só não basta · 3 a 2ª falha seguida tira o 16 do degrau · 4 o que NÃO conta · 5 a Fase C chama o contador
#
# Reproduz o achado de 08/12 (pós-reboot 20:21): toda abertura de gate-reviewer-remote-mini16 morria no início (stale_async_start / failed-create), a sessão
# ficava no roster em estado `failed-create` e a Fase C a tratava como «listada = não confirmada morta»: só o TIMEOUT (48 min por vez) a classificava, e o
# disjuntor do 16 só contava TIMEOUT e unlinked. Resultado: LIVE_REVIEWERS=0 por ~1 h, 7 runs presas em dispatching, o 16 sempre de novo no degrau.
# A identidade vem do TEMPLATE da linha do roster, nunca do nome da sessão: o nome do incidente era s-ga-wisp-0jusjb, sem o template dentro.
# Sem Dolt, sem launchd, sem rede. Sai 0 sse toda asserção vale.

set -uo pipefail

SELF_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
CITY_SRC="$(cd "$SELF_DIR/../../.." && pwd)"
LIB="$SELF_DIR/gate-remote-reviewers.lib.sh"
DISPATCHER="$SELF_DIR/quality-gate-dispatcher.sh"
M16T=gate-reviewer-remote-mini16
FN=gate_remote_mini16_note_start_failure

PASS=0
FAIL=0
ok()  { echo "  ✓ $*"; PASS=$((PASS+1)); }
bad() { echo "  ✗ $*"; FAIL=$((FAIL+1)); }

T="$(mktemp -d)"
trap 'rm -rf "$T"' EXIT

echo "== gate-mini16-startfail-breaker.selftest (ga-grgi631) =="

# ── fixtures ──────────────────────────────────────────────────────────────────────────
# A cidade de mentira: só o 16 na config (a bandeira dele ligada), o agent.toml real do template, um provider que sempre diz «vaga e freio aberto».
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
: > "$C/.gc/gate-remote-mini16.on"

# O roster que `gc session list --json` devolve (uma linha por sessão): o nome do incidente NÃO tem o template dentro.
roster() { printf '[{"id":"ga-wisp-0jusjb","session_name":"s-ga-wisp-0jusjb","name":"s-ga-wisp-0jusjb","template":"%s","state":"%s","closed":false}]' "$1" "$2"; }

# O contador: outro processo, a lib real, o mesmo `set -euo pipefail` do dispatcher. Imprime só o rc; o aviso da lib vai para o arquivo do 3º argumento.
count() { # <bead-de-veredito> <sessão> <roster-json>
  env GC_CITY="$C" bash -c 'set -euo pipefail; source "$0"; rc=0; '"$FN"' "$1" "$2" "$3" || rc=$?; printf "%s" "$rc"' "$LIB" "$1" "$2" "$3" 2>> "$T/count.err"
}
# A admissão: a lib real, num processo próprio. Imprime "<template>|<porquê>".
pick() { env GC_CITY="$C" bash -c 'set -euo pipefail; source "$0"; gate_remote_pick_template; printf "%s|%s" "$GATE_REMOTE_PICK_TEMPLATE" "$GATE_REMOTE_PICK_WHY"' "$LIB" 2>&1; }
outcomes() { cat "$C/.gc/gate-remote-mini16.outcomes" 2>/dev/null || true; }

echo "── 1. no failure yet: the 16 has room and serves ──"
R="$(pick)"
case "$R" in "$M16T|"*) ok "the 16 is picked (control: the step works before any failure)" ;; *) bad "the 16 is not picked with room and the flag on — got [$R]" ;; esac

echo "── 2. ONE failed start of a 16 reviewer is not enough ──"
RC="$(count vb-run1 s-ga-wisp-0jusjb "$(roster $M16T failed-create)")"
if [ "$RC" = 0 ]; then ok "$FN exists and returns 0 for a failed-create 16 row"; else bad "$FN did not return 0 (rc=[$RC]): $(tail -n 2 "$T/count.err" | tr '\n' ' ')"; fi
case "$(outcomes)" in *"vb-run1 startfail"*) ok "the outcome is recorded as startfail on vb-run1" ;; *) bad "no 'vb-run1 startfail' line in the outcomes file — got [$(outcomes | tr '\n' '|')]" ;; esac
R="$(pick)"
case "$R" in "$M16T|"*) ok "1 failed start: the 16 still serves (N is 2, not 1)" ;; *) bad "1 failed start already took the 16 out — got [$R]" ;; esac

echo "── 3. the 2nd failed start in a row takes the 16 out, and the log says why ──"
RC="$(count vb-run2 s-ga-wisp-tb0ota "$(roster $M16T failed-create)")"
[ "$RC" = 0 ] && ok "the 2nd failed-create row returns 0" || bad "the 2nd call did not return 0 (rc=[$RC])"
R="$(pick)"
case "$R" in "$M16T|"*) bad "2 failed starts in a row: the 16 is out of the step — got [$R]" ;; *) ok "2 failed starts in a row: the 16 is out of the step (picked ${R%%|*})" ;; esac
case "$R" in *cooldown*) ok "the log line says cooldown" ;; *) bad "the log line does not say cooldown — got [$R]" ;; esac

echo "── 4. what must NOT count ──"
rm -f "$C/.gc/gate-remote-mini16.outcomes" "$C/.gc/gate-remote-mini16.cooldown"
for case_ in "$M16T active" "$M16T asleep" "gate-reviewer failed-create" "gate-reviewer-remote failed-create"; do
  set -- $case_
  count vb-neg "s-ga-wisp-0jusjb" "$(roster "$1" "$2")" >/dev/null
  case "$(outcomes)" in *vb-neg*) bad "template=$1 state=$2 was counted as a 16 start failure" ;; *) ok "template=$1 state=$2: not counted" ;; esac
done
# falhou/ilegível: roster que não é JSON → nada contado, e o aviso diz (não é «não é do 16»)
RC="$(count vb-bad s-x 'not json at all')"
case "$(outcomes)" in *vb-bad*) bad "an unreadable roster was counted" ;; *) ok "an unreadable roster: not counted" ;; esac
[ "$RC" = 0 ] && ok "an unreadable roster still returns 0 (never aborts the sweep)" || bad "an unreadable roster returned rc=[$RC]"
grep -q "NOT counted" "$T/count.err" 2>/dev/null && ok "the lib says out loud that the unreadable roster was NOT counted" || bad "no 'NOT counted' warning for an unreadable roster: [$(tail -n 2 "$T/count.err" | tr '\n' ' ')]"
# vazio: a sessão não está no roster → nada contado
count vb-gone s-nao-existe "$(roster $M16T failed-create)" >/dev/null
case "$(outcomes)" in *vb-gone*) bad "a session absent from the roster was counted" ;; *) ok "a session absent from the roster: not counted" ;; esac
# o mesmo veredito relido a cada varredura conta UMA vez
rm -f "$C/.gc/gate-remote-mini16.outcomes" "$C/.gc/gate-remote-mini16.cooldown"
count vb-dup s-ga-wisp-0jusjb "$(roster $M16T failed-create)" >/dev/null; count vb-dup s-ga-wisp-0jusjb "$(roster $M16T failed-create)" >/dev/null
N="$(outcomes | grep -c 'vb-dup startfail' || true)"
[ "$N" = 1 ] && ok "the same verdict bead re-read on every sweep counts once" || bad "vb-dup was recorded $N times"

echo "── 5. the dispatcher's Phase C calls it where a listed session is in a dead state ──"
grep -q "$FN" "$DISPATCHER" && ok "quality-gate-dispatcher.sh calls $FN" || bad "quality-gate-dispatcher.sh never calls $FN: a failed-create 16 reviewer still waits for the TIMEOUT"

echo "passed $PASS, failed $FAIL"
[ "$FAIL" -eq 0 ]
