#!/usr/bin/env bash
# supervisor-liveness-rare.selftest.sh — ga-6i3poju, o teste que REPRODUZ os dois achados RARO que o gate deixou ao
# aprovar ga-o7l5t36 (scripts/supervisor-restart-watchdog.sh). O gatilho dos dois não acontece em operação normal
# hoje; este teste o provoca de propósito, contra um launchctl/lsof/notify FALSOS (nenhum supervisor real é tocado) e
# com o relógio do vigia posto à mão (SRW_NOW_EPOCH), para andar tick a tick sem dormir.
#
# ## Contents
#   S  o gate de amostra nunca avança quando o arquivo de estado não grava · H  hold com mtime à frente do relógio
#
# S — `sample_epoch` só era gravado no último bloco da rodada. Se essa gravação falha (disco cheio, .gc/state sem
#     escrita), o gate fica aberto e CADA tick de 60 s faz a amostra cara (lsof + linha no ledger) em vez de uma a cada
#     14 min. A gravação ainda movia o arquivo temporário por cima do estado MESMO com o jq falhando: um jq que bate em
#     "disco cheio" deixa um arquivo vazio, e o estado bom (runs, log_offset, sample_epoch) era destruído.
#       S0  controle, diretório saudável: 1 amostra em 5 ticks, a seguinte em +840 s
#       S1  .gc/state sem escrita (chmod 555): no máximo 1 amostra em 5 ticks, e o vigia AVISA (falha não é silêncio);
#           quando o diretório volta a gravar, a rodada seguinte toma a amostra (pular não é "para sempre")
#       S2  disco cheio (limite de tamanho de arquivo 0: criar arquivo vazio funciona, TODA escrita de dados falha):
#           no máximo 1 amostra em 5 ticks, o estado fica byte a byte como estava, e há aviso
#       S3  só a gravação FINAL falha (o jq dela sai com 2): no máximo 1 amostra em 5 ticks e o estado não é esvaziado
# H — `_srw_hold_state` lia um hold com mtime À FRENTE do relógio (o relógio voltou depois do touch, ou `touch -d` no
#     futuro) como "ativo": sem religar, sem avisar, e sem vencer depois das 2 h até o relógio alcançar. Todo outro
#     carimbo no futuro desse arquivo é "ilegível" + aviso p5.
#       H1  hold dois dias à frente do relógio: não religa, evento hold_unreadable, e um aviso que cita o arquivo
#       H2  controle: hold com mtime IGUAL ao relógio (idade 0) segue ativo (evento hold, sem aviso)
#
# Cada caso que falha de propósito diz o porquê na própria mensagem. Os de simular falha conferem que a falha foi
# mesmo injetada (um teste que não consegue provocar o defeito diria "ok" sem provar nada).
#
# Uso: bash supervisor-liveness-rare.selftest.sh
set -uo pipefail
PASS=0; FAIL=0
ok()  { echo "  ok  $*"; PASS=$((PASS+1)); }
bad() { echo "  BAD $*"; FAIL=$((FAIL+1)); }

SRC="$(cd "$(dirname "$0")" && pwd)/supervisor-restart-watchdog.sh"
[ -f "$SRC" ] || { echo "FATAL: supervisor-restart-watchdog.sh not found next to this selftest"; exit 1; }
REAL_JQ="$(command -v jq)" || { echo "FATAL: jq not found"; exit 1; }
command -v python3 >/dev/null 2>&1 || { echo "FATAL: python3 not found"; exit 1; }
IS_ROOT=0; [ "$(id -u)" = "0" ] && IS_ROOT=1

SCRATCH_ROOT="$(mktemp -d)"
# um caso que falha entre o chmod 555 e o chmod 755 não pode deixar um diretório que o rm não remove
trap 'chmod -R u+rwx "$SCRATCH_ROOT" 2>/dev/null; rm -rf "$SCRATCH_ROOT"' EXIT
FAKE_BIN="$SCRATCH_ROOT/fakebin"; mkdir -p "$FAKE_BIN"

# Os falsos levantam o limite de tamanho de arquivo antes de gravar o próprio log: o limite do S2 vale para o vigia e
# para o que ele roda (jq, mktemp), não para a contabilidade do teste.
cat > "$FAKE_BIN/launchctl" <<'FAKE'
#!/usr/bin/env bash
ulimit -S -f unlimited 2>/dev/null
D="${FAKE_DIR:-/nonexistent-fake-dir}"
if [ "${1:-}" = "print" ]; then
  if [ -s "$D/pid" ]; then printf '\tstate = running\n'; else printf '\tstate = not running\n'; fi
  printf '\truns = %s\n' "${FAKE_LAUNCHCTL_RUNS:-2}"
  [ -s "$D/pid" ] && printf '\tpid = %s\n' "$(cat "$D/pid")"
  printf '\tlast exit code = %s\n' "${FAKE_LAUNCHCTL_EXIT:-0}"
  exit 0
fi
if [ "${1:-}" = "kickstart" ]; then
  printf '%s\n' "$*" >> "$D/kickstart.log"
  echo 9001 > "$D/pid"
  exit 0
fi
exit 1
FAKE
# cada chamada ao lsof é uma "caminhada" nos fds: é o custo que o gate existe para limitar
cat > "$FAKE_BIN/lsof" <<'FAKE'
#!/usr/bin/env bash
ulimit -S -f unlimited 2>/dev/null
printf '%s\n' "$*" >> "${FAKE_DIR:-/nonexistent-fake-dir}/lsof.log"
printf 'COMMAND PID USER FD TYPE DEVICE SIZE/OFF NODE NAME\n'
for i in 1 2 3; do printf 'gc 4242 athos %dr REG 1,4 0 1 /x/%d\n' "$i" "$i"; done
FAKE
cat > "$FAKE_BIN/tmux" <<'FAKE'
#!/usr/bin/env bash
printf 'x\nx\nx\n'
FAKE
cat > "$FAKE_BIN/notify" <<'FAKE'
#!/usr/bin/env bash
ulimit -S -f unlimited 2>/dev/null
printf '%s\n' "$*" >> "${FAKE_DIR:-/nonexistent-fake-dir}/notify.log"
FAKE
# jq: igual ao de verdade, menos com FAKE_JQ_FAIL_PERSIST=1 — aí a chamada que grava o registro FINAL do estado (a única
# que passa --argjson log_offset) sai 2 sem escrever nada, como um jq cuja saída bateu em ENOSPC. Cada falha injetada
# fica em jq-failed.log, para o teste provar que o defeito foi mesmo provocado.
cat > "$FAKE_BIN/jq" <<'FAKE'
#!/usr/bin/env bash
if [ "${FAKE_JQ_FAIL_PERSIST:-0}" = "1" ]; then
  for a in "$@"; do
    if [ "$a" = "log_offset" ]; then echo "injected" >> "${FAKE_DIR:-/nonexistent-fake-dir}/jq-failed.log"; exit 2; fi
  done
fi
exec "$REAL_JQ" "$@"
FAKE
chmod +x "$FAKE_BIN/launchctl" "$FAKE_BIN/lsof" "$FAKE_BIN/tmux" "$FAKE_BIN/notify" "$FAKE_BIN/jq"

# run_at <city> <epoch> [VAR=val ...] — uma rodada do vigia com o relógio em <epoch> e o gate de produção (840 s).
# TEST_FSIZE=0 baixa o limite de tamanho de arquivo do vigia e do que ele roda: criar um arquivo VAZIO ainda funciona e
# toda escrita de dados falha, que é um disco cheio. O SIGXFSZ é ignorado para a escrita voltar com erro em vez de matar.
# A saída vai por um pipe (um limite de arquivo não vale para pipe), então o log do vigia chega inteiro em last.out.
run_at() {
  local city="$1" now="$2"; shift 2
  mkdir -p "$city/.fake" "$city/tmp"
  env PATH="$FAKE_BIN:$PATH" REAL_JQ="$REAL_JQ" GC_CITY_PATH="$city" GC_SUPERVISOR_LOG="$SCRATCH_ROOT/sup.log" FAKE_DIR="$city/.fake" \
      TMPDIR="$city/tmp" SRW_NOW_EPOCH="$now" SRW_RESTART_WAIT=1 SRW_RESTART_POLL=0.2 SRW_SAMPLE_EVERY=840 \
      SRW_SUPERVISOR_PLIST="$SCRATCH_ROOT/absent.plist" "$@" \
      /bin/bash -c 'trap "" XFSZ; ulimit -S -f "${TEST_FSIZE:-unlimited}"; exec /bin/bash "$0"' "$SRC" 2>&1 | cat > "$SCRATCH_ROOT/last.out"
}
mkcity() { local c="$SCRATCH_ROOT/$1"; mkdir -p "$c/.fake" "$c/tmp"; : > "$SCRATCH_ROOT/sup.log"; echo "$c"; }
# vazio → o arquivo ainda não existe: 0 linhas; falhou/ilegível → idem (um contador que não lê vale 0, e o caso que o espera maior reprova)
lines()  { if [ -f "$1" ]; then wc -l < "$1" | tr -d ' '; else echo 0; fi; }
walks()  { lines "$1/.fake/lsof.log"; }
kicks()  { lines "$1/.fake/kickstart.log"; }
pages()  { lines "$1/.fake/notify.log"; }
# pages_with <city> <texto fixo>: quantos avisos enviados contêm o texto
pages_with() { if [ -f "$1/.fake/notify.log" ]; then grep -c -F -e "$2" "$1/.fake/notify.log" || true; else echo 0; fi; }
# vazio → o ledger de liveness ainda não existe: nada, e o caso que espera um evento reprova
lv_last()  { tail -1 "$1/.gc/logs/supervisor-liveness.jsonl" 2>/dev/null | jq -r '.action' 2>/dev/null; }
state_file() { echo "$1/.gc/state/supervisor-restart-watchdog.json"; }
set_mtime() { python3 -I -c 'import os,sys; os.utime(sys.argv[1], (int(sys.argv[2]), int(sys.argv[2])))' "$1" "$2"; }
T0=1797500000

echo "== S0: controle — diretório de estado saudável: 1 amostra por SRW_SAMPLE_EVERY, não 1 por tick =="
C=$(mkcity s0); echo 4242 > "$C/.fake/pid"
for k in 0 1 2 3 4; do run_at "$C" $(( T0 + 60 * k )); done
[ "$(walks "$C")" = "1" ] && ok "S0: 5 ticks de 60 s -> 1 caminhada nos fds" || bad "S0: $(walks "$C") caminhadas em 5 ticks (esperava 1; o harness não está medindo o que diz?)"
run_at "$C" $(( T0 + 840 ))
[ "$(walks "$C")" = "2" ] && ok "S0: o tick de +840 s toma a amostra seguinte" || bad "S0: $(walks "$C") caminhadas em +840 s (esperava 2)"

echo "== S1: .gc/state sem escrita — o gate não pode ficar aberto, e a falha não pode ser silêncio =="
C=$(mkcity s1); echo 4242 > "$C/.fake/pid"
run_at "$C" "$T0"                                   # a 1ª amostra, com o diretório saudável: cria o estado
chmod 555 "$C/.gc/state"
if touch "$C/.gc/state/.probe" 2>/dev/null; then
  # root (ou uma ACL) ignora o modo: a falha não pode ser injetada, e dizer isso é melhor que passar sem provar nada
  rm -f "$C/.gc/state/.probe"
  echo "  skip S1: não dá para deixar o diretório sem escrita aqui (uid $(id -u))"
else
  W0=$(walks "$C")
  for k in 0 1 2 3 4; do run_at "$C" $(( T0 + 840 + 60 * k )); done
  W=$(( $(walks "$C") - W0 ))
  [ "$W" -le 1 ] && ok "S1: 5 ticks com o estado sem escrita -> $W caminhada(s) (no máximo 1)" || bad "S1: $W caminhadas em 5 ticks com o estado sem escrita (esperava no máximo 1): o gate não avança sem gravar"
  N=$(pages_with "$C" "$(state_file "$C")")
  [ "$N" -ge 1 ] && ok "S1: o vigia avisou que o estado não grava ($N aviso(s) citando o arquivo)" || bad "S1: nenhum aviso citou $(state_file "$C"): o estado sem escrita ficou silencioso"
  chmod 755 "$C/.gc/state"
  W1=$(walks "$C")
  run_at "$C" $(( T0 + 840 + 300 ))
  E=$(jq -r '.sample_epoch // "null"' "$(state_file "$C")" 2>/dev/null)
  [ "$(( $(walks "$C") - W1 ))" = "1" ] && [ "$E" = "$(( T0 + 840 + 300 ))" ] && ok "S1: o diretório voltou a gravar -> a rodada seguinte toma a amostra e o gate avança" || bad "S1: depois de voltar a gravar: caminhadas +$(( $(walks "$C") - W1 )), sample_epoch=$E (esperava +1 e $(( T0 + 840 + 300 )))"
fi

echo "== S2: disco cheio (criar arquivo vazio funciona, escrever dado não) =="
C=$(mkcity s2); echo 4242 > "$C/.fake/pid"
run_at "$C" "$T0"                                   # a 1ª amostra, com disco
cp "$(state_file "$C")" "$SCRATCH_ROOT/s2.before"
# a falha tem mesmo de existir aqui: uma plataforma que não aplica o limite faria o caso passar sem provar nada
( trap '' XFSZ; ulimit -S -f 0; printf 'x' > "$SCRATCH_ROOT/fsize.probe" ) 2>/dev/null
if [ -s "$SCRATCH_ROOT/fsize.probe" ]; then
  echo "  skip S2: o limite de tamanho de arquivo não é aplicado aqui, não dá para simular disco cheio"
else
  W0=$(walks "$C")
  for k in 0 1 2 3 4; do run_at "$C" $(( T0 + 840 + 60 * k )) TEST_FSIZE=0 SRW_LOCK_ENABLED=0; done
  W=$(( $(walks "$C") - W0 ))
  [ "$W" -le 1 ] && ok "S2: 5 ticks com o disco cheio -> $W caminhada(s) (no máximo 1)" || bad "S2: $W caminhadas em 5 ticks com o disco cheio (esperava no máximo 1)"
  cmp -s "$SCRATCH_ROOT/s2.before" "$(state_file "$C")" && ok "S2: o estado ficou byte a byte como estava (gravação que falha não pode esvaziá-lo)" || bad "S2: o estado foi alterado por uma gravação que falhou (agora tem $(wc -c < "$(state_file "$C")" | tr -d ' ') bytes, tinha $(wc -c < "$SCRATCH_ROOT/s2.before" | tr -d ' '))"
  N=$(pages_with "$C" "$(state_file "$C")")
  [ "$N" -ge 1 ] && ok "S2: o vigia avisou que o estado não grava ($N aviso(s) citando o arquivo)" || bad "S2: nenhum aviso citou $(state_file "$C"): o disco cheio ficou silencioso"
fi

echo "== S3: só a gravação FINAL do estado falha — o gate não pode reabrir e o estado não pode ser esvaziado =="
C=$(mkcity s3); echo 4242 > "$C/.fake/pid"
run_at "$C" "$T0"
W0=$(walks "$C")
for k in 0 1 2 3 4; do run_at "$C" $(( T0 + 840 + 60 * k )) FAKE_JQ_FAIL_PERSIST=1; done
if [ ! -s "$C/.fake/jq-failed.log" ]; then
  bad "S3: a falha nunca foi injetada (a chamada do jq que grava o estado final deixou de passar log_offset?): o caso não prova nada"
else
  W=$(( $(walks "$C") - W0 ))
  [ "$W" -le 1 ] && ok "S3: 5 ticks com a gravação final falhando -> $W caminhada(s) (no máximo 1)" || bad "S3: $W caminhadas em 5 ticks com a gravação final falhando (esperava no máximo 1): o gate reabre quando o fim da rodada falha"
  R=$(jq -r '.runs // "null"' "$(state_file "$C")" 2>/dev/null)
  [ "$R" != "null" ] && [ -n "$R" ] && ok "S3: o estado ainda tem o contador runs=$R (gravação que falhou não o esvazia)" || bad "S3: o estado perdeu o runs (lido: '${R:-vazio}'): a gravação que falhou esvaziou o arquivo"
  N=$(pages_with "$C" "$(state_file "$C")")
  [ "$N" -ge 1 ] && ok "S3: o vigia avisou que a gravação do estado falhou ($N aviso(s) citando o arquivo)" || bad "S3: nenhum aviso citou $(state_file "$C"): a gravação final que falha ficou silenciosa"
fi

# H — o supervisor morreu, a carência de 45 s passou e há um hold: o que o vigia lê do hold?
# hold_down <city>: vivo em T0, sem pid desde então, hold criado (o mtime é posto por cada caso)
hold_down() { echo 4242 > "$1/.fake/pid"; run_at "$1" "$T0"; rm -f "$1/.fake/pid"; mkdir -p "$1/.gc"; : > "$1/.gc/supervisor-hold"; }

echo "== H1: hold com mtime À FRENTE do relógio não é 'ativo': não religa, mas avisa =="
C=$(mkcity h1); hold_down "$C"
set_mtime "$C/.gc/supervisor-hold" $(( T0 + 2 * 86400 ))      # dois dias à frente do relógio do vigia
run_at "$C" $(( T0 + 60 ))                                     # 1ª vez que vê o job sem pid
run_at "$C" $(( T0 + 130 ))                                    # a carência de 45 s passou: o hold é lido
[ "$(kicks "$C")" = "0" ] && ok "H1: com o hold no futuro, nenhum kickstart (um hold é uma parada pedida de propósito)" || bad "H1: religou com um hold no futuro (kicks=$(kicks "$C"))"
[ "$(lv_last "$C")" = "hold_unreadable" ] && ok "H1: o evento é hold_unreadable (a idade de um hold no futuro não se lê)" || bad "H1: o evento é '$(lv_last "$C")', esperava hold_unreadable: um hold no futuro virou 'ativo' sem aviso"
N=$(pages_with "$C" "$C/.gc/supervisor-hold")
[ "$N" -ge 1 ] && ok "H1: um aviso cita o arquivo de hold ($N)" || bad "H1: nenhum aviso citou o hold: um hold no futuro fica mudo até o relógio alcançar"
run_at "$C" $(( T0 + 3 * 3600 ))                               # 3 h depois: um hold por idade já teria vencido
[ "$(kicks "$C")" = "0" ] && ok "H1: 3 h depois ainda não religou (inerte sob dúvida)" || bad "H1: religou 3 h depois com o hold ainda no futuro (kicks=$(kicks "$C"))"

echo "== H2: controle — hold com mtime IGUAL ao relógio (idade 0) segue ativo =="
C=$(mkcity h2); hold_down "$C"
set_mtime "$C/.gc/supervisor-hold" $(( T0 + 130 ))
run_at "$C" $(( T0 + 60 )); run_at "$C" $(( T0 + 130 ))
[ "$(lv_last "$C")" = "hold" ] && [ "$(kicks "$C")" = "0" ] && [ "$(pages "$C")" = "0" ] && ok "H2: hold de idade 0 -> evento hold, sem kickstart, sem aviso" || bad "H2: evento '$(lv_last "$C")', kicks=$(kicks "$C"), avisos=$(pages "$C") (esperava hold, 0, 0)"

echo
echo "supervisor-liveness-rare selftest: PASS=$PASS FAIL=$FAIL"
[ "$FAIL" -eq 0 ] || exit 1
