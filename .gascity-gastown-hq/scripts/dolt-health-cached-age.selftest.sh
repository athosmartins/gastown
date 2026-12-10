#!/bin/bash
# dolt-health-cached-age.selftest.sh — ga-6dh445f: a leitura do teste de saúde do Dolt compartilhado sai COM a idade, e arquivo datado do futuro nunca vale «fresco».
#
# Contents
#   O que prova · Como · O stat de mentira
#
# O QUE PROVA (achado RARO do gate em ga-2pqvaep): o script devolvia o JSON do cache por até DOLT_HEALTH_CACHE_MAX_S (600 s) sem marca de idade, e quem lia logava e
#   decidia («lat=42ms, dolt-calm») sobre uma leitura de até 10 min como se fosse de agora. Prova: (1) toda leitura servida, fresca ou velha-utilizável, traz `cache_age_s`
#   (inteiro, segundos desde que o teste terminou) e o resto do JSON sai igual; (2) arquivo datado do futuro (relógio recuado, cópia restaurada) NÃO vale «fresco» até o
#   relógio alcançá-lo: sai 1 sem imprimir, dispara a atualização, e a leitura nova volta a sair com idade pequena; (3) folga de relógio de poucos segundos (corrida com o mv
#   de outro leitor) sai com idade 0, nunca negativa; (4) controles que passam antes e depois: o teto não mudou (700 s = «não sei») e arquivo que não é objeto JSON não sai.
# COMO: `gc` falso que conta chamadas; a idade vai posta com os.utime (o `date -r <epoch>` e o `touch -t` do selftest irmão são do BSD); EXE= troca o script testado.
# O STAT DE MENTIRA: no GNU o `stat -f %m` imprime o sistema de arquivos em vez do mtime, e o script (feito para o macOS do mini) leria «sem idade» sempre; quando o `stat`
#   daqui não devolve um número, um `stat` que traduz `-f %m` para `-c %Y` entra na frente do PATH, só nas chamadas ao script.
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"; EXE="${EXE:-$HERE/dolt-health-cached.sh}"
T=$(mktemp -d "${TMPDIR:-/tmp}/dhca.XXXXXX"); trap 'rm -rf "$T"' EXIT
mkdir "$T/bin"
cat > "$T/gc" <<'EOF'
#!/bin/bash
echo x >> "$FAKE_CALLS"
sleep "${FAKE_SLEEP:-0}"
echo '{"server":{"reachable":true,"pid":4242,"latency_ms":42}}'
EOF
chmod +x "$T/gc"
REAL_STAT="$(command -v stat)"
NEED_SHIM=0
# vazio/ilegível (o stat daqui não imprime o mtime: GNU) → o stat de mentira; número (BSD/macOS) → o de verdade
case "$("$REAL_STAT" -f %m "$T" 2>/dev/null | head -n 1)" in ''|*[!0-9]*) NEED_SHIM=1 ;; esac
if [ "$NEED_SHIM" = 1 ]; then
cat > "$T/bin/stat" <<EOF
#!/bin/bash
if [ "\${1:-}" = "-f" ] && [ "\${2:-}" = "%m" ]; then shift 2; exec "$REAL_STAT" -c %Y "\$@"; fi
exec "$REAL_STAT" "\$@"
EOF
chmod +x "$T/bin/stat"
fi
pass=0; fail=0
chk() { if [ "$1" = 0 ]; then pass=$((pass+1)); echo "ok   $2"; else fail=$((fail+1)); echo "FAIL $2"; fi; }
run() { PATH="$T/bin:$PATH" DOLT_HEALTH_CACHE_DIR="$D" DOLT_HEALTH_CACHE_GC="$T/gc" FAKE_CALLS="$C" GC_CITY="$T" "$@"; }
waitc() { for _ in $(seq 1 50); do [ ! -d "$D/refresh.lock.d" ] && break; sleep 0.1; done; }
calls() { if [ -f "$C" ]; then wc -l < "$C" | tr -d ' '; else echo 0; fi; }
# setmt <arquivo> <delta s>: mtime = agora + delta (negativo = passado). python3 -I: a pasta do script não entra no sys.path
setmt() { python3 -I -c 'import os,sys,time; t=time.time()+float(sys.argv[2]); os.utime(sys.argv[1],(t,t))' "$1" "$2"; }
PAYLOAD='{"server":{"reachable":true,"pid":4242,"latency_ms":42}}'
# seed <dir> <delta s> [conteúdo]: cache com uma leitura de verdade (ou o conteúdo dado), datada de agora + delta
seed() { mkdir -p "$1"; printf '%s\n' "${3:-$PAYLOAD}" > "$1/health.json"; setmt "$1/health.json" "$2"; }
# field <json> <filtro jq>: o campo da saída do script; vazio se a saída não for JSON
field() { printf '%s' "$1" | jq -r "$2" 2>/dev/null; }
echo "== ga-6dh445f: a leitura do teste de saúde do Dolt sai com a idade =="
# 1. fresca
D="$T/d1"; C="$T/c1"; seed "$D" -10
out=$(run bash "$EXE"); rc=$?; waitc; a=$(field "$out" .cache_age_s)
chk $([ $rc = 0 ] && [ "$a" -ge 10 ] 2>/dev/null && [ "$a" -le 40 ]; echo $?) "fresca (10 s) → sai com cache_age_s entre 10 e 40 [achou: ${a:-nada}]"
chk $([ "$(field "$out" .server.latency_ms)" = 42 ] && [ "$(field "$out" .server.pid)" = 4242 ] && [ "$(field "$out" .server.reachable)" = true ]; echo $?) "fresca → o resto do JSON sai igual (latency_ms 42, pid 4242, reachable true)"
# 2. velha mas utilizável
D="$T/d2"; C="$T/c2"; seed "$D" -200
out=$(run bash "$EXE"); rc=$?; waitc; a=$(field "$out" .cache_age_s)
chk $([ $rc = 0 ] && [ "$a" -ge 200 ] 2>/dev/null && [ "$a" -le 240 ]; echo $?) "velha-utilizável (200 s) → sai com cache_age_s entre 200 e 240 [achou: ${a:-nada}]"
# 3. datado do futuro
D="$T/d3"; C="$T/c3"; seed "$D" 3600
out=$(run bash "$EXE"); rc=$?; waitc
chk $([ $rc = 1 ] && [ -z "$out" ]; echo $?) "datado do futuro (+1 h) → «não sei» (sai 1, nada impresso), não «fresco» [rc=$rc]"
chk $([ "$(calls)" = 1 ]; echo $?) "datado do futuro → dispara UMA atualização [chamadas: $(calls)]"
out=$(run bash "$EXE"); rc=$?; waitc; a=$(field "$out" .cache_age_s)
chk $([ $rc = 0 ] && [ "$a" -ge 0 ] 2>/dev/null && [ "$a" -le 40 ]; echo $?) "depois da atualização a leitura nova volta a sair, com idade pequena [achou: ${a:-nada}]"
# 4. folga de relógio
D="$T/d4"; C="$T/c4"; seed "$D" 2
out=$(run bash "$EXE"); rc=$?; waitc; a=$(field "$out" .cache_age_s)
chk $([ $rc = 0 ] && [ "$a" = 0 ]; echo $?) "folga de relógio (+2 s) → sai como fresca com cache_age_s 0, nunca negativo [achou: ${a:-nada}]"
# 5. controles (o gc dorme 1 s para a atualização não trocar o arquivo antes de o script decidir)
D="$T/d5"; C="$T/c5"; seed "$D" -700
out=$(FAKE_SLEEP=1 run bash "$EXE"); rc=$?; waitc
chk $([ $rc = 1 ] && [ -z "$out" ]; echo $?) "controle: 700 s (acima do teto de 600) segue «não sei» (sai 1, nada impresso)"
D="$T/d6"; C="$T/c6"; seed "$D" -10 '[1,2]'
out=$(FAKE_SLEEP=1 run bash "$EXE"); rc=$?; waitc
chk $([ $rc = 1 ] && [ -z "$out" ]; echo $?) "controle: arquivo que não é objeto JSON ([1,2]) não sai (sai 1, nada impresso)"
echo "dolt-health-cached-age selftest: PASS=$pass FAIL=$fail"
[ "$fail" = 0 ]
