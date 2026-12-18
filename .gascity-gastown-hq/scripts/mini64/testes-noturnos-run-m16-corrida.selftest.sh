#!/usr/bin/env bash
# testes-noturnos-run-m16-corrida.selftest.sh — os 4 achados RARO do gate em ga-1ukdj5o (bead ga-sfqnnyt) sobre a trava do wrapper do mini 16 (testes-noturnos-run-m16.py).
# Hermético: ssh e rsync são stubs que executam NA MESMA máquina (a «HOME do 16» é uma pasta temporária) e o python do venv do WA é um stub; nenhuma rede, nenhum mini 16.
#
# ## Contents
#   Achados · Casos · Variáveis
#
# ACHADOS: (1) sobrevivente da bateria de mutantes: apagar `trap '' PIPE` passava nas duas baterias (o caso mede a sessão com a conexão já fechada) · (2) julgar a trava órfã e removê-la eram dois passos sobre um NOME: dois contendores que
#   julgavam a MESMA órfã podiam acabar os dois como donos · (3) `kill -9` só do shell dono, com o runner (python) vivo, deixava um registro de pid morto: o lote seguinte julgava a trava órfã e o `rsync --delete` trocava a árvore sob o runner ·
#   (4) tentativa 1 que acaba por «prazo» (sem resposta em 90 s) pode já ser dona da trava; a tentativa 2 lia a sessão da própria tentativa 1 como «um lote anterior ainda corre lá», e a mensagem culpava um lote que não existe.
# CASOS: G1 = mede o guarda `trap '' PIPE` (passa no código de hoje; o que prova o caso é a bateria de mutantes, que o reprova SEM o guarda) · G2 (a, b) corrida de dois contendores sobre a MESMA órfã · G3 (a, b) shell dono morto com o runner vivo ·
#   G4 (a) mensagem da tentativa 2 depois de um «prazo» na 1ª; (b) controle: sem «prazo» antes a mensagem segue a de sempre. A última linha é `RESULTADO falhas=N de M: ids`.
# VARIÁVEIS: T64_UNDER_M16 aponta para a cópia a testar (A/B contra o código de antes e bancada de mutantes).
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"
M16="${T64_UNDER_M16:-$HERE/testes-noturnos-run-m16.py}"
[ -f "$M16" ] || { echo "FATAL: falta $M16"; exit 1; }
P3=$(command -v python3) || { echo "SELFTEST NÃO RODOU: sem python3"; exit 3; }
RSYNC=$(command -v rsync) || { echo "SELFTEST NÃO RODOU: sem rsync"; exit 3; }
REALPS=$(command -v ps)
# mktemp: vazio/não-pasta → sai 2; falhou/ilegível (mktemp, cd ou pwd -P) → sai 2 antes de armar o trap, nunca T vazio (bash 5.3) nem $PWD (bash 3.2) (ga-t37co63)
T=$(mktemp -d "${TMPDIR:-/tmp}/m16-corrida.XXXXXX") && [ -n "$T" ] && [ -d "$T" ] && T=$(cd "$T" && pwd -P) || { echo "mktemp falhou: sem diretório de trabalho" >&2; exit 2; }
trap 'kill $(cat "$T"/sleepers "$T"/runner.pid "$T"/B.pid 2>/dev/null) 2>/dev/null; exec 7>&- 8>&-; chmod -R u+rwx "$T" 2>/dev/null; find "$T" -mindepth 1 -delete 2>/dev/null; rmdir "$T" 2>/dev/null' EXIT
H16="$T/home16"; WA="$T/wa16"; B="$T/bin"; STAGE="$H16/.cache/m64n-m16"; mkdir -p "$H16" "$WA/venv/bin" "$B" "$B/psrace"
TREE="$T/tree"; mkdir -p "$TREE/tests"; echo "def test_a(): pass" > "$TREE/tests/test_a.py"
# ssh de mentira: tira as opções `-o X`, o 1º argumento seguinte é o host, o resto é o comando; roda-o aqui com a HOME do «16». ssh.half: a 1ª chamada é uma conexão MEIO ABERTA — a sessão do 16 roda sozinha (sessão própria, a saída
# vai para o nada, o stdin é a fifo ffH), toma a trava e não responde nada; o ssh local fica mudo até o wrapper o matar por prazo (matar o ssh NÃO mata a sessão de lá: é o que o sshd só vê quando a conexão fecha)
cat > "$B/ssh" <<EOF
#!/bin/sh
while [ "\$1" = -o ]; do shift 2; done
shift
if [ -e "$T/ssh.half" ]; then
  rm -f "$T/ssh.half"
  "$P3" -I "$T/detach.py" "$T/ffH" "$H16" "\$1" &
  i=0; while [ \$i -lt 100 ] && [ ! -s "$STAGE/run.lock/pid" ]; do sleep 0.1; i=\$((i+1)); done
  exec sleep 600
fi
HOME="$H16" exec sh -c "\$1"
EOF
cat > "$T/detach.py" <<'PYEOF'
import os, sys
fifo, home, cmd = sys.argv[1:4]
os.setsid()
os.dup2(os.open(fifo, os.O_RDONLY), 0)
nul = os.open("/dev/null", os.O_WRONLY); os.dup2(nul, 1); os.dup2(nul, 2)
os.environ["HOME"] = home
os.execvp("sh", ["sh", "-c", cmd])
PYEOF
# rsync de mentira: tira `-e CMD`, `--timeout=N` e o prefixo host: do destino; o resto é o rsync de verdade
cat > "$B/rsync" <<EOF
#!/bin/sh
: > "$T/rsync.called"
n=\$#; skip=0
while [ \$n -gt 0 ]; do
  a=\$1; shift; n=\$((n-1))
  [ "\$skip" = 1 ] && { skip=0; continue; }
  case "\$a" in -e) skip=1; continue ;; --timeout=*) continue ;; *:*) a="$H16/\${a#*:}" ;; esac
  set -- "\$@" "\$a"
done
exec $RSYNC "\$@"
EOF
# python do venv do WA de mentira: com py.sleep o «runner» fica vivo 60 s (e diz o próprio pid em runner.pid)
cat > "$WA/venv/bin/python" <<EOF
#!/bin/sh
echo "GTN-ISO: isolado (stub)"; echo "GTN-CAP: MemoryMax=1M MemorySwapMax=0 workers=1 (stub)"
[ -e "$T/py.sleep" ] && { echo \$\$ > "$T/runner.pid"; exec sleep 60; }
echo "1 passed in 0.01s"
exit 0
EOF
# ps de mentira (G2): na 1ª pergunta sobre o pid da órfã (race.pid), antes de responder, deixa um 2º contendor (B) julgar a MESMA órfã e tomar a trava; depois responde como o ps de verdade
cat > "$B/psrace/ps" <<EOF
#!/bin/sh
for a in "\$@"; do last=\$a; done
if [ -s "$T/race.pid" ] && [ "\$last" = "\$(cat "$T/race.pid")" ] && [ ! -e "$T/race.fired" ]; then
  : > "$T/race.fired"
  HOME="$H16" PATH="$B/psrace:\$PATH" bash "$T/sess.sh" < "$T/ffB" > "$T/outB" 2>&1 &
  echo \$! > "$T/B.pid"
  i=0; while [ \$i -lt 100 ]; do [ "\$(cut -d' ' -f1 "$STAGE/run.lock/pid" 2>/dev/null)" = "\$(cat "$T/B.pid")" ] && break; sleep 0.1; i=\$((i+1)); done
fi
exec $REALPS "\$@"
EOF
chmod +x "$B/ssh" "$B/rsync" "$WA/venv/bin/python" "$B/psrace/ps"
# o texto REAL da sessão do 16, renderizado (sess.sh) e rodado à mão; epipe.py roda um script com o stdout num pipe cujo leitor já fechou
cat > "$T/render.py" <<'PYEOF'
import importlib.util, sys
sp = importlib.util.spec_from_file_location("m", sys.argv[1]); m = importlib.util.module_from_spec(sp); sp.loader.exec_module(m)
print(m.SESSION_SH % {"stage": '"$HOME"/.cache/m64n-m16', "wa": sys.argv[2], "wait": int(sys.argv[3]), "path": "/usr/bin:/bin", "tun": "", "args": "tests/test_a.py"})
PYEOF
cat > "$T/epipe.py" <<'PYEOF'
import os, subprocess, sys
r, w = os.pipe(); os.close(r)
p = subprocess.Popen(["bash", sys.argv[1]], stdin=subprocess.DEVNULL, stdout=w, stderr=subprocess.DEVNULL)
os.close(w); print(p.wait())
PYEOF
export T64M16_RETRY_S=0 T64M16_SSH_BIN="$B/ssh" T64M16_RSYNC_BIN="$B/rsync" T64M16_WA_REPO="$WA" T64M16_MIN_DISK_MB=1 HETZNER_ISOLATE=1 MBP_RUN_TIMEOUT_S=120
n=0; f=0; ids=""
ck() { local id=$1 d=$2; shift 2; n=$((n+1)); if "$@"; then :; else f=$((f+1)); ids="$ids $id"; echo "FAIL $id $d (RC=${RC:-?})"; [ ! -s "$T/out" ] || tail -n 3 "$T/out" | sed "s/^/       | /"; fi; }
reset() { chmod -R u+rwx "$H16" 2>/dev/null; find "$H16" -mindepth 1 -delete 2>/dev/null; rm -f "$T"/rsync.* "$T"/race.* "$T"/py.sleep "$T"/runner.pid "$T"/B.pid "$T"/outA "$T"/outB "$T"/out; }
run() { env T64M16_X=1 "$@" "$P3" -I "$M16" --host linux --repo wa --dir "$TREE" -- tests/test_a.py -n auto > "$T/out" 2>&1; RC=$?; }
last() { grep . "$T/out" | tail -n 1; }
pstart() { LC_ALL=C TZ=UTC ps -o lstart= -p "$1" 2>/dev/null | sed 's/  */ /g;s/^ //;s/ $//'; }
mklock() { mkdir -p "$STAGE/run.lock"; [ $# -eq 0 ] || printf '%b' "$1" > "$STAGE/run.lock/pid"; }
sleep 300 & SL=$!; echo "$SL" > "$T/sleepers"; sh -c 'exit 0' & DEAD=$!; wait "$DEAD" 2>/dev/null   # DEAD = pid de um processo que já saiu e foi colhido
SST=$(pstart "$SL")
"$P3" -I "$T/render.py" "$M16" "$WA" 30 > "$T/sess.sh"

# ---- G1: a conexão já fechada quando a sessão escreve a 1ª linha (o PRE): o shell ignora o SIGPIPE, lê o EOF do stdin, sai 98 e o trap SOLTA a trava (sem o guarda ele morre no 1º echo, com a trava tomada)
reset; RC1=$(HOME="$H16" "$P3" -I "$T/epipe.py" "$T/sess.sh")
ck G1 "stdout num pipe sem leitor + stdin EOF: a sessão sai 98 e a trava é solta (rc=$RC1)" eval '[ "$RC1" = 98 ] && [ ! -e "$STAGE/run.lock" ]'

# ---- G2: dois contendores julgam a MESMA órfã; o 2º (A) só remove depois de o 1º (B) já ter tomado a trava. A NÃO pode virar dono por cima do registro vivo de B
reset; mklock "$DEAD $SST\n"; echo "$DEAD" > "$T/race.pid"; mkfifo "$T/ffB"; exec 8<>"$T/ffB"
HOME="$H16" PATH="$B/psrace:$PATH" bash "$T/sess.sh" < /dev/null > "$T/outA" 2>&1; ARC=$?
BP=$(cat "$T/B.pid" 2>/dev/null)
ck G2a "A perde a corrida: lock=busy (não toma a trava que B acabou de tomar)" eval '[ "$ARC" = 0 ] && grep -q "^GTN-M16-PRE .* lock=busy " "$T/outA"'
ck G2b "o registro da trava segue sendo o de B (vivo); A não o apagou" eval '[ -n "$BP" ] && kill -0 "$BP" 2>/dev/null && [ "$(cut -d" " -f1 "$STAGE/run.lock/pid" 2>/dev/null)" = "$BP" ]'
kill "$BP" 2>/dev/null; wait "$BP" 2>/dev/null; exec 8>&-

# ---- G3: o shell dono morre (kill -9) com o runner vivo: o lote seguinte NÃO pode tratar a trava como órfã
reset; : > "$T/py.sleep"
"$P3" -I "$M16" --host linux --repo wa --dir "$TREE" -- tests/test_a.py -n auto > "$T/out" 2>&1 & WP=$!
for i in $(seq 1 150); do [ -s "$T/runner.pid" ] && break; sleep 0.1; done
RP=$(cat "$T/runner.pid" 2>/dev/null); SHP=$(cut -d' ' -f1 "$STAGE/run.lock/pid" 2>/dev/null)
[ -n "$SHP" ] && kill -9 "$SHP" 2>/dev/null; kill -9 "$WP" 2>/dev/null; wait "$WP" 2>/dev/null
rm -f "$T/py.sleep"; rm -f "$T/rsync.called"; run
ck G3a "shell dono morto e runner vivo → o lote seguinte é 95 «16 ocupado» e não faz rsync" eval '[ "$RC" = 95 ] && last | grep -q "^GTN-M16: 16 ocupado" && [ ! -e "$T/rsync.called" ]'
ck G3b "o registro do runner (runner.<pid do shell>) tem o pid do runner" eval '[ -n "$RP" ] && [ "$(cut -d" " -f1 "$STAGE/run.lock/runner.$SHP" 2>/dev/null)" = "$RP" ]'
kill "$RP" 2>/dev/null; for i in $(seq 1 30); do kill -0 "$RP" 2>/dev/null || break; sleep 0.1; done

# ---- G4: tentativa 1 sem resposta (conexão meio aberta, a sessão de lá já dona da trava) e tentativa 2 que dá com a trava dela
reset; mkfifo "$T/ffH"; exec 7<>"$T/ffH"; : > "$T/ssh.half"
run T64M16_PRE_WAIT_S=2 MBP_RUN_TIMEOUT_S=10
ck G4a "2ª tentativa dá com a trava da sessão da 1ª (sem resposta): 95 e a mensagem diz que pode ser a da tentativa anterior" eval '[ "$RC" = 95 ] && last | grep -q -E "^GTN-M16: 16 ocupado.*tentativa 1.*sem resposta"'
exec 7>&-; for i in $(seq 1 60); do [ -e "$STAGE/run.lock" ] || break; sleep 0.1; done   # o stdin da sessão solta dá EOF: ela sai 98 e solta a trava
reset; mklock "$SL $SST\n"; run
ck G4b "sem «prazo» antes, trava viva: a mensagem de sempre (um lote anterior), sem culpar tentativa nenhuma" eval '[ "$RC" = 95 ] && last | grep -q "^GTN-M16: 16 ocupado: um lote anterior ainda corre lá" && ! last | grep -q "tentativa [0-9]"'

{ kill "$SL"; wait "$SL"; } 2>/dev/null
echo "---"; echo "RESULTADO falhas=$f de $n:${ids:- nenhuma}"; [ "$f" = 0 ]
