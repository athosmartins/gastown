#!/usr/bin/env bash
# supervisor-liveness-edges.selftest.sh — ga-o7l5t36 (P0), gate rounds 1-3.
#
# supervisor-liveness.selftest.sh is the repro test of the bug and is locked (the gate
# compares it with the commit that locked it), so the edges it does not reach, and the
# fixes the gate asked for, live here. Same harness: a fake launchctl (nothing real is
# touched) and the watchdog's clock set by hand (SRW_NOW_EPOCH), so a run walks minute by
# minute without sleeping. Groups that exercise a throttle kept in a stamp FILE
# (E2, E5, E7a, E4c) anchor the clock on the real time, because that file's mtime is real.
#
#   E1  the 45 s grace has an exact edge: 44 s waits, 45 s relaunches
#   E2  a hold whose age cannot be read: no relaunch, ONE page
#   E3  the four ways a kickstart can end: failed / never answered / answered late / landed
#   E4  the supervisor comes back after several attempts: the "is back" page always speaks,
#       and never repeats when its outage record cannot be removed
#   E5  first sighting with the state directory unwritable: one page (a dead supervisor must
#       not stay down in silence just because nothing can be stamped)
#   E6  a stamp in the future (clock stepped back) is unreadable, never "recent"
#   E7  a page that did not go out is not counted as sent (no stamp, so the next run tries)
#   E8  the KeepAlive audit says "unknown" for a print it does not recognise
#   E9  the KeepAlive nag (p3, once per 24 h) is not counted as sent when the notify failed or is
#       not on PATH: no stamp, so the next sample nags again (gate round 2: it stamped regardless)
#   E10 the one definition of "the page went out" (_srw_deliver) is the only place that calls notify
#
# Uso: bash supervisor-liveness-edges.selftest.sh
set -uo pipefail
PASS=0; FAIL=0
ok()  { echo "  ok  $*"; PASS=$((PASS+1)); }
bad() { echo "  BAD $*"; FAIL=$((FAIL+1)); }

SRC="$(cd "$(dirname "$0")" && pwd)/supervisor-restart-watchdog.sh"
[ -f "$SRC" ] || { echo "FATAL: supervisor-restart-watchdog.sh not found next to this selftest"; exit 1; }
command -v jq >/dev/null 2>&1 || { echo "FATAL: jq not on PATH"; exit 1; }
IS_ROOT=0; [ "$(id -u)" = "0" ] && IS_ROOT=1

SCRATCH_ROOT="$(mktemp -d)"
# a case that fails between chmod 555 and chmod 755 must not leave a directory rm cannot remove
trap 'chmod -R u+rwx "$SCRATCH_ROOT" 2>/dev/null; rm -rf "$SCRATCH_ROOT"' EXIT
FAKE_BIN="$SCRATCH_ROOT/fakebin"; mkdir -p "$FAKE_BIN"

# launchctl falso. Prints what the real one prints (checked against `launchctl print` of live jobs on 17/12):
# a `state =` line, `runs =`, `pid =` only while there is a pid, `last exit code =`, and the
# `semaphores = { successful exit => 0 }` block of a conditional KeepAlive.
cat > "$FAKE_BIN/launchctl" <<'FAKE'
#!/usr/bin/env bash
D="${FAKE_DIR:-/nonexistent-fake-dir}"
if [ "${1:-}" = "print" ]; then
  [ "${FAKE_LAUNCHCTL_EMPTY:-0}" = "1" ] && exit 1
  if [ "${FAKE_LAUNCHCTL_NO_STATE:-0}" != "1" ]; then
    if [ -s "$D/pid" ]; then printf '\tstate = running\n'; else printf '\tstate = not running\n'; fi
  fi
  printf '\truns = %s\n' "${FAKE_LAUNCHCTL_RUNS:-2}"
  [ -s "$D/pid" ] && printf '\tpid = %s\n' "$(cat "$D/pid")"
  printf '\tlast exit code = %s\n' "${FAKE_LAUNCHCTL_EXIT:-0}"
  if [ "${FAKE_LAUNCHCTL_CONDITIONAL:-0}" = "1" ]; then
    printf '\n\tsemaphores = {\n\t\tsuccessful exit => 0\n\t}\n'
  fi
  exit 0
fi
if [ "${1:-}" = "kickstart" ]; then
  printf '%s\n' "$*" >> "$D/kickstart.log"
  # FAKE_KICKSTART_RC: the client exits with this status. The job is NOT touched unless FAKE_KICKSTART_LANDS=1
  # (launchd acted although the client never said so: 124 = the client timed out, 137 = it was killed).
  if [ -n "${FAKE_KICKSTART_RC:-}" ] && [ "${FAKE_KICKSTART_LANDS:-0}" != "1" ]; then exit "$FAKE_KICKSTART_RC"; fi
  [ "${FAKE_KICKSTART_NO_NEWPID:-0}" = "1" ] || echo 9001 > "$D/pid"
  [ -n "${FAKE_KICKSTART_RC:-}" ] && exit "$FAKE_KICKSTART_RC"
  exit 0
fi
exit 1
FAKE
cat > "$FAKE_BIN/lsof" <<'FAKE'
#!/usr/bin/env bash
printf 'COMMAND PID USER FD TYPE DEVICE SIZE/OFF NODE NAME\n'
for i in 1 2 3; do printf 'gc 4242 athos %dr REG 1,4 0 1 /x/%d\n' "$i" "$i"; done
FAKE
cat > "$FAKE_BIN/tmux" <<'FAKE'
#!/usr/bin/env bash
printf 'x\nx\nx\n'
FAKE
# notify.attempts = every call; notify.log = the calls that succeeded (FAKE_NOTIFY_FAIL=1 makes the call fail)
cat > "$FAKE_BIN/notify" <<'FAKE'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "${FAKE_DIR:-/nonexistent-fake-dir}/notify.attempts"
[ "${FAKE_NOTIFY_FAIL:-0}" = "1" ] && exit 1
printf '%s\n' "$*" >> "${FAKE_DIR:-/nonexistent-fake-dir}/notify.log"
FAKE
# stat falso: passes through, except for a path matching the glob in FAKE_STAT_FAIL, which gets no output and rc 1
# (the only way to stage "the file exists but its age cannot be read")
cat > "$FAKE_BIN/stat" <<'FAKE'
#!/usr/bin/env bash
if [ -n "${FAKE_STAT_FAIL:-}" ]; then
  for a in "$@"; do
    # shellcheck disable=SC2254
    case "$a" in $FAKE_STAT_FAIL) exit 1 ;; esac
  done
fi
exec /usr/bin/stat "$@"
FAKE
chmod +x "$FAKE_BIN/launchctl" "$FAKE_BIN/lsof" "$FAKE_BIN/tmux" "$FAKE_BIN/notify" "$FAKE_BIN/stat"

# run_at <city> <epoch> [VAR=val ...] — one run of the watchdog with its clock at <epoch>. Each city has its own TMPDIR
# (the single-instance lock and the alarm stamps live there), so cases cannot throttle each other.
run_at() {
  local city="$1" now="$2"; shift 2
  mkdir -p "$city/.fake" "$city/tmp"
  env PATH="$FAKE_BIN:$PATH" GC_CITY_PATH="$city" GC_SUPERVISOR_LOG="$SCRATCH_ROOT/sup.log" FAKE_DIR="$city/.fake" \
      TMPDIR="$city/tmp" SRW_NOW_EPOCH="$now" SRW_RESTART_WAIT=1 SRW_RESTART_POLL=0.2 SRW_SAMPLE_EVERY=0 \
      SRW_SUPERVISOR_PLIST="$SCRATCH_ROOT/absent.plist" "$@" /bin/bash "$SRC" >"$SCRATCH_ROOT/last.out" 2>&1
}
mkcity() { local c="$SCRATCH_ROOT/$1"; mkdir -p "$c/.fake" "$c/tmp"; : > "$SCRATCH_ROOT/sup.log"; echo "$c"; }
lines()  { if [ -f "$1" ]; then wc -l < "$1" | tr -d ' '; else echo 0; fi; }
kicks()  { lines "$1/.fake/kickstart.log"; }
pages()  { lines "$1/.fake/notify.log"; }
tries()  { lines "$1/.fake/notify.attempts"; }
# pages_with <city> <fixed text>: how many sent pages contain the text (-F -e: a text that starts with "-" is not an option)
pages_with() { if [ -f "$1/.fake/notify.log" ]; then grep -c -F -e "$2" "$1/.fake/notify.log" || true; else echo 0; fi; }
lv_last()  { tail -1 "$1/.gc/logs/supervisor-liveness.jsonl" 2>/dev/null | jq -r '.action' 2>/dev/null; }
lv_field() { tail -1 "$1/.gc/logs/supervisor-liveness.jsonl" 2>/dev/null | jq -r ".$2" 2>/dev/null; }
st_field() { jq -r ".$2 // \"null\"" "$1/.gc/state/supervisor-liveness.json" 2>/dev/null; }
sample_field() { tail -1 "$1/.gc/logs/supervisor-restart-watchdog.jsonl" 2>/dev/null | jq -r ".$2" 2>/dev/null; }
# write_state <city> <down_since> <last_kick|null> <kicks> <last_notify|null>
write_state() {
  mkdir -p "$1/.gc/state"
  printf '{"down_since_epoch":%s,"last_kick_epoch":%s,"kicks":%s,"last_notify_epoch":%s}\n' "$2" "$3" "$4" "$5" > "$1/.gc/state/supervisor-liveness.json"
}
# a city whose supervisor is down since <epoch>: alive at <epoch - 1>, no pid from then on (no state written yet)
alive_then_down() { echo 4242 > "$1/.fake/pid"; run_at "$1" "$2"; rm -f "$1/.fake/pid"; }
T0=1797500000

echo "== E1: o limite exato da carência de 45 s =="
C=$(mkcity e1); alive_then_down "$C" "$T0"
run_at "$C" $(( T0 + 1 ))                 # 1ª vez que vê o job sem pid: grava o instante (down_since = T0+1)
run_at "$C" $(( T0 + 1 + 44 ))
[ "$(kicks "$C")" = "0" ] && [ "$(lv_last "$C")" = "down_wait" ] && ok "E1: 44 s sem pid -> down_wait, sem kickstart" || bad "E1: 44 s: kicks=$(kicks "$C") last=$(lv_last "$C")"
run_at "$C" $(( T0 + 1 + 45 ))
[ "$(kicks "$C")" = "1" ] && ok "E1: 45 s sem pid -> religa" || bad "E1: 45 s: kicks=$(kicks "$C") last=$(lv_last "$C")"

echo "== E2: hold que existe mas cuja idade não se lê -> não religa, avisa UMA vez (p5) =="
C=$(mkcity e2); B=$(date +%s); alive_then_down "$C" "$B"
mkdir -p "$C/.gc"; : > "$C/.gc/supervisor-hold"
run_at "$C" $(( B + 1 )) FAKE_STAT_FAIL='*supervisor-hold'       # 1ª vista
run_at "$C" $(( B + 61 )) FAKE_STAT_FAIL='*supervisor-hold'      # passou a carência; o hold não se lê
[ "$(kicks "$C")" = "0" ] && [ "$(lv_last "$C")" = "hold_unreadable" ] && ok "E2: hold ilegível -> hold_unreadable, sem kickstart" || bad "E2: kicks=$(kicks "$C") last=$(lv_last "$C")"
[ "$(pages_with "$C" '-p 5')" = "1" ] && [ "$(pages_with "$C" 'cannot be read')" = "1" ] && ok "E2: UM aviso p5 dizendo que a idade não se lê" || bad "E2: avisos: $(cat "$C/.fake/notify.log" 2>/dev/null)"
run_at "$C" $(( B + 121 )) FAKE_STAT_FAIL='*supervisor-hold'
[ "$(pages "$C")" = "1" ] && [ "$(kicks "$C")" = "0" ] && ok "E2: o minuto seguinte não repete o aviso (1 por 30 min) e segue sem religar" || bad "E2: pages=$(pages "$C") kicks=$(kicks "$C")"

echo "== E3: os quatro finais de um kickstart =="
# e3 <nome> [VAR=val ...]: queda, 1ª vista, e a rodada de +46 s que religa com o kickstart configurado
e3() { local n="$1"; shift; E3C=$(mkcity "e3-$n"); alive_then_down "$E3C" "$T0"; run_at "$E3C" $(( T0 + 1 )); run_at "$E3C" $(( T0 + 47 )) "$@"; }
e3 failed FAKE_KICKSTART_RC=1
[ "$(lv_last "$E3C")" = "relaunch_failed" ] && [ "$(lv_field "$E3C" kick_rc)" = "1" ] && [ "$(pages_with "$E3C" 'kickstart FAILED')" = "1" ] && ok "E3: rc 1 -> relaunch_failed + aviso 'kickstart FAILED'" || bad "E3 failed: last=$(lv_last "$E3C") rc=$(lv_field "$E3C" kick_rc) pages=$(cat "$E3C/.fake/notify.log" 2>/dev/null)"
e3 timeout FAKE_KICKSTART_RC=124
[ "$(lv_last "$E3C")" = "relaunch_unknown" ] && [ "$(pages_with "$E3C" 'never answered')" = "1" ] && [ "$(pages_with "$E3C" '-p 5')" = "1" ] && ok "E3: rc 124 sem pid novo -> relaunch_unknown (não 'falhou'), p5 'never answered'" || bad "E3 timeout: last=$(lv_last "$E3C") pages=$(cat "$E3C/.fake/notify.log" 2>/dev/null)"
[ "$(st_field "$E3C" kicks)" = "1" ] && ok "E3: a tentativa fica gravada (kicks=1): a próxima espera o cooldown" || bad "E3 timeout: kicks no estado=$(st_field "$E3C" kicks)"
run_at "$E3C" $(( T0 + 47 + 10 ))
[ "$(kicks "$E3C")" = "1" ] && ok "E3: 10 s depois não há outra tentativa (cooldown de 120 s)" || bad "E3 timeout: kicks=$(kicks "$E3C") 10 s depois"
e3 killed FAKE_KICKSTART_RC=137
[ "$(lv_last "$E3C")" = "relaunch_unknown" ] && ok "E3: rc 137 (morto por sinal) sem pid novo -> relaunch_unknown" || bad "E3 killed: last=$(lv_last "$E3C")"
e3 late FAKE_KICKSTART_RC=124 FAKE_KICKSTART_LANDS=1
[ "$(lv_last "$E3C")" = "relaunched" ] && [ "$(pages_with "$E3C" '-p 4')" = "1" ] && ok "E3: rc 124 mas o launchd agiu (pid novo) -> relaunched: o pid é a prova, vale mais que o rc" || bad "E3 late: last=$(lv_last "$E3C") pages=$(cat "$E3C/.fake/notify.log" 2>/dev/null)"
e3 nopid FAKE_KICKSTART_NO_NEWPID=1
[ "$(lv_last "$E3C")" = "relaunch_unconfirmed" ] && ok "E3: rc 0 mas sem pid em 1 s -> relaunch_unconfirmed" || bad "E3 nopid: last=$(lv_last "$E3C")"

echo "== E4: o supervisor volta depois de várias tentativas =="
# E4a: 4 tentativas, outro aviso há 60 s -> o aviso de 'voltou' fala mesmo assim (encerra a queda: nunca é segurado)
C=$(mkcity e4a); write_state "$C" $(( T0 - 600 )) $(( T0 - 300 )) 4 $(( T0 - 60 )); echo 7777 > "$C/.fake/pid"
run_at "$C" "$T0"
[ "$(pages_with "$C" 'supervisor is back')" = "1" ] && ok "E4a: 4 tentativas + aviso recente -> 'supervisor is back' sai mesmo assim" || bad "E4a: avisos: $(cat "$C/.fake/notify.log" 2>/dev/null) / ledger $(lv_last "$C")"
[ "$(lv_last "$C")" = "recovered" ] && [ ! -e "$C/.gc/state/supervisor-liveness.json" ] && ok "E4a: ledger 'recovered' e o registro da queda foi removido" || bad "E4a: last=$(lv_last "$C") state=$(ls "$C/.gc/state" 2>/dev/null | tr '\n' ' ')"
[ "$(pages_with "$C" 'at least')" = "1" ] && ok "E4a: o aviso diz 'at least N s' (a contagem começa na 1ª vista, não na saída)" || bad "E4a: o aviso não diz 'at least': $(cat "$C/.fake/notify.log" 2>/dev/null)"
# E4b: controles — 1 tentativa também avisa; registro ilegível não avisa e é removido
C=$(mkcity e4b); write_state "$C" $(( T0 - 600 )) $(( T0 - 300 )) 1 null; echo 7777 > "$C/.fake/pid"
run_at "$C" "$T0"
[ "$(pages_with "$C" 'supervisor is back')" = "1" ] && ok "E4b: 1 tentativa -> avisa que voltou" || bad "E4b: avisos: $(cat "$C/.fake/notify.log" 2>/dev/null)"
C=$(mkcity e4b2); mkdir -p "$C/.gc/state"; echo 'not json {' > "$C/.gc/state/supervisor-liveness.json"; echo 7777 > "$C/.fake/pid"
run_at "$C" "$T0"
[ "$(lv_last "$C")" = "recovered_state_unreadable" ] && [ "$(pages "$C")" = "0" ] && [ ! -e "$C/.gc/state/supervisor-liveness.json" ] && ok "E4b: registro ilegível + supervisor vivo -> removido, sem aviso (não dá para dizer quantas tentativas houve)" || bad "E4b2: last=$(lv_last "$C") pages=$(pages "$C")"
# E4c: o registro não pode ser removido (diretório de estado sem escrita) -> NÃO anuncia a cada minuto
if [ "$IS_ROOT" = "1" ]; then ok "E4c: rodando como root — um diretório sem escrita não barra o root; caso pulado"
else
  C=$(mkcity e4c); B=$(date +%s); write_state "$C" $(( B - 600 )) $(( B - 300 )) 1 null; echo 7777 > "$C/.fake/pid"
  chmod 555 "$C/.gc/state"
  run_at "$C" "$B"; run_at "$C" $(( B + 60 )); run_at "$C" $(( B + 120 ))
  chmod 755 "$C/.gc/state"
  [ "$(pages_with "$C" 'supervisor is back')" = "0" ] && ok "E4c: com o registro preso, 'supervisor is back' não é repetido a cada minuto" || bad "E4c: $(pages_with "$C" 'supervisor is back') avisos 'is back' em 3 rodadas"
  [ "$(pages_with "$C" 'cannot be removed')" = "1" ] && ok "E4c: um único aviso diz que o registro da queda não sai (1 por 30 min)" || bad "E4c: avisos 'cannot be removed': $(pages_with "$C" 'cannot be removed'); todos: $(cat "$C/.fake/notify.log" 2>/dev/null)"
fi

echo "== E5: 1ª vista com o diretório de estado sem escrita -> avisa (p5), não fica mudo =="
if [ "$IS_ROOT" = "1" ]; then ok "E5: rodando como root — caso pulado"
else
  C=$(mkcity e5); B=$(date +%s); mkdir -p "$C/.gc/state"; chmod 555 "$C/.gc/state"
  run_at "$C" "$B"; run_at "$C" $(( B + 60 ))
  chmod 755 "$C/.gc/state"
  [ "$(lv_last "$C")" = "state_unwritable" ] && [ "$(kicks "$C")" = "0" ] && ok "E5: state_unwritable no ledger e nenhum kickstart (sem carimbo, sem rate limit)" || bad "E5: last=$(lv_last "$C") kicks=$(kicks "$C")"
  [ "$(pages_with "$C" 'cannot be written')" = "1" ] && [ "$(pages_with "$C" '-p 5')" = "1" ] && ok "E5: UM aviso p5 'cannot be written' em duas rodadas seguidas" || bad "E5: avisos: $(cat "$C/.fake/notify.log" 2>/dev/null)"
fi

echo "== E6: carimbo no futuro (relógio voltou) é ilegível, nunca 'recente' =="
C=$(mkcity e6a); write_state "$C" $(( T0 - 1000 )) $(( T0 + 3600 )) 1 null
run_at "$C" "$T0"
[ "$(lv_last "$C")" = "down_state_unreadable" ] && [ "$(kicks "$C")" = "0" ] && ok "E6a: last_kick_epoch no futuro -> down_state_unreadable (não 'cooldown' até o relógio alcançar)" || bad "E6a: last=$(lv_last "$C") kicks=$(kicks "$C")"
ls "$C/.gc/state/" | grep -q 'supervisor-liveness.json.unreadable' && ok "E6a: o registro ruim fica guardado para quem for olhar" || bad "E6a: sem cópia .unreadable"
run_at "$C" $(( T0 + 60 ))
[ "$(kicks "$C")" = "1" ] && ok "E6a: re-carimbado, a rodada seguinte (60 s) religa" || bad "E6a: kicks=$(kicks "$C") depois da carência"
C=$(mkcity e6b); write_state "$C" $(( T0 - 1000 )) $(( T0 - 500 )) 4 $(( T0 + 3600 ))
run_at "$C" "$T0" FAKE_KICKSTART_NO_NEWPID=1
[ "$(lv_last "$C")" = "down_state_unreadable" ] && [ "$(kicks "$C")" = "0" ] && ok "E6b: last_notify_epoch no futuro -> down_state_unreadable (não segura os avisos até o relógio alcançar)" || bad "E6b: last=$(lv_last "$C") kicks=$(kicks "$C")"
C=$(mkcity e6c); write_state "$C" $(( T0 - 1000 )) $(( T0 - 500 )) 2 $(( T0 - 400 ))
run_at "$C" "$T0" FAKE_KICKSTART_NO_NEWPID=1
[ "$(kicks "$C")" = "1" ] && [ "$(st_field "$C" kicks)" = "3" ] && ok "E6c: controle — carimbos no passado seguem valendo (religa, kicks 2 -> 3)" || bad "E6c: kicks=$(kicks "$C") estado=$(st_field "$C" kicks) last=$(lv_last "$C")"

echo "== E7: aviso que NÃO saiu não conta como enviado =="
# E7a: alarme com chave (carimbo em arquivo): o notify falha -> sem carimbo -> a rodada seguinte tenta de novo
C=$(mkcity e7a); B=$(date +%s); alive_then_down "$C" "$B"
mkdir -p "$C/.gc"; : > "$C/.gc/supervisor-hold"
run_at "$C" $(( B + 1 )) FAKE_STAT_FAIL='*supervisor-hold'
run_at "$C" $(( B + 61 )) FAKE_STAT_FAIL='*supervisor-hold' FAKE_NOTIFY_FAIL=1
[ "$(tries "$C")" = "1" ] && [ "$(pages "$C")" = "0" ] && ok "E7a: o aviso foi tentado e falhou (1 tentativa, 0 enviados)" || bad "E7a: tries=$(tries "$C") pages=$(pages "$C")"
[ ! -e "$C/tmp/supervisor-liveness.hold-unreadable.stamp" ] && ok "E7a: o aviso que falhou não deixou carimbo" || bad "E7a: carimbo criado por um aviso que não saiu"
run_at "$C" $(( B + 121 )) FAKE_STAT_FAIL='*supervisor-hold'
[ "$(pages "$C")" = "1" ] && ok "E7a: a rodada seguinte tenta de novo e o aviso sai" || bad "E7a: pages=$(pages "$C") tries=$(tries "$C") (um aviso que falhou calou o seguinte)"
# E7b: aviso de religar (política padrão, 4+ tentativas): o notify falha -> last_notify_epoch NÃO muda no estado
C=$(mkcity e7b); write_state "$C" $(( T0 - 1000 )) $(( T0 - 500 )) 4 $(( T0 - 3600 ))
run_at "$C" "$T0" FAKE_KICKSTART_NO_NEWPID=1 FAKE_NOTIFY_FAIL=1
[ "$(tries "$C")" = "1" ] && [ "$(st_field "$C" kicks)" = "5" ] && ok "E7b: 5ª tentativa, o aviso foi tentado e falhou" || bad "E7b: tries=$(tries "$C") kicks=$(st_field "$C" kicks) last=$(lv_last "$C")"
[ "$(st_field "$C" last_notify_epoch)" = "$(( T0 - 3600 ))" ] && ok "E7b: last_notify_epoch segue o do último aviso que SAIU (o que falhou não o move)" || bad "E7b: last_notify_epoch=$(st_field "$C" last_notify_epoch), esperava $(( T0 - 3600 ))"
C=$(mkcity e7c); write_state "$C" $(( T0 - 1000 )) $(( T0 - 500 )) 4 $(( T0 - 3600 ))
run_at "$C" "$T0" FAKE_KICKSTART_NO_NEWPID=1
[ "$(st_field "$C" last_notify_epoch)" = "$T0" ] && [ "$(pages "$C")" = "1" ] && ok "E7c: controle — aviso que sai carimba last_notify_epoch = agora" || bad "E7c: last_notify_epoch=$(st_field "$C" last_notify_epoch) pages=$(pages "$C")"
# E7d: da 4ª tentativa em diante o aviso sai uma vez por 30 min (1800 s): 1 s antes do prazo segura, no prazo fala
C=$(mkcity e7d); write_state "$C" $(( T0 - 1000 )) $(( T0 - 500 )) 4 $(( T0 - 60 ))
run_at "$C" "$T0" FAKE_KICKSTART_NO_NEWPID=1
[ "$(tries "$C")" = "0" ] && [ "$(st_field "$C" kicks)" = "5" ] && [ "$(st_field "$C" last_notify_epoch)" = "$(( T0 - 60 ))" ] && ok "E7d: 5ª tentativa com outro aviso há 60 s -> aviso segurado (nem é tentado); a tentativa conta mesmo assim (kicks=5)" || bad "E7d: tries=$(tries "$C") kicks=$(st_field "$C" kicks) last_notify=$(st_field "$C" last_notify_epoch)"
C=$(mkcity e7e); write_state "$C" $(( T0 - 2000 )) $(( T0 - 500 )) 4 $(( T0 - 1799 ))
run_at "$C" "$T0" FAKE_KICKSTART_NO_NEWPID=1
[ "$(tries "$C")" = "0" ] && ok "E7d: outro aviso há 1799 s -> ainda segurado" || bad "E7d: tries=$(tries "$C") com o último aviso há 1799 s"
C=$(mkcity e7f); write_state "$C" $(( T0 - 2000 )) $(( T0 - 500 )) 4 $(( T0 - 1800 ))
run_at "$C" "$T0" FAKE_KICKSTART_NO_NEWPID=1
[ "$(pages "$C")" = "1" ] && ok "E7d: outro aviso há 1800 s -> fala" || bad "E7d: pages=$(pages "$C") com o último aviso há 1800 s"
C=$(mkcity e7g); write_state "$C" $(( T0 - 1000 )) $(( T0 - 500 )) 2 $(( T0 - 60 ))
run_at "$C" "$T0" FAKE_KICKSTART_NO_NEWPID=1
[ "$(pages "$C")" = "1" ] && ok "E7d: as 3 primeiras tentativas sempre falam (3ª tentativa, outro aviso há 60 s)" || bad "E7d: pages=$(pages "$C") na 3ª tentativa"

echo "== E8: a auditoria de KeepAlive não conclui 'not_conditional' de um print que não reconhece =="
C=$(mkcity e8a); echo 4242 > "$C/.fake/pid"
run_at "$C" "$T0" FAKE_LAUNCHCTL_NO_STATE=1
[ "$(sample_field "$C" keepalive_loaded)" = "unknown" ] && [ "$(pages "$C")" = "0" ] && ok "E8: print sem 'state =' e sem semáforo -> keepalive_loaded=unknown (e sem aviso)" || bad "E8a: keepalive_loaded=$(sample_field "$C" keepalive_loaded) pages=$(pages "$C")"
C=$(mkcity e8b); echo 4242 > "$C/.fake/pid"
run_at "$C" "$T0"
[ "$(sample_field "$C" keepalive_loaded)" = "not_conditional" ] && ok "E8: print com 'state =' e sem semáforo -> not_conditional" || bad "E8b: keepalive_loaded=$(sample_field "$C" keepalive_loaded)"
C=$(mkcity e8c); echo 4242 > "$C/.fake/pid"
run_at "$C" "$T0" FAKE_LAUNCHCTL_CONDITIONAL=1
[ "$(sample_field "$C" keepalive_loaded)" = "conditional" ] && ok "E8: print com o semáforo 'successful exit => 0' -> conditional" || bad "E8c: keepalive_loaded=$(sample_field "$C" keepalive_loaded)"
C=$(mkcity e8d); echo 4242 > "$C/.fake/pid"
run_at "$C" "$T0" FAKE_LAUNCHCTL_CONDITIONAL=1 FAKE_LAUNCHCTL_NO_STATE=1
[ "$(sample_field "$C" keepalive_loaded)" = "conditional" ] && ok "E8: o semáforo basta para 'conditional', mesmo sem 'state ='" || bad "E8d: keepalive_loaded=$(sample_field "$C" keepalive_loaded)"

echo "== E9: o lembrete de KeepAlive (p3, 1 por 24 h) não conta como enviado se o notify não saiu =="
# Job VIVO (pid) e CARREGADO com a política condicional: o único aviso que sai é o lembrete de KeepAlive (o aviso do plist
# nunca é o que esta bateria mede). nags = lembretes que SAÍRAM (notify.log só guarda as chamadas que deram certo);
# tries = toda chamada ao notify, deu certo ou não.
nags()     { pages_with "$1" 'Supervisor KeepAlive'; }
ka_stamp() { echo "$1/.gc/state/supervisor-keepalive-alarm.json"; }
# E9a: o notify falha -> o lembrete foi tentado, não deixou carimbo, e a amostra seguinte tenta de novo
C=$(mkcity e9a); echo 4242 > "$C/.fake/pid"
run_at "$C" "$T0" FAKE_LAUNCHCTL_CONDITIONAL=1 FAKE_NOTIFY_FAIL=1
[ "$(tries "$C")" = "1" ] && [ "$(nags "$C")" = "0" ] && ok "E9a: o lembrete foi tentado e o notify falhou (1 tentativa, 0 enviados)" || bad "E9a: tries=$(tries "$C") enviados=$(nags "$C")"
[ ! -e "$(ka_stamp "$C")" ] && ok "E9a: o lembrete que não saiu não deixou carimbo" || bad "E9a: carimbo criado por um lembrete que não saiu: $(cat "$(ka_stamp "$C")" 2>/dev/null)"
grep -q 'WARN: notify failed or timed out' "$SCRATCH_ROOT/last.out" && ok "E9a: o log diz que o aviso não saiu" || bad "E9a: sem WARN no log: $(cat "$SCRATCH_ROOT/last.out")"
run_at "$C" $(( T0 + 60 )) FAKE_LAUNCHCTL_CONDITIONAL=1
[ "$(tries "$C")" = "2" ] && [ "$(nags "$C")" = "1" ] && ok "E9a: a amostra seguinte, com o notify de volta, manda o lembrete" || bad "E9a: tries=$(tries "$C") enviados=$(nags "$C") (um lembrete que falhou calou o seguinte)"
run_at "$C" $(( T0 + 120 )) FAKE_LAUNCHCTL_CONDITIONAL=1
[ "$(tries "$C")" = "2" ] && ok "E9a: depois de enviado o carimbo vale: não repete (1 por 24 h)" || bad "E9a: tries=$(tries "$C"): repetiu um lembrete que já tinha saído"
run_at "$C" $(( T0 + 60 + 86400 )) FAKE_LAUNCHCTL_CONDITIONAL=1
[ "$(nags "$C")" = "2" ] && ok "E9a: 24 h depois do que saiu, fala de novo (o job segue condicional)" || bad "E9a: enviados=$(nags "$C") 24 h depois do lembrete"
# E9b: sem `notify` no PATH -> nada sai, o log diz, nenhum carimbo, e a amostra seguinte (com notify) manda.
#      PATH restrito: os falsos, jq, timeout e só os diretórios do sistema. Se o sistema tiver um `notify` de verdade
#      nesses diretórios o caso é pulado: este teste nunca pode mandar um aviso real.
NB="$SCRATCH_ROOT/nonotify-bin"; mkdir -p "$NB"
for t in launchctl lsof tmux stat; do ln -sf "$FAKE_BIN/$t" "$NB/$t"; done
for t in jq timeout; do p="$(command -v "$t" 2>/dev/null)"; if [ -n "$p" ]; then ln -sf "$p" "$NB/$t"; fi; done
NN_PATH="$NB:/usr/bin:/bin:/usr/sbin:/sbin"
if [ -n "$(env PATH="$NN_PATH" /bin/bash -c 'command -v notify' 2>/dev/null)" ]; then
  ok "E9b: há um notify de verdade no PATH do sistema deste host — caso pulado (o teste nunca manda aviso real)"
elif [ ! -x "$NB/jq" ] || [ ! -x "$NB/timeout" ]; then
  ok "E9b: sem jq ou timeout para montar o PATH restrito — caso pulado"
else
  C=$(mkcity e9b); echo 4242 > "$C/.fake/pid"
  run_at "$C" "$T0" FAKE_LAUNCHCTL_CONDITIONAL=1 PATH="$NN_PATH"
  [ "$(tries "$C")" = "0" ] && [ "$(nags "$C")" = "0" ] && ok "E9b: sem notify no PATH nada saiu" || bad "E9b: tries=$(tries "$C") enviados=$(nags "$C")"
  grep -q 'WARN: notify is not on PATH' "$SCRATCH_ROOT/last.out" && ok "E9b: o log diz que o notify não está no PATH (antes: silêncio)" || bad "E9b: sem WARN de notify ausente: $(cat "$SCRATCH_ROOT/last.out")"
  [ ! -e "$(ka_stamp "$C")" ] && ok "E9b: o lembrete que não saiu não deixou carimbo" || bad "E9b: carimbo criado sem notify no PATH: $(cat "$(ka_stamp "$C")" 2>/dev/null)"
  run_at "$C" $(( T0 + 60 )) FAKE_LAUNCHCTL_CONDITIONAL=1
  [ "$(nags "$C")" = "1" ] && ok "E9b: a amostra seguinte, com o notify de volta, manda o lembrete" || bad "E9b: enviados=$(nags "$C") (sem notify o lembrete foi dado como enviado)"
fi

echo "== E10: a definição de 'o aviso saiu' é uma só, e é a única que chama o notify =="
# O defeito dos dois primeiros rounds do gate foi o mesmo escrito em lugares diferentes: cada ponto que chamava o
# notify decidia sozinho o que contava como "saiu" (carimbo antes do rc, ausência calada). Este detector estático
# faz a próxima cópia reprovar aqui. Só linhas de código contam (comentário descreve o notify à vontade).
CODE="$SCRATCH_ROOT/code-only.sh"; grep -vE '^[[:space:]]*#' "$SRC" > "$CODE"
N_CALLS=$(grep -cE '(^|[[:space:];&|(])notify[[:space:]]+-' "$CODE")
N_IN_DELIVER=$(awk '/^_srw_deliver\(\)[[:space:]]*\{/ { f = 1 } f && /(^|[[:space:];&|(])notify[[:space:]]+-/ { n++ } f && /^}/ { f = 0 } END { print n + 0 }' "$CODE")
[ "$N_CALLS" = "1" ] && [ "$N_IN_DELIVER" = "1" ] && ok "E10: exatamente uma chamada ao notify no código, dentro de _srw_deliver" || bad "E10: $N_CALLS chamada(s) ao notify no código, $N_IN_DELIVER dentro de _srw_deliver (esperado 1 e 1)"

echo
echo "supervisor-liveness-edges selftest: PASS=$PASS FAIL=$FAIL"
[ "$FAIL" -eq 0 ] || exit 1
