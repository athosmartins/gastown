#!/bin/bash
# dolt-health-cached.selftest.sh — ga-2pqvaep: um teste de saúde do Dolt compartilhado, que nunca bloqueia quem lê.
#
# Contents
#   O que prova · Como · Mutantes
#
# O QUE PROVA: sem resultado → sai 1 sem imprimir e dispara UMA atualização · resultado fresco → devolve e não testa de novo ·
#   velho mas utilizável → devolve o antigo e atualiza em segundo plano · velho demais → 1 · teste que falha ou devolve lixo →
#   o arquivo NÃO é trocado · 5 leitores ao mesmo tempo com o resultado velho → 1 teste só · nunca espera o teste (gc lento 3 s).
# COMO: `gc` falso que conta chamadas, dorme e responde conforme variáveis. A idade da leitura (ga-6dh445f) mora em dolt-health-cached-age.selftest.sh, o python3 que existe mas não roda
#   (ga-0vlzmsn) em dolt-health-cached-python-quebrado.selftest.sh e o worker que não nasce (ga-arcw20o) em dolt-health-cached-worker-nao-nasce.selftest.sh, a trava de worker morto (ga-c2ht4v5) em dolt-health-cached-trava-sem-worker.selftest.sh e o contrato do pid da trava em
#   dolt-health-cached-trava-dono.selftest.sh; os mutantes dos cinco estão no fim daqui.
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"; EXE="${EXE:-$HERE/dolt-health-cached.sh}"
T=$(mktemp -d "${TMPDIR:-/tmp}/dhc.XXXXXX"); trap 'rm -rf "$T"' EXIT
cat > "$T/gc" <<'EOF'
#!/bin/bash
echo x >> "$FAKE_CALLS"
sleep "${FAKE_SLEEP:-0}"
case "${FAKE_MODE:-ok}" in ok) echo '{"server":{"reachable":true},"latency_ms":42}' ;; junk) echo 'nao e json' ;; fail) exit 3 ;; esac
EOF
chmod +x "$T/gc"
pass=0; fail=0
chk() { if [ "$1" = 0 ]; then pass=$((pass+1)); [ -n "${QUIET:-}" ] || echo "ok   $2"; else fail=$((fail+1)); [ -n "${QUIET:-}" ] || echo "FAIL $2"; fi; }
suite() {
  local X="$1" f0=$fail D C
  run() { DOLT_HEALTH_CACHE_DIR="$D" DOLT_HEALTH_CACHE_GC="$T/gc" FAKE_CALLS="$C" GC_CITY="$T" "$@"; }
  waitc() { for _ in $(seq 1 50); do [ ! -d "$D/refresh.lock.d" ] && break; sleep 0.1; done; }
  calls() { [ -f "$C" ] && wc -l < "$C" | tr -d ' ' || echo 0; }
  age() { touch -t "$(date -r $(( $(date +%s) - $1 )) +%Y%m%d%H%M.%S)" "$D/health.json"; }
  # 1. sem resultado
  D="$T/d1"; C="$T/c1"; out=$(run bash "$X"); rc=$?; waitc
  chk $([ $rc = 1 ] && [ -z "$out" ]; echo $?) "sem resultado → 1 e nada impresso"
  chk $([ "$(calls)" = 1 ] && jq -e '.latency_ms==42' "$D/health.json" >/dev/null 2>&1; echo $?) "sem resultado → UMA atualização grava o resultado"
  # 2. fresco
  out=$(run bash "$X"); rc=$?; waitc
  chk $([ $rc = 0 ] && [ "$(printf '%s' "$out" | jq -r .latency_ms)" = 42 ] && [ "$(calls)" = 1 ]; echo $?) "fresco → devolve e não testa de novo"
  # 3. velho utilizável + nunca espera
  age 200; s=$(date +%s); out=$(FAKE_SLEEP=3 run bash "$X"); rc=$?; e=$(date +%s)
  chk $([ $rc = 0 ] && [ -n "$out" ] && [ $((e - s)) -le 1 ]; echo $?) "velho (200 s) → devolve o antigo na hora, sem esperar o teste de 3 s"
  waitc; sleep 3.5; chk $([ "$(calls)" = 2 ]; echo $?) "velho → atualizou em segundo plano"
  # 4. velho demais
  age 700; out=$(FAKE_SLEEP=2 run bash "$X"); rc=$?
  chk $([ $rc = 1 ] && [ -z "$out" ]; echo $?) "velho demais (700 s) → 1, não devolve dado vencido"
  sleep 2.5; waitc
  # 5. teste que falha / lixo não troca o arquivo
  D="$T/d5"; C="$T/c5"; mkdir -p "$D"; echo '{"keep":1}' > "$D/health.json"; age 200
  FAKE_MODE=fail run bash "$X" >/dev/null; sleep 0.5; waitc
  chk $(jq -e '.keep==1' "$D/health.json" >/dev/null 2>&1; echo $?) "teste que falha → arquivo antigo intacto"
  age 200; FAKE_MODE=junk run bash "$X" >/dev/null; sleep 0.5; waitc
  chk $(jq -e '.keep==1' "$D/health.json" >/dev/null 2>&1; echo $?) "teste que devolve lixo → arquivo antigo intacto"
  # 6. 5 leitores concorrentes → 1 teste
  D="$T/d6"; C="$T/c6"; mkdir -p "$D"; echo '{"old":1}' > "$D/health.json"; age 200
  for i in 1 2 3 4 5; do FAKE_SLEEP=1 run bash "$X" >/dev/null & done; wait; sleep 1.5; waitc
  chk $([ "$(calls)" = 1 ]; echo $?) "5 leitores com resultado velho → 1 teste só"
  # 7. o chamador mata o PRÓPRIO grupo de processos ao terminar (o launchd faz isso com o job da rodada do gate): a atualização
  #    em segundo plano tem de sobreviver e trocar o resultado (10/12: morria no meio e o resultado envelhecia 340 s)
  D="$T/d7"; C="$T/c7"; mkdir -p "$D"; echo '{"old":1}' > "$D/health.json"; age 200
  DOLT_HEALTH_CACHE_DIR="$D" DOLT_HEALTH_CACHE_GC="$T/gc" FAKE_CALLS="$C" GC_CITY="$T" FAKE_SLEEP=2 python3 -I -c '
import os, signal, subprocess, sys
os.setpgrp(); subprocess.run(["bash", sys.argv[1]], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
signal.signal(signal.SIGTERM, signal.SIG_DFL); os.killpg(0, signal.SIGTERM)' "$X" >/dev/null 2>&1
  for _ in $(seq 1 60); do jq -e '.latency_ms==42' "$D/health.json" >/dev/null 2>&1 && break; sleep 0.1; done
  chk $(jq -e '.latency_ms==42' "$D/health.json" >/dev/null 2>&1; echo $?) "o chamador mata o próprio grupo ao sair → a atualização sobrevive e troca o resultado"
  echo $((fail - f0))
}
echo "== ga-2pqvaep: teste de saúde do Dolt compartilhado =="
suite "$EXE" > "$T/main.out"; grep -vE '^[0-9]+$' "$T/main.out"   # suite roda no shell principal: o chk já somou (somar de novo pelo arquivo contava cada checagem em dobro)
echo "== mutantes =="
mut() {
  local M="$T/mut.sh"
  python3 -I - "$EXE" "$M" "$2" "$3" <<'EOF' || { echo "FAIL mutante $1: trecho ausente"; fail=$((fail+1)); return; }
import sys
s=open(sys.argv[1]).read(); a,b=sys.argv[3],sys.argv[4]; assert s.count(a)==1; open(sys.argv[2],"w").write(s.replace(a,b))
EOF
  local n; n=$(QUIET=1 suite "$M" | tail -1)
  if [ "${n:-0}" -gt 0 ]; then pass=$((pass+1)); echo "ok   mutante $1 morto"; else fail=$((fail+1)); echo "FAIL mutante $1 SOBREVIVEU"; fi
}
mut sem-trava 'if ! mkdir "$LOCK" 2>/dev/null; then' 'if false; then'
mut lixo-vira-resultado "&& jq -e 'type == \"object\"' \"\$tmp\" >/dev/null 2>&1; then" "; then"
mut vencido-vale '[ "$age" -lt "$MAX" ]' '[ "$age" -ge 0 ]'
mut espera-o-teste 'os.setsid(); os.read(r2,1); os.execvp' 'os.setsid(); import time; time.sleep(5); os.read(r2,1); os.execvp'
mut mesmo-grupo 'command -v python3 >/dev/null 2>&1; then' 'false; then'
# ga-6dh445f: a idade da leitura (cache_age_s), o arquivo datado do futuro e a folga de relógio são provados em dolt-health-cached-age.selftest.sh (travado); aqui só os mutantes dele,
# e um mutante só conta como morto se a linha de falha ESPERADA do teste dele aparecer (quebrar à toa não vale); o teste é o de idade, ou o 5º argumento do muta
AGE="$HERE/dolt-health-cached-age.selftest.sh"
muta() {
  local M="$T/muta.sh" out
  rm -f "$M"
  python3 -I - "$EXE" "$M" "$2" "$3" <<'EOF' || { echo "FAIL mutante $1: trecho ausente"; fail=$((fail+1)); return; }
import sys
s=open(sys.argv[1]).read(); a,b=sys.argv[3],sys.argv[4]; assert s.count(a)==1; open(sys.argv[2],"w").write(s.replace(a,b))
EOF
  out=$(EXE="$M" bash "${5:-$AGE}" 2>&1)
  if printf '%s\n' "$out" | grep -qF "FAIL $4"; then pass=$((pass+1)); echo "ok   mutante $1 morto"; else fail=$((fail+1)); echo "FAIL mutante $1 SOBREVIVEU"; fi
}
muta sem-carimbo        'then . + {cache_age_s: $a} else' 'then . else'                 'fresca (10 s)'
muta idade-fixa-zero    '--argjson a "$age"'              '--argjson a 0'               'velha-utilizável (200 s)'
muta futuro-vale-fresco 'then age=0; else age=""; fi'     'then age=0; else age=0; fi'  'datado do futuro (+1 h) → «não sei»'
muta futuro-sem-atualiza 'then age=0; else age=""; fi'    'then age=0; else exit 1; fi' 'datado do futuro → dispara UMA'
muta folga-zero         'SKEW=5'                          'SKEW=0'                      'folga de relógio (+2 s)'
muta sem-clamp          'then age=0; else'                'then :; else'                'folga de relógio (+2 s)'
muta lixo-sai           'else empty end'                  'else . end'                  'controle: arquivo que não é objeto'
# ga-0vlzmsn: o python3 que existe mas não roda é provado em dolt-health-cached-python-quebrado.selftest.sh (travado); aqui só os mutantes dele, pela mesma regra (a linha de falha ESPERADA tem de aparecer)
BROKEN="$HERE/dolt-health-cached-python-quebrado.selftest.sh"
muta python-ignorado    '--refresh-worker </dev/null >/dev/null 2>&1 && return'  '--refresh-worker </dev/null >/dev/null 2>&1; return'  'python quebrado (shim, sai 1) → a atualização ACONTECE'  "$BROKEN"
muta reserva-sempre     '--refresh-worker </dev/null >/dev/null 2>&1 && return'  '--refresh-worker </dev/null >/dev/null 2>&1'          'controle: python que roda → UMA atualização só'          "$BROKEN"
muta reserva-espera     '( probe_once ) </dev/null >/dev/null 2>&1 &'            '( probe_once ) </dev/null >/dev/null 2>&1'            'python quebrado + teste de 4 s → quem lê sai em até 3 s' "$BROKEN"
muta reserva-segura-saida '( probe_once ) </dev/null >/dev/null 2>&1 &'          '( probe_once ) &'                                     'python quebrado + teste de 4 s → quem lê sai em até 3 s' "$BROKEN"
# ga-arcw20o: o worker que não nasce é provado em dolt-health-cached-worker-nao-nasce.selftest.sh (travado); aqui só os mutantes dele, pela mesma regra (a linha de falha ESPERADA tem de aparecer)
NASCE="$HERE/dolt-health-cached-worker-nao-nasce.selftest.sh"
muta exec-sem-aviso      'sys.exit(1 if os.read(r,1) else 0)'                                 'os.read(r,1)'                                                     'E1 /bin/bash sumiu (ENOENT)'          "$NASCE"
muta filho-sem-byte      'finally: os.write(w,b"x")'                                          'finally: pass'                                                    'E1 /bin/bash sumiu (ENOENT)'          "$NASCE"
muta w-fecha-antes-exec  'os.setsid(); os.read(r2,1); os.execvp'                                 'os.setsid(); os.read(r2,1); os.close(w); os.execvp'               'E1 /bin/bash sumiu (ENOENT)'          "$NASCE"
muta reserva-invertida   '--refresh-worker </dev/null >/dev/null 2>&1 && return'              '--refresh-worker </dev/null >/dev/null 2>&1 || return'            'E1 /bin/bash sumiu (ENOENT)'          "$NASCE"
muta pai-sempre-falha    'sys.exit(1 if os.read(r,1) else 0)'                                 'os.read(r,1); sys.exit(1)'                                        'C1 controle: worker que nasce'        "$NASCE"
muta w-herdavel          'r,w=os.pipe(); r2,w2=os.pipe(); pid=os.fork()'                      'r,w=os.pipe(); os.set_inheritable(w,True); r2,w2=os.pipe(); pid=os.fork()' 'C1 controle: worker que nasce'    "$NASCE"
muta sem-guarda-do-self  'if [ -f "$self" ] && [ -r "$self" ] && command -v python3'          'if command -v python3'                                            'S1 $self torto'                       "$NASCE"
muta self-sem-f          '[ -f "$self" ] && [ -r "$self" ] && command -v'                     '[ -r "$self" ] && command -v'                                     'S2 $self é uma pasta'                 "$NASCE"
muta self-sem-r          '[ -f "$self" ] && [ -r "$self" ] && command -v'                     '[ -f "$self" ] && command -v'                                     'S3 $self existe mas o bash não o lê'  "$NASCE"
# ga-c2ht4v5: a trava de worker morto é provada em dolt-health-cached-trava-sem-worker.selftest.sh (travado) e o contrato do pid em dolt-health-cached-trava-dono.selftest.sh; aqui só os mutantes deles, pela mesma regra (a linha de falha ESPERADA tem de aparecer)
SEMW="$HERE/dolt-health-cached-trava-sem-worker.selftest.sh"; DONO="$HERE/dolt-health-cached-trava-dono.selftest.sh"
muta dono-nunca-morto    'if [ -n "$op" ] && dono_morto "$op"; then dono=morto; fi'           'if false; then dono=morto; fi'                                    'K1 filho morto'                       "$SEMW"
muta pid-nao-gravado     'try: open(sys.argv[1],"w").write(str(pid))'                         'try: pass'                                                        'K2 worker morto'                      "$SEMW"
muta solta-sem-tirar-pid 'rm -f "$LOCK/pid"; rmdir "$LOCK" 2>/dev/null   # o pid gravado'     'rmdir "$LOCK" 2>/dev/null   # o pid gravado'                        'L1 controle: trava de worker VIVO'    "$SEMW"
muta pid-do-pai          'write(str(pid))'                                                    'write(str(os.getpid()))'                                          'D8 o pid da trava é o do WORKER'      "$DONO"
muta zumbi-vale-vivo     'Z*) return 0 ;;'                                                    'Z*) return 1 ;;'                                                  'D6 trava jovem de dono ZUMBI'         "$DONO"
muta ps-vazio-vale-morto "'') kill -0 \"\$1\" 2>/dev/null && return 1; return 0 ;;"           "'') return 0 ;;"                                                  'D2b ps que não lista'                 "$DONO"
muta pid-lixo-vale-pid   '*[!0-9]*) op="" ;; esac'                                            '*[!0-9]*) ;; esac'                                                'D3 pid com lixo'                      "$DONO"
muta idade-some          '[ "$dono" = morto ] || [ $((now - lm)) -gt $((PROBE + 30)) ] || return' '[ "$dono" = morto ] || return'                                 'D5 trava velha'                       "$DONO"
muta fallback-sem-pid    '{ echo "$!" > "$LOCK/pid"; } 2>/dev/null'                           ':'                                                                'D9 reserva'                           "$DONO"
echo "dolt-health-cached selftest: PASS=$pass FAIL=$fail"
[ "$fail" = 0 ]
