#!/bin/bash
# delta-corte.selftest.sh — o teste de delta-corte.sh (ga-ke5w2ie.6 / ga-ke5w2ie.16). Sem rede e sem a máquina: ssh, rsync, launchctl, pgrep e hostname
# de MENTIRA num PATH temporário, HOME temporário; o mundo de cada caso é um diretório de estado (arquivos <chave>.out / <chave>.rc) que os falsos leem.
# Cada recusa tem um caso que fica VERMELHO se o guarda dela for tirado do script (prova: a bateria de mutantes no comentário da bead).
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"; SUT="${DELTA_CORTE_SH:-$HERE/delta-corte.sh}"
[ -f "$SUT" ] || { echo "FATAL: falta $SUT" >&2; exit 1; }
PASS=0; FAIL=0
ok() { PASS=$((PASS + 1)); printf '  ok: %s\n' "$1"; }
bad() { FAIL=$((FAIL + 1)); printf '  BAD: %s\n     %s\n' "$1" "$(printf '%s' "${2:-}" | tr '\n' ' ' | cut -c1-300)"; }
TMP="$(mktemp -d "${TMPDIR:-/tmp}/delta-corte-st.XXXXXX")"; trap 'rm -rf "$TMP"' EXIT
BIN="$TMP/bin"; mkdir -p "$BIN"
# o falso lê <chave>.out (ou o padrão) e sai com <chave>.rc (ou o padrão); ssh.down simula o ssh que não conecta
cat > "$BIN/ssh" <<'EOF'
#!/bin/bash
for c; do :; done; echo "ssh $c" >> "$ST/calls.log"
[ -f "$ST/ssh.down" ] && { echo "ssh: connect to host: Operation timed out" >&2; exit 255; }
em() { if [ -f "$ST/$1.out" ]; then cat "$ST/$1.out"; else printf '%b\n' "$2"; fi; exit "$(cat "$ST/$1.rc" 2>/dev/null || echo 0)"; }
case "$c" in
  *gui-ok*) em gui 'gui-ok' ;;
  'hostname -s') em host 'antigo' ;;
  *'launchctl list'*) n=$(( $(cat "$ST/ll.n" 2>/dev/null || echo 0) + 1 )); echo $n > "$ST/ll.n"
    if { [ -f "$ST/volta.em" ] && [ "$n" -ge "$(cat "$ST/volta.em")" ]; } || { [ -f "$ST/carregado.ate" ] && [ "$n" -le "$(cat "$ST/carregado.ate")" ]; }; then printf '{\n\t"PID" = 999;\n\t"Label" = "com.gastown.dolt-server";\n};\nrc=0\n'; exit 0; fi
    em ll 'Could not find service "com.gastown.dolt-server" in domain for port\nrc=113' ;;
  *'kill -0'*) em kill 'zsh:kill:1: kill 4242 failed: no such process\nrc=1' ;;
  *pgrep*) em pg 'rc=1' ;;
  *'find . -type f'*) em count '      10' ;;
  *) echo "ssh falso: comando desconhecido: $c" >&2; exit 97 ;;
esac
EOF
cat > "$BIN/rsync" <<'EOF'
#!/bin/bash
echo "rsync $*" >> "$ST/calls.log"; seco=0; for a; do [ "$a" = -n ] && seco=1; done
if [ "$seco" = 0 ]; then touch "$ST/aplicou"; [ -f "$ST/rs.falha" ] && { echo "rsync error: some files could not be transferred" >&2; exit 23; }; printf '>f+++++++ x\n'; exit 0; fi
case "$*" in *.beads/dolt/*) if [ -f "$ST/aplicou" ]; then cat "$ST/confer.out" 2>/dev/null; exit 0; fi ;; esac
[ -f "$ST/rsn.falha" ] && { echo "rsync: connection unexpectedly closed" >&2; exit 12; }
printf '>f+++++++ a\n>f+++++++ b\n'; exit 0
EOF
cat > "$BIN/launchctl" <<'EOF'
#!/bin/bash
echo "launchctl-local $*" >> "$ST/calls.log"
if [ -f "$ST/l_ll.out" ]; then cat "$ST/l_ll.out"; exit "$(cat "$ST/l_ll.rc" 2>/dev/null || echo 0)"; fi
echo 'Could not find service "com.gastown.dolt-server" in domain for port'; exit 113
EOF
cat > "$BIN/pgrep" <<'EOF'
#!/bin/bash
echo "pgrep-local $*" >> "$ST/calls.log"
[ -f "$ST/l_pg.out" ] && cat "$ST/l_pg.out"; [ -f "$ST/l_pg.rc" ] && exit "$(cat "$ST/l_pg.rc")"; [ -f "$ST/l_pg.out" ] && exit 0; exit 1
EOF
printf '#!/bin/bash\ncat "$ST/lhost" 2>/dev/null || echo novo\n' > "$BIN/hostname"
chmod +x "$BIN"/*

mundo() {   # <nome>: estado limpo, HOME com 12 arquivos no banco (≥ os 10 que o antigo diz ter)
  ST="$TMP/$1"; H="$ST/home"; mkdir -p "$H/gt/.gascity-gastown-hq/.beads/dolt/hq/.dolt/noms"
  i=0; while [ $i -lt 12 ]; do : > "$H/gt/.gascity-gastown-hq/.beads/dolt/hq/.dolt/noms/t$i"; i=$((i + 1)); done; : > "$ST/calls.log"
}
put() { printf '%b' "$2" > "$ST/$1"; }
roda() {   # [ENV=valor ...] -- <args>
  local envs=""; while [ $# -gt 0 ] && [ "$1" != -- ]; do envs="$envs $1"; shift; done; shift
  OUT="$(env PATH="$BIN:/usr/bin:/bin" HOME="$H" ST="$ST" TMPDIR="$ST" DELTA_SSH="$BIN/ssh" DELTA_RSYNC="$BIN/rsync" DELTA_LAUNCHCTL="$BIN/launchctl" \
    DELTA_PGREP="$BIN/pgrep" DELTA_ESPERA_S=0 DELTA_LOG="$ST/delta.log" $envs /bin/bash "$SUT" "$@" 2>&1)"; RC=$?
}
n_rsync() { grep -c '^rsync ' "$ST/calls.log"; }
n_real() { grep '^rsync ' "$ST/calls.log" | grep -vc -- ' -n ' ; }
caso() {   # <desc> <rc esperado> <texto esperado na saída> [rsync esperados]
  local w=""; [ "$RC" = "$2" ] || w="rc $RC (queria $2)"
  case "$OUT" in *"$3"*) ;; *) w="$w; falta «$3»" ;; esac
  [ -z "${4:-}" ] || [ "$(n_rsync)" = "$4" ] || w="$w; $(n_rsync) rsync (queria $4)"
  if [ -z "$w" ]; then ok "$1"; else bad "$1: $w" "$OUT"; fi
}
A="--origem athos@antigo.local --pid-dolt 4242"

echo "── uso"
mundo u1; roda -- --pid-dolt 4242; caso "sem --origem: rc 2, nenhum ssh" 2 "uso:" 0
mundo u2; roda -- --origem athos@antigo.local --pid-dolt abc; caso "PID que não é número: rc 2" 2 "não é um PID" 0
mundo u3; roda -- --origem athos@antigo.local --pid-dolt ""; caso "PID vazio (não sei): rc 2" 2 "" 0
mundo u4; roda DELTA_PASTAS=Library/LaunchAgents -- $A; caso "pasta dentro de Library recusada" 2 "recusada" 0
mundo u5; roda DELTA_PASTAS=../x -- $A; caso "pasta com .. recusada" 2 "recusada" 0
[ "$(grep -c '^ssh ' "$ST/calls.log")" = 0 ] && ok "uso errado não chama ssh" || bad "uso errado chamou ssh" "$(cat "$ST/calls.log")"

echo "── ensaio e aplicar (caminho feliz)"
mundo e1; roda -- $A; caso "ensaio: rc 0, 3 rsync todos com -n" 0 "itens copiaria" 3
[ "$(n_real)" = 0 ] && ok "ensaio não roda rsync sem -n" || bad "ensaio rodou rsync de verdade" "$(cat "$ST/calls.log")"
mundo a1; roda -- $A --aplicar; caso "aplicar: copiou as 3 pastas, conferiu o banco, rc 0" 0 "conferido ~/gt/.gascity-gastown-hq/.beads/dolt" 4
[ "$(n_real)" = 3 ] && ok "aplicar: 3 rsync de verdade + 1 conferência" || bad "aplicar: rsync de verdade = $(n_real)" "$(cat "$ST/calls.log")"
case "$OUT" in *"antigo 10, novo 12"*) ok "contagem dos dois lados impressa" ;; *) bad "contagem" "$OUT" ;; esac
EXC=0; while IFS= read -r l; do
  for e in Library/LaunchAgents/ Library/LaunchAgents.mini64-espera/ .mini64-espera .servidor-aposentado .mini64-crontab.salvo .mini64-crontab.antigo; do
    case "$l" in *"--exclude=$e "*) ;; *) EXC=$((EXC + 1)) ;; esac; done
  case "$l" in *--del*) EXC=$((EXC + 100)) ;; esac
done <<EOF
$(grep '^rsync ' "$ST/calls.log")
EOF
[ "$EXC" = 0 ] && ok "todo rsync leva as 6 exclusões e nenhum --delete" || bad "exclusões/--delete ($EXC)" "$(grep '^rsync ' "$ST/calls.log")"
grep -q "pgrep -fl '\[d\]olt sql-server'" "$ST/calls.log" && ok "pgrep remoto com [d]olt (não acha o próprio shell do ssh)" || bad "pgrep remoto sem [d]olt" "$(cat "$ST/calls.log")"

echo "── recusas: o Dolt do antigo (nada copiado)"
mundo r1; put ll.out '{\n\t"PID" = 999;\n\t"Label" = "com.gastown.dolt-server";\n};\nrc=0\n'; roda -- $A --aplicar; caso "Dolt ainda carregado no launchd" 1 "não provou descarregado" 0
mundo r2; touch "$ST/ssh.down"; roda -- $A --aplicar; caso "ssh que não conecta = não sei, nunca parado" 1 "RECUSADO" 0
mundo r3; put ll.out ''; roda -- $A --aplicar; caso "launchctl com saída vazia = não sei" 1 "não provou descarregado" 0
mundo r4; put ll.out 'Bootstrap failed: 5: Input/output error\nrc=5\n'; roda -- $A --aplicar; caso "launchctl com outro erro = não sei" 1 "não provou descarregado" 0
mundo r5; put kill.out 'rc=0\n'; roda -- $A --aplicar; caso "kill -0: processo vivo" 1 "não provou morto" 0
mundo r6; put kill.out 'kill: (4242) - Operation not permitted\nrc=1\n'; roda -- $A --aplicar; caso "kill -0 rc 1 mas sem «No such process»" 1 "não provou morto" 0
mundo r7; put pg.out '777 dolt sql-server --config x\nrc=0\n'; roda -- $A --aplicar; caso "pgrep achou um Dolt" 1 "pgrep achou" 0
mundo r8; put pg.out 'rc=2\n'; roda -- $A --aplicar; caso "pgrep rc 2 = não sei" 1 "pgrep achou" 0
mundo r9; echo 2 > "$ST/volta.em"; roda -- $A --aplicar; caso "Dolt voltou entre a 1ª e a 2ª leitura" 1 "2ª leitura" 0
mundo r10; echo 1 > "$ST/carregado.ate"; roda -- $A --aplicar; caso "Dolt ainda carregado na 1ª leitura e parado na 2ª: recusa (as duas têm de dizer parado)" 1 "1ª leitura" 0
echo "── recusas: o ssh e as máquinas"
mundo s1; put gui.out 'SEM-GUI\n'; roda -- $A --aplicar; caso "ssh sem domínio gráfico" 1 "gui-ok" 0
mundo s2; put host.out 'novo\n'; roda -- $A --aplicar; caso "origem com o mesmo hostname daqui" 1 "nomes trocados" 0
mundo s3; put host.out ''; roda -- $A --aplicar; caso "hostname remoto vazio = não sei" 1 "hostnames" 0
echo "── recusas: o Dolt deste mini"
mundo l1; put l_ll.out '{\n\t"Label" = "com.gastown.dolt-server";\n};\n'; put l_ll.rc 0; roda -- $A --aplicar; caso "Dolt local carregado" 1 "deste mini" 0
mundo l2; put l_ll.out 'Could not find service'; put l_ll.rc 5; roda -- $A --aplicar; caso "launchctl local com rc estranho = não sei" 1 "deste mini" 0
mundo l3; put l_pg.out '555 dolt sql-server'; roda -- $A --aplicar; caso "Dolt local de pé" 1 "Dolt de pé neste mini" 0
mundo l4; put l_pg.rc 2; roda -- $A --aplicar; caso "pgrep local rc 2 = não sei" 1 "Dolt de pé neste mini" 0
echo "── falhas depois de copiar (rc 3)"
mundo f1; touch "$ST/rs.falha"; roda -- $A --aplicar; caso "rsync com rc 23" 3 "rsync rc 23"
mundo f2; put confer.out '>f.st...... hq/.dolt/noms/manifest\n'; roda -- $A --aplicar; caso "conferência: o banco ainda difere" 3 "ainda difere"
mundo f3; put count.out '      15'; roda -- $A --aplicar; caso "o novo com MENOS arquivos que o antigo" 3 "MENOS arquivos"
mundo f4; put count.out 'find: ./x: Permission denied'; roda -- $A --aplicar; caso "contagem ilegível = falha, nunca ok" 3 "não li as duas"
mundo f5; put count.out ''; put count.rc 1; roda -- $A --aplicar; caso "contagem vazia com rc 1 = falha" 3 "FALHA contagem"
mundo f6; echo 3 > "$ST/volta.em"; roda -- $A --aplicar; caso "o Dolt do antigo voltou durante a cópia" 3 "DEPOIS da cópia"
mundo f7; touch "$ST/rsn.falha"; roda -- $A; caso "ensaio com rsync -n que falha = rc 3 (não sei o que copiaria)" 3 "sem resposta do rsync"

printf '\n=== RESULT: PASS=%s FAIL=%s ===\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
