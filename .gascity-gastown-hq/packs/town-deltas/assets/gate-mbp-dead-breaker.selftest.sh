#!/usr/bin/env bash
# gate-mbp-dead-breaker.selftest.sh (ga-oonv3sa) — um revisor do MBP que MORRE antes de entregar conta para o disjuntor do MBP, pelos dois pontos em que a Fase C do dispatcher decide «revisor morto»
#
# Contents: fixtures · 1 o MBP serve antes de qualquer morte · 2 primário CONFIRMADO FECHADO (ga-peb71d): 2 mortes não bastam, a 3ª tira o MBP · 3 prazo estourado, revisor morto sem estar confirmado fechado (ga-eqjo): idem, e a morte conta mesmo com irmão vivo · 4 o que NÃO conta · 5 mutantes
#
# Reproduz o achado do gate (ga-oonv3sa, tentativa 1): o gancho `dead` estava dentro de respawn_reviewer_slot, que nenhum código de produção chama (o ga-eqjo aposentou o re-convene de dentro do poll), e o selftest que extraía
# essa função pelo texto e a chamava direto ficava verde com o gancho morto. Aqui nada é chamado «direto»: roda o bloco REAL phase-c-verdict-decision do dispatcher (com o classificador de fechado do próprio dispatcher e o
# reviewer_session_alive do guard; só `bd`/`gc` são de mentira) e a lib REAL do disjuntor, e depois a ESCOLHA real (gate_remote_pick_template), cada um num processo próprio, como no gate.
# Sem Dolt, sem launchd, sem rede, sem MBP: NÃO prova que o MBP ao vivo morre desse jeito, só que, quando a Fase C vê o revisor dele morto, o disjuntor sabe. Sai 0 sse toda asserção vale.

set -uo pipefail

SELF_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
CITY_SRC="$(cd "$SELF_DIR/../../.." && pwd)"
LIB="$SELF_DIR/gate-remote-reviewers.lib.sh"
DISPATCHER="${DISPATCHER_UNDER_TEST:-$SELF_DIR/quality-gate-dispatcher.sh}"
GUARD="$SELF_DIR/quality-gate-guard.sh"
MBPT=gate-reviewer-remote-mbp

PASS=0
FAIL=0
ok()  { echo "  ✓ $*"; PASS=$((PASS+1)); }
bad() { echo "  ✗ $*"; FAIL=$((FAIL+1)); }
eq()  { if [ "$2" = "$3" ]; then ok "$1 (=$2)"; else bad "$1: expected [$3], got [$2]"; fi; }
has() { case "$2" in *"$3"*) ok "$1" ;; *) bad "$1 — [$3] not in [$2]" ;; esac; }

T="$(mktemp -d)"
trap 'rm -rf "$T"' EXIT

echo "== gate-mbp-dead-breaker.selftest (ga-oonv3sa) =="

# ── fixtures ───────────────────────────────────────────────────────────────────────────────────────────────────
extract_block() { sed -n "/# SELFTEST-EXTRACT $2: BEGIN/,/# SELFTEST-EXTRACT $2: END/p" "$1" | sed '1d;$d'; }
# vazio (bloco não achado: o marcador mudou de lugar) → a suíte INTEIRA para aqui, em vez de rodar um bloco vazio que «não faz nada» e passa; falhou/ilegível → idem
for _blk in "$DISPATCHER:reviewer-session-confirmed-closed-fn" "$DISPATCHER:phase-c-closed-reviewer-classify-fn" "$DISPATCHER:phase-c-verdict-decision" "$GUARD:reviewer-session-alive-fn"; do
  if [ -z "$(extract_block "${_blk%%:*}" "${_blk#*:}")" ]; then echo "FATAL: block ${_blk#*:} not found in ${_blk%%:*} — did its SELFTEST-EXTRACT marker move?" >&2; exit 2; fi
done
command -v jq >/dev/null 2>&1 || { echo "FATAL: jq not found" >&2; exit 2; }

# A cidade de mentira: a config (o Hetzner padrão + o MBP pronto para revisor), os agent.toml REAIS, um provider de mentira («o MBP tem vaga»: a lista dele é vazia) e as duas bandeiras ligadas.
mkcity() {
  local c="$1"
  mkdir -p "$c/.gc" "$c/scripts" "$c/agents/gate-reviewer-remote" "$c/agents/$MBPT"
  cp "$CITY_SRC/agents/gate-reviewer-remote/agent.toml" "$c/agents/gate-reviewer-remote/agent.toml"
  cp "$CITY_SRC/agents/$MBPT/agent.toml" "$c/agents/$MBPT/agent.toml"
  cat > "$c/.gc/session-ssh.json" <<'JSON'
{"default_host":"hetzner","hosts":{"hetzner":{"ssh":"hetzner-teste","cap":4,"remote_root":"/r","remote_home":"/h","real_sessions_released_by":"mayor test","worktree_rigs":{"dog":"gascity","gate-reviewer":"gascity"}},"mbp":{"ssh":"athos@athoss-macbook-pro","cap":4,"remote_root":"/Users/athos/gt-remote/bundle","remote_home":"/Users/athos","mini_home":"/Users/athos","path_extra":["/opt/homebrew/bin"],"session_env":{"path":["/usr/bin","/bin"],"claude":"/Users/athos/.local/bin/claude"},"presence_gate":true,"sleeps":true,"guard_layer":"session","real_sessions_released_by":"mayor test","worktree_rigs":{"gate-reviewer":"gascity","wa-worker":"whatsapp_automation"}}}}
JSON
  cat > "$c/scripts/gc-session-ssh" <<'SH'
#!/bin/sh
if [ "$1" = gate ] && [ "${2:-}" = mbp ]; then echo '{"cap":4,"host":"mbp","mem_free_pct":60,"ok":true,"reason":"Athos fora e MBP saudavel","slot_cap":4}'; exit 0; fi
case "${GC_SSH_HOST:-}" in mbp) : ;; *) printf 'dog-remote-adhoc-1\n' ;; esac
exit 0
SH
  chmod +x "$c/scripts/gc-session-ssh"
  # ga-is8j8xp.2: o pick lê a lista de sessões (as pendentes contam contra o teto) antes de dizer `room`; esta cidade não tem sessão pendente
  printf '#!/bin/sh\necho '"'"'{"sessions":[]}'"'"'\n' > "$c/scripts/gc-session-list-cached.sh"
  : > "$c/.gc/gate-remote-reviewers.on"
  : > "$c/.gc/gate-remote-mbp.on"
}
# A ESCOLHA real, num processo próprio sob o mesmo `set -euo pipefail` do dispatcher: imprime "<template>|<porquê>"
pick() { env GC_CITY="$1" bash -c 'set -euo pipefail; source "$0"; gate_remote_pick_template; printf "%s|%s" "$GATE_REMOTE_PICK_TEMPLATE" "$GATE_REMOTE_PICK_WHY"' "$LIB" 2>&1; }
tpl() { printf '%s' "${1%%|*}"; }

# O processo da Fase C: `bd`/`gc` de mentira (a bead de veredito está ABERTA e o revisor dela é a sessão dada) e, tirados POR MARCADOR do dispatcher e do guard, o classificador de fechado, o
# reviewer_session_alive e o bloco de decisão; a lib carregada como no dispatcher. Uma verdict bead pendente por sessão (vb-<rodada>-1, -2…); E5_SLOT=<n> põe o rótulo e5-extra no slot n.
write_run() { # <dispatcher> <arquivo>
  local disp="$1" out="$2"
  {
    cat <<'HEAD'
set -euo pipefail
GATE_RUN_ID="test-run-1"; BRANCH="fake-branch"; PC_TIMEOUT_MIN=50; PC_TIMEOUT_SECS=3000; VERDICTS_RECEIVED=0; ANY_FAIL=0
PC_ELAPSED="${PC_ELAPSED_V-60}"; QUOTA_REQUEUE=0; REQUEUE_REASON="quota"
RUN="$1"; shift
VERDICT_BEAD_IDS=(); SESSION_IDS=(); n=0
for s in "$@"; do n=$((n + 1)); VERDICT_BEAD_IDS+=("vb-$RUN-$n"); SESSION_IDS+=("$s"); done
REQUIRED_REVIEWERS=$n
bd() {
  case " $* " in
    *" query "*)
      local expr="" a
      for a in "$@"; do case "$a" in type=session*) expr="$a" ;; esac; done
      case "$expr" in
        *"status!=closed"*) printf '%s' "${OPEN_OUT-[]}"; return 0 ;;
        *"status=closed"*)  printf '%s' "${CLOSED_OUT-[]}"; return 0 ;;
      esac
      return 1 ;;
    *" show "*)
      local id="" a idx who lab='["type:quality-gate-verdict","verdict:pending","gate-run:test-run-1"]'
      for a in "$@"; do case "$a" in vb-*) id="$a" ;; esac; done
      idx=$(( ${id##*-} - 1 )); who="${SESSION_IDS[$idx]}"
      if [ "$who" = "__UNKNOWN__" ]; then who=""; fi
      if [ "${E5_SLOT:-0}" = "$(( idx + 1 ))" ]; then lab='["type:quality-gate-verdict","verdict:pending","gate-run:test-run-1","e5-extra"]'; fi
      printf '{"id":"%s","status":"open","labels":%s,"assignee":"%s","metadata":{"gc.session_name":"%s"}}\n' "$id" "$lab" "$who" "$who"
      return 0 ;;
  esac
  echo "bd:$*" >> "$LOG"; return 0
}
gc_json_or_unknown() { printf '%s' "${SESS_JSON-}"; return 0; }
warn() { echo "warn:$*" >> "$LOG"; }
log()  { echo "log:$*" >> "$LOG"; }
gate_quota_limited() { echo 0; }
gate_quota_stop_verdict() { echo none; }
vb_status_action() { case "$1" in closed) echo skip ;; __UNKNOWN__) echo unknown ;; *) echo requeue ;; esac; }
close_gate_verdict() { return 0; }
gate_finalize_run() { echo "finalize_called:QUOTA_REQUEUE=${QUOTA_REQUEUE}:REQUEUE_REASON=${REQUEUE_REASON}:OVERALL_VERDICT=${OVERALL_VERDICT:-unset}" >> "$LOG"; }
source "$LIB_UNDER_TEST"
HEAD
    extract_block "$disp" reviewer-session-confirmed-closed-fn
    extract_block "$disp" phase-c-closed-reviewer-classify-fn
    extract_block "$GUARD" reviewer-session-alive-fn
    echo 'for _dummy in 1; do'
    extract_block "$disp" phase-c-verdict-decision
    echo 'done'
    echo 'echo REACHED_END >> "$LOG"'
  } > "$out"
}
# run_dec <dispatcher> <cidade> <rodada> <sessão>... : UMA rodada da Fase C real. O roster vem de $SESS_JSON, o tempo de $PC_ELAPSED_V (60 s; o prazo é 3000), as session beads de $CLOSED_OUT/$OPEN_OUT.
run_dec() {
  local disp="$1" city="$2" run="$3"; shift 3
  write_run "$disp" "$T/dec.sh"
  : > "$T/dec.log"
  env LOG="$T/dec.log" GC_CITY="$city" LIB_UNDER_TEST="$LIB" SESS_JSON="${SESS_JSON-}" PC_ELAPSED_V="${PC_ELAPSED_V-60}" CLOSED_OUT="${CLOSED_OUT-[]}" OPEN_OUT="${OPEN_OUT-[]}" E5_SLOT="${E5_SLOT:-0}" bash "$T/dec.sh" "$run" "$@" > "$T/dec.out" 2>&1
}
reached()   { grep -q '^REACHED_END' "$T/dec.log"; }
requeued()  { grep -q '^finalize_called:QUOTA_REQUEUE=1:REQUEUE_REASON=dead-reviewer' "$T/dec.log"; }
finalized() { grep -q '^finalize_called:' "$T/dec.log"; }
dump()      { tr '\n' ';' < "$T/dec.log" | cut -c1-600; echo " out: $(tr '\n' ';' < "$T/dec.out" | cut -c1-300)"; }
# a coluna 3 do ledger do MBP, na ordem: "dead dead dead"
# vazio (sem arquivo) → "" e as asserções que esperam um desfecho reprovam; falhou/ilegível → "" também, e reprovam do mesmo jeito (o teste não precisa distinguir os dois: nenhum caso feliz espera "")
outs()      { awk '{ s = s (NR > 1 ? " " : "") $3 } END { print s }' "$1/.gc/gate-remote-mbp.outcomes" 2>/dev/null; }
cooled()    { [ -e "$1/.gc/gate-remote-mbp.cooldown" ]; }
untouched() { [ ! -e "$1/.gc/gate-remote-mbp.outcomes" ] && [ ! -e "$1/.gc/gate-remote-mbp.cooldown" ]; }
ran_requeued() { # <rótulo> <rc>: a Fase C real chegou ao fim e re-enfileirou dead-reviewer (o controle de que o caminho foi percorrido)
  if [ "$2" -eq 0 ] && reached && requeued; then ok "$1: the real decision block ran to its end and re-queued dead-reviewer"; else bad "$1: the decision did not re-queue (rc=$2): $(dump)"; fi
}

# O ponto A: o revisor PRIMÁRIO do MBP está PRESENTE no roster com closed=true (ga-peb71d: re-fila na hora, sem esperar o prazo)
dead_a() { # <cidade> <n>
  local nm="$MBPT-adhoc-Aa11Bb22C$2"
  SESS_JSON="{\"sessions\":[{\"session_name\":\"$nm\",\"closed\":true,\"state\":\"asleep\"}]}" run_dec "$DISPATCHER" "$1" "a$2" "$nm"
}
# O ponto B: o prazo estourou (3100 s > 3000 s) e o revisor do MBP está morto SEM estar confirmado fechado: listado em estado morto (failed-create, quarantined) ou ausente do roster sem session bead
dead_b() { # <cidade> <n> <failed-create|quarantined|absent>
  local nm="$MBPT-adhoc-Dd33Ee44F$2" roster
  case "$3" in
    absent) roster='{"sessions":[]}' ;;
    *)      roster="{\"sessions\":[{\"session_name\":\"$nm\",\"closed\":false,\"state\":\"$3\"}]}" ;;
  esac
  SESS_JSON="$roster" PC_ELAPSED_V=3100 CLOSED_OUT='[]' OPEN_OUT='[]' run_dec "$DISPATCHER" "$1" "b$2" "$nm"
}

echo "── 1. no death yet: the MBP has room and serves (control: the fixture city is one the pick can use) ──"
C1="$T/c1"; mkcity "$C1"; R="$(pick "$C1")"
eq "the pick takes the MBP template" "$(tpl "$R")" "$MBPT"; has "…and the log line says it has room" "$R" "mbp has room"

echo "── 2. a PRIMARY MBP reviewer CONFIRMED CLOSED (present, closed=true), three times in a row: the real Phase C re-queues each run and the breaker takes the MBP out ──"
C2="$T/c2"; mkcity "$C2"
dead_a "$C2" 1; ran_requeued "death 1" $?
eq "death 1: the MBP breaker's ledger has the death" "$(outs "$C2")" "dead"
dead_a "$C2" 2; ran_requeued "death 2" $?
eq "death 2: the ledger has both" "$(outs "$C2")" "dead dead"
if cooled "$C2"; then bad "2 deaths already wrote a cooldown (N is 3)"; else ok "2 deaths: no cooldown yet"; fi
eq "…and the pick still takes the MBP" "$(tpl "$(pick "$C2")")" "$MBPT"
dead_a "$C2" 3; ran_requeued "death 3" $?
eq "death 3: the ledger has all three" "$(outs "$C2")" "dead dead dead"
has "the 3rd death's own sweep says the breaker TRIPPED (through the dispatcher's warn)" "$(cat "$T/dec.log")" "mbp breaker TRIPPED: 3 bad outcomes in a row"
if cooled "$C2"; then ok "…and the cooldown file is there"; else bad "3 deaths in a row wrote no cooldown: $(ls "$C2/.gc")"; fi
R="$(pick "$C2")"
if [ "$(tpl "$R")" = "$MBPT" ]; then bad "after 3 deaths the pick still takes the MBP: $R"; else ok "…and the pick leaves the MBP (took $(tpl "$R"))"; fi
has "…and the log line gives the cooldown as the reason" "$R" "mbp cooldown ("

echo "── 3. the deadline passed (3100 s > 3000 s) with the MBP reviewer dead but NOT confirmed closed — listed in a dead state, or gone from the roster: the timeout classifier counts it too ──"
C3="$T/c3"; mkcity "$C3"
dead_b "$C3" 1 failed-create; ran_requeued "death 1 (listed failed-create)" $?
eq "death 1: the ledger has the death" "$(outs "$C3")" "dead"
dead_b "$C3" 2 absent; ran_requeued "death 2 (absent from the roster, no session bead)" $?
eq "death 2: the ledger has both" "$(outs "$C3")" "dead dead"
if cooled "$C3"; then bad "2 deaths already wrote a cooldown (N is 3)"; else ok "2 deaths: no cooldown yet"; fi
dead_b "$C3" 3 quarantined; ran_requeued "death 3 (listed quarantined)" $?
eq "death 3: the ledger has all three" "$(outs "$C3")" "dead dead dead"
has "the 3rd death's own sweep says the breaker TRIPPED" "$(cat "$T/dec.log")" "mbp breaker TRIPPED: 3 bad outcomes in a row"
R="$(pick "$C3")"
if [ "$(tpl "$R")" = "$MBPT" ]; then bad "after 3 deaths the pick still takes the MBP: $R"; else ok "…and the pick leaves the MBP (took $(tpl "$R"))"; fi

# o ponto B grava POR SLOT morto, não só quando a rodada inteira re-enfileira: um revisor do MBP morto ao lado de um irmão VIVO deixa a rodada terminar TIMED OUT (o irmão impede a re-fila) e a morte conta do mesmo jeito
C="$T/c3s"; mkcity "$C"
DEADM="$MBPT-adhoc-Hh12Jj34K"; LIVE=gate-reviewer-adhoc-5566778899
SESS_JSON="{\"sessions\":[{\"session_name\":\"$DEADM\",\"closed\":false,\"state\":\"failed-create\"},{\"session_name\":\"$LIVE\",\"closed\":false,\"state\":\"active\"}]}" PC_ELAPSED_V=3100 run_dec "$DISPATCHER" "$C" "s1" "$DEADM" "$LIVE"; RC=$?
if [ "$RC" -eq 0 ] && reached && ! requeued && grep -q 'TIMED OUT' "$T/dec.log"; then ok "a dead MBP reviewer beside a LIVE sibling past the deadline: the run ends TIMED OUT, not re-queued"; else bad "the live sibling did not hold the run (rc=$RC): $(dump)"; fi
eq "…and the death still counts for the MBP (the dead slot is recorded; the live one is not)" "$(outs "$C")" "dead"

echo "── 4. what does NOT count against the MBP ──"
# um revisor que não é do MBP morto: a Fase C re-enfileira (o caminho foi percorrido) e o MBP não é tocado
for NM in gate-reviewer-adhoc-0123456789 gate-reviewer-remote-adhoc-0123456789 gate-reviewer-remote-mini16-adhoc-0123456789 gate-reviewer-remote-mbpx-adhoc-0123456789; do
  C="$T/n.$NM"; mkcity "$C"
  SESS_JSON="{\"sessions\":[{\"session_name\":\"$NM\",\"closed\":true,\"state\":\"asleep\"}]}" run_dec "$DISPATCHER" "$C" "n1" "$NM"; RC=$?
  ran_requeued "[$NM] confirmed closed" "$RC"
  if untouched "$C"; then ok "…and the MBP's ledger and cooldown stay untouched (not the MBP's reviewer)"; else bad "[$NM]: a reviewer that is not the MBP's left a trace: $(ls "$C/.gc")"; fi
done
C="$T/n.pending"; mkcity "$C"
NM="$MBPT-adhoc-Pp55Qq66Rr"
SESS_JSON='{"sessions":[]}' CLOSED_OUT='[]' OPEN_OUT='[]' run_dec "$DISPATCHER" "$C" "p1" "$NM"; RC=$?
if [ "$RC" -eq 0 ] && reached && ! finalized; then ok "an MBP reviewer that is only absent from the roster (start-pending, no session bead) at 60 s: the run keeps waiting"; else bad "a start-pending reviewer was acted on (rc=$RC): $(dump)"; fi
if untouched "$C"; then ok "…and nothing is recorded against the MBP (absence is not death, ga-wcd86)"; else bad "a start-pending MBP reviewer was recorded: $(ls "$C/.gc")"; fi
C="$T/n.alive"; mkcity "$C"
NM="$MBPT-adhoc-Ss77Tt88Uu"
SESS_JSON="{\"sessions\":[{\"session_name\":\"$NM\",\"closed\":false,\"state\":\"active\"}]}" PC_ELAPSED_V=3100 run_dec "$DISPATCHER" "$C" "v1" "$NM"; RC=$?
if [ "$RC" -eq 0 ] && reached && ! requeued && grep -q 'TIMED OUT' "$T/dec.log"; then ok "an MBP reviewer that is ALIVE past the deadline: TIMED OUT, not re-queued as dead"; else bad "an alive MBP reviewer was not left to TIME OUT (rc=$RC): $(dump)"; fi
eq "…and the breaker hears TIMEOUT for it (the 16's hook feeds the MBP's), never dead" "$(outs "$C")" "timeout"
for NAME_CASE in empty:'' unknown:__UNKNOWN__; do
  C="$T/n.${NAME_CASE%%:*}"; mkcity "$C"
  SESS_JSON='{"sessions":[]}' run_dec "$DISPATCHER" "$C" "u1" "${NAME_CASE#*:}"; RC=$?
  if [ "$RC" -eq 0 ] && reached && ! finalized; then ok "[${NAME_CASE%%:*}] a reviewer that cannot be NAMED, at 60 s: the run keeps waiting"; else bad "[${NAME_CASE%%:*}] acted on an unnameable reviewer (rc=$RC): $(dump)"; fi
  SESS_JSON='{"sessions":[]}' PC_ELAPSED_V=3100 run_dec "$DISPATCHER" "$C" "u2" "${NAME_CASE#*:}"; RC=$?
  if [ "$RC" -eq 0 ] && reached && ! requeued; then ok "…past the deadline: TIMED OUT, never re-queued as dead (third state: not 'dead')"; else bad "[${NAME_CASE%%:*}] an unnameable reviewer was read as dead (rc=$RC): $(dump)"; fi
  if untouched "$C"; then ok "…and nothing is recorded against the MBP"; else bad "[${NAME_CASE%%:*}] an unnameable reviewer was recorded: $(ls "$C/.gc"): $(cat "$C/.gc/gate-remote-mbp.outcomes" 2>/dev/null)"; fi
done
# um nome que a bead trouxe e que NÃO se lê (caractere fora de [A-Za-z0-9_.-]; o nome vem de fora): a Fase C re-enfileira como sempre, o disjuntor NÃO conta e o log DIZ que não sabe se era o MBP (o `dead` não passa pelo gancho do 16, que é quem diz nos outros desfechos)
C="$T/n.unreadable"; mkcity "$C"
NM="$MBPT-adhoc-Xx11 Yy22"
SESS_JSON="{\"sessions\":[{\"session_name\":\"$NM\",\"closed\":true,\"state\":\"asleep\"}]}" run_dec "$DISPATCHER" "$C" "w1" "$NM"; RC=$?
ran_requeued "[unreadable name] confirmed closed" "$RC"
if untouched "$C"; then ok "…and the breaker counts nothing for a name it cannot read"; else bad "an unreadable name was recorded: $(ls "$C/.gc")"; fi
has "…and the log says it cannot tell whether it was the MBP (not silent)" "$(cat "$T/dec.log")" "mbp breaker: dead of vb-w1-1 - the reviewer identity is unreadable"
C="$T/n.e5"; mkcity "$C"
PRI=gate-reviewer-adhoc-1122334455; EXTRA="$MBPT-adhoc-Ee99Ff00Gg"
SESS_JSON="{\"sessions\":[{\"session_name\":\"$PRI\",\"closed\":false,\"state\":\"active\"},{\"session_name\":\"$EXTRA\",\"closed\":true,\"state\":\"asleep\"}]}" E5_SLOT=2 run_dec "$DISPATCHER" "$C" "e1" "$PRI" "$EXTRA"; RC=$?
if [ "$RC" -eq 0 ] && reached && ! finalized; then ok "a dead E5 EXTRA on the MBP beside a live primary: the run is not re-queued (the E5 hook retires an extra)"; else bad "a dead extra re-queued the run (rc=$RC): $(dump)"; fi
if untouched "$C"; then ok "…and it is not recorded against the MBP either"; else bad "a dead extra was recorded: $(ls "$C/.gc")"; fi

echo "── 4b. a cooldown file the breaker CANNOT READ keeps the MBP out: not knowing the deadline is not 'no cooldown' (gate-remote-reviewers.lib.sh reads it with the pick) ──"
# O disjuntor do MBP lê a 1ª linha do .cooldown ("<instante-limite> <motivo>"). Ilegível (diretório, link quebrado, sem permissão de leitura, linha vazia, sem número, número implausível) NÃO pode virar «sem cooldown» e devolver o MBP que falhava:
# o MBP FICA FORA, sem pergunta de ssh, e o log diz «unknown». Cada caso falha a leitura de um jeito e nenhum cai no degrau do MBP.
unreadable_stays_out() { # <rótulo> <cidade> <trecho do motivo esperado no log>
  local R; R="$(pick "$2")"
  if [ "$(tpl "$R")" = "$MBPT" ]; then bad "$1: the pick took the MBP with a cooldown file it could not read: $R"; else ok "$1: the pick leaves the MBP (took $(tpl "$R"))"; fi
  has "…and the log says unknown, with the reason" "$R" "mbp unknown ($3"
}
for spec in "empty:|the MBP cooldown file has no deadline" "garbage:no deadline here|the MBP cooldown file has no deadline" "negative:-5 x|the MBP cooldown file has no deadline" "huge:99999999999999999999 x|cooldown deadline is not a plausible time"; do
  C="$T/u-${spec%%:*}"; mkcity "$C"; body="${spec#*:}"; printf '%s' "${body%%|*}" > "$C/.gc/gate-remote-mbp.cooldown"
  unreadable_stays_out "a cooldown file with content that cannot be read [${spec%%:*}]" "$C" "${body#*|}"
done
C="$T/u-dir"; mkcity "$C"; mkdir "$C/.gc/gate-remote-mbp.cooldown"; unreadable_stays_out "the cooldown path is a directory" "$C" "cooldown file is not a readable file"
C="$T/u-link"; mkcity "$C"; ln -s "$T/nowhere" "$C/.gc/gate-remote-mbp.cooldown"; unreadable_stays_out "the cooldown path is a broken link" "$C" "cooldown file is a broken link"
if [ "$(id -u)" != "0" ]; then
  C="$T/u-perm"; mkcity "$C"; printf '%s 3 in a row' "$(( $(date +%s) + 600 ))" > "$C/.gc/gate-remote-mbp.cooldown"; chmod 000 "$C/.gc/gate-remote-mbp.cooldown"
  unreadable_stays_out "a cooldown file that exists but cannot be opened (chmod 000)" "$C" "cooldown file is not a readable file"
  chmod 644 "$C/.gc/gate-remote-mbp.cooldown"
else ok "(running as root: the chmod 000 case is not meaningful, skipped)"; fi
C="$T/u-ok"; mkcity "$C"; printf '%s' "$(( $(date +%s) - 5 ))  expired" > "$C/.gc/gate-remote-mbp.cooldown"; R="$(pick "$C")"
eq "control: a cooldown file that READS and whose deadline passed gives the MBP back (half-open)" "$(tpl "$R")" "$MBPT"

echo "── 5. mutants: each rule fails when it is removed ──"
mutate_disp() { # <nome> <old> <new> [<old> <new>]... → o caminho do dispatcher mutado, ou NADA quando algum <old> já não está nele (a âncora mudou)
  local name="$1"; shift
  python3 -I - "$DISPATCHER" "$T/mut-$name.disp.sh" "$@" <<'PY' || return 1
import sys
src, dst, *pairs = sys.argv[1:]
s = open(src, encoding="utf-8").read()
for old, new in zip(pairs[0::2], pairs[1::2]):
    if old not in s:
        sys.exit("mutation target not found: %r" % old)
    s = s.replace(old, new, 1)
open(dst, "w", encoding="utf-8").write(s)
PY
  printf '%s' "$T/mut-$name.disp.sh"
}
killed() { # <rótulo> <dispatcher mutado> <resposta com o mutante> <resposta com o dispatcher bom>
  if [ -z "$2" ]; then bad "mutant '$1': its anchor is gone from the dispatcher, so it proves nothing"; return; fi
  if [ "$3" = "$4" ]; then bad "mutant '$1' SURVIVED (answer [$3] is the good one's)"; else ok "mutant '$1' killed (got [$3], the good dispatcher says [$4])"; fi
}
# as respostas de cada cenário, com o dispatcher dado (cada um numa cidade nova): o que o ledger do MBP guardou
scen_a() { local c="$T/sa.$RANDOM$RANDOM" i; mkcity "$c"; for i in 1 2 3; do DISPATCHER="$1" dead_a "$c" "$i" >/dev/null 2>&1; done; outs "$c"; }
scen_b() { local c="$T/sb.$RANDOM$RANDOM" i; mkcity "$c"; for i in 1 2 3; do DISPATCHER="$1" dead_b "$c" "$i" failed-create >/dev/null 2>&1; done; outs "$c"; }
scen_alive() { local c="$T/sv.$RANDOM$RANDOM" nm="$MBPT-adhoc-Ss77Tt88Uu"; mkcity "$c"; SESS_JSON="{\"sessions\":[{\"session_name\":\"$nm\",\"closed\":false,\"state\":\"active\"}]}" PC_ELAPSED_V=3100 run_dec "$1" "$c" "v1" "$nm" >/dev/null 2>&1; outs "$c"; }
scen_pending() { local c="$T/sp.$RANDOM$RANDOM"; mkcity "$c"; SESS_JSON='{"sessions":[]}' CLOSED_OUT='[]' OPEN_OUT='[]' run_dec "$1" "$c" "p1" "$MBPT-adhoc-Pp55Qq66Rr" >/dev/null 2>&1; if [ -e "$c/.gc/gate-remote-mbp.outcomes" ]; then outs "$c"; else echo none; fi; }   # «sem ledger algum» (none) não é «ledger sem linhas»
GOOD_A="$(scen_a "$DISPATCHER")"; GOOD_B="$(scen_b "$DISPATCHER")"; GOOD_V="$(scen_alive "$DISPATCHER")"; GOOD_P="$(scen_pending "$DISPATCHER")"
eq "control, the real dispatcher: three confirmed-closed MBP reviewers are recorded" "$GOOD_A" "dead dead dead"
eq "control: three dead-listed MBP reviewers past the deadline are recorded" "$GOOD_B" "dead dead dead"
eq "control: an alive MBP reviewer past the deadline is a TIMEOUT" "$GOOD_V" "timeout"
eq "control: a start-pending MBP reviewer leaves no ledger at all" "$GOOD_P" "none"
HOOK_A='gate_remote_mbp_note dead "$_pcc_vb" "$_pcc_sid"'
HOOK_B='gate_remote_mbp_note dead "$PC_VB" "$PC_SID"'
MD="$(mutate_disp a-del "$HOOK_A" ':')"; killed "the confirmed-closed branch never tells the breaker" "$MD" "$([ -z "$MD" ] || scen_a "$MD")" "$GOOD_A"
MD="$(mutate_disp a-word "$HOOK_A" 'gate_remote_mbp_note timeout "$_pcc_vb" "$_pcc_sid"')"; killed "the confirmed-closed branch tells it a TIMEOUT instead of a death" "$MD" "$([ -z "$MD" ] || scen_a "$MD")" "$GOOD_A"
MD="$(mutate_disp a-args "$HOOK_A" 'gate_remote_mbp_note dead "$_pcc_sid" "$_pcc_vb"')"; killed "the confirmed-closed branch swaps the bead and the reviewer's name" "$MD" "$([ -z "$MD" ] || scen_a "$MD")" "$GOOD_A"
MD="$(mutate_disp b-del "$HOOK_B" ':')"; killed "the 'all pending dead' branch never tells the breaker" "$MD" "$([ -z "$MD" ] || scen_b "$MD")" "$GOOD_B"
MD="$(mutate_disp b-early "$HOOK_B" ':' 'PC_SID="${SESSION_IDS[$PC_J]:-}"' $'PC_SID="${SESSION_IDS[$PC_J]:-}"\n          '"$HOOK_B")"; killed "the timeout classifier records every pending MBP slot as dead, alive or not" "$MD" "$([ -z "$MD" ] || scen_alive "$MD")" "$GOOD_V"
MD="$(mutate_disp a-early "$HOOK_A" ':' '_pcc_how=""' $'_pcc_how=""\n    '"$HOOK_A")"; killed "the confirmed-closed check records a slot that is only pending" "$MD" "$([ -z "$MD" ] || scen_pending "$MD")" "$GOOD_P"

echo
echo "gate-mbp-dead-breaker selftest: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
