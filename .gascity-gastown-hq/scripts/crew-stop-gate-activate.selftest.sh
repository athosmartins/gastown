#!/usr/bin/env bash
# Selftest hermético do crew-stop-gate-activate.sh (ga-gjako09): tudo num diretório temporário (RIGS_ROOT falso, hook real copiado para
# dentro). Cobre: registro idempotente sem tocar no que não é nosso, --check (GUARDED / INERT / NOT-GUARDED), semente da lista, alvo
# corrompido que não derruba os outros, e o COMANDO gerado rodando sob sh/bash/zsh (fail-open: saída 2 ou queda do python nunca
# vira bloqueio; pool e lista vazia saem calados) -- mais um mutante (o wrapper repassa o exit code) que o teste tem de matar.
set -uo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
ACT="$HERE/crew-stop-gate-activate.sh"
HOOK_SRC="$HERE/crew-stop-gate.py"
PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); }
bad() { FAIL=$((FAIL+1)); echo "  ✗ $1"; }
t()   { if eval "$2"; then ok; else bad "$1"; fi; }

SC="$(mktemp -d "${TMPDIR:-/tmp}/csg-act-selftest.XXXXXX")" || exit 1
trap 'rm -rf "$SC"' EXIT
RIGS="$SC/rigs"; CITY="$RIGS/.gascity-gastown-hq"
mkdir -p "$CITY/scripts" "$CITY/.gc" "$CITY/.claude" "$RIGS/wa/crew/oracle/.claude" "$RIGS/wa/crew/.claude" "$RIGS/wa/witness/.claude" "$RIGS/wa/refinery/.claude"
cp "$HOOK_SRC" "$CITY/scripts/crew-stop-gate.py"
echo '{}' > "$RIGS/wa/crew/oracle/.claude/settings.json"
cat > "$RIGS/wa/crew/.claude/settings.json" <<'EOF'
{"permissions":{"deny":["x"]},"hooks":{"PreToolUse":[{"matcher":"^Bash$","hooks":[{"type":"command","command":"guard-a"}]}],"Stop":[{"hooks":[{"type":"command","command":"ntfy-on-stop.sh"}]}]}}
EOF
echo '{"hooks":{"Stop":[{"matcher":"zzz","hooks":[{"type":"command","command":"other-matcher"}]}]}}' > "$RIGS/wa/witness/.claude/settings.json"
echo '{"env":{"A":"1"}}' > "$RIGS/wa/refinery/.claude/settings.json"
echo '{"remoteControlAtStartup":true}' > "$CITY/.claude/settings.json"
export CREW_STOP_GATE_RIGS_ROOT="$RIGS"
ALL=("$RIGS/wa/crew/oracle/.claude/settings.json" "$RIGS/wa/crew/.claude/settings.json" "$RIGS/wa/witness/.claude/settings.json" "$RIGS/wa/refinery/.claude/settings.json" "$CITY/.claude/settings.json")
ours() { jq '[.hooks.Stop[]?.hooks[]? | select(.command | contains("crew-stop-gate"))] | length' "$1"; }

# --- 1. --check antes de ativar: NOT-GUARDED em tudo, nada escrito, lista NÃO semeada
OUT="$(bash "$ACT" --check 2>&1)"; RC=$?
t "--check antes: exit 1 e NOT-GUARDED" '[ "$RC" -eq 1 ] && [ "$(grep -c "^NOT-GUARDED" <<<"$OUT")" -eq 5 ]'
t "--check não semeia a lista" '[ ! -e "$CITY/.gc/crew-stop-gate.sessions" ]'
t "--check não escreve nos settings" '[ "$(jq -c . "$RIGS/wa/crew/oracle/.claude/settings.json")" = "{}" ]'

# --- 2. ativar
OUT="$(bash "$ACT" 2>&1)"; RC=$?
t "ativar: exit 0" '[ "$RC" -eq 0 ]'
for f in "${ALL[@]}"; do t "ativar: nosso hook uma vez em $(basename "$(dirname "$(dirname "$f")")")/$(basename "$(dirname "$f")")" '[ "$(ours "$f")" = 1 ]'; done
t "ativar: ntfy do mesmo Stop sem matcher continua, antes do nosso" '[ "$(jq -r ".hooks.Stop[0].hooks[0].command" "$RIGS/wa/crew/.claude/settings.json")" = "ntfy-on-stop.sh" ] && [ "$(jq ".hooks.Stop[0].hooks | length" "$RIGS/wa/crew/.claude/settings.json")" = 2 ]'
t "ativar: PreToolUse e permissions intactos" '[ "$(jq -r ".hooks.PreToolUse[0].hooks[0].command" "$RIGS/wa/crew/.claude/settings.json")" = "guard-a" ] && [ "$(jq -r ".permissions.deny[0]" "$RIGS/wa/crew/.claude/settings.json")" = "x" ]'
t "ativar: entry com outro matcher não é tocada; o nosso ganha entry própria" '[ "$(jq -r ".hooks.Stop[0].hooks[0].command" "$RIGS/wa/witness/.claude/settings.json")" = "other-matcher" ] && [ "$(jq ".hooks.Stop | length" "$RIGS/wa/witness/.claude/settings.json")" = 2 ]'
t "ativar: campos do override da cidade preservados" '[ "$(jq -r .remoteControlAtStartup "$CITY/.claude/settings.json")" = true ]'
t "ativar: timeout 45 e type command" '[ "$(jq -r "[.hooks.Stop[].hooks[] | select(.command|contains(\"crew-stop-gate\"))][0] | \"\(.type) \(.timeout)\"" "$RIGS/wa/crew/oracle/.claude/settings.json")" = "command 45" ]'
t "ativar: semeia a lista com oracle-wa" 'grep -qx "oracle-wa" "$CITY/.gc/crew-stop-gate.sessions"'
t "ativar: backup feito de cada alvo" '[ "$(ls "$RIGS"/wa/*/.claude/settings.json.bak.* "$RIGS"/wa/crew/oracle/.claude/settings.json.bak.* "$CITY"/.claude/settings.json.bak.* 2>/dev/null | wc -l)" -ge 5 ]'

# --- 3. idempotência e lista do Mayor preservada
BAKS_ANTES="$(find "$RIGS" -name '*.bak.*' | wc -l)"
printf 'oracle-wa\nmayor\n' > "$CITY/.gc/crew-stop-gate.sessions"
OUT="$(bash "$ACT" 2>&1)"; RC=$?
t "2ª ativação: GUARDED em tudo, exit 0" '[ "$RC" -eq 0 ] && [ "$(grep -c "^GUARDED" <<<"$OUT")" -eq 5 ]'
t "2ª ativação: nenhum backup novo (nada foi reescrito)" '[ "$(find "$RIGS" -name "*.bak.*" | wc -l)" -eq "$BAKS_ANTES" ]'
t "2ª ativação: lista editada pelo Mayor não é sobrescrita" '[ "$(cat "$CITY/.gc/crew-stop-gate.sessions")" = "$(printf "oracle-wa\nmayor")" ]'
t "2ª ativação: nosso hook continua UMA vez" '[ "$(ours "$RIGS/wa/crew/.claude/settings.json")" = 1 ]'
t "--check depois: exit 0" 'bash "$ACT" --check >/dev/null 2>&1'

# --- 4. INERT: script do hook sumiu
mv "$CITY/scripts/crew-stop-gate.py" "$SC/hook.bak"
OUT="$(bash "$ACT" --check 2>&1)"; RC=$?
t "script ausente: INERT (nunca GUARDED) e exit 1" '[ "$RC" -eq 1 ] && [ "$(grep -c "^INERT" <<<"$OUT")" -eq 5 ] && ! grep -q "^GUARDED" <<<"$OUT"'
mv "$SC/hook.bak" "$CITY/scripts/crew-stop-gate.py"

# --- 5. alvo corrompido não derruba os outros
echo '{"hooks": [' > "$RIGS/wa/refinery/.claude/settings.json"
echo '{}' > "$RIGS/wa/crew/oracle/.claude/settings.json"
OUT="$(bash "$ACT" 2>&1)"; RC=$?
t "alvo corrompido: FATAL dele, exit 1" '[ "$RC" -eq 1 ] && grep -q "FATAL: jq failed processing .*refinery" <<<"$OUT"'
t "alvo corrompido: os outros foram registrados mesmo assim" '[ "$(ours "$RIGS/wa/crew/oracle/.claude/settings.json")" = 1 ]'
t "alvo corrompido: arquivo dele intacto" '[ "$(cat "$RIGS/wa/refinery/.claude/settings.json")" = "{\"hooks\": [" ]'
echo '{"env":{"A":"1"}}' > "$RIGS/wa/refinery/.claude/settings.json"; bash "$ACT" >/dev/null 2>&1

# --- 5b. escrita que falha: settings somente-leitura (chmod 444) e diretório que não aceita backup (chmod 555)
mkdir -p "$SC/ro-file" "$SC/ro-dir"
echo '{}' > "$SC/ro-file/settings.json"; chmod 444 "$SC/ro-file/settings.json"
OUT="$(bash "$ACT" "$SC/ro-file/settings.json" 2>&1)"; RC=$?
t "settings somente-leitura: FATAL «could not write», exit 1" '[ "$RC" -eq 1 ] && grep -q "FATAL: could not write" <<<"$OUT"'
t "settings somente-leitura: original intacto e sem .new. sobrando" '[ "$(cat "$SC/ro-file/settings.json")" = "{}" ] && [ -z "$(ls "$SC"/ro-file/*.new.* 2>/dev/null)" ]'
echo '{}' > "$SC/ro-dir/settings.json"; chmod 555 "$SC/ro-dir"
OUT="$(bash "$ACT" "$SC/ro-dir/settings.json" 2>&1)"; RC=$?
chmod 755 "$SC/ro-dir"
t "diretório sem escrita (backup impossível): FATAL «could not back up», exit 1, original intacto" '[ "$RC" -eq 1 ] && grep -q "FATAL: could not back up" <<<"$OUT" && [ "$(cat "$SC/ro-dir/settings.json")" = "{}" ]'
OUT="$(bash "$ACT" "$SC/nao-existe/settings.json" 2>&1)"; RC=$?
t "alvo inexistente: FATAL e exit 1 (nunca «registrado»)" '[ "$RC" -eq 1 ] && grep -q "FATAL: settings.json not found" <<<"$OUT"'

# --- 5c. override da cidade AUSENTE (o Mayor ficaria sem hook): dito em voz alta, exit 1, e os outros alvos seguem
NR="$SC/nrigs"; mkdir -p "$NR/.gascity-gastown-hq/scripts" "$NR/.gascity-gastown-hq/.gc" "$NR/wa/crew/oracle/.claude"
cp "$HOOK_SRC" "$NR/.gascity-gastown-hq/scripts/crew-stop-gate.py"; echo '{}' > "$NR/wa/crew/oracle/.claude/settings.json"
OUT="$(CREW_STOP_GATE_RIGS_ROOT="$NR" bash "$ACT" --check 2>&1)"; RC=$?
t "city-root ausente (--check): exit 1 e «NOT-GUARDED: ...file absent» dito" '[ "$RC" -eq 1 ] && grep -q "^NOT-GUARDED: .*/.claude/settings.json (file absent" <<<"$OUT"'
OUT="$(CREW_STOP_GATE_RIGS_ROOT="$NR" bash "$ACT" 2>&1)"; RC=$?
t "city-root ausente (ativar): exit 1, dito, e o alvo existente foi registrado mesmo assim" '[ "$RC" -eq 1 ] && grep -q "file absent" <<<"$OUT" && [ "$(ours "$NR/wa/crew/oracle/.claude/settings.json")" = 1 ]'
t "city-root ausente: o arquivo não é criado do nada" '[ ! -e "$NR/.gascity-gastown-hq/.claude/settings.json" ]'

# --- 6. o COMANDO gerado, sob sh / bash / zsh
CMD="$(jq -r '[.hooks.Stop[].hooks[] | select(.command|contains("crew-stop-gate"))][0].command' "$RIGS/wa/crew/oracle/.claude/settings.json")"
LOG="$CITY/.gc/logs/crew-stop-gate.log"
rodar() {   # rodar <shell> [VAR=valor ...]  -> stdout; rc em $RC_CMD
  local sh="$1"; shift
  local out; out="$(echo '{"stop_hook_active":true}' | env -i PATH="/usr/bin:/bin:/opt/homebrew/bin:/usr/local/bin" HOME="$SC" CREW_STOP_GATE_CITY="$CITY" GC_ALIAS=oracle-wa GC_SESSION_ORIGIN=manual "$@" "$sh" -c "$CMD" 2>/dev/null)"
  echo "$?" > "$SC/rc"; printf "%s" "$out"
}
for SH in sh bash zsh; do
  command -v "$SH" >/dev/null 2>&1 || { echo "  (sem $SH aqui, pulado)"; continue; }
  rm -f "$LOG"
  O="$(rodar "$SH")"; RC_CMD="$(cat "$SC/rc")"
  t "[$SH] sessão listada, anti-laço ativo: exit 0, sem saída, e uma linha no log" '[ "$RC_CMD" -eq 0 ] && [ -z "$O" ] && grep -q "alias=oracle-wa decisao=liberou motivo=stop-hook-ativo" "$LOG"'
done
rm -f "$LOG"
O="$(rodar bash GC_SESSION_ORIGIN=ephemeral)"; RC_CMD="$(cat "$SC/rc")"
t "pool (ephemeral): sai calado antes do python, sem log" '[ "$RC_CMD" -eq 0 ] && [ -z "$O" ] && [ ! -e "$LOG" ]'
: > "$CITY/.gc/crew-stop-gate.sessions"
O="$(rodar bash)"; RC_CMD="$(cat "$SC/rc")"
t "lista vazia: inerte, sem log" '[ "$RC_CMD" -eq 0 ] && [ -z "$O" ] && [ ! -e "$LOG" ]'
printf 'oracle-wa\n' > "$CITY/.gc/crew-stop-gate.sessions"
mv "$CITY/scripts/crew-stop-gate.py" "$SC/hook.bak"
O="$(rodar bash)"; RC_CMD="$(cat "$SC/rc")"
t "script ausente: exit 0 calado" '[ "$RC_CMD" -eq 0 ] && [ -z "$O" ]'
# stub que bloqueia (saída legítima passa por inteiro)
printf '%s\n' 'import sys' 'sys.stdout.write("{\"decision\":\"block\",\"reason\":\"r\"}")' > "$CITY/scripts/crew-stop-gate.py"
O="$(rodar bash)"; RC_CMD="$(cat "$SC/rc")"
t "stub que bloqueia (rc 0): o JSON passa por inteiro" '[ "$RC_CMD" -eq 0 ] && [ "$O" = "{\"decision\":\"block\",\"reason\":\"r\"}" ]'
# stub que quebra: nunca vira bloqueio, vira «nao-sei:wrapper» no log
printf '%s\n' 'import sys' 'sys.stdout.write("{\"decision\":\"block\",\"reason\":\"lixo\"}")' 'sys.exit(2)' > "$CITY/scripts/crew-stop-gate.py"
rm -f "$LOG"
O="$(rodar bash)"; RC_CMD="$(cat "$SC/rc")"
t "python saindo 2 (com JSON na saída): exit 0, nada repassado" '[ "$RC_CMD" -eq 0 ] && [ -z "$O" ]'
t "python saindo 2: fica «nao-sei:wrapper rc=2» no log" 'grep -q "alias=oracle-wa decisao=liberou motivo=nao-sei:wrapper rc=2" "$LOG"'
printf '%s\n' 'import sys' 'raise SystemExit(3)' > "$CITY/scripts/crew-stop-gate.py"
O="$(rodar bash)"; RC_CMD="$(cat "$SC/rc")"
t "python caindo (rc 3): exit 0 e contado" '[ "$RC_CMD" -eq 0 ] && grep -q "nao-sei:wrapper rc=3" "$LOG"'
printf '%s\n' 'def (:' > "$CITY/scripts/crew-stop-gate.py"
O="$(rodar bash)"; RC_CMD="$(cat "$SC/rc")"
t "arquivo com erro de sintaxe: exit 0 (não bloqueia o turno)" '[ "$RC_CMD" -eq 0 ] && [ -z "$O" ]'
cp "$HOOK_SRC" "$CITY/scripts/crew-stop-gate.py"

# --- 7. MUTANTE: o wrapper repassa a saída mesmo quando o python caiu → o teste «python saindo 2» tem de falhar
MUT="$SC/mut-activate.sh"
sed 's/if \[ "\$r" -eq 0 \]; then/if true; then/' "$ACT" > "$MUT"
if cmp -s "$ACT" "$MUT"; then bad "mutante: o trecho a arrancar do wrapper não existe mais"; else
  MRIGS="$SC/mrigs"; MCITY="$MRIGS/.gascity-gastown-hq"
  mkdir -p "$MCITY/scripts" "$MCITY/.gc" "$MRIGS/wa/crew/oracle/.claude"
  printf '%s\n' 'import sys' 'sys.stdout.write("{\"decision\":\"block\",\"reason\":\"lixo\"}")' 'sys.exit(2)' > "$MCITY/scripts/crew-stop-gate.py"
  echo '{}' > "$MRIGS/wa/crew/oracle/.claude/settings.json"; echo oracle-wa > "$MCITY/.gc/crew-stop-gate.sessions"
  CREW_STOP_GATE_RIGS_ROOT="$MRIGS" bash "$MUT" >/dev/null 2>&1
  MC="$(jq -r '.hooks.Stop[0].hooks[0].command' "$MRIGS/wa/crew/oracle/.claude/settings.json")"
  MO="$(echo '{}' | env -i PATH=/usr/bin:/bin:/opt/homebrew/bin GC_ALIAS=oracle-wa bash -c "$MC" 2>/dev/null)"
  t "mutante «repassa saída de python que caiu» morre (o teste real o pegaria)" '[ -n "$MO" ]'
fi

echo "crew-stop-gate-activate.selftest: $PASS ok, $FAIL falha(s)"
[ "$FAIL" -eq 0 ]
