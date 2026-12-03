#!/usr/bin/env bash
# hqswap-local.selftest.sh (ga-ke5w2ie.26) — teste hermético do modo LOCAL do hqswap.sh (HQSWAP_WHERE=local):
# o `dolt gc --full` do hq roda no próprio mini 64, sem a viagem de ida e volta ao nó Hetzner.
#
# ## Contents
# - O que cobre · Como roda
#
# O que cobre: o contrato de HQSWAP_WHERE (valor inválido = uso errado, nada é tocado); as quatro funções puras do modo
# local (espaço em disco, impressão digital do hq parado, pico de RAM lido do `time` e a opção do `time` desta máquina),
# todas com o terceiro estado («não sei» nunca vira 0 nem «ok»); e a janela inteira de `hqswap.sh rehearsal` com um Dolt DE
# VERDADE numa cópia descartável: caminho feliz (contagens e HEAD iguais, GC e fsck na CÓPIA, hq.old byte a byte, tempo e RAM
# registrados), flatten, cópia velha realinhada, cada falha ANTES da troca deixando o hq intacto (exit 10) e a falha DEPOIS
# dela deixando o Dolt parado (exit 20); mais a regressão do modo nó (o padrão), que segue indo ao ssh/rsync.
#
# Como roda: sem rede e sem launchctl. O servidor do Dolt é de mentira: o `dolt` do PATH de teste passa tudo ao dolt real e
# transforma `--host/--port` em CLI sobre o diretório do banco, só «respondendo» com o servidor de pé. lifecycle, flock, lsof, time
# e ssh são de mentira; df, mv e rsync são wrappers que passam ao real, salvo quando um arquivo-controle pede a falha. Os controles
# são ARQUIVOS (o lifecycle roda sob `env -i`, sem herdar env).
# Precisa do dolt real no PATH, como os casos de flatten do hqswap.selftest.sh.
set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SCRIPT="${HQSWAP_SCRIPT_PATH:-$SCRIPT_DIR/hqswap.sh}"

PASS=0; FAIL=0
ok()   { PASS=$((PASS+1)); printf 'ok   - %s\n' "$1"; }
nope() { FAIL=$((FAIL+1)); printf 'FAIL - %s\n' "$1"; }
check() { local d="$1"; shift; if "$@"; then ok "$d"; else nope "$d"; fi; }
fin() { echo; echo "hqswap-local.selftest: $PASS ok, $FAIL FAIL"; [ "$FAIL" -eq 0 ]; }

# sem o modo local no script não há o que testar: falha já, em vez de rodar a janela inteira contra o código velho
if ! grep -q 'HQSWAP_WHERE' "$SCRIPT"; then nope "hqswap.sh não conhece HQSWAP_WHERE (modo local)"; fin; exit $?; fi

WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
fn_of() { sed -n "/^$1() {/,/^}/p" "$SCRIPT"; }
for f in local_space_ok maxrss_mb time_flag src_fingerprint; do
  fn_of "$f" > "$WORK/f-$f.sh"
  [ -s "$WORK/f-$f.sh" ] && ok "$f existe em hqswap.sh" || nope "$f não existe em hqswap.sh"
done

echo "── contrato de HQSWAP_WHERE ──"
OUT=$(HQSWAP_WHERE=nuvem HQSWAP_C="$WORK/nada" bash "$SCRIPT" rehearsal 2>&1); RCW=$?
check "valor inválido: sai 2 com a mensagem (rc=$RCW)" sh -c "[ $RCW = 2 ] && printf '%s' '$OUT' | grep -q 'HQSWAP_WHERE tem de ser node ou local'"

echo "── local_space_ok (cópia de trabalho + pico do GC + 2 GB de folga) ──"
sp() { bash -c ". '$WORK/f-local_space_ok.sh'; local_space_ok \"\$1\" \"\$2\"" _ "$1" "$2"; }
sp 1000 2099152; check "1000 KB com 2099152 livres (2x + 2 GB exatos): cabe"        test $? = 0
sp 1000 2099151; check "1000 KB com 2099151 livres (1 KB a menos): não cabe"        test $? = 1
sp 0 2097152;    check "hq de 0 KB com 2 GB exatos: cabe"                             test $? = 0
sp "" 99999999;  check "tamanho do hq vazio = não sei: recusa"                        test $? = 1
sp 1000 "";      check "livre vazio = não sei: recusa"                                test $? = 1
sp abc 99999999; check "tamanho que não é número: recusa"                             test $? = 1
sp 1000 -5;      check "livre negativo: recusa"                                       test $? = 1
sp 1e3 99999999; check "notação científica: recusa"                                   test $? = 1
# por SAÍDA, não só pelo rc: sem a guarda de número o erro aritmético derruba o comando e o `|| echo RECUSADO` nunca roda (bash 3.2 e 5.2)
spo() { bash -c ". '$WORK/f-local_space_ok.sh'; local_space_ok \"\$1\" \"\$2\" || echo RECUSADO; echo FIM" _ "$1" "$2" 2>/dev/null | tr '\n' ' '; }
for v in "" abc 1e3 -5; do check "tamanho do hq [$v] ilegível: recusa E o resto da linha roda"  test "$(spo "$v" 99999999)" = "RECUSADO FIM "; done
check "zero à esquerda é decimal (08 KB, nunca octal): cabe, sem recusa e sem erro"    test "$(spo 08 99999999)" = "FIM "

echo "── maxrss_mb (relatório do time: BSD/macOS em bytes, GNU em kbytes) ──"
mr() { bash -c ". '$WORK/f-maxrss_mb.sh'; maxrss_mb \"\$1\"" _ "$1"; }
printf '        1.00 real         0.50 user         0.10 sys\n   209715200  maximum resident set size\n           0  average shared memory size\n' > "$WORK/t-bsd"
printf '\tCommand being timed: "dolt gc"\n\tMaximum resident set size (kbytes): 204800\n\tMinor (reclaiming a frame) page faults: 10\n' > "$WORK/t-gnu"
printf '           0  maximum resident set size\n' > "$WORK/t-zero"
printf '         abc  maximum resident set size\n' > "$WORK/t-abc"
printf 'nada que o time escreveria\n' > "$WORK/t-outro"; : > "$WORK/t-vazio"
check "BSD: 209715200 bytes = 200 MB"                       test "$(mr "$WORK/t-bsd")" = "200 MB"
check "GNU: 204800 kbytes = 200 MB"                         test "$(mr "$WORK/t-gnu")" = "200 MB"
check "valor 0 é leitura quebrada: '?', nunca 0 MB"         test "$(mr "$WORK/t-zero")" = "?"
check "valor que não é número: '?'"                         test "$(mr "$WORK/t-abc")" = "?"
check "arquivo sem a linha: '?'"                            test "$(mr "$WORK/t-outro")" = "?"
check "arquivo vazio: '?'"                                  test "$(mr "$WORK/t-vazio")" = "?"
check "arquivo ausente: '?'"                                test "$(mr "$WORK/nao-existe/t")" = "?"

echo "── time_flag (opção do time desta máquina: -l BSD, -v GNU) ──"
mktime() { printf '#!/bin/sh\n[ "$1" = "%s" ] || exit 1\nshift; [ "$1" = -o ] && shift 2; exec "$@"\n' "$2" > "$1"; chmod +x "$1"; }
tflag() { TIMEBIN="$1" bash -c ". '$WORK/f-time_flag.sh'; time_flag" 2>/dev/null; }
mktime "$WORK/time-l" -l; mktime "$WORK/time-v" -v; mktime "$WORK/time-n" nenhuma
check "só aceita -l: imprime -l"                            test "$(tflag "$WORK/time-l")" = "-l"
check "só aceita -v: imprime -v"                            test "$(tflag "$WORK/time-v")" = "-v"
tflag "$WORK/time-n" >/dev/null; RT=$?
check "não aceita nenhuma: sai ≠ 0 e não imprime nada"      sh -c "[ $RT != 0 ] && [ -z \"\$(TIMEBIN='$WORK/time-n' bash -c \". '$WORK/f-time_flag.sh'; time_flag\" 2>/dev/null)\" ]"
tflag "$WORK/nao-existe/time" >/dev/null; RT=$?
check "binário ausente: sai ≠ 0"                            test "$RT" != 0

echo "── src_fingerprint (hq parado: nº de arquivos, bytes e cksum do manifest) ──"
FPD="$WORK/fp"; mkdir -p "$FPD/hq/.dolt/noms"; printf 'm1\n' > "$FPD/hq/.dolt/noms/manifest"; printf 'dados\n' > "$FPD/hq/.dolt/noms/tabela"
fp() { D="$1" DB=hq bash -c ". '$WORK/f-src_fingerprint.sh'; src_fingerprint" 2>/dev/null; }
FP1=$(fp "$FPD"); FP2=$(fp "$FPD")
check "duas leituras do mesmo hq dão a mesma impressão ($FP1)" test -n "$FP1" -a "$FP1" = "$FP2"
printf 'mais\n' > "$FPD/hq/.dolt/noms/outra"
check "arquivo novo muda a impressão"                       test "$(fp "$FPD")" != "$FP1"
rm -f "$FPD/hq/.dolt/noms/outra"
check "tirar o arquivo novo volta à impressão antiga (e ela não é vazia)" test -n "$FP1" -a "$(fp "$FPD")" = "$FP1"
printf 'x' >> "$FPD/hq/.dolt/noms/tabela"
check "um byte a mais num arquivo (mesmo nº de arquivos, mesmo manifest) muda a impressão" test -n "$FP1" -a "$(fp "$FPD")" != "$FP1"
printf 'dados\n' > "$FPD/hq/.dolt/noms/tabela"
: > "$FPD/hq/.dolt/noms/vazio"
check "um arquivo VAZIO a mais (mesmos bytes, mesmo manifest) muda a impressão: só a contagem vê" test -n "$FP1" -a "$(fp "$FPD")" != "$FP1"
rm -f "$FPD/hq/.dolt/noms/vazio"
printf 'm2\n' > "$FPD/hq/.dolt/noms/manifest"
check "manifest mudado (mesmo tamanho) muda a impressão"    test "$(fp "$FPD")" != "$FP1"
printf 'm1\n' > "$FPD/hq/.dolt/noms/manifest"; rm -f "$FPD/hq/.dolt/noms/tabela"
check "arquivo a menos muda a impressão"                    test "$(fp "$FPD")" != "$FP1"
rm -f "$FPD/hq/.dolt/noms/manifest"; fp "$FPD" >/dev/null; RF=$?
check "sem manifest: sai ≠ 0 e não imprime nada"            sh -c "[ $RF != 0 ] && [ -z \"\$(D='$FPD' DB=hq bash -c \". '$WORK/f-src_fingerprint.sh'; src_fingerprint\" 2>/dev/null)\" ]"
fp "$WORK/nao-existe" >/dev/null; RF=$?
check "hq ausente: sai ≠ 0"                                 test "$RF" != 0

REAL_DOLT=$(command -v dolt || true); REAL_DF=$(command -v df); REAL_MV=$(command -v mv); REAL_RSYNC=$(command -v rsync)
if [ -z "$REAL_DOLT" ]; then nope "dolt não está no PATH — a janela inteira não rodou (não é verde)"; fin; exit $?; fi
export DOLT_ROOT_PATH="$WORK/doltroot"; mkdir -p "$DOLT_ROOT_PATH"
dolt config --global --add user.name selftest >/dev/null; dolt config --global --add user.email selftest@example.invalid >/dev/null

# modelo do hq: 4 tabelas (2 versionadas, 2 ignoradas como as wisps do hq: o que não está commitado vive SÓ nelas, e o passo 12
# confere as versionadas AS OF o HEAD), 5 commits além do init; cada cena copia
TPL="$WORK/tpl/hq"; mkdir -p "$TPL"
( cd "$TPL" && dolt init >/dev/null &&
  dolt sql -q "insert into dolt_ignore values ('wisps', true), ('events', true); create table issues (id int primary key, t varchar(40)); create table comments (id int primary key, t varchar(40)); create table wisps (id int primary key); create table events (id int primary key)" >/dev/null &&
  dolt add -A >/dev/null && dolt commit -m c1 >/dev/null &&
  for i in 1 2 3 4; do dolt sql -q "insert into issues values ($i,'v$i'); insert into comments values ($i,'c$i'); update issues set t='x$i' where id=1" >/dev/null && dolt commit -am "c$i" >/dev/null || exit 1; done &&
  dolt sql -q "insert into wisps values (1),(2); insert into events values (1)" >/dev/null ) </dev/null \
  || { nope "setup: não montei o hq-modelo"; fin; exit $?; }
counts_of() { ( cd "$1" && printf 'HEAD %s\n' "$(dolt sql -r csv -q 'select commit_hash from dolt_log limit 1' </dev/null | tail -1)"
  for t in issues comments wisps events; do printf '%s %s\n' "$t" "$(dolt sql -r csv -q "select count(*) from \`$t\`" </dev/null | tail -1)"; done ); }
ncommits() { ( cd "$1" && dolt sql -r csv -q 'select count(*) from dolt_log' </dev/null | tail -1 ); }

# stub <nome>: grava $BINS/<nome> (sh) com os caminhos da cena embutidos; o corpo vem do stdin
stub() {
  { printf '#!/bin/sh\nCTL="%s"; D="%s"; X="%s"; REAL="%s"; REALDF="%s"; REALMV="%s"; REALRSYNC="%s"\n' "$CTL" "$C/.beads/dolt" "$C/.hqswap" "$REAL_DOLT" "$REAL_DF" "$REAL_MV" "$REAL_RSYNC"; cat; } > "$BINS/$1"
  chmod +x "$BINS/$1"
}
# mkscene <nome> [no]: cidade de teste com o hq copiado do modelo, a pasta de controle e o PATH de mentira;
# "no" faz ssh e rsync responderem (regressão do modo nó)
mkscene() {
  SC="$WORK/$1"; C="$SC/city"; CTL="$SC/ctl"; BINS="$SC/bin"
  mkdir -p "$C/.beads/dolt" "$C/.gc/runtime/packs/dolt" "$C/.hqswap" "$CTL" "$BINS"
  cp -R "$TPL" "$C/.beads/dolt/hq" && : > "$CTL/server.up"
  stub dolt <<'EOF'
case "$1" in
  --host)  # servidor de mentira: só responde com o servidor "de pé"; vira CLI sobre o diretório do banco
    [ -e "$CTL/server.up" ] || { echo "dial tcp: connection refused" >&2; exit 1; }
    [ -e "$CTL/live-mente" ] && case "$*" in *"as of"*) printf 'count(*)\n999\n'; exit 0 ;; esac
    while [ $# -gt 0 ]; do case "$1" in --host|--port|-u|-p|--use-db) shift 2 ;; --no-tls) shift ;; *) break ;; esac; done
    cd "$D/hq" || exit 1
    exec "$REAL" "$@" ;;
  gc)
    echo "gc $PWD" >> "$CTL/events.log"
    [ -e "$CTL/gc-falha" ] && { echo "gc simulado: falhou" >&2; exit 1; }
    "$REAL" "$@" || exit $?
    [ -e "$CTL/gc-apaga-linha" ] && "$REAL" sql -q "delete from issues where id=1" >/dev/null
    [ -e "$CTL/gc-mexe-no-original" ] && echo x >> "$D/hq/.dolt/noms/manifest"
    [ -e "$CTL/gc-abre-hq" ] && : > "$CTL/dolt-aberto"
    exit 0 ;;
  fsck)
    echo "fsck $PWD" >> "$CTL/events.log"
    [ -e "$CTL/fsck-falha" ] && { echo "fsck simulado: sujo" >&2; exit 1; }
    exec "$REAL" "$@" ;;
esac
exec "$REAL" "$@"
EOF
  stub flock <<'EOF'
shift; exec "$@"
EOF
  stub lsof <<'EOF'
case "$1" in
  +D) [ -e "$CTL/dolt-aberto" ] && printf 'COMMAND PID USER FD TYPE DEVICE SIZE/OFF NODE NAME\ndolt 999 u 3r REG 1,1 0 1 %s/x\n' "$2"; exit 0 ;;
  -a) exit 0 ;;
esac
pid=$(cat "$X/holder.pid" 2>/dev/null)
if [ -n "$pid" ] && kill -0 "$pid" 2>/dev/null; then
  echo 'COMMAND PID USER FD TYPE DEVICE SIZE/OFF NODE NAME'
  for f in "$@"; do echo "sh $pid u 3r REG 1,1 0 1 $f"; done
fi
exit 0
EOF
  stub time <<'EOF'
mode=$(cat "$CTL/time-mode" 2>/dev/null); [ -n "$mode" ] || mode=bsd
case "$mode:$1" in bsd:-l|gnu:-v|lixo:-l) ;; *) exit 1 ;; esac
f=$1; shift
out=/dev/stderr; [ "$1" = -o ] && { out=$2; shift 2; }
"$@"; rc=$?
if [ "$mode" = lixo ]; then echo "nada util" > "$out"
elif [ "$f" = -l ]; then printf '        1.00 real         0.50 user         0.10 sys\n   209715200  maximum resident set size\n' > "$out"
else printf '\tMaximum resident set size (kbytes): 204800\n' > "$out"; fi
exit $rc
EOF
  stub df <<'EOF'
if [ -e "$CTL/df-pouco" ]; then printf 'Filesystem 1K-blocks Used Available Capacity Mounted on\nx 1000 900 100 90%% /\n'; exit 0; fi
exec "$REALDF" "$@"
EOF
  stub mv <<'EOF'
echo "$*" >> "$CTL/mv.calls"
if [ -e "$CTL/mv-falha-work" ]; then case "$*" in *hq.work*) echo "mv simulado: falhou" >&2; exit 1 ;; esac; fi
exec "$REALMV" "$@"
EOF
  stub ssh <<'EOF'
echo "$*" >> "$CTL/ssh.calls"
[ -e "$CTL/ssh-ok" ] || exit 1
echo x
EOF
  stub lifecycle.sh <<'EOF'
echo "$1" >> "$CTL/lifecycle.calls"
case "$1" in
  stop) rm -f "$CTL/server.up"; exit 0 ;;
  start) : > "$CTL/server.up"; exit 0 ;;
esac
exit 2
EOF
  # rsync: passa ao real; com rsync-corrompe, DEPOIS de copiar suja o manifest do destino (a cópia sai diferente do hq parado)
  stub rsync <<'EOF'
case "$*" in
  *--dry-run*) ;;
  *) if [ -e "$CTL/rsync-corrompe" ]; then "$REALRSYNC" "$@"; rc=$?; for a in "$@"; do d=$a; done; echo x >> "$d/.dolt/noms/manifest"; exit $rc; fi ;;
esac
exec "$REALRSYNC" "$@"
EOF
  if [ "${2:-}" = no ]; then
    : > "$CTL/ssh-ok"
    stub rsync <<'EOF'
echo "$*" >> "$CTL/rsync.calls"
exit 0
EOF
  fi
  CK0=$(cksum < "$C/.beads/dolt/hq/.dolt/noms/manifest"); counts_of "$C/.beads/dolt/hq" > "$SC/antes.txt"
}
# runhq <modo> [VAR=valor...]: roda o hqswap.sh na cena; saída em $SC/out.log, status em RC
runhq() {
  local mode="$1"; shift
  ( env PATH="$BINS:$PATH" HQSWAP_C="$C" HQSWAP_LIFECYCLE="$BINS/lifecycle.sh" HQSWAP_PORT=4242 HQSWAP_TIME="$BINS/time" \
      HQSWAP_VERSIONED="issues comments" HQSWAP_IGNORED="wisps events" "$@" bash "$SCRIPT" "$mode" ) > "$SC/out.log" 2>&1
  RC=$?
}
# endscene: solta o holder (que fica de pé quando a janela morre depois da troca) e manda os vigias pararem
endscene() { touch "$C/.hqswap/release" "$C/.hqswap/stop-watch"; local p; p=$(cat "$C/.hqswap/holder.pid" 2>/dev/null); [ -n "$p" ] && kill "$p" 2>/dev/null; return 0; }
orig_intact() { [ "$(cksum < "$C/.beads/dolt/hq/.dolt/noms/manifest")" = "$CK0" ] && [ ! -e "$C/.hqswap/hq.old" ]; }
calls() { tr '\n' ' ' < "$CTL/lifecycle.calls" 2>/dev/null; }

echo "── janela local: caminho feliz ──"
mkscene feliz
runhq rehearsal HQSWAP_WHERE=local
check "sai 0 ($(tail -1 "$SC/out.log"))"                                     test "$RC" = 0
counts_of "$C/.beads/dolt/hq" > "$SC/depois.txt"
check "o hq no lugar tem as MESMAS contagens e o MESMO HEAD de antes"          diff "$SC/antes.txt" "$SC/depois.txt"
check "o hq antigo ficou em .hqswap/hq.old, byte a byte (manifest igual)"      test "$(cksum < "$C/.hqswap/hq.old/.dolt/noms/manifest" 2>/dev/null)" = "$CK0"
check "a cópia de trabalho foi para o lugar (hq.work não existe mais)"         test ! -e "$C/.hqswap/hq.work"
check "o GC rodou na CÓPIA (hq.work), nunca no hq parado"                      grep -q -F -x "gc $C/.hqswap/hq.work" "$CTL/events.log"
check "o fsck rodou na cópia, depois do GC"                                    sh -c "tr '\n' ' ' < '$CTL/events.log' | grep -q -F 'gc $C/.hqswap/hq.work fsck $C/.hqswap/hq.work'"
check "medidas: GC com tempo e pico de RAM (200 MB do time de mentira)"        grep -q '^gc: [0-9]* s, pico de RAM 200 MB, rc 0$' "$C/.hqswap/medidas.txt"
check "medidas: fsck idem"                                                     grep -q '^fsck: [0-9]* s, pico de RAM 200 MB, rc 0$' "$C/.hqswap/medidas.txt"
check "o log do operador diz o tempo e a RAM do GC"                            sh -c "grep -q 'gc local: [0-9]* s, pico de RAM 200 MB' '$SC/out.log'"
check "nenhum ssh: o modo local não sai da máquina"                            test ! -e "$CTL/ssh.calls"
check "Dolt parado uma vez e religado uma vez, nessa ordem"                    test "$(calls)" = "stop start "
check "servidor de pé no fim"                                                  test -e "$CTL/server.up"
check "o log registra o hq novo no lugar e o antigo guardado"                  sh -c "grep -q '11 hq novo no lugar' '$SC/out.log' && grep -q 'hq.old ainda em' '$SC/out.log' && tail -1 '$SC/out.log' | grep -q '=== fim OK'"
endscene

echo "── janela local: relatório do time em formato GNU, sem time e com lixo ──"
mkscene gnu; echo gnu > "$CTL/time-mode"; runhq rehearsal HQSWAP_WHERE=local
check "time GNU (-v): sai 0 e a RAM sai igual (200 MB)"                        sh -c "[ $RC = 0 ] && grep -q '^gc: [0-9]* s, pico de RAM 200 MB, rc 0\$' '$C/.hqswap/medidas.txt'"
endscene
mkscene semtime; echo nenhum > "$CTL/time-mode"; echo '   999999999999  maximum resident set size' > "$C/.hqswap/time-gc.txt"; runhq rehearsal HQSWAP_WHERE=local
check "sem time utilizável (e com um relatório velho largado lá): o GC roda e a janela fecha (sai 0), RAM '?' e não 0" sh -c "[ $RC = 0 ] && grep -q '^gc: [0-9]* s, pico de RAM ?, rc 0\$' '$C/.hqswap/medidas.txt' && ! grep -q 'pico de RAM 0' '$C/.hqswap/medidas.txt'"
endscene
mkscene lixo; echo lixo > "$CTL/time-mode"; runhq rehearsal HQSWAP_WHERE=local
check "relatório do time ilegível: idem, RAM '?' e a janela fecha"             sh -c "[ $RC = 0 ] && grep -q '^gc: [0-9]* s, pico de RAM ?, rc 0\$' '$C/.hqswap/medidas.txt'"
endscene

echo "── janela local: flatten (HQSWAP_FLATTEN=1) ──"
mkscene achata; runhq rehearsal HQSWAP_WHERE=local HQSWAP_FLATTEN=1
check "sai 0 ($(tail -1 "$SC/out.log"))"                                     test "$RC" = 0
check "o histórico virou no máximo 2 commits (tinha $(ncommits "$TPL"); ficou $(ncommits "$C/.beads/dolt/hq"))" test "$(ncommits "$C/.beads/dolt/hq")" -le 2
counts_of "$C/.beads/dolt/hq" | grep -v '^HEAD ' > "$SC/depois-rows.txt"; grep -v '^HEAD ' "$SC/antes.txt" > "$SC/antes-rows.txt"
check "as contagens de tabela seguem iguais (o HEAD muda de propósito)"        diff "$SC/antes-rows.txt" "$SC/depois-rows.txt"
check "o histórico completo fica no hq.old DESTA máquina (não no MacBook)"     sh -c "grep -q 'só em .*hq.old' '$SC/out.log' && ! grep -q 'MacBook' '$SC/out.log'"
check "o flatten.log (que roda na cópia) também não manda o histórico para o MacBook" sh -c "grep -q 'branches antes' '$C/.hqswap/flatten.log' && ! grep -q 'MacBook' '$C/.hqswap/flatten.log'"
check "o hq.old é o original: manifest igual e histórico inteiro"              sh -c "[ \"\$(cksum < '$C/.hqswap/hq.old/.dolt/noms/manifest')\" = '$CK0' ] && [ \"\$(cd '$C/.hqswap/hq.old' && dolt sql -r csv -q 'select count(*) from dolt_log' </dev/null | tail -1)\" = '$(ncommits "$TPL")' ]"
endscene

echo "── janela local: cópia de trabalho velha (de uma janela que abortou) é realinhada ──"
mkscene velha
cp -R "$TPL" "$C/.hqswap/hq.work"; ( cd "$C/.hqswap/hq.work" && dolt sql -q "insert into issues values (555,'velho')" </dev/null >/dev/null ); echo lixo > "$C/.hqswap/hq.work/lixo.txt"
runhq rehearsal HQSWAP_WHERE=local
check "sai 0 apesar do hq.work velho ($(tail -1 "$SC/out.log"))"             test "$RC" = 0
counts_of "$C/.beads/dolt/hq" > "$SC/depois.txt"
check "houve troca (hq.old tem o original) e o hq novo tem as contagens do hq PARADO, não as da cópia velha" sh -c "[ \"\$(cksum < '$C/.hqswap/hq.old/.dolt/noms/manifest' 2>/dev/null)\" = '$CK0' ] && diff '$SC/antes.txt' '$SC/depois.txt' >/dev/null"
check "houve troca e o hq novo não carrega arquivo da cópia velha"             sh -c "[ -d '$C/.hqswap/hq.old' ] && [ ! -e '$C/.beads/dolt/hq/lixo.txt' ]"
endscene

echo "── janela local: falhas ANTES da troca deixam o hq intacto (exit 10) ──"
mkscene gcfalha; : > "$CTL/gc-falha"; runhq rehearsal HQSWAP_WHERE=local
check "dolt gc falha: sai 10 com a mensagem do modo local ($RC)"              sh -c "[ $RC = 10 ] && grep -q 'dolt gc local falhou' '$SC/out.log'"
check "o hq parado segue intacto e sem hq.old"                                 orig_intact
check "o Dolt foi parado e religado (stop start) e está de pé"                 sh -c "[ \"\$(tr '\n' ' ' < '$CTL/lifecycle.calls')\" = 'stop start ' ] && [ -e '$CTL/server.up' ]"
check "a medida do GC que falhou foi registrada com rc 1"                      grep -q '^gc: [0-9]* s, pico de RAM 200 MB, rc 1$' "$C/.hqswap/medidas.txt"
endscene
mkscene apaga; : > "$CTL/gc-apaga-linha"; runhq rehearsal HQSWAP_WHERE=local
check "contagem muda no GC: sai 10 ($RC), diz 'mudaram com o GC' e o hq fica intacto" sh -c "[ $RC = 10 ] && grep -q 'mudaram com o GC' '$SC/out.log'"
check "o hq parado segue intacto e sem hq.old"                                 orig_intact
endscene
mkscene fsck; : > "$CTL/fsck-falha"; runhq rehearsal HQSWAP_WHERE=local
check "fsck sujo: sai 10 ($RC), diz 'fsck sujo' e o hq fica intacto"          sh -c "[ $RC = 10 ] && grep -q 'fsck sujo' '$SC/out.log'"
check "o hq parado segue intacto e sem hq.old"                                 orig_intact
endscene
mkscene mexeu; : > "$CTL/gc-mexe-no-original"; runhq rehearsal HQSWAP_WHERE=local
check "alguém escreve no hq parado depois da cópia: sai 10 ($RC) e diz 'mudou desde a cópia'" sh -c "[ $RC = 10 ] && grep -q 'mudou desde a cópia' '$SC/out.log'"
check "NÃO trocou: sem hq.old, a cópia de trabalho segue lá e o hq parado ainda tem a escrita estranha" sh -c "[ ! -e '$C/.hqswap/hq.old' ] && [ -d '$C/.hqswap/hq.work' ] && [ \"\$(cksum < '$C/.beads/dolt/hq/.dolt/noms/manifest')\" != '$CK0' ]"
endscene
mkscene abriu; : > "$CTL/gc-abre-hq"; runhq rehearsal HQSWAP_WHERE=local
check "um processo dolt abre o hq parado durante a janela: sai 10 ($RC) e o passo 11 não troca" sh -c "[ $RC = 10 ] && grep -q 'processo dolt abriu o hq antes da troca' '$SC/out.log'"
check "o hq parado segue intacto e sem hq.old"                                 orig_intact
endscene
mkscene copiaruim; : > "$CTL/rsync-corrompe"; runhq rehearsal HQSWAP_WHERE=local
check "a cópia de trabalho sai diferente do hq parado: sai 10 ($RC) com 'não confere' e SEM rodar o GC" sh -c "[ $RC = 10 ] && grep -q 'cópia de trabalho não confere com o hq parado' '$SC/out.log' && ! grep -q '^gc ' '$CTL/events.log' 2>/dev/null"
check "o hq parado segue intacto e sem hq.old"                                 orig_intact
endscene
mkscene semmanifest; rm -f "$C/.beads/dolt/hq/.dolt/noms/manifest"; runhq rehearsal HQSWAP_WHERE=local
check "hq parado sem manifest (não há impressão a guardar): sai 10 ($RC) com 'não consegui ler o hq parado', sem GC" sh -c "[ $RC = 10 ] && grep -q 'não consegui ler o hq parado' '$SC/out.log' && ! grep -q '^gc ' '$CTL/events.log' 2>/dev/null"
endscene
mkscene disco; : > "$CTL/df-pouco"; runhq rehearsal HQSWAP_WHERE=local
check "pouco disco: sai 2 ($RC) com a conta na mensagem"                       sh -c "[ $RC = 2 ] && grep -q 'pouco disco' '$SC/out.log'"
check "nada foi tocado: Dolt nem foi parado e não há cópia de trabalho"        sh -c "[ ! -e '$CTL/lifecycle.calls' ] && [ ! -e '$C/.hqswap/hq.work' ]"
endscene
mkscene semdolt; runhq rehearsal HQSWAP_WHERE=local HQSWAP_LOCAL_DOLT="$WORK/nao-existe/dolt"
check "dolt que não existe: sai 2 ($RC) antes de parar o Dolt"                 sh -c "[ $RC = 2 ] && grep -q 'dolt não achado' '$SC/out.log' && [ ! -e '$CTL/lifecycle.calls' ]"
endscene

mkscene elo; mkdir "$SC/alheio"; echo precioso > "$SC/alheio/arquivo"; ln -s "$SC/alheio" "$C/.hqswap/hq.work"; runhq rehearsal HQSWAP_WHERE=local
check "hq.work que é um link: sai 2 ($RC) antes de qualquer rsync --delete"    sh -c "[ $RC = 2 ] && grep -q 'é um link ou não é uma pasta' '$SC/out.log'"
check "nada foi tocado: o destino do link segue intacto e o Dolt nem foi parado" sh -c "[ \"\$(cat '$SC/alheio/arquivo')\" = precioso ] && [ \"\$(ls '$SC/alheio' | wc -l | tr -d ' ')\" = 1 ] && [ ! -e '$CTL/lifecycle.calls' ]"
endscene

echo "── janela local: falha DEPOIS da troca deixa o Dolt parado (exit 20) ──"
mkscene irrev; : > "$CTL/mv-falha-work"; runhq rehearsal HQSWAP_WHERE=local
check "mv da cópia para o lugar falha: sai 20 ($RC)"                           sh -c "[ $RC = 20 ] && grep -q 'depois do irreversível' '$SC/out.log'"
check "o Dolt segue PARADO (só stop) e o hq antigo está inteiro em hq.old"     sh -c "[ \"\$(tr '\n' ' ' < '$CTL/lifecycle.calls')\" = 'stop ' ] && [ \"\$(cksum < '$C/.hqswap/hq.old/.dolt/noms/manifest')\" = '$CK0' ]"
check "o holder segue segurando (Dolt travado para a volta à mão)"             sh -c "p=\$(cat '$C/.hqswap/holder.pid') && kill -0 \$p"
endscene

mkscene liveruim; : > "$CTL/live-mente"; runhq rehearsal HQSWAP_WHERE=local
check "servidor novo com outra contagem no passo 12: sai 20 ($RC) e a mensagem manda ao hq.old desta máquina, não ao MacBook" sh -c "[ $RC = 20 ] && grep -q 'hq antigo em .*hq.old' '$SC/out.log' && ! grep -q 'MacBook' '$SC/out.log'"
check "e é verdade: o hq antigo está inteiro em hq.old e o Dolt segue de pé com o hq novo" sh -c "[ \"\$(cksum < '$C/.hqswap/hq.old/.dolt/noms/manifest')\" = '$CK0' ] && [ -e '$CTL/server.up' ]"
endscene

echo "── regressão: o modo nó (padrão) segue indo ao ssh/rsync ──"
mkscene no no; runhq rehearsal
check "sem HQSWAP_WHERE a cópia vai ao nó (rsync ... hetzner-teste:hqgc/seed/hq/)" grep -q -F ' hetzner-teste:hqgc/seed/hq/' "$CTL/rsync.calls"
check "o GC roda no nó pelo ssh, com o dolt do home do nó (~/hqgc/bin/dolt) e as mesmas opções" grep -q -F -x -- '-o BatchMode=yes hetzner-teste cd hqgc/seed/hq && ~/hqgc/bin/dolt gc --full --archive-level=0 --incremental-file-size=1073741824' "$CTL/ssh.calls"
check "nada local: sem hq.work, sem medidas.txt e nenhum gc no dolt local"     sh -c "[ ! -e '$C/.hqswap/hq.work' ] && [ ! -e '$C/.hqswap/medidas.txt' ] && ! grep -q '^gc ' '$CTL/events.log' 2>/dev/null"
check "o MacBook segue na conta do modo nó (a janela morre em 'MacBook não confere' com o ssh de mentira)" sh -c "[ $RC = 10 ] && grep -q 'MacBook não confere' '$SC/out.log'"
check "e a mensagem do passo 12 do modo nó segue mandando ao MacBook"         grep -q 'OLDAT="no MacBook"' "$SCRIPT"
endscene

fin
