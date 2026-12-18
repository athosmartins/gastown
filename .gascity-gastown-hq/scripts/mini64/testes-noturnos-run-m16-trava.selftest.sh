#!/usr/bin/env bash
# testes-noturnos-run-m16-trava.selftest.sh — a trava e o espelho do wrapper do mini 16 (testes-noturnos-run-m16.py): os 3 achados RARO do gate em ga-c5qhbcz (ga-1ukdj5o).
# Hermético: ssh e rsync são stubs que executam NA MESMA máquina (a «HOME do 16» é uma pasta temporária) e o python do venv do WA é um stub que diz o que viu; nenhuma rede, nenhum mini 16.
#
# ## Contents
#   Achados · Casos · Variáveis
#
# ACHADOS (do gate; os 3 foram medidos aqui no código de antes do conserto): (1) a trava era tomada DEPOIS do `rsync --delete` do espelho compartilhado: um 2º lote (ex.: o teste de produção) no vão trocava a árvore sob o 1º e o
#   runner do 1º rodava na árvore do 2º · (2) o dono da trava era só o pid: o pid de um processo vivo qualquer (um pid reaproveitado depois do reboot do 16) lia «ocupado», e um registro «pid início» era arrancado, vivo, por um
#   `kill -0` que falha, além de pasta sem registro, registro vazio e lixo lerem como «dono morto» · (3) T64M16_STAGE=. (e ./ ./. .//) fazia o `rsync --delete` espelhar em $HOME/tree/.
# CASOS: R = vermelho no código de antes (o conserto os põe verdes) · C = controle que já passava e tem de continuar passando (um conserto errado o quebra). A última linha é `RESULTADO falhas=N de M: ids`.
# VARIÁVEIS: T64_UNDER_M16 aponta para a cópia a testar (A/B contra o código de antes e bancada de mutantes).
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"
M16="${T64_UNDER_M16:-$HERE/testes-noturnos-run-m16.py}"
[ -f "$M16" ] || { echo "FATAL: falta $M16"; exit 1; }
P3=$(command -v python3) || { echo "SELFTEST NÃO RODOU: sem python3"; exit 3; }
RSYNC=$(command -v rsync) || { echo "SELFTEST NÃO RODOU: sem rsync"; exit 3; }
# mktemp: vazio/não-pasta → sai 2; falhou/ilegível (mktemp, cd ou pwd -P) → sai 2 antes de armar o trap, nunca T vazio (bash 5.3) nem $PWD (bash 3.2) (ga-t37co63)
T=$(mktemp -d "${TMPDIR:-/tmp}/m16-trava.XXXXXX") && [ -n "$T" ] && [ -d "$T" ] && T=$(cd "$T" && pwd -P) || { echo "mktemp falhou: sem diretório de trabalho" >&2; exit 2; }
trap 'kill $(cat "$T"/sleepers 2>/dev/null) 2>/dev/null; chmod -R u+rwx "$T" 2>/dev/null; find "$T" -mindepth 1 -delete 2>/dev/null; rmdir "$T" 2>/dev/null' EXIT
H16="$T/home16"; WA="$T/wa16"; B="$T/bin"; STAGE="$H16/.cache/m64n-m16"; mkdir -p "$H16" "$WA/venv/bin" "$B"
TREE="$T/tree"; TREEB="$T/treeB"; mkdir -p "$TREE/tests" "$TREEB/tests"; echo "def test_a(): pass" > "$TREE/tests/test_a.py"; echo "def test_b(): pass" > "$TREEB/tests/test_b.py"
# ssh de mentira: tira as opções `-o X`, o 1º argumento seguinte é o host, o resto é o comando; roda-o aqui com a HOME do «16» (o stdin passa: é o canal do `go`)
cat > "$B/ssh" <<EOF
#!/bin/sh
while [ "\$1" = -o ]; do shift 2; done
shift
HOME="$H16" exec sh -c "\$1"
EOF
# rsync de mentira: tira `-e CMD`, `--timeout=N` e o prefixo host: do destino; ANOTA se a trava tinha dono vivo naquele instante (lk.tree / lk.bundle); com nest.on roda um 2º lote (B, outra árvore) logo depois do rsync da árvore de A
cat > "$B/rsync" <<EOF
#!/bin/sh
: > "$T/rsync.called"
[ -e "$T/rsync.fail" ] && { echo "rsync: falhou de mentira" >&2; exit 23; }
n=\$#; skip=0
while [ \$n -gt 0 ]; do
  a=\$1; shift; n=\$((n-1))
  [ "\$skip" = 1 ] && { skip=0; continue; }
  case "\$a" in -e) skip=1; continue ;; --timeout=*) continue ;; *:*) a="$H16/\${a#*:}" ;; esac
  set -- "\$@" "\$a"
done
w=outro; case "\$*" in */tree/*) w=tree ;; */bundle/*) w=bundle ;; esac
p=\$(cut -d' ' -f1 "$STAGE/run.lock/pid" 2>/dev/null)
if [ -n "\$p" ] && kill -0 "\$p" 2>/dev/null; then echo segura > "$T/lk.\$w"; else echo livre > "$T/lk.\$w"; fi
[ -e "$T/rsync.slow" ] && sleep 30
$RSYNC "\$@"; rc=\$?
if [ "\$w" = tree ] && [ -e "$T/nest.on" ] && [ ! -e "$T/nest.done" ]; then
  : > "$T/nest.done"
  env T64M16_X=1 "$P3" -I "$M16" --host linux --repo wa --dir "$TREEB" -- tests/test_b.py -n auto > "$T/outB" 2>&1; echo \$? > "$T/rcB"
fi
exit \$rc
EOF
# python do venv do WA de mentira: anota o que a ÁRVORE espelhada tinha na hora de rodar (tree.seen) e o registro da trava com o início REAL do dono (lock.seen)
cat > "$WA/venv/bin/python" <<EOF
#!/bin/sh
for a in "\$@"; do case "\$a" in */tree) td=\$a ;; esac; done
echo "\$(ls "\$td/tests" 2>/dev/null | tr '\n' ' ')" >> "$T/tree.seen"
rec=\$(cat "$STAGE/run.lock/pid" 2>/dev/null); p=\${rec%% *}
echo "\$rec|\$(LC_ALL=C TZ=UTC ps -o lstart= -p "\$p" 2>/dev/null | sed 's/  */ /g;s/^ //;s/ \$//')" >> "$T/lock.seen"
echo "GTN-ISO: isolado (stub)"; echo "GTN-CAP: MemoryMax=1M MemorySwapMax=0 workers=1 (stub)"; echo "1 passed in 0.01s"
exit 0
EOF
chmod +x "$B/ssh" "$B/rsync" "$WA/venv/bin/python"
export T64M16_RETRY_S=0 T64M16_SSH_BIN="$B/ssh" T64M16_RSYNC_BIN="$B/rsync" T64M16_WA_REPO="$WA" T64M16_MIN_DISK_MB=1 HETZNER_ISOLATE=1 MBP_RUN_TIMEOUT_S=120
n=0; f=0; ids=""
ck() { local id=$1 d=$2; shift 2; n=$((n+1)); if "$@"; then :; else f=$((f+1)); ids="$ids $id"; echo "FAIL $id $d"; fi; }
reset() { chmod -R u+rwx "$H16" 2>/dev/null; find "$H16" -mindepth 1 -delete 2>/dev/null; rm -f "$T"/lk.* "$T"/rsync.* "$T"/nest.* "$T"/tree.seen "$T"/lock.seen "$T"/rcB "$T"/outB; }
run() { env T64M16_X=1 "$@" "$P3" -I "$M16" --host linux --repo wa --dir "$TREE" -- tests/test_a.py -n auto > "$T/out" 2>&1; RC=$?; }
last() { grep . "$T/out" | tail -n 1; }
pstart() { LC_ALL=C TZ=UTC ps -o lstart= -p "$1" 2>/dev/null | sed 's/  */ /g;s/^ //;s/ $//'; }
mklock() { mkdir -p "$STAGE/run.lock"; [ $# -eq 0 ] || printf '%b' "$1" > "$STAGE/run.lock/pid"; }
# SL = dono vivo; DEAD = pid de um processo que já saiu e foi colhido (NUNCA matar um filho recém-criado com `&`: o kill logo depois do fork travou o `wait` do bash em 8+ de 40 execuções, medido)
sleep 300 & SL=$!; echo "$SL" > "$T/sleepers"; sh -c 'exit 0' & DEAD=$!; wait "$DEAD" 2>/dev/null
SST=$(pstart "$SL"); OLD=202001010000

# ---- (1) o vão entre o rsync e a trava: um 2º lote (B, outra árvore) roda DENTRO do rsync da árvore do 1º (A)
reset; : > "$T/nest.on"; run
ck R1  "B no vão do rsync de A é recusado (95, trava viva) em vez de trocar a árvore" eval '[ "$(cat "$T/rcB" 2>/dev/null)" = 95 ] && grep -q "^GTN-M16: 16 ocupado" "$T/outB"'
ck R1b "o runner de A roda na árvore de A (não na de B)" eval '[ "$RC" = 0 ] && [ "$(sed -n 1p "$T/tree.seen")" = "test_a.py " ] && ! grep -q test_b "$T/tree.seen"'
ck R2t "a trava tem dono vivo enquanto a ÁRVORE é espelhada" eval '[ "$(cat "$T/lk.tree" 2>/dev/null)" = segura ]'
ck R2b "a trava tem dono vivo enquanto o PACOTE do runner é espelhado" eval '[ "$(cat "$T/lk.bundle" 2>/dev/null)" = segura ]'
reset; : > "$T/rsync.fail"; run
ck C11 "rsync que falha → 98 e a trava (tomada antes dele) é solta" eval '[ "$RC" = 98 ] && [ ! -e "$STAGE/run.lock" ]'
reset; : > "$T/rsync.slow"; "$P3" -I "$M16" --host linux --repo wa --dir "$TREE" -- tests/test_a.py -n auto > "$T/out" 2>&1 & WP=$!
for i in $(seq 1 50); do [ -e "$T/lk.tree" ] && break; sleep 0.2; done
kill -TERM "$WP"; wait "$WP" 2>/dev/null; RC=$?
for i in $(seq 1 50); do [ -e "$STAGE/run.lock" ] || break; sleep 0.1; done   # o trap do shell remoto roda DEPOIS de o wrapper sair (o líder do grupo morre antes dele): espera até 5 s
ck C12 "SIGTERM no meio do rsync, com a trava já tomada → 143 e a trava é solta" eval '[ "$RC" = 143 ] && [ ! -e "$STAGE/run.lock" ]'

# ---- (2) o dono da trava é pid + início do processo
reset; run
ck R3  "o registro da trava, no meio do lote, é «pid início» e o início é o do processo vivo" eval 'l=$(tail -n 1 "$T/lock.seen"); r=${l%%|*}; c=${l#*|}; s=${r#* }; [ "$r" != "$s" ] && [ -n "$c" ] && [ "$s" = "$c" ]'
ck C4  "no fim do lote a trava foi solta" eval '[ "$RC" = 0 ] && [ ! -e "$STAGE/run.lock" ]'
reset; mklock "$SL $SST\n"; run
ck R4  "dono VIVO com o MESMO início → 95 e nenhum rsync" eval '[ "$RC" = 95 ] && [ ! -e "$T/rsync.called" ]'
reset; mklock "$SL Mon Jan  1 00:00:00 2001\n"; run
ck C1  "pid VIVO com início DIFERENTE (pid reaproveitado após reboot) é órfão: o lote roda e solta a trava" eval '[ "$RC" = 0 ] && [ -e "$T/rsync.called" ] && [ ! -e "$STAGE/run.lock" ]'
reset; mklock "$SL\n"; run
ck C5  "registro de antes (só o pid) de processo VIVO segue valendo: 95 e nenhum rsync" eval '[ "$RC" = 95 ] && [ ! -e "$T/rsync.called" ]'
reset; mklock "$DEAD $SST\n"; run
ck C2  "registro de pid MORTO é órfão: o lote roda" eval '[ "$RC" = 0 ] && [ -e "$T/rsync.called" ]'
# registro que não se lê NÃO é dono morto: o «não sei» fica ocupado (só a pasta velha sem registro, ou com lixo, é órfã)
reset; mklock; run
ck R6  "pasta de trava SEM registro e recém-criada (o dono pode estar gravando) → 95" eval '[ "$RC" = 95 ] && [ ! -e "$T/rsync.called" ]'
reset; mklock "abc\n"; run
ck R8  "registro com lixo e recém-criado → 95" eval '[ "$RC" = 95 ] && [ ! -e "$T/rsync.called" ]'
reset; mklock "$SL $SST\n"; chmod 000 "$STAGE/run.lock/pid"; touch -t $OLD "$STAGE/run.lock"; run
ck R7  "registro que existe e NÃO abre (dono vivo que não consigo ler), mesmo com a pasta velha → 95 (como root o chmod 000 não impede a leitura: aí o caso passa sem provar nada)" eval '[ "$(id -u)" = 0 ] || { [ "$RC" = 95 ] && [ ! -e "$T/rsync.called" ]; }'
reset; mklock; touch -t $OLD "$STAGE/run.lock"; run
ck C9  "pasta de trava SEM registro e velha (dono que morreu entre o mkdir e a gravação) é órfã" eval '[ "$RC" = 0 ] && [ -e "$T/rsync.called" ]'
reset; mklock "abc\n"; touch -t $OLD "$STAGE/run.lock"; run
ck C10 "registro com lixo e pasta velha é órfão" eval '[ "$RC" = 0 ] && [ -e "$T/rsync.called" ]'

# ---- (3) T64M16_STAGE que resolve à própria HOME
for c in "R5a ." "R5b ./" "R5c ./." "R5d .//"; do
  id=${c%% *}; st=${c#* }; reset; run T64M16_STAGE="$st"
  ck "$id" "STAGE='$st' resolve à HOME: 97 e nada é espelhado" eval '[ "$RC" = 97 ] && last | grep -q "^GTN-M16: uso invalido: T64M16_STAGE" && [ ! -e "$H16/tree" ] && [ ! -e "$T/rsync.called" ]'
done
reset; run T64M16_STAGE=.cache/x/y
ck C3a "STAGE com pasta oculta no começo (.cache/x/y) segue valendo" eval '[ "$RC" = 0 ] && [ -f "$H16/.cache/x/y/tree/tests/test_a.py" ]'
reset; run T64M16_STAGE=a/./b
ck C3b "STAGE a/./b é só outro nome de a/b (não resolve à HOME) e segue valendo" eval '[ "$RC" = 0 ] && [ -f "$H16/a/b/tree/tests/test_a.py" ]'
reset; run
ck C3c "STAGE padrão segue valendo" eval '[ "$RC" = 0 ] && [ -f "$STAGE/tree/tests/test_a.py" ]'

{ kill "$SL"; wait "$SL"; } 2>/dev/null   # o bash 3.2 avisa «Terminated» ao colher o sleeper: antes do RESULTADO, para ele ser a ÚLTIMA linha em qualquer bash
echo "---"; echo "RESULTADO falhas=$f de $n:${ids:- nenhuma}"; [ "$f" = 0 ]
