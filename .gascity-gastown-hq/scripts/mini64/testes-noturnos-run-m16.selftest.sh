#!/usr/bin/env bash
# testes-noturnos-run-m16.selftest.sh — testes-noturnos-run-m16.py e a escolha de nó do testes-noturnos.sh, hermético: ssh e rsync são stubs que executam NA MESMA máquina (a «HOME do 16» é uma pasta temporária) e o python do venv do WA é
# um stub que registra o que recebeu; nenhuma rede, nenhum pytest, nenhum mini 16 de verdade (ga-c5qhbcz).
#
# ## Contents
#   Casos · Variáveis
#
# CASOS: (C) contrato: uso errado (argumentos, HETZNER_ISOLATE, prazo, --dir, STAGE/WA_REPO fora do formato) = 97 sem tocar o ssh · (P) preflight: ssh caído, resposta ilegível, df ilegível, disco baixo, venv ausente = 98 com a razão na ÚLTIMA
#   linha; trava viva = 95 · (R) rsync da árvore/pacote que falha = 98; árvore espelhada EXATA (o que sobrou lá é apagado), pacote com o layout do runner · (L) o lote: o exit do runner passa (0/1/97/124/137), a saída dele passa, argumentos com
#   espaço/aspas/$() chegam intactos (e 600 arquivos), T64_* do 16 + prazo restante + PATH do homebrew chegam ao runner, a trava solta ao fim e a de um pid morto é retomada · (F) ssh que cai no meio do lote = 98, prazo menor que o
#   necessário = 124, SIGTERM = 143 sem deixar filho · (N) o testes-noturnos.sh escolhe o 16 por padrão e o 64 com a chave testes-noturnos-local.on (arquivo ou elo solto), e o nó sai no HZN_NODE_HOST.
# VARIÁVEIS: T64_UNDER_M16 / T64_UNDER_DRV apontam para a cópia a testar (bateria de mutantes); T64_FAILFAST=1 para no primeiro FAIL.
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"
M16="${T64_UNDER_M16:-$HERE/testes-noturnos-run-m16.py}"; DRV="${T64_UNDER_DRV:-$HERE/testes-noturnos.sh}"
for f in "$M16" "$DRV"; do [ -f "$f" ] || { echo "FATAL: falta $f"; exit 1; }; done
P3=$(command -v python3) || { echo "SELFTEST NÃO RODOU: sem python3"; exit 3; }
T=$(cd "$(mktemp -d "${TMPDIR:-/tmp}/m16-selftest.XXXXXX")" && pwd -P)
trap 'kill $(cat "$T/sleeper.pid" 2>/dev/null) 2>/dev/null; chmod -R u+rwx "$T" 2>/dev/null; find "$T" -mindepth 1 -delete 2>/dev/null; rmdir "$T" 2>/dev/null' EXIT
n=0; fails=0
ck() { local l=$1; shift; n=$((n+1)); if "$@"; then echo "ok   $l"; else echo "FAIL $l"; [ ! -s "$T/out" ] || tail -n 4 "$T/out" | sed "s/^/       | /"; fails=$((fails+1)); [ -z "${T64_FAILFAST:-}" ] || exit 1; fi; }
has() { grep -q -E -- "$2" "$1"; }
last() { grep . "$1" | tail -n 1; }
H16="$T/home16"; WA="$T/wa16"; B="$T/bin"; mkdir -p "$H16" "$WA/venv/bin" "$B"
# ssh de mentira: tira as opções `-o X`, o 1º argumento seguinte é o host, o resto é o comando; roda-o aqui com a HOME do «16». Knobs (arquivos em $T): ssh.down = 255 sempre; ssh.mid = 255 só no comando do lote; ssh.pre = o que o preflight responde
cat > "$B/ssh" <<EOF
#!/bin/sh
while [ "\$1" = -o ]; do shift 2; done
shift   # o host
[ -e "$T/ssh.down" ] && { echo "ssh: connect to host: Connection refused" >&2; exit 255; }
case "\$1" in *MBP_RUN_TIMEOUT_S*) [ -e "$T/ssh.mid" ] && exit 255 ;; *GTN-M16-PRE*) [ -e "$T/ssh.pre" ] && { cat "$T/ssh.pre"; exit 0; } ;; esac
HOME="$H16" exec sh -c "\$1"
EOF
# rsync de mentira: tira `-e CMD`, `--timeout=N` e o prefixo host: do destino; o resto é o rsync de verdade. rsync.fail = rc 23
cat > "$B/rsync" <<EOF
#!/bin/sh
[ -e "$T/rsync.fail" ] && { echo "rsync: falhou de mentira" >&2; exit 23; }
n=\$#; skip=0
while [ \$n -gt 0 ]; do
  a=\$1; shift; n=\$((n-1))
  [ "\$skip" = 1 ] && { skip=0; continue; }
  case "\$a" in -e) skip=1; continue ;; --timeout=*) continue ;; *:*) a="$H16/\${a#*:}" ;; esac
  set -- "\$@" "\$a"
done
exec /usr/bin/rsync "\$@"
EOF
# python do venv do WA de mentira: grava o que recebeu e sai como o knob $WA/knob mandar (rc [sleep N])
cat > "$WA/venv/bin/python" <<EOF
#!/bin/sh
{ echo "ARGC=\$#"; for a in "\$@"; do printf 'ARG<%s>\n' "\$a"; done; env | grep -E '^(T64_|MBP_RUN|HETZNER_ISOLATE|HZN_WA_REPO|PATH=)' | sort; } > "$T/py.seen"
[ -f "$WA/knob" ] && read -r krc ksleep < "$WA/knob"
echo "GTN-ISO: isolado (stub)"; echo "GTN-CAP: MemoryMax=1M MemorySwapMax=0 workers=1 (stub)"; echo "1 passed in 0.01s"
[ -n "\${ksleep:-}" ] && { echo \$\$ > "$T/sleeper.pid"; sleep "\$ksleep"; }
exit "\${krc:-0}"
EOF
chmod +x "$B/ssh" "$B/rsync" "$WA/venv/bin/python"
export T64M16_RETRY_S=0 T64M16_SSH_BIN="$B/ssh" T64M16_RSYNC_BIN="$B/rsync" T64M16_WA_REPO="$WA" T64M16_MIN_DISK_MB=1 HETZNER_ISOLATE=1 MBP_RUN_TIMEOUT_S=120
TREE="$T/tree"; mkdir -p "$TREE/tests"; echo "def test_a(): pass" > "$TREE/tests/test_a.py"
FARR=()   # os arquivos do lote (padrão: um); array de verdade, para o espaço e as aspas de um nome chegarem inteiros
run() { local fa=(tests/test_a.py); [ "${#FARR[@]}" -eq 0 ] || fa=("${FARR[@]}"); env "$@" "$P3" -I "$M16" --host linux --repo wa --dir "${TREEDIR:-$TREE}" -- "${fa[@]}" -n auto > "$T/out" 2>&1; RC=$?; }
STAGE="$H16/.cache/m64n-m16"
rcis() { [ "$RC" = "$1" ] && last "$T/out" | grep -q -E -- "^GTN-M16: $2"; }

# ---- (C) contrato
run T64M16_X=1; ck "feliz: rc 0, saída do runner passa, linhas GTN-M16 do wrapper" eval '[ "$RC" = 0 ] && has "$T/out" "^GTN-M16: .*venv ok" && has "$T/out" "^GTN-ISO: isolado \(stub\)" && has "$T/out" "^1 passed"'
"$P3" -I "$M16" --host linux --repo wa --dir "$TREE" > "$T/out" 2>&1; RC=$?; ck "uso errado (sem --)" rcis 97 "uso invalido"
HETZNER_ISOLATE=0 run T64M16_X=1; ck "uso errado (HETZNER_ISOLATE=0)" rcis 97 "uso invalido: HETZNER_ISOLATE"
run MBP_RUN_TIMEOUT_S=abc; ck "uso errado (prazo não numérico)" rcis 97 "uso invalido: MBP_RUN_TIMEOUT_S"
run MBP_RUN_TIMEOUT_S=0; ck "uso errado (prazo 0)" rcis 97 "uso invalido: MBP_RUN_TIMEOUT_S"
TREEDIR="$T/nao-existe" run T64M16_X=1; ck "uso errado (--dir não é pasta)" rcis 97 "uso invalido: --dir"
run T64M16_STAGE=../fora; ck "STAGE com .. recusado" rcis 97 "uso invalido: T64M16_STAGE"
run T64M16_STAGE=/abs; ck "STAGE absoluto recusado" rcis 97 "uso invalido: T64M16_STAGE"
run T64M16_WA_REPO='/x y'; ck "WA_REPO com espaço recusado" rcis 97 "uso invalido: T64M16_WA_REPO"
run T64M16_MAX_WORKERS=zero; ck "constante ilegível (MAX_WORKERS=zero)" rcis 97 "uso invalido: T64M16_MAX_WORKERS"
run T64M16_RETRY_S=abc; ck "espera entre tentativas ilegível (RETRY_S=abc) → 97 antes da rede, não traceback" rcis 97 "uso invalido: T64M16_RETRY_S"
run T64M16_RETRY_S=-1; ck "espera entre tentativas negativa → 97" rcis 97 "uso invalido: T64M16_RETRY_S"
# ssh que nem existe: o Popen estoura FileNotFoundError; sem o guarda do __main__ sairia 1 («o pytest rodou») e sem GTN-ISO viraria «sem prova»
run T64M16_SSH_BIN="$T/nao-existe-ssh"; ck "binário do ssh ausente → 98 «o lote não rodou» (não 1, não traceback)" eval '[ "$RC" = 98 ] && last "$T/out" | grep -q "^GTN-M16: erro inesperado no wrapper (FileNotFoundError" && ! has "$T/out" "Traceback"'

# ---- (P) preflight
touch "$T/ssh.down"; run T64M16_X=1; ck "ssh caído → 98, razão na última linha" rcis 98 "ssh para .* falhou \(rc=255\)"; rm -f "$T/ssh.down"
# ssh que falha 2 vezes e volta: a 3ª tentativa do preflight pega (o mDNS do .local falha de vez em quando)
printf '2' > "$T/ssh.flaky"; sed -i.bak 's|^\[ -e "'"$T"'/ssh.down" \].*|&\nif [ -s "'"$T"'/ssh.flaky" ]; then k=$(cat "'"$T"'/ssh.flaky"); if [ "$k" -gt 0 ]; then echo $((k-1)) > "'"$T"'/ssh.flaky"; exit 255; fi; fi|' "$B/ssh"
run T64M16_X=1; ck "preflight: 2 falhas de ssh e a 3ª tentativa passa (rc 0)" eval '[ "$RC" = 0 ] && has "$T/out" "venv ok"'
touch "$T/ssh.down"; echo 1 > "$T/ssh.flaky"; run T64M16_X=1; ck "preflight: 3 falhas seguidas → 98 (sem tentar a 4ª)" rcis 98 "ssh para .* falhou \(rc=255\)"; rm -f "$T/ssh.down" "$T/ssh.flaky"
echo "lixo qualquer" > "$T/ssh.pre"; run T64M16_X=1; ck "preflight ilegível → 98" rcis 98 "preflight ilegível"
echo "GTN-M16-PRE erro=df" > "$T/ssh.pre"; run T64M16_X=1; ck "df ilegível → 98 com o motivo" rcis 98 "preflight ilegível \(df\)"
: > "$T/ssh.pre"; run T64M16_X=1; ck "preflight VAZIO → 98 (não sei = não rodo)" rcis 98 "preflight ilegível"; rm -f "$T/ssh.pre"
run T64M16_MIN_DISK_MB=999999999; ck "disco do 16 baixo → 98" rcis 98 "disco do 16 baixo"
mv "$WA/venv/bin/python" "$WA/venv/bin/python.off"; run T64M16_X=1; ck "venv do WA ausente → 98" rcis 98 "o venv do WA no 16 não existe"; mv "$WA/venv/bin/python.off" "$WA/venv/bin/python"
mkdir -p "$STAGE/run.lock"; sleep 300 & SL=$!; echo "$SL" > "$T/sleeper.pid"; echo "$SL" > "$STAGE/run.lock/pid"
run T64M16_X=1; ck "trava viva (lote anterior ainda corre) → 95, sem rsync" eval '[ "$RC" = 95 ] && last "$T/out" | grep -q "^GTN-M16: 16 ocupado"'
kill "$SL" 2>/dev/null; wait "$SL" 2>/dev/null; : > "$T/sleeper.pid"
run T64M16_X=1; ck "trava de pid MORTO é retomada (rc 0) e solta ao fim" eval '[ "$RC" = 0 ] && [ ! -e "$STAGE/run.lock" ]'

# ---- (R) rsync, árvore e pacote
touch "$T/rsync.fail"; run T64M16_X=1; ck "rsync falha → 98" rcis 98 "rsync da árvore para o 16 falhou \(rc=23\)"; rm -f "$T/rsync.fail"
echo stale > "$STAGE/tree/sobrou.txt"; run T64M16_X=1
ck "árvore espelhada EXATA: o que sobrou no 16 é apagado e o teste novo chegou" eval '[ ! -e "$STAGE/tree/sobrou.txt" ] && [ -f "$STAGE/tree/tests/test_a.py" ]'
ck "pacote do runner no layout relativo (runner, fastcollect, stable_ids, guard)" eval 'for f in scripts/mini64/testes-noturnos-run.py scripts/mini64/gtn_fastcollect.py scripts/gtn_stable_ids.py packs/town-deltas/assets/quality-gate-guard.sh; do [ -f "$STAGE/bundle/$f" ] || exit 1; done'

# ---- (L) o lote
for rc in 0 1 97 124 137; do echo "$rc" > "$WA/knob"; run T64M16_X=1; ck "o exit do runner passa ($rc)" eval '[ "$RC" = '"$rc"' ] && has "$T/out" "^GTN-CAP: MemoryMax=1M"'; done; rm -f "$WA/knob"
run T64M16_RESERVE_MB=3000 T64M16_MAX_WORKERS=3 MBP_RUN_TIMEOUT_S=500
ck "T64_* do 16 (padrões e override), prazo restante e PATH com homebrew chegam ao runner" eval 'has "$T/py.seen" "^T64_RESERVE_MB=3000$" && has "$T/py.seen" "^T64_MAX_WORKERS=3$" && has "$T/py.seen" "^T64_CEIL_MAX_MB=10240$" && has "$T/py.seen" "^T64_BASE_MB=2048$" && has "$T/py.seen" "^T64_PERWORKER_MB=1200$" && has "$T/py.seen" "^T64_CPU_RESERVE=2$" && has "$T/py.seen" "^PATH=/opt/homebrew/bin:" && has "$T/py.seen" "^HETZNER_ISOLATE=1$" && has "$T/py.seen" "^HZN_WA_REPO=$WA$" && tmo=$(sed -n "s/^MBP_RUN_TIMEOUT_S=//p" "$T/py.seen") && [ "$tmo" -le 500 ] && [ "$tmo" -gt 400 ]'
ck "o runner é chamado com -I, o caminho do pacote e a árvore espelhada" eval 'has "$T/py.seen" "^ARG<-I>$" && has "$T/py.seen" "^ARG<.*/bundle/scripts/mini64/testes-noturnos-run.py>$" && has "$T/py.seen" "^ARG<.*/tree>$"'
# os argumentos chegam intactos: espaço, aspas, $(), crase, ; e # (nada é interpretado no caminho local → ssh → bash)
touch "$TREE/tests/a b.py"
FARR=('tests/a b.py' 'tests/q"x.py' "tests/\$(touch $T/PWNED).py" 'tests/`id`.py' 'tests/x;y#z.py'); run T64M16_X=1; FARR=()
ck "argumentos com espaço, aspas, \$(), crase, ; e # chegam intactos e NADA é executado" eval '[ "$RC" = 0 ] && has "$T/py.seen" "^ARG<tests/a b.py>$" && has "$T/py.seen" "^ARG<tests/q\"x.py>$" && has "$T/py.seen" "^ARG<tests/\\\$\(touch .*/PWNED\)\.py>$" && has "$T/py.seen" "^ARG<tests/\`id\`.py>$" && has "$T/py.seen" "^ARG<tests/x;y#z.py>$" && [ ! -e "$T/PWNED" ]'
FARR=(); for i in $(seq 1 600); do FARR+=("$(printf 'tests/muito/longo/caminho/de/arquivo/test_numero_%04d.py' "$i")"); done
run T64M16_X=1; FARR=(); ck "600 arquivos no lote chegam (ARGC = 9 do runner + 600 + 2 do pytest)" eval '[ "$RC" = 0 ] && has "$T/py.seen" "^ARGC=611$" && has "$T/py.seen" "^ARG<tests/muito/longo/caminho/de/arquivo/test_numero_0600.py>$"'

# ---- (F) falhas no meio
touch "$T/ssh.mid"; run T64M16_X=1; ck "ssh cai no meio do lote (255) → 98, resultado descartado" rcis 98 "o ssh para o 16 caiu no meio do lote"; rm -f "$T/ssh.mid"
run MBP_RUN_TIMEOUT_S=30; ck "prazo menor que 60s depois do rsync → 124 antes de o pytest começar" eval '[ "$RC" = 124 ] && last "$T/out" | grep -q "^GTN-M16: o prazo do lote"'
echo "0 60" > "$WA/knob"; rm -f "$T/py.seen"
"$P3" -I "$M16" --host linux --repo wa --dir "$TREE" -- tests/test_a.py -n auto > "$T/out" 2>&1 & WP=$!
for i in $(seq 1 100); do [ -s "$T/sleeper.pid" ] && [ -s "$STAGE/run.lock/pid" ] && break; sleep 0.2; done
SLP=$(cat "$T/sleeper.pid" 2>/dev/null)
kill -TERM "$WP"; wait "$WP"; RC=$?
ck "SIGTERM → 143, última linha explica, e o filho (python do lote) não fica" eval '[ "$RC" = 143 ] && last "$T/out" | grep -q "^GTN-M16: SIGTERM" && ! kill -0 "$SLP" 2>/dev/null'
rm -f "$WA/knob"; rmdir "$STAGE/run.lock" 2>/dev/null; rm -f "$STAGE/run.lock/pid"; rmdir "$STAGE/run.lock" 2>/dev/null

# ---- (N) o driver escolhe o nó
CITY="$T/city"; mkdir -p "$CITY/.gc" "$T/drv/scripts/mini64"
# o orquestrador de mentira só mostra o que o driver exportou
printf '#!/bin/sh\necho "NODE=$HZN_NODE_HOST RUN=$HZN_RUN"\necho "VEREDITO: INERTE"\nexit 0\n' > "$T/drv/scripts/hetzner-nightly-tests.sh"
cp "$DRV" "$T/drv/scripts/mini64/testes-noturnos.sh"; : > "$T/drv/scripts/mini64/testes-noturnos-confirma.py"
drv() { env GC_CITY_PATH="$CITY" T64_STATE_CITY="$CITY/.gc/mini64-noturnos" bash "$T/drv/scripts/mini64/testes-noturnos.sh" > "$T/drv.out" 2>&1; DRC=$?; }
drv; ck "sem a chave: lotes no 16 (HZN_NODE_HOST=mini16, HZN_RUN=o wrapper)" eval '[ "$DRC" = 0 ] && has "$T/drv.out" "^NODE=mini16 RUN=.*/testes-noturnos-run-m16\.py$" && has "$T/drv.out" "lotes no mini16"'
: > "$CITY/.gc/testes-noturnos-local.on"; drv; ck "com a chave testes-noturnos-local.on: lotes no 64 (o runner local)" eval '[ "$DRC" = 0 ] && has "$T/drv.out" "^NODE=mini64 RUN=.*/testes-noturnos-run\.py$" && has "$T/drv.out" "lotes no mini64"'
rm -f "$CITY/.gc/testes-noturnos-local.on"; ln -s "$T/nao-existe" "$CITY/.gc/testes-noturnos-local.on"; drv; ck "elo solto também é a chave posta: 64" eval 'has "$T/drv.out" "^NODE=mini64 "'
rm -f "$CITY/.gc/testes-noturnos-local.on"; : > "$CITY/.gc/mini64-testes-noturnos.off"; drv; ck "a chave de desligar de sempre continua valendo (PULADO, nada roda)" eval '[ "$DRC" = 0 ] && has "$T/drv.out" "PULADO" && ! has "$T/drv.out" "^NODE="'

echo "---"; echo "$n casos, $fails falha(s)"; [ "$fails" = 0 ]
