#!/usr/bin/env bash
# testes-noturnos-run-m16-janelas.selftest.sh — as 4 janelas estreitas da trava do wrapper do mini 16 (testes-noturnos-run-m16.py): os achados RARO do gate em ga-sfqnnyt (bead ga-jx8cnp8).
# Hermético: ssh e rsync são stubs que executam NA MESMA máquina (a «HOME do 16» é uma pasta temporária), o python do venv do WA é um stub e cat/ps/mv são dublês que abrem a janela de propósito; nenhuma rede, nenhum mini 16.
#
# ## Contents
#   Achados · Casos · Variáveis
#
# ACHADOS: (1) o julgamento lia o registro da trava DUAS vezes (`read` e depois `cat`): se a pasta trocasse de dono entre as duas, ele julgava um registro e removia a pasta de outro (a de um dono VIVO) · (2) SIGTERM só no shell dono, com o
#   runner vivo, soltava a trava debaixo dele: o lote seguinte trocava a árvore com `rsync --delete` · (3) a devolução da pasta tirada por engano era um `mv` sobre um nome que um 3º contendor já podia ter recriado: o `mv` a ANINHAVA dentro da dele
#   (run.lock/run.lock.stale.<pid>) e o `rmdir` do dono novo falhava · (4) o registro do runner gravado com o `ps` mudo ficava só com o pid: um pid reaproveitado lia «vivo» até o processo alheio sair.
# CASOS: J0 gabarito renderizado sem `${x%y}` de um `%` só · J1 (a-f) leitura única do registro · J2 (a-i) SIGTERM com o runner vivo, morto, lento para morrer e ilegível · J3 (a-d) devolução da pasta tirada · J4 (a-d) `ps` mudo na hora de gravar o
#   registro do runner e a hora de início em UTC. A última linha é `RESULTADO falhas=N de M: ids`.
# VARIÁVEIS: T64_UNDER_M16 aponta para a cópia a testar (A/B contra o código de antes e bancada de mutantes).
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"
M16="${T64_UNDER_M16:-$HERE/testes-noturnos-run-m16.py}"
[ -f "$M16" ] || { echo "FATAL: falta $M16"; exit 1; }
P3=$(command -v python3) || { echo "SELFTEST NÃO RODOU: sem python3"; exit 3; }
RSYNC=$(command -v rsync) || { echo "SELFTEST NÃO RODOU: sem rsync"; exit 3; }
REALPS=$(command -v ps); REALCAT=$(command -v cat); REALMV=$(command -v mv)
# mktemp: vazio/não-pasta → sai 2; falhou/ilegível (mktemp, cd ou pwd -P) → sai 2 antes de armar o trap, nunca T vazio (bash 5.3) nem $PWD (bash 3.2) (ga-t37co63)
T=$(mktemp -d "${TMPDIR:-/tmp}/m16-janelas.XXXXXX") && [ -n "$T" ] && [ -d "$T" ] && T=$(cd "$T" && pwd -P) || { echo "mktemp falhou: sem diretório de trabalho" >&2; exit 2; }
trap 'kill $(cat "$T"/sleepers "$T"/runner.pid "$T"/B.pid 2>/dev/null) 2>/dev/null; exec 8>&-; chmod -R u+rwx "$T" 2>/dev/null; find "$T" -mindepth 1 -delete 2>/dev/null; rmdir "$T" 2>/dev/null' EXIT
H16="$T/home16"; WA="$T/wa16"; B="$T/bin"; STAGE="$H16/.cache/m64n-m16"; mkdir -p "$H16" "$WA/venv/bin" "$B" "$B/shim"
TREE="$T/tree"; mkdir -p "$TREE/tests"; echo "def test_a(): pass" > "$TREE/tests/test_a.py"
# ssh de mentira: tira as opções `-o X`, o 1º argumento seguinte é o host, o resto é o comando; roda-o aqui com a HOME do «16»
cat > "$B/ssh" <<EOF
#!/bin/sh
while [ "\$1" = -o ]; do shift 2; done
shift
HOME="$H16" exec sh -c "\$1"
EOF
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
# python do venv do WA de mentira: py.seen = o runner rodou; com py.sleep o «runner» fica vivo 60 s (e diz o próprio pid em runner.pid); com py.slow ele leva 0,5 s para morrer depois de um TERM (o teardown do runner de verdade)
cat > "$WA/venv/bin/python" <<EOF
#!/bin/sh
: > "$T/py.seen"
echo "GTN-ISO: isolado (stub)"; echo "GTN-CAP: MemoryMax=1M MemorySwapMax=0 workers=1 (stub)"
[ -e "$T/py.slow" ] && { trap 'sleep 0.5; exit 143' TERM; echo \$\$ > "$T/runner.pid"; sleep 60 & wait; exit 0; }
[ -e "$T/py.sleep" ] && { echo \$\$ > "$T/runner.pid"; exec sleep 60; }
echo "1 passed in 0.01s"
exit 0
EOF
chmod +x "$B/ssh" "$B/rsync" "$WA/venv/bin/python"
# o texto REAL da sessão do 16, renderizado (sess.sh) e rodado à mão
cat > "$T/render.py" <<'PYEOF'
import importlib.util, sys
sp = importlib.util.spec_from_file_location("m", sys.argv[1]); m = importlib.util.module_from_spec(sp); sp.loader.exec_module(m)
print(m.SESSION_SH % {"stage": '"$HOME"/.cache/m64n-m16', "wa": sys.argv[2], "wait": int(sys.argv[3]), "path": "/usr/bin:/bin", "tun": "", "args": "tests/test_a.py"})
PYEOF
export T64M16_RETRY_S=0 T64M16_SSH_BIN="$B/ssh" T64M16_RSYNC_BIN="$B/rsync" T64M16_WA_REPO="$WA" T64M16_MIN_DISK_MB=1 HETZNER_ISOLATE=1 MBP_RUN_TIMEOUT_S=120
n=0; f=0; ids=""
ck() { local id=$1 d=$2; shift 2; n=$((n+1)); if "$@"; then :; else f=$((f+1)); ids="$ids $id"; echo "FAIL $id $d (RC=${RC:-?})"; for o in out outA; do [ ! -s "$T/$o" ] || tail -n 3 "$T/$o" | sed "s/^/       $o| /"; done; fi; }
reset() { chmod -R u+rwx "$H16" 2>/dev/null; find "$H16" -mindepth 1 -delete 2>/dev/null; rm -f "$T"/rsync.* "$T"/race.* "$T"/py.* "$T"/runner.pid "$T"/B.pid "$T"/outA "$T"/outB "$T"/out "$T"/swap.* "$T"/restore.* "$T"/after.* "$T"/ps.mute; RC=; }
run() { env T64M16_X=1 "$@" "$P3" -I "$M16" --host linux --repo wa --dir "$TREE" -- tests/test_a.py -n auto > "$T/out" 2>&1; RC=$?; }
last() { grep . "$T/out" | tail -n 1; }
pstart() { LC_ALL=C TZ=UTC ps -o lstart= -p "$1" 2>/dev/null | sed 's/  */ /g;s/^ //;s/ $//'; }
mklock() { mkdir -p "$STAGE/run.lock"; [ $# -eq 0 ] || printf '%b' "$1" > "$STAGE/run.lock/pid"; }
swait() { local i; for i in $(seq 1 100); do kill -0 "$1" 2>/dev/null || return 0; sleep 0.1; done; return 1; }   # espera o pid sumir (até 10 s)
# SL = dono vivo; DEAD = pid de um processo que já saiu e foi colhido (NUNCA matar um filho recém-criado com `&`: o kill logo depois do fork trava o `wait` do bash)
sleep 300 & SL=$!; echo "$SL" > "$T/sleepers"; sh -c 'exit 0' & DEAD=$!; wait "$DEAD" 2>/dev/null
SST=$(pstart "$SL"); OLD=202001010000
"$P3" -I "$T/render.py" "$M16" "$WA" 30 > "$T/sess.sh"
# cat de mentira (J1): na 1ª leitura do registro da trava com swap.arm posto, ANTES de responder, a pasta troca de dono (a órfã sai, entra a de um dono VIVO), como se outro contendor a tivesse tomado agora
cat > "$B/shim/cat" <<EOF
#!/bin/sh
if [ "\$1" = "$STAGE/run.lock/pid" ] && [ -e "$T/swap.arm" ] && [ ! -e "$T/swap.fired" ]; then
  : > "$T/swap.fired"
  rm -f "$STAGE/run.lock/pid"; rmdir "$STAGE/run.lock"
  mkdir "$STAGE/run.lock"; printf '%s %s\n' "$SL" "$SST" > "$STAGE/run.lock/pid"
fi
exec $REALCAT "\$@"
EOF
# ps de mentira. race.pid (J3): na 1ª pergunta sobre o pid da órfã, antes de responder, um 2º contendor (B) julga a MESMA órfã e toma a trava (com race.runner ele deixa também um registro de runner); ps.mute (J4): o ps não diz
# nada de nenhum pid que não seja o do dono da trava, que é a pergunta que o runner faz sobre si mesmo
cat > "$B/shim/ps" <<EOF
#!/bin/sh
for a in "\$@"; do last=\$a; done
if [ -s "$T/race.pid" ] && [ "\$last" = "\$(cat "$T/race.pid")" ] && [ ! -e "$T/race.fired" ]; then
  : > "$T/race.fired"
  HOME="$H16" bash "$T/sess.sh" < "$T/ffB" > "$T/outB" 2>&1 &
  echo \$! > "$T/B.pid"
  i=0; while [ \$i -lt 100 ]; do [ "\$(cut -d' ' -f1 "$STAGE/run.lock/pid" 2>/dev/null)" = "\$(cat "$T/B.pid")" ] && break; sleep 0.1; i=\$((i+1)); done
  [ -e "$T/race.runner" ] && echo "$SL $SST" > "$STAGE/run.lock/runner.\$(cat "$T/B.pid")"
fi
if [ -e "$T/ps.mute" ]; then
  o=\$(cut -d' ' -f1 "$STAGE/run.lock/pid" 2>/dev/null)
  [ -n "\$o" ] && [ "\$last" != "\$o" ] && exit 0
fi
exec $REALPS "\$@"
EOF
# mv de mentira (J3). restore.arm: no mv que DEVOLVE a pasta (run.lock.stale.<n> → run.lock), um 3º contendor (C) recria run.lock um instante antes, no vão entre «o nome está livre» e o mv · after.arm: no mv que A usa para tirar a
# pasta de B (run.lock → run.lock.stale.<n>, com o registro de B dentro), C recria run.lock logo depois · restore.fail: o mv que devolve um item da pasta tirada (… → run.lock/) falha
cat > "$B/shim/mv" <<EOF
#!/bin/sh
b=\$(cat "$T/B.pid" 2>/dev/null)
if [ -e "$T/restore.fail" ] && [ "\$2" = "$STAGE/run.lock/" ]; then exit 1; fi
if [ -e "$T/restore.arm" ] && [ ! -e "$T/restore.fired" ] && [ "\$2" = "$STAGE/run.lock" ]; then
  case "\$1" in "$STAGE"/run.lock.stale.[0-9]*) : > "$T/restore.fired"; mkdir "$STAGE/run.lock"; printf '%s %s\n' "$SL" "$SST" > "$STAGE/run.lock/pid" ;; esac
fi
if [ -e "$T/after.arm" ] && [ ! -e "$T/after.fired" ] && [ "\$1" = "$STAGE/run.lock" ] && [ -n "\$b" ] && [ "\$(cut -d' ' -f1 "$STAGE/run.lock/pid" 2>/dev/null)" = "\$b" ]; then
  : > "$T/after.fired"; $REALMV "\$@"; rc=\$?; mkdir "$STAGE/run.lock"; printf '%s %s\n' "$SL" "$SST" > "$STAGE/run.lock/pid"; exit \$rc
fi
exec $REALMV "\$@"
EOF
chmod +x "$B/shim/cat" "$B/shim/ps" "$B/shim/mv"
PATH="$B/shim:$PATH"; export PATH
mkfifo "$T/ffB"; exec 8<>"$T/ffB"

# ---- J0: o gabarito é formatado com `%` do Python: um `${x%%y}` escrito com `%%` vira `${x%y}` (outro significado) em silêncio
nosingle() { ! grep -Eq '\$\{[A-Za-z0-9_]+%[^%]' "$T/sess.sh"; }
ck J0 "gabarito renderizado sem \${x%y} de um % só (escreva %%%% no gabarito para sair %% no shell)" nosingle

# ---- J1: o julgamento lê o registro da trava UMA vez e decide e age sobre os mesmos bytes
reset; mklock "$DEAD $SST\n"; : > "$T/swap.arm"
HOME="$H16" bash "$T/sess.sh" < /dev/null > "$T/outA" 2>&1; ARC=$?
ck J1a "a pasta troca de dono na hora de ler o registro: o julgamento é do registro NOVO (vivo) → lock=busy e a sessão não vira dona" eval '[ -e "$T/swap.fired" ] && grep -q "^GTN-M16-PRE .* lock=busy py=[a-z]* owner=$SL\$" "$T/outA"'
ck J1b "...e a pasta do dono vivo que entrou fica como estava, com o registro dele" eval '[ "$(cut -d" " -f1 "$STAGE/run.lock/pid" 2>/dev/null)" = "$SL" ]'
reset; mklock "$SL $SST\nlixo\n"; run
ck J1c "registro com 2ª linha de lixo e dono vivo: só a 1ª linha conta, o dono segue vivo (95, nenhum rsync)" eval '[ "$RC" = 95 ] && [ ! -e "$T/rsync.called" ]'
reset; mkdir -p "$STAGE/run.lock/pid"; touch -t $OLD "$STAGE/run.lock"; run
ck J1d "o registro existe e o cat dele FALHA (aqui o pid é uma pasta), mesmo com a pasta velha: «não sei» = ocupada (95, nenhum rsync)" eval '[ "$RC" = 95 ] && [ ! -e "$T/rsync.called" ]'
reset; mklock "$SL\n"; touch -t $OLD "$STAGE/run.lock"; run
ck J1e "registro de antes (só o pid) de processo VIVO, mesmo com a pasta velha: o pid responder basta (95, nenhum rsync)" eval '[ "$RC" = 95 ] && [ ! -e "$T/rsync.called" ]'
reset; mklock "$DEAD $SST\nlixo\n"; run
ck J1f "dono MORTO com 2ª linha de lixo no registro: é órfã e o lote roda (a remoção compara o texto INTEIRO que o julgamento leu)" eval '[ "$RC" = 0 ] && [ -e "$T/rsync.called" ] && [ ! -e "$STAGE/run.lock" ]'

# ---- J2: SIGTERM no shell dono. Runner vivo: a trava e os registros ficam (J2a-b); runner que morre: o lote seguinte retoma a trava (J2c); TERM no grupo: a trava é solta, mesmo com um runner lento (J2d, J2h);
# registro do runner ilegível: fica («não sei»); de processo morto, de início diferente ou só com o pid e morto: é solta (J2e-g, J2i)
startlot() { : > "$T/py.sleep"; rm -f "$T/runner.pid"; "$P3" -I "$M16" --host linux --repo wa --dir "$TREE" -- tests/test_a.py -n auto > "$T/out" 2>&1 & WP=$!
  for i in $(seq 1 150); do [ -s "$T/runner.pid" ] && break; sleep 0.1; done
  RP=$(cat "$T/runner.pid" 2>/dev/null); SHP=$(cut -d' ' -f1 "$STAGE/run.lock/pid" 2>/dev/null); }
termshell() { { kill -9 "$WP"; wait "$WP"; } 2>/dev/null; kill -TERM "$SHP" 2>/dev/null; swait "$SHP"; }   # o 64 some e só o shell dono leva o TERM (o trap dele espera uns segundos pelo runner)
reset; startlot; RREC=$(cat "$STAGE/run.lock/runner.$SHP" 2>/dev/null); RSTART=$(pstart "$RP"); termshell; SW=$?
ck J2a "TERM só no shell dono, runner vivo: a trava, o registro do dono e o do runner ficam, o runner segue vivo e o shell sai em até 10 s (o trap só espera uns segundos)" eval '[ "$SW" = 0 ] && [ -n "$RP" ] && [ -s "$STAGE/run.lock/pid" ] && [ -s "$STAGE/run.lock/runner.$SHP" ] && kill -0 "$RP" 2>/dev/null'
ck J4c "o registro do runner é «pid início» com a hora de início REAL dele" eval '[ -n "$RSTART" ] && [ "$RREC" = "$RP $RSTART" ]'
rm -f "$T/py.sleep" "$T/rsync.called"; run
ck J2b "...e o lote seguinte dá 95 «16 ocupado» e não faz rsync (a árvore não troca debaixo do runner)" eval '[ "$RC" = 95 ] && last | grep -q "^GTN-M16: 16 ocupado" && [ ! -e "$T/rsync.called" ]'
kill "$RP" 2>/dev/null; swait "$RP"; run
ck J2c "com o runner morto o shell já morto não segura mais nada: a trava é órfã, o lote seguinte roda e solta" eval '[ "$RC" = 0 ] && [ -e "$T/rsync.called" ] && [ ! -e "$STAGE/run.lock" ]'
grouptem() { MYPG=$(ps -o pgid= -p $$ | tr -d ' '); PG=$(ps -o pgid= -p "$SHP" | tr -d ' ')   # TERM no GRUPO do shell dono (o shell e o runner): é o que o `on_term` do wrapper causa quando o «ssh» é local, como no selftest principal; o 64 não é tocado
  [ -n "$PG" ] && [ "$PG" != "$MYPG" ] && kill -TERM -- "-$PG" 2>/dev/null; { wait "$WP"; } 2>/dev/null
  for i in $(seq 1 100); do [ -e "$STAGE/run.lock" ] || break; sleep 0.1; done; }
reset; startlot; grouptem
ck J2d "TERM no GRUPO (shell e runner morrem juntos): a trava é solta" eval '[ ! -e "$STAGE/run.lock" ]'
reset; : > "$T/py.slow"; startlot; grouptem
ck J2h "TERM no GRUPO com um runner que leva ~0,5 s para morrer: o trap espera por ele (olha de novo) e a trava é solta" eval '[ ! -e "$STAGE/run.lock" ]'
reset; startlot; printf 'lixo\n' > "$STAGE/run.lock/runner.$SHP"; termshell
ck J2e "registro do runner ilegível (lixo) quando o shell leva o TERM: «não sei» = a trava fica" eval '[ -s "$STAGE/run.lock/pid" ]'
kill "$RP" 2>/dev/null; swait "$RP"
reset; startlot; printf '%s %s\n' "$DEAD" "$SST" > "$STAGE/run.lock/runner.$SHP"; termshell
ck J2f "registro do runner de um processo MORTO quando o shell leva o TERM: a trava é solta" eval '[ ! -e "$STAGE/run.lock" ]'
kill "$RP" 2>/dev/null; swait "$RP"
reset; startlot; printf '%s Mon Jan  1 00:00:00 2001\n' "$RP" > "$STAGE/run.lock/runner.$SHP"; termshell
ck J2g "registro do runner com o pid VIVO e início DIFERENTE (pid reaproveitado) não segura a trava" eval '[ ! -e "$STAGE/run.lock" ]'
kill "$RP" 2>/dev/null; swait "$RP"
reset; startlot; printf '%s\n' "$DEAD" > "$STAGE/run.lock/runner.$SHP"; termshell
ck J2i "registro do runner só com o pid (formato sem a hora de início) de um processo MORTO: a trava é solta" eval '[ ! -e "$STAGE/run.lock" ]'
kill "$RP" 2>/dev/null; swait "$RP"

# ---- J3: a devolução da pasta tirada por engano. A julga a órfã DEAD; B julga a MESMA e toma a trava no meio; A tira a pasta de B e a devolve
j3() { reset; mklock "$DEAD $SST\n"; echo "$DEAD" > "$T/race.pid"; for a in "$@"; do : > "$T/$a"; done
  HOME="$H16" bash "$T/sess.sh" < /dev/null > "$T/outA" 2>&1; ARC=$?; BP=$(cat "$T/B.pid" 2>/dev/null); }
nonest() { [ -z "$(find "$STAGE/run.lock" -mindepth 1 -maxdepth 1 -name 'run.lock.stale.*' 2>/dev/null)" ]; }
j3 restore.arm
ck J3a "a devolução não aninha a pasta tirada dentro de um run.lock recriado (o dublê de mv recria o run.lock no vão do mv da pasta; sem esse mv no conserto o caso mede só que nada se aninha: o rmdir do dono novo falharia)" nonest
ck J3a2 "...e A não vira dona (nenhum lock=mine)" eval '! grep -q "lock=mine" "$T/outA"'
kill -9 "$BP" 2>/dev/null
j3 race.runner
ck J3b "sem 3º contendor: a pasta de B volta inteira (registro e registro do runner), A sai ocupada com o dono certo e não sobra run.lock.stale.*" eval 'grep -q "^GTN-M16-PRE .* lock=busy py=[a-z]* owner=$BP\$" "$T/outA" && [ "$(cut -d" " -f1 "$STAGE/run.lock/pid")" = "$BP" ] && [ -s "$STAGE/run.lock/runner.$BP" ] && [ -z "$(find "$STAGE" -maxdepth 1 -name "run.lock.stale.*")" ]'
kill -9 "$BP" 2>/dev/null
j3 after.arm
ck J3c "C recria run.lock logo depois de A tirar a pasta de B: o registro de C fica intacto, nada é aninhado e A sai erro=lock, sem virar dona" eval '[ -e "$T/after.fired" ] && [ "$(cut -d" " -f1 "$STAGE/run.lock/pid")" = "$SL" ] && nonest && grep -q "^GTN-M16-PRE erro=lock\$" "$T/outA"'
kill -9 "$BP" 2>/dev/null
j3 restore.fail
ck J3d "a devolução não consegue mover o conteúdo: A sai erro=lock (não vira dona) e a pasta de B fica em run.lock.stale.<pid>, com o registro dele, para diagnóstico" eval 'grep -q "^GTN-M16-PRE erro=lock\$" "$T/outA" && grep -q "^$BP " "$STAGE"/run.lock.stale.*/pid'
kill -9 "$BP" 2>/dev/null

# ---- J4: o registro do runner só vale com a hora de início (o ps mudo na hora de gravar não pode deixar só o pid)
reset; : > "$T/ps.mute"; run
ck J4a "ps mudo na hora de gravar o registro do runner: 98 com o motivo na última linha e o runner NÃO roda" eval '[ "$RC" = 98 ] && [ ! -e "$T/py.seen" ] && last | grep -q "^GTN-M16: .*hora de início do runner"'
ck J4b "...e a trava é solta (o shell sai, o runner nunca nasceu)" eval '[ ! -e "$STAGE/run.lock" ]'
reset; TZ=JST-9 startlot; RREC=$(cat "$STAGE/run.lock/runner.$SHP" 2>/dev/null); RSTART=$(pstart "$RP"); termshell; kill "$RP" 2>/dev/null; swait "$RP"
ck J4d "com TZ=JST-9 no ambiente do lote o registro do runner segue em UTC: a mesma string que o ps da leitura dá com TZ=UTC fixado (a do pstart deste teste)" eval '[ -n "$RSTART" ] && [ "$RREC" = "$RP $RSTART" ]'

{ kill "$SL"; wait "$SL"; } 2>/dev/null   # o bash 3.2 avisa «Terminated» ao colher o sleeper: antes do RESULTADO, para ele ser a ÚLTIMA linha em qualquer bash
echo "---"; echo "RESULTADO falhas=$f de $n:${ids:- nenhuma}"; [ "$f" = 0 ]
