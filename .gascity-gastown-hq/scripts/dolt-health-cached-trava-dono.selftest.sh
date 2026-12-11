#!/bin/bash
# dolt-health-cached-trava-dono.selftest.sh — ga-c2ht4v5: o contrato do pid gravado na trava refresh.lock.d (quem a recolhe, quem a respeita).
#
# Contents
#   O que prova · Como · Os cenários
#
# O QUE PROVA: o leitor que acha a trava presa lê o pid que ela guarda e decide: dono MORTO (o processo não existe, ou é zumbi) → recolhe na hora e a atualização acontece (D1, D6); dono VIVO → respeita (D2, e D2b com um `ps` que não lista:
#   o kill -0 desempata); sem dono conhecido (pid com lixo, trava sem o arquivo) → só a regra da idade, trava jovem respeitada (D3, D4); trava VELHA com dono vivo → recolhida pela idade, a rede de segurança segue de pé (D5). E o
#   que grava o pid: o do WORKER (a linha de comando dele tem --refresh-worker) enquanto o teste roda (D8), e o do subshell da reserva quando o python não roda — morto esse, o leitor seguinte recolhe (D9). O repro dos dois
#   achados do gate (filho morto antes do exec, worker morto no meio do teste) mora em dolt-health-cached-trava-sem-worker.selftest.sh (travado); aqui o formato da trava (arquivo «pid») entra de propósito.
# COMO: `gc` falso que conta chamadas e dorme. A trava é montada À MÃO com `mkdir` + o arquivo pid; processo morto = `sleep 0` já colhido; vivo = `sleep 30` em segundo plano (morto no fim); zumbi = filho que sai e
#   cujo pai (um `exec sleep`) não o colhe (se o sistema não deixa observar o zumbi, o D6 sai como SKIP explícito, nunca como ok). O que o segundo leitor FAZ é medido pelas chamadas ao gc falso, pelo health.json e pela trava.
#   Os cenários rodam JUNTOS (cada um com pasta e chamadas próprias). EXE= troca o script testado.
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"; EXE="${EXE:-$HERE/dolt-health-cached.sh}"
T=$(mktemp -d "${TMPDIR:-/tmp}/dhctd.XXXXXX"); VIVOS=()
trap 'for p in "${VIVOS[@]:-}"; do [ -n "$p" ] && kill "$p" 2>/dev/null; done; rm -rf "$T"' EXIT
# vazio (o script testado não abre) → SAI 2, nunca passa por falta de dado; falhou/ilegível → o mesmo
[ -r "$EXE" ] && [ -s "$EXE" ] || { echo "FAIL pré-requisito: não li o script testado ($EXE)"; exit 2; }
mkdir "$T/psfake" "$T/pyquebrado"
cat > "$T/gc" <<'EOF'
#!/bin/bash
echo x >> "$FAKE_CALLS"
sleep "${FAKE_SLEEP:-0}"
echo '{"server":{"reachable":true},"latency_ms":42}'
EOF
# ps que não lista nada (quebrado): o desempate é o kill -0
printf '#!/bin/bash\nexit 1\n' > "$T/psfake/ps"
# python3 que existe mas não roda: o fluxo cai na reserva (subshell)
printf '#!/bin/bash\nexit 126\n' > "$T/pyquebrado/python3"
chmod +x "$T/gc" "$T/psfake/ps" "$T/pyquebrado/python3"
pass=0; fail=0; falhas=()
chk() { if [ "$1" = 0 ]; then pass=$((pass+1)); echo "ok   $2"; else fail=$((fail+1)); falhas+=("${2%% *}"); echo "FAIL $2"; fi; }
run() { DOLT_HEALTH_CACHE_DIR="$D" DOLT_HEALTH_CACHE_GC="$T/gc" FAKE_CALLS="$C" GC_CITY="$T" "$@"; }
# vazio (sem arquivo: o gc falso nunca foi chamado) → 0 chamadas, que é a verdade e não um erro de leitura; falhou/ilegível → não imprime número e o `= N` REPROVA
calls() { if [ -f "$C" ]; then wc -l < "$C" | tr -d ' '; else echo 0; fi; }
espera() { local n="$1"; shift; for _ in $(seq 1 "$n"); do "$@" && return 0; sleep 0.1; done; return 1; }
trava_solta() { [ ! -e "$D/refresh.lock.d" ]; }
gravou() { jq -e '.latency_ms==42' "$D/health.json" >/dev/null 2>&1; }
sel() { ID="$1"; D="$T/d.$1"; C="$T/c.$1"; }
estado() { local g=nao l=solta; gravou && g=sim; [ -d "$D/refresh.lock.d" ] && l=PRESA; echo "gc=$(calls) health.json=$g trava=$l"; }
# trava <pid ou texto ou vazio para sem arquivo> [idade em s]: monta a trava à mão na pasta da célula
trava() {
  mkdir -p "$D/refresh.lock.d"
  [ -n "${1:-}" ] && printf '%s' "$1" > "$D/refresh.lock.d/pid"
  if [ -n "${2:-}" ]; then touch -t "$(date -r $(( $(date +%s) - $2 )) +%Y%m%d%H%M.%S)" "$D/refresh.lock.d"; fi
}
# pid morto e colhido
sleep 0 & MORTO=$!; wait "$MORTO" 2>/dev/null
# pid vivo (um por cenário que precisa: o cenário o mata no fim)
vivo() { sleep 30 >/dev/null 2>&1 & LASTV=$!; VIVOS+=("$LASTV"); }
# zumbi: o filho (sleep 0) sai e o pai (exec sleep, que não colhe) o deixa como Z
bash -c 'sleep 0 & echo $! > "$1"; exec sleep 25' _ "$T/zpid" >/dev/null 2>&1 & VIVOS+=("$!")
for _ in $(seq 1 30); do [ -s "$T/zpid" ] && break; sleep 0.1; done
ZPID=$(cat "$T/zpid" 2>/dev/null); sleep 0.3
# vazio (ZPID vazio ou o ps não o lista) → ZOMBI_OK=0 e o D6 sai como SKIP; falhou/ilegível → o mesmo
ZOMBI_OK=0; case "$(ps -o stat= -p "${ZPID:-0}" 2>/dev/null | tr -d ' ')" in Z*) ZOMBI_OK=1 ;; esac
echo "== ga-c2ht4v5: o pid da trava =="
# D1: trava jovem de dono morto → recolhida e a atualização acontece
( sel D1; trava "$MORTO"; run bash "$EXE" >/dev/null 2>&1; espera 60 trava_solta ) &
# D2: trava jovem de dono vivo → respeitada (nenhuma chamada ao gc)
vivo; V2=$LASTV
( sel D2; trava "$V2"; run bash "$EXE" >/dev/null 2>&1; sleep 1.5 ) &
# D2b: o ps não lista nada (quebrado) e o dono está vivo → o kill -0 desempata: respeitada
vivo; V2b=$LASTV
( sel D2b; trava "$V2b"; PATH="$T/psfake:$PATH" run bash "$EXE" >/dev/null 2>&1; sleep 1.5 ) &
# D3: o arquivo pid tem lixo → sem dono conhecido, trava jovem respeitada
( sel D3; trava "abc"; run bash "$EXE" >/dev/null 2>&1; sleep 1.5 ) &
# D4: trava sem o arquivo pid (de antes do conserto) → trava jovem respeitada
( sel D4; trava ""; run bash "$EXE" >/dev/null 2>&1; sleep 1.5 ) &
# D5: trava VELHA (200 s) com dono vivo → recolhida pela idade
vivo; V5=$LASTV
( sel D5; trava "$V5" 200; run bash "$EXE" >/dev/null 2>&1; espera 60 trava_solta ) &
# D6: trava jovem de dono ZUMBI → recolhida
if [ "$ZOMBI_OK" = 1 ]; then ( sel D6; trava "$ZPID"; run bash "$EXE" >/dev/null 2>&1; espera 60 trava_solta ) & fi
# D8: com o worker rodando (gc de 3 s) o pid da trava é o do worker: o ps o mostra com --refresh-worker
( sel D8; FAKE_SLEEP=3 run bash "$EXE" >/dev/null 2>&1
  espera 50 test -s "$C"; cat "$D/refresh.lock.d/pid" > "$T/pid8" 2>/dev/null
  ps -o command= -p "$(cat "$T/pid8" 2>/dev/null)" > "$T/cmd8" 2>/dev/null
  espera 80 trava_solta ) &
# D9: python que não roda → a reserva grava o pid do subshell; morto esse (SIGKILL), o leitor seguinte recolhe e a atualização acontece
( sel D9; PATH="$T/pyquebrado:$PATH" FAKE_SLEEP=3 run bash "$EXE" >/dev/null 2>&1
  espera 50 test -s "$C"; cat "$D/refresh.lock.d/pid" > "$T/pid9" 2>/dev/null
  p9=$(cat "$T/pid9" 2>/dev/null); case "$p9" in ''|*[!0-9]*) ;; *) kill -9 "$p9" 2>/dev/null ;; esac
  sleep 0.5
  run bash "$EXE" >/dev/null 2>&1
  espera 80 trava_solta ) &
wait
sel D1; chk $([ "$(calls)" = 1 ] && gravou && trava_solta; echo $?) "D1 trava jovem de dono MORTO → recolhida e a atualização acontece [$(estado)]"
sel D2; chk $([ "$(calls)" = 0 ] && [ -d "$D/refresh.lock.d" ]; echo $?) "D2 trava jovem de dono VIVO → respeitada, nenhuma atualização [$(estado)]"
sel D2b; chk $([ "$(calls)" = 0 ] && [ -d "$D/refresh.lock.d" ]; echo $?) "D2b ps que não lista + dono vivo → respeitada (o kill -0 desempata) [$(estado)]"
sel D3; chk $([ "$(calls)" = 0 ] && [ -d "$D/refresh.lock.d" ]; echo $?) "D3 pid com lixo → sem dono conhecido, trava jovem respeitada [$(estado)]"
sel D4; chk $([ "$(calls)" = 0 ] && [ -d "$D/refresh.lock.d" ]; echo $?) "D4 trava sem o arquivo pid → trava jovem respeitada [$(estado)]"
sel D5; chk $([ "$(calls)" = 1 ] && gravou && trava_solta; echo $?) "D5 trava velha (200 s) com dono vivo → recolhida pela idade [$(estado)]"
if [ "$ZOMBI_OK" = 1 ]; then sel D6; chk $([ "$(calls)" = 1 ] && gravou && trava_solta; echo $?) "D6 trava jovem de dono ZUMBI → recolhida e a atualização acontece [$(estado)]"
else echo "SKIP D6 (o sistema não deixou observar o zumbi: ZPID=${ZPID:-vazio}); não conta como ok"; fi
sel D8; p8=$(cat "$T/pid8" 2>/dev/null); c8=$(cat "$T/cmd8" 2>/dev/null)
# vazio ou nao numerico → reprova (r8=1); so o pid numerico com --refresh-worker na linha de comando passa. case fora do $( ): o bash 3.2 do macOS recusa case sem parenteses dentro de $( ) (ga-7dx2vw)
r8=1; case "$p8" in ''|*[!0-9]*) ;; *) case "$c8" in *--refresh-worker*) r8=0 ;; esac ;; esac
chk "$r8" "D8 o pid da trava é o do WORKER (linha de comando com --refresh-worker) [pid='${p8:-vazio}' cmd='${c8:-vazio}']"
sel D9; p9=$(cat "$T/pid9" 2>/dev/null)
# vazio ou nao numerico → reprova (r9=1); pid numerico → vale o resultado da atualizacao (2 chamadas, gravou, trava solta)
r9=1; case "$p9" in ''|*[!0-9]*) ;; *) if [ "$(calls)" = 2 ] && gravou && trava_solta; then r9=0; fi ;; esac
chk "$r9" "D9 reserva (python quebrado): o pid do subshell morto → o leitor seguinte recolhe e a atualização acontece [pid='${p9:-vazio}', $(estado)]"
if [ "$fail" -gt 0 ]; then echo "falhas:"; for f in "${falhas[@]:0:8}"; do echo "  FAIL $f"; done; fi
echo "dolt-health-cached-trava-dono selftest: PASS=$pass FAIL=$fail"
ids=""; [ "$fail" -gt 0 ] && ids=$(printf '%s,' "${falhas[@]:0:8}")
echo "RESULTADO falhas=$fail de $((pass + fail))${ids:+: ${ids%,}}"
[ "$fail" = 0 ]
