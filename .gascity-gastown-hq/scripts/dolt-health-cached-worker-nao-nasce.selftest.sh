#!/bin/bash
# dolt-health-cached-worker-nao-nasce.selftest.sh — ga-arcw20o: se o worker da atualização NÃO NASCE, quem leu faz a atualização em vez de deixar a trava presa.
#
# Contents
#   O que prova · Como · Os cenários
#
# O QUE PROVA (achado RARO do gate em ga-0vlzmsn): refresh() lança a atualização por um python3 (fork, setsid, exec de /bin/bash <script> --refresh-worker) e só cai na atualização de reserva quando esse
#   python sai ≠ 0. O pai python só esperava o fim do pipe e saía 0, mas o filho fechava o pipe ANTES do exec: um filho que morria no exec (/bin/bash sumido ou sem permissão de execução) também fechava o
#   pipe, o pai lia o fim, saía 0, o `&& return` pulava a reserva e a trava refresh.lock.d ficava presa até PROBE+30 s, sem worker e sem log. Uma atualização que não nasce TODA vez deixa o resultado envelhecer
#   até o teto (600 s) e todo leitor passa a ouvir «não sei». O mesmo vale quando o exec dá certo mas o bash não abre o script: $self torto (o cd do dirname falhou e $self virou «/nome») ou que não é arquivo
#   legível. Prova, com a cidade SEM resultado nenhum: (1) para cada forma de o worker não nascer a atualização acontece mesmo assim (o gc falso é chamado UMA vez, o health.json é gravado, a trava é solta)
#   e quem lê sai 1 sem imprimir; de controle, e passam antes e depois: (2) com o worker que nasce e um gc de 4 s quem lê sai em até 3 s e a atualização é UMA só (a reserva não roda junto, e o pipe não
#   segura quem lê até o fim do worker); (3) com o worker que não nasce e um gc de 4 s quem lê também sai em até 3 s; (4) o python de mentira de fato chega ao exec (sem isto os cenários de exec poderiam
#   passar no vazio).
# COMO: `gc` falso que conta chamadas e dorme. «Sem exec» = um `python3` de mentira na frente do PATH, só nas chamadas ao script, que devolve ao python de verdade com o argumento /bin/bash trocado por
#   $FAKE_BASH: o código de produção roda como está, só o programa do exec é outro. «$self torto» = o script roda por `bash -c "<texto>" <$0>`, e o $0 escolhido decide o $self. Nenhum cenário depende da idade
#   do arquivo (todos começam sem resultado), então o `stat -f %m` do macOS não entra e o teste é o mesmo no GNU. EXE= troca o script testado. Os cenários rodam JUNTOS (cada um com pasta e chamadas próprias)
#   e as travas são esperadas numa espera só: um cenário vermelho espera uma trava que nunca solta, e em fila seriam 5 s por cenário (o guarda do gate roda o teste novo contra a base com prazo de 30 s).
#   LIMITE: o S3 precisa de um arquivo que o bash não consiga ler; como root o bash lê tudo, então o S3 passa mesmo sem a guarda do $self (E1, E2, S1 e S2 não dependem disso).
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"; EXE="${EXE:-$HERE/dolt-health-cached.sh}"
T=$(mktemp -d "${TMPDIR:-/tmp}/dhcw.XXXXXX"); trap 'rm -rf "$T"' EXIT
# vazio (python3 não achado) → o teste não pode rodar e SAI 2, nunca passa por falta de dado; falhou/ilegível → o mesmo
REALPY=$(command -v python3) || { echo "FAIL pré-requisito: python3 não achado"; exit 2; }
mkdir "$T/pyfake" "$T/dirx" "$T/semleitura"
cat > "$T/gc" <<'EOF'
#!/bin/bash
echo x >> "$FAKE_CALLS"
sleep "${FAKE_SLEEP:-0}"
echo '{"server":{"reachable":true},"latency_ms":42}'
EOF
cat > "$T/pyfake/python3" <<EOF
#!/bin/bash
args=()
for a in "\$@"; do if [ "\$a" = /bin/bash ]; then args+=("\$FAKE_BASH"); else args+=("\$a"); fi; done
exec "$REALPY" "\${args[@]}"
EOF
printf '#!/bin/bash\necho rodou >> "$FAKE_MARCA"\n' > "$T/gravador.sh"
printf '#!/bin/bash\necho nao deveria rodar\n' > "$T/sem-permissao"
chmod +x "$T/gc" "$T/pyfake/python3" "$T/gravador.sh"
chmod 644 "$T/sem-permissao"
# $self torto, três formas: o cd do dirname falha (pasta que não existe); o nome é uma pasta; o arquivo existe mas não tem leitura
mkdir "$T/dirx/dolt-health-cached.sh"
: > "$T/semleitura/dolt-health-cached.sh"; chmod 000 "$T/semleitura/dolt-health-cached.sh"
# vazio (o script testado não abre) → o texto sai vazio e o teste SAI 2, nunca roda um `bash -c ''` que passaria calado; falhou/ilegível → o mesmo
TEXTO=$(cat "$EXE") && [ -n "$TEXTO" ] || { echo "FAIL pré-requisito: não li o script testado ($EXE)"; exit 2; }
pass=0; fail=0; falhas=()
chk() { if [ "$1" = 0 ]; then pass=$((pass+1)); echo "ok   $2"; else fail=$((fail+1)); falhas+=("${2%% *}"); echo "FAIL $2"; fi; }
run() { DOLT_HEALTH_CACHE_DIR="$D" DOLT_HEALTH_CACHE_GC="$T/gc" FAKE_CALLS="$C" GC_CITY="$T" "$@"; }
# runx <programa do exec> <comando…>: o mesmo, com o python de mentira na frente do PATH trocando o /bin/bash por esse programa
runx() { local P="$1"; shift; PATH="$T/pyfake:$PATH" FAKE_BASH="$P" run "$@"; }
# cel <id> <modo> <arg> <segundos do gc falso>: roda UM leitor numa cidade nova (pasta d.<id>, chamadas c.<id>) em segundo plano e deixa a saída em o.<id>, o rc em r.<id> e os segundos que ele levou em t.<id>
#   modo: exec = o python de mentira troca /bin/bash por <arg> · self = `bash -c <texto do script> <arg>` (o <arg> é o $0) · normal = o script como está (<arg> não conta) · marca = como exec, com o programa trocado
#   gravando em <arg> quando roda
cel() {
  local id="$1" modo="$2" arg="$3" slp="$4"
  (
    D="$T/d.$id"; C="$T/c.$id"; s=$(date +%s)
    case "$modo" in
      exec)   out=$(FAKE_SLEEP="$slp" runx "$arg" bash "$EXE") ;;
      self)   out=$(FAKE_SLEEP="$slp" run bash -c "$TEXTO" "$arg") ;;
      normal) out=$(FAKE_SLEEP="$slp" run bash "$EXE") ;;
      marca)  out=$(FAKE_MARCA="$arg" runx "$T/gravador.sh" bash "$EXE") ;;
    esac
    rc=$?; e=$(date +%s)
    printf '%s' "$out" > "$T/o.$id"; echo "$rc" > "$T/r.$id"; echo $((e - s)) > "$T/t.$id"
  ) &
}
# rd <o|r|t> <id>: o que a célula deixou; vazio (ela não gravou: morreu antes) → "" e a checagem REPROVA (nunca passa por falta de dado); falhou/ilegível (o cat não lê) → o mesmo
rd() { cat "$T/$1.$2" 2>/dev/null; }
# vazio (sem arquivo: o gc falso nunca foi chamado) → 0 chamadas, que é a verdade e não um erro de leitura; falhou/ilegível (o wc não lê o arquivo) → não imprime número e o `= 1` REPROVA
calls() { if [ -f "$C" ]; then wc -l < "$C" | tr -d ' '; else echo 0; fi; }
# gravou <pasta>: o health.json é um objeto com a leitura do gc falso (arquivo ausente ou lixo → jq sai ≠ 0 → a checagem REPROVA, nunca passa)
gravou() { jq -e '.latency_ms==42' "$1/health.json" >/dev/null 2>&1; }
# sel <id>: aponta D e C para a cidade dessa célula. estado: o que sobrou depois da rodada, para a mensagem (trava ausente = solta; presente = PRESA)
sel() { D="$T/d.$1"; C="$T/c.$1"; }
estado() { local g=nao l=solta; gravou "$D" && g=sim; [ -d "$D/refresh.lock.d" ] && l=PRESA; echo "gc=$(calls) health.json=$g trava=$l"; }
# atualizou: a atualização aconteceu — UMA chamada ao gc, o resultado gravado e a trava solta
atualizou() { [ "$(calls)" = 1 ] && gravou "$D" && [ ! -e "$D/refresh.lock.d" ]; }
# lido <id>: quem leu saiu 1 sem imprimir (não há resultado antigo para servir)
lido() { [ "$(rd r "$1")" = 1 ] && [ -z "$(rd o "$1")" ]; }
echo "== ga-arcw20o: o worker da atualização não nasce =="
M="$T/marca"
cel E1 exec /nonexistent/bash 0
cel E2 exec "$T/sem-permissao" 0
cel S1 self "$T/naoexiste/dolt-health-cached.sh" 0
cel S2 self "$T/dirx/dolt-health-cached.sh" 0
cel S3 self "$T/semleitura/dolt-health-cached.sh" 0
cel C1 normal - 4
cel C2 exec /nonexistent/bash 4
cel C3 marca "$M" 0
wait
# espera as atualizações em segundo plano: até 10 s, ou até todas as travas soltas (o C3 fica de fora: o programa dele só grava e a trava dele nunca solta)
for _ in $(seq 1 100); do
  presa=0; for id in E1 E2 S1 S2 S3 C1 C2; do [ -d "$T/d.$id/refresh.lock.d" ] && presa=1; done
  [ "$presa" = 0 ] && break; sleep 0.1
done
sleep 0.4
for _ in $(seq 1 30); do [ -s "$M" ] && break; sleep 0.1; done
# 1a. o exec do worker falha (o filho python levanta antes de virar o worker)
sel E1; chk $(lido E1 && atualizou; echo $?) "E1 /bin/bash sumiu (ENOENT) → a atualização ACONTECE e quem lê sai 1 sem imprimir [rc=$(rd r E1), $(estado)]"
sel E2; chk $(lido E2 && atualizou; echo $?) "E2 /bin/bash sem permissão de exec (EACCES) → a atualização ACONTECE e quem lê sai 1 sem imprimir [rc=$(rd r E2), $(estado)]"
# 1b. o exec dá certo e o bash não abre o script: $self torto
sel S1; chk $(lido S1 && atualizou; echo $?) "S1 \$self torto (o cd do dirname falhou, \$self vira /nome) → a atualização ACONTECE [rc=$(rd r S1), $(estado)]"
sel S2; chk $(lido S2 && atualizou; echo $?) "S2 \$self é uma pasta → a atualização ACONTECE [rc=$(rd r S2), $(estado)]"
sel S3; chk $(lido S3 && atualizou; echo $?) "S3 \$self existe mas o bash não o lê → a atualização ACONTECE [rc=$(rd r S3), $(estado)]"
# 2. controle: com o worker que nasce quem lê não espera o teste (o pipe fecha no exec e não passa para o worker: se passasse, quem lê esperaria o fim do teste) e a atualização é UMA só (a reserva não roda junto)
# vazio/ilegível (a célula não gravou os segundos) → 99 e o `-le 3` REPROVA
sel C1; t=$(rd t C1)
chk $(lido C1 && [ "${t:-99}" -le 3 ] && atualizou; echo $?) "C1 controle: worker que nasce + teste de 4 s → quem lê sai em até 3 s e a atualização é UMA só [levou ${t:-?} s, rc=$(rd r C1), $(estado)]"
# 3. controle: o worker que não nasce não faz quem lê esperar o teste (o chamador da cidade lê por $(…), então a reserva também não pode segurar o stdout dele)
sel C2; t=$(rd t C2)
chk $(lido C2 && [ "${t:-99}" -le 3 ]; echo $?) "C2 controle: /bin/bash sumiu + teste de 4 s → quem lê sai em até 3 s, sem esperar o teste [levou ${t:-?} s, rc=$(rd r C2)]"
# 4. liveness do python de mentira: com um programa que GRAVA quando roda, a troca do /bin/bash chega ao exec (vazio = a troca não pegou e os cenários E1/E2 provariam nada)
chk $([ -s "$M" ]; echo $?) "C3 controle: o python de mentira troca o /bin/bash e o programa trocado RODA (a troca chega ao exec)"
if [ "$fail" -gt 0 ]; then echo "falhas:"; for f in "${falhas[@]:0:8}"; do echo "  FAIL $f"; done; fi
echo "dolt-health-cached-worker-nao-nasce selftest: PASS=$pass FAIL=$fail"
ids=""; [ "$fail" -gt 0 ] && ids=$(printf '%s,' "${falhas[@]:0:8}")
echo "RESULTADO falhas=$fail de $((pass + fail))${ids:+: ${ids%,}}"
[ "$fail" = 0 ]
