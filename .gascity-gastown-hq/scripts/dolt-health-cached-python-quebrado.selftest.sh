#!/bin/bash
# dolt-health-cached-python-quebrado.selftest.sh — ga-0vlzmsn: python3 que EXISTE mas NÃO RODA não pode deixar o teste de saúde compartilhado sem atualização.
#
# Contents
#   O que prova · Como · Os pythons de mentira
#
# O QUE PROVA (achado RARO do gate em ga-lg9cyhm): refresh() lança a atualização por um python3 (setsid, ga-2pqvaep) e só usava o ramo sem python quando `command -v python3` não achava nada.
#   Um python3 que existe mas não roda (o shim do /usr/bin sem as ferramentas de desenvolvedor sai 1; um interpretador removido sai 126) devolvia um exit ≠ 0 que ninguém lia: a trava
#   refresh.lock.d ficava presa até PROBE+30 s, nenhum worker nascia, o health.json envelhecia até o teto (600 s) e todo leitor passava a ouvir «não sei», sem uma linha de log.
#   Prova, com a cidade SEM resultado nenhum: (1) para cada python quebrado a atualização acontece mesmo assim (o gc falso é chamado UMA vez, o health.json é gravado, a trava é solta);
#   (2) com o shim e um gc de 4 s, quem lê sai na hora, sem esperar o teste (a atualização é em segundo plano). De controle, e passa antes e depois: (3) com um python que roda a atualização
#   também é UMA só (o ramo de reserva não roda junto com o do python).
# COMO: `gc` falso que conta chamadas e dorme; o python quebrado é um `python3` de mentira na frente do PATH, só nas chamadas ao script; EXE= troca o script testado. Nenhum cenário depende
#   da idade do arquivo (todos começam sem resultado), então o `stat -f %m` do macOS não entra e o teste é o mesmo no GNU.
# OS PYTHONS DE MENTIRA: «shim» imita o /usr/bin/python3 de um mac sem as ferramentas de desenvolvedor (avisa no stderr e sai 1); «interpretador removido» é um arquivo executável cujo #!
#   aponta para um interpretador que não existe mais (o bash sai 126). Os dois são `command -v python3` válidos: o script os acha e tenta rodá-los.
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"; EXE="${EXE:-$HERE/dolt-health-cached.sh}"
T=$(mktemp -d "${TMPDIR:-/tmp}/dhcq.XXXXXX"); trap 'rm -rf "$T"' EXIT
mkdir "$T/shim" "$T/removido"
cat > "$T/gc" <<'EOF'
#!/bin/bash
echo x >> "$FAKE_CALLS"
sleep "${FAKE_SLEEP:-0}"
echo '{"server":{"reachable":true},"latency_ms":42}'
EOF
cat > "$T/shim/python3" <<'EOF'
#!/bin/bash
echo "xcode-select: note: no developer tools were found, requesting install." >&2
exit 1
EOF
printf '#!/nonexistent/interpretador-removido\nprint(1)\n' > "$T/removido/python3"
chmod +x "$T/gc" "$T/shim/python3" "$T/removido/python3"
pass=0; fail=0; falhas=()
chk() { if [ "$1" = 0 ]; then pass=$((pass+1)); echo "ok   $2"; else fail=$((fail+1)); falhas+=("$2"); echo "FAIL $2"; fi; }
run() { DOLT_HEALTH_CACHE_DIR="$D" DOLT_HEALTH_CACHE_GC="$T/gc" FAKE_CALLS="$C" GC_CITY="$T" "$@"; }
# runq <pasta do python de mentira> <comando…>: o mesmo, com essa pasta na frente do PATH só para esse comando
runq() { local B="$1"; shift; PATH="$B:$PATH" run "$@"; }
waitlock() { for _ in $(seq 1 "${1:-50}"); do [ ! -d "$D/refresh.lock.d" ] && break; sleep 0.1; done; }
# vazio (sem arquivo: o gc falso nunca foi chamado) → 0 chamadas, que é a verdade e não um erro de leitura; falhou/ilegível (o wc não lê o arquivo) → não imprime número e o `= 1` REPROVA
calls() { if [ -f "$C" ]; then wc -l < "$C" | tr -d ' '; else echo 0; fi; }
# gravou <pasta>: o health.json é um objeto com a leitura do gc falso (arquivo ausente ou lixo → jq sai ≠ 0 → a checagem REPROVA, nunca passa)
gravou() { jq -e '.latency_ms==42' "$1/health.json" >/dev/null 2>&1; }
echo "== ga-0vlzmsn: python3 que existe mas não roda =="
n=0
for flavor in shim removido; do
  n=$((n+1)); D="$T/d$n"; C="$T/c$n"
  case $flavor in shim) nome="shim, sai 1" ;; removido) nome="interpretador removido, sai 126" ;; esac
  out=$(runq "$T/$flavor" bash "$EXE"); rc=$?; waitlock
  chk $([ $rc = 1 ] && [ -z "$out" ]; echo $?) "python quebrado ($nome), sem resultado → sai 1 sem imprimir [rc=$rc]"
  chk $([ "$(calls)" = 1 ]; echo $?) "python quebrado ($nome) → a atualização ACONTECE: o gc é chamado 1 vez [chamadas: $(calls)]"
  chk $(gravou "$D"; echo $?) "python quebrado ($nome) → o health.json é gravado com a leitura"
  chk $([ ! -e "$D/refresh.lock.d" ]; echo $?) "python quebrado ($nome) → a trava é solta, não fica presa até PROBE+30 s"
done
# quem lê nunca espera o teste: com o gc de 4 s, a leitura sai em até 3 s (o chamador da cidade lê por $(…), então a atualização também não pode segurar o stdout dele)
D="$T/dlento"; C="$T/clento"
s=$(date +%s); out=$(FAKE_SLEEP=4 runq "$T/shim" bash "$EXE"); rc=$?; e=$(date +%s)
chk $([ $rc = 1 ] && [ -z "$out" ] && [ $((e - s)) -le 3 ]; echo $?) "python quebrado + teste de 4 s → quem lê sai em até 3 s, sem esperar o teste [levou $((e - s)) s, rc=$rc]"
waitlock 120
chk $([ "$(calls)" = 1 ] && gravou "$D"; echo $?) "python quebrado + teste de 4 s → a atualização termina em segundo plano e grava [chamadas: $(calls)]"
# controle: com o python que roda a atualização é UMA só (o ramo de reserva não pode rodar junto)
D="$T/dok"; C="$T/cok"
out=$(FAKE_SLEEP=1 run bash "$EXE"); rc=$?; waitlock; sleep 0.5
chk $([ "$(calls)" = 1 ]; echo $?) "controle: python que roda → UMA atualização só, o ramo de reserva não roda junto [chamadas: $(calls)]"
chk $(gravou "$D"; echo $?) "controle: python que roda → o health.json é gravado"
if [ "$fail" -gt 0 ]; then echo "falhas:"; for f in "${falhas[@]:0:8}"; do echo "  FAIL $f"; done; fi
echo "dolt-health-cached-python-quebrado selftest: PASS=$pass FAIL=$fail"
[ "$fail" = 0 ]
