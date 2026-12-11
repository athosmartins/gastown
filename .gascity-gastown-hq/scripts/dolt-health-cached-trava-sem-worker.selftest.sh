#!/bin/bash
# dolt-health-cached-trava-sem-worker.selftest.sh — ga-c2ht4v5: trava de atualização cujo worker MORREU é recolhida pelo próximo leitor, sem esperar PROBE+30 s.
#
# Contents
#   O que prova · Como · Os cenários
#
# O QUE PROVA (dois achados RARO do gate em ga-arcw20o, mesma classe: «trava presa sem worker»): refresh() cria a trava refresh.lock.d e lança o worker. Se o worker morre sem soltar a trava,
#   quem lê depois só a recolhe quando ela passa de PROBE+30 s (120 s), sem worker e sem log, e nesse tempo NENHUMA atualização acontece (o resultado envelhece até o teto de 600 s e todo leitor
#   passa a ouvir «não sei»). Duas formas: (K1) o filho do python é morto por sinal entre o fork e o exec: o pipe fecha sem byte, o pai lê «o exec deu certo», sai 0 e o `&& return` pula a reserva;
#   (K2) o worker nasce (o bash abre o script) e morre depois, no meio do teste (SIGKILL antes do rmdir). Prova, com a cidade SEM resultado nenhum: (K1, K2) um segundo leitor logo em seguida
#   recolhe a trava do worker morto e a atualização ACONTECE (o gc falso é chamado a quantidade esperada, o health.json é gravado, a trava é solta); de controle, e passam antes e depois:
#   (L1) a trava de um worker VIVO e lento NÃO é roubada pelo segundo leitor (uma chamada ao gc no total); (K1m, K2m) o cenário de fato chegou onde diz (o filho foi morto no exec; o gc falso matou o worker),
#   sem isto K1 e K2 poderiam reprovar por outro motivo.
# COMO: `gc` falso que conta chamadas. K1 = um `python3` de mentira na frente do PATH (só nas chamadas ao script) que roda o python de verdade com o código de produção INTACTO, só trocando os.execvp por
#   «anota e se mata com SIGKILL»: o filho morre onde o relato diz, sem o `finally` (SIGKILL não se captura). K2 = o gc falso, com FAKE_KILL_WORKER, sobe os ancestrais e mata o MAIS ALTO cuja linha de comando
#   tem --refresh-worker (o subshell do probe_once tem a mesma linha do worker; só ancestrais DESTE gc, nunca um worker de outra cidade). Os cenários rodam JUNTOS (cada um com pasta e chamadas próprias):
#   o leitor 2 de K2 e de L1 só começa depois que o gc falso foi chamado (o worker 1 está de fato no teste), e a espera pela trava solta tem prazo de 6 s (o guarda do gate roda o teste novo contra a base com prazo de 30 s).
#   Nenhum cenário depende da idade do arquivo nem do formato da trava: só do que o segundo leitor FAZ. EXE= troca o script testado.
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"; EXE="${EXE:-$HERE/dolt-health-cached.sh}"
T=$(mktemp -d "${TMPDIR:-/tmp}/dhct.XXXXXX"); trap 'rm -rf "$T"' EXIT
# vazio (python3 não achado) → o teste não pode rodar e SAI 2, nunca passa por falta de dado; falhou/ilegível → o mesmo
REALPY=$(command -v python3) || { echo "FAIL pré-requisito: python3 não achado"; exit 2; }
# vazio (o script testado não abre) → SAI 2; falhou/ilegível → o mesmo
[ -r "$EXE" ] && [ -s "$EXE" ] || { echo "FAIL pré-requisito: não li o script testado ($EXE)"; exit 2; }
mkdir "$T/pyfake"
cat > "$T/gc" <<'EOF'
#!/bin/bash
echo x >> "$FAKE_CALLS"
if [ -n "${FAKE_KILL_WORKER:-}" ]; then
  # sobe os ancestrais DESTE gc e mata o mais alto cuja linha de comando tem --refresh-worker (o worker; o subshell dele tem a mesma linha)
  p=$$; alvo=""
  for _ in 1 2 3 4 5 6 7 8; do
    p=$(ps -o ppid= -p "$p" 2>/dev/null | tr -d ' '); [ -n "$p" ] || break
    case "$(ps -o command= -p "$p" 2>/dev/null)" in *--refresh-worker*) alvo="$p" ;; esac
  done
  [ -n "$alvo" ] && kill -9 "$alvo" && echo "$alvo" > "$FAKE_KILLED"
  exit 3
fi
sleep "${FAKE_SLEEP:-0}"
echo '{"server":{"reachable":true},"latency_ms":42}'
EOF
# prelúdio do python de mentira: o exec do filho vira «anota que chegou e se mata com SIGKILL»
cat > "$T/prelude.py" <<'EOF'
import os, signal
def _morre(*a):
    open(os.environ["FAKE_MARCA"], "a").write("k")
    os.kill(os.getpid(), signal.SIGKILL)
os.execvp = _morre
EOF
cat > "$T/pyfake/python3" <<EOF
#!/bin/bash
# só a chamada do script (-I -c <código> ...) leva o prelúdio; qualquer outra vai ao python de verdade como veio
if [ "\${1:-}" = -I ] && [ "\${2:-}" = -c ]; then
  code="\$3"; shift 3
  exec "$REALPY" -I -c "\$(cat "$T/prelude.py")"\$'\n'"\$code" "\$@"
fi
exec "$REALPY" "\$@"
EOF
chmod +x "$T/gc" "$T/pyfake/python3"
pass=0; fail=0; falhas=()
chk() { if [ "$1" = 0 ]; then pass=$((pass+1)); echo "ok   $2"; else fail=$((fail+1)); falhas+=("${2%% *}"); echo "FAIL $2"; fi; }
run() { DOLT_HEALTH_CACHE_DIR="$D" DOLT_HEALTH_CACHE_GC="$T/gc" FAKE_CALLS="$C" FAKE_KILLED="$T/killed.$ID" FAKE_MARCA="$T/marca.$ID" GC_CITY="$T" "$@"; }
# vazio (sem arquivo: o gc falso nunca foi chamado) → 0 chamadas, que é a verdade e não um erro de leitura; falhou/ilegível (o wc não lê o arquivo) → não imprime número e o `= N` REPROVA
calls() { if [ -f "$C" ]; then wc -l < "$C" | tr -d ' '; else echo 0; fi; }
# espera <prazo em décimos de segundo> <comando…>: repete o comando até ele dar 0 ou o prazo acabar (rc do último)
espera() { local n="$1"; shift; for _ in $(seq 1 "$n"); do "$@" && return 0; sleep 0.1; done; return 1; }
trava_solta() { [ ! -e "$D/refresh.lock.d" ]; }
gc_chamado() { [ -s "$C" ]; }
matou() { [ -s "$T/killed.$ID" ]; }
# sel <id>: aponta ID, D e C para a cidade dessa célula
sel() { ID="$1"; D="$T/d.$1"; C="$T/c.$1"; }
# gravou: o health.json é um objeto com a leitura do gc falso (arquivo ausente ou lixo → jq sai ≠ 0 → a checagem REPROVA, nunca passa)
gravou() { jq -e '.latency_ms==42' "$D/health.json" >/dev/null 2>&1; }
estado() { local g=nao l=solta; gravou && g=sim; [ -d "$D/refresh.lock.d" ] && l=PRESA; echo "gc=$(calls) health.json=$g trava=$l"; }
echo "== ga-c2ht4v5: trava de worker morto =="
# K1: o filho do python morre por sinal antes do exec (python de mentira); o leitor 2 vem logo depois
( sel K1
  PATH="$T/pyfake:$PATH" run bash "$EXE" >/dev/null 2>&1
  run bash "$EXE" >/dev/null 2>&1
  espera 60 trava_solta ) &
# K2: o worker nasce e o gc falso o mata no meio do teste; o leitor 2 só vem depois que ele morreu
( sel K2
  FAKE_KILL_WORKER=1 run bash "$EXE" >/dev/null 2>&1
  espera 50 matou; sleep 0.5
  run bash "$EXE" >/dev/null 2>&1
  espera 60 trava_solta ) &
# L1: controle — o worker está VIVO (gc de 3 s); o leitor 2 só vem depois que o gc falso foi chamado e não pode roubar a trava
( sel L1
  FAKE_SLEEP=3 run bash "$EXE" >/dev/null 2>&1
  espera 50 gc_chamado
  run bash "$EXE" >/dev/null 2>&1
  espera 80 trava_solta; sleep 1.5 ) &
wait
sel K1
chk $([ -s "$T/marca.K1" ]; echo $?) "K1m controle: o filho do python chegou ao exec e foi morto por SIGKILL (o cenário K1 acontece de fato)"
chk $([ "$(calls)" = 1 ] && gravou && trava_solta; echo $?) "K1 filho morto entre o fork e o exec → o leitor seguinte recolhe a trava e a atualização ACONTECE [$(estado)]"
sel K2
chk $(matou; echo $?) "K2m controle: o gc falso matou o worker no meio do teste (o cenário K2 acontece de fato)"
chk $([ "$(calls)" = 2 ] && gravou && trava_solta; echo $?) "K2 worker morto no meio do teste → o leitor seguinte recolhe a trava e a atualização ACONTECE [$(estado)]"
sel L1
chk $([ "$(calls)" = 1 ] && gravou && trava_solta; echo $?) "L1 controle: trava de worker VIVO não é roubada (uma chamada ao gc, resultado gravado, trava solta) [$(estado)]"
if [ "$fail" -gt 0 ]; then echo "falhas:"; for f in "${falhas[@]:0:8}"; do echo "  FAIL $f"; done; fi
echo "dolt-health-cached-trava-sem-worker selftest: PASS=$pass FAIL=$fail"
ids=""; [ "$fail" -gt 0 ] && ids=$(printf '%s,' "${falhas[@]:0:8}")
echo "RESULTADO falhas=$fail de $((pass + fail))${ids:+: ${ids%,}}"
[ "$fail" = 0 ]
