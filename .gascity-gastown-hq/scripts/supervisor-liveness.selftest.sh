#!/usr/bin/env bash
# supervisor-liveness.selftest.sh — ga-o7l5t36 (P0), o teste que REPRODUZ o bug.
#
# 17/12: o supervisor recebeu SIGTERM às 03:53:25 (saída 0) e ficou 4h40 morto.
# O launchd não o religou (KeepAlive condicional: SuccessfulExit=false), e o
# supervisor-restart-watchdog rodou a cada 15 min vendo `pid=null`,
# `last exit code = 0`, e NÃO agiu — o texto dele é "contador de mortes", só
# `kickstart -k` por excesso de fds, e `no_pid` caía em "não consegui ler os fds,
# nenhuma ação".
#
# Critério da bead: matar o supervisor com TERM → religado sozinho em ≤ 3 min,
# com notificação. Este arquivo prova isso contra um launchctl FALSO (nenhum
# supervisor real é tocado), com o relógio do watchdog posto à mão
# (SRW_NOW_EPOCH) para andar minuto a minuto sem dormir.
#
# Estados que o watchdog precisa separar (nunca colapsar):
#   vivo (pid)  ·  morto (job carregado, sem pid)  ·  não sei (print vazio/ilegível)
# Só "morto" religa; "não sei" não faz nada.
#
# Uso: bash supervisor-liveness.selftest.sh
set -uo pipefail
PASS=0; FAIL=0
ok()  { echo "  ok  $*"; PASS=$((PASS+1)); }
bad() { echo "  BAD $*"; FAIL=$((FAIL+1)); }

SRC="$(cd "$(dirname "$0")" && pwd)/supervisor-restart-watchdog.sh"
[ -f "$SRC" ] || { echo "FATAL: supervisor-restart-watchdog.sh not found next to this selftest"; exit 1; }

SCRATCH_ROOT="$(mktemp -d)"
trap 'rm -rf "$SCRATCH_ROOT"' EXIT
FAKE_BIN="$SCRATCH_ROOT/fakebin"; mkdir -p "$FAKE_BIN" "$SCRATCH_ROOT/tmp"

# launchctl falso: $FAKE_DIR/pid existe = job com pid; ausente = job carregado sem pid.
cat > "$FAKE_BIN/launchctl" <<'FAKE'
#!/usr/bin/env bash
D="${FAKE_DIR:-/nonexistent-fake-dir}"
if [ "${1:-}" = "print" ]; then
  [ "${FAKE_LAUNCHCTL_EMPTY:-0}" = "1" ] && exit 1
  printf '\truns = %s\n' "${FAKE_LAUNCHCTL_RUNS:-2}"
  [ -s "$D/pid" ] && printf '\tpid = %s\n' "$(cat "$D/pid")"
  printf '\tlast exit code = %s\n' "${FAKE_LAUNCHCTL_EXIT:-0}"
  exit 0
fi
if [ "${1:-}" = "kickstart" ]; then
  printf '%s\n' "$*" >> "$D/kickstart.log"
  [ "${FAKE_KICKSTART_FAIL:-0}" = "1" ] && exit 1
  # o job volta com pid novo, a não ser que o cenário diga que não volta
  [ "${FAKE_KICKSTART_NO_NEWPID:-0}" = "1" ] || echo 9001 > "$D/pid"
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
cat > "$FAKE_BIN/notify" <<'FAKE'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "${FAKE_DIR:-/nonexistent-fake-dir}/notify.log"
FAKE
chmod +x "$FAKE_BIN/launchctl" "$FAKE_BIN/lsof" "$FAKE_BIN/tmux" "$FAKE_BIN/notify"

# run_at <city> <epoch> [env...] — uma rodada do watchdog com o relógio em <epoch>.
run_at() {
  local city="$1" now="$2"; shift 2
  mkdir -p "$city/.fake"
  env PATH="$FAKE_BIN:$PATH" GC_CITY_PATH="$city" GC_SUPERVISOR_LOG="$SCRATCH_ROOT/sup.log" FAKE_DIR="$city/.fake" \
      TMPDIR="$SCRATCH_ROOT/tmp" SRW_NOW_EPOCH="$now" SRW_RESTART_WAIT=2 SRW_RESTART_POLL=0.2 \
      SRW_SUPERVISOR_PLIST="$SCRATCH_ROOT/absent.plist" "$@" /bin/bash "$SRC" >"$SCRATCH_ROOT/last.out" 2>&1
}
kicks()  { local f="$1/.fake/kickstart.log"; [ -f "$f" ] && wc -l < "$f" | tr -d ' ' || echo 0; }
kickk()  { local f="$1/.fake/kickstart.log"; if [ -f "$f" ]; then grep -c -- ' -k ' "$f" || true; else echo 0; fi; }
notes()  { local f="$1/.fake/notify.log";    [ -f "$f" ] && wc -l < "$f" | tr -d ' ' || echo 0; }
mkcity() { local c="$SCRATCH_ROOT/$1"; mkdir -p "$c/.fake"; : > "$SCRATCH_ROOT/sup.log"; echo "$c"; }
T0=1797500000

echo "== L1: a morte por SIGTERM (saída 0, sem pid) é religada em <= 3 min, rodando de 60 em 60 s =="
C=$(mkcity l1); echo 4242 > "$C/.fake/pid"
run_at "$C" "$T0"                    # vivo: linha de base
[ "$(kicks "$C")" = "0" ] && ok "L1: supervisor vivo -> nenhum kickstart" || bad "L1: kickstart com o supervisor vivo"
rm -f "$C/.fake/pid"                 # TERM: o job segue carregado, sem pid, 'last exit code = 0'
KICK_AT=""
for k in 1 2 3 4 5 6; do
  run_at "$C" $(( T0 + 30 + 60 * k ))   # a morte ocorreu em T0+30; a 1ª rodada que a vê é T0+90
  if [ "$(kicks "$C")" -ge 1 ] && [ -z "$KICK_AT" ]; then KICK_AT=$(( 60 * k )); fi   # a rodada k acontece 60*k s depois da morte
done
[ -n "$KICK_AT" ] && [ "$KICK_AT" -le 180 ] \
  && ok "L1: religou ${KICK_AT} s depois da morte (<= 180 s)" \
  || bad "L1: não religou dentro de 3 min (kicks=$(kicks "$C"), kick_at=${KICK_AT:-nunca})"
[ "$(kicks "$C")" = "1" ] && ok "L1: UM kickstart só (as rodadas seguintes veem o pid novo)" || bad "L1: kicks=$(kicks "$C"), esperava 1"
[ "$(kicks "$C")" -ge 1 ] && [ "$(kickk "$C")" = "0" ] && ok "L1: kickstart SEM -k (não há processo para matar; -k mataria um que o launchd acabou de subir)" || bad "L1: usou -k num job morto"
grep -q 'gui/[0-9]*/com.gascity.supervisor' "$C/.fake/kickstart.log" 2>/dev/null && ok "L1: alvo é o rótulo com.gascity.supervisor" || bad "L1: kickstart no alvo errado: $(cat "$C/.fake/kickstart.log" 2>/dev/null)"
[ "$(notes "$C")" -ge 1 ] && grep -q -- '-p 4' "$C/.fake/notify.log" && ok "L1: notificou (prioridade 4)" || bad "L1: sem notificação do religamento"

echo "== L2: dentro da carência não religa (o launchd pode estar subindo o job agora) =="
C=$(mkcity l2); echo 4242 > "$C/.fake/pid"; run_at "$C" "$T0"; rm -f "$C/.fake/pid"
run_at "$C" $(( T0 + 10 ))
run_at "$C" $(( T0 + 20 ))
[ "$(kicks "$C")" = "0" ] && ok "L2: 10 s e 20 s sem pid -> sem kickstart (dentro da carência)" || bad "L2: religou cedo demais (kicks=$(kicks "$C"))"
[ -s "$C/.gc/state/supervisor-liveness.json" ] && ok "L2: o instante em que o job foi visto morto fica gravado" || bad "L2: nada gravado em .gc/state/supervisor-liveness.json"

echo "== L3: religar que não pegou -> espera o cooldown, não faz kickstart em laço =="
C=$(mkcity l3); echo 4242 > "$C/.fake/pid"; run_at "$C" "$T0"; rm -f "$C/.fake/pid"
for k in 1 2 3; do run_at "$C" $(( T0 + 60 * k )) FAKE_KICKSTART_NO_NEWPID=1; done
N1=$(kicks "$C")
run_at "$C" $(( T0 + 60 * 3 + 5 )) FAKE_KICKSTART_NO_NEWPID=1
[ "$N1" -ge 1 ] && [ "$(kicks "$C")" = "$N1" ] && ok "L3: 5 s depois de uma tentativa não há outra (cooldown)" || bad "L3: kicks=$N1 -> $(kicks "$C")"
run_at "$C" $(( T0 + 60 * 3 + 400 )) FAKE_KICKSTART_NO_NEWPID=1
[ "$(kicks "$C")" -gt "$N1" ] && ok "L3: passado o cooldown, tenta de novo (um supervisor morto não fica sem tentativa)" || bad "L3: não tentou de novo depois do cooldown"
grep -q -- '-p 5' "$C/.fake/notify.log" 2>/dev/null && ok "L3: religar que não pegou notifica em prioridade 5" || bad "L3: sem alarme p5 quando o religar não pegou"

echo "== L4: kickstart que FALHA (rc != 0) é registrado como falha, não como religado =="
C=$(mkcity l4); echo 4242 > "$C/.fake/pid"; run_at "$C" "$T0"; rm -f "$C/.fake/pid"
run_at "$C" $(( T0 + 60 )) FAKE_KICKSTART_FAIL=1
run_at "$C" $(( T0 + 130 )) FAKE_KICKSTART_FAIL=1
LAST=$(tail -1 "$C/.gc/logs/supervisor-liveness.jsonl" 2>/dev/null)
[ "$(echo "$LAST" | jq -r '.action' 2>/dev/null)" = "relaunch_failed" ] && ok "L4: ledger diz relaunch_failed" || bad "L4: ledger: ${LAST:-vazio}"

echo "== L5: pausa deliberada (.gc/supervisor-hold) -> não religa; hold vencido -> religa =="
C=$(mkcity l5); echo 4242 > "$C/.fake/pid"; run_at "$C" "$T0"; rm -f "$C/.fake/pid"
mkdir -p "$C/.gc"; : > "$C/.gc/supervisor-hold"
python3 -I -c 'import os,sys; os.utime(sys.argv[1], (int(sys.argv[2]), int(sys.argv[2])))' "$C/.gc/supervisor-hold" $(( T0 + 50 ))
run_at "$C" $(( T0 + 60 )); run_at "$C" $(( T0 + 200 ))
[ "$(kicks "$C")" = "0" ] && ok "L5: com hold fresco, 200 s morto, sem kickstart" || bad "L5: religou com hold ativo"
run_at "$C" $(( T0 + 50 + 3 * 3600 ))
[ "$(kicks "$C")" -ge 1 ] && ok "L5: hold com mais de 2 h vence e o watchdog religa" || bad "L5: hold vencido não religou"

echo "== L6: launchctl print vazio/ilegível = 'não sei' -> nunca religa =="
C=$(mkcity l6)
for k in 0 1 2 3 4; do run_at "$C" $(( T0 + 60 * k )) FAKE_LAUNCHCTL_EMPTY=1; done
[ "$(kicks "$C")" = "0" ] && ok "L6: job não listado/print vazio -> sem kickstart" || bad "L6: religou sem saber o estado"

echo "== L7: supervisor volta sozinho (KeepAlive funcionou) -> limpa o estado, sem kickstart =="
C=$(mkcity l7); echo 4242 > "$C/.fake/pid"; run_at "$C" "$T0"; rm -f "$C/.fake/pid"
run_at "$C" $(( T0 + 20 )); echo 5555 > "$C/.fake/pid"; run_at "$C" $(( T0 + 80 ))
[ "$(kicks "$C")" = "0" ] && ok "L7: voltou antes da carência -> nenhum kickstart" || bad "L7: kickstart sobrando"
rm -f "$C/.fake/pid"; run_at "$C" $(( T0 + 140 ))      # nova queda: a contagem recomeça do zero
[ "$(kicks "$C")" = "0" ] && ok "L7: nova queda recomeça a carência (o estado velho não herda idade)" || bad "L7: usou a idade da queda anterior"

echo
echo "supervisor-liveness selftest: PASS=$PASS FAIL=$FAIL"
[ "$FAIL" -eq 0 ] || exit 1
