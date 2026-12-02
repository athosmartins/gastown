#!/bin/bash
# Selftest de display-watch.sh (ga-8esv8zx.1). Hermético: ioreg e pasta de relatórios falsos.
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"
W="$HERE/display-watch.sh"
T=$(mktemp -d) || exit 1
trap 'rm -rf "$T"' EXIT
FAIL=0
ok()  { echo "ok   - $1"; }
bad() { echo "FAIL - $1"; FAIL=1; }

export DISPLAY_WATCH_STATE_DIR="$T/state" DISPLAY_WATCH_LOG="$T/w.log" DIAG_DIR="$T/diag"
mkdir -p "$T/diag/Retired"
touch "$T/diag/WindowServer_2026-12-02-095423_x.userspace_watchdog_timeout.spin"
ONE='"DisplayAttributes" = {"ProductAttributes"={"ProductName"="DELL U3818DW"}}'

run() { DISPLAY_WATCH_NOW="$1" IOREG_CMD="$2" bash "$W"; }

# 1) primeira execução: registra o início e NÃO trata relatório antigo como trava nova
run t1 "printf '%s' '$ONE'"
grep -q "monitores: inicio (DELL U3818DW)" "$T/w.log" && ok "inicio registrado" || bad "inicio"
grep -q "relatorios: inicio (1 ja existentes)" "$T/w.log" && ok "relatorio antigo semeado" || bad "semeadura"
grep -q "TRAVA" "$T/w.log" && bad "relatorio antigo virou trava" || ok "sem trava falsa"

# 2) ioreg falha: nao-sei, e o estado guardado NÃO vira 'nenhum'
run t2 "false"
grep -q "\[t2\] monitores: nao-sei" "$T/w.log" && ok "falha = nao-sei" || bad "falha nao registrada"
[ "$(cat "$T/state/displays")" = "DELL U3818DW" ] && ok "estado intacto apos falha" || bad "estado sobrescrito na falha"

# 3) monitor some: PERDEU
run t3 "printf ''"
grep -q "\[t3\] monitores: PERDEU (antes: DELL U3818DW)" "$T/w.log" && ok "perdeu" || bad "perdeu"

# 4) monitor volta: VOLTOU
run t4 "printf '%s' '$ONE'"
grep -q "\[t4\] monitores: VOLTOU (DELL U3818DW)" "$T/w.log" && ok "voltou" || bad "voltou"

# 5) relatório novo de WindowServer e panic: TRAVA, uma vez só
touch "$T/diag/WindowServer-2026-12-03-101010.ips" "$T/diag/Retired/panic-full-2026-12-03-101100.0001.panic"
run t5 "printf '%s' '$ONE'"
run t6 "printf '%s' '$ONE'"
[ "$(grep -c 'TRAVA: relatorio novo WindowServer-2026-12-03' "$T/w.log")" = 1 ] && ok "trava ips 1x" || bad "trava ips"
[ "$(grep -c 'TRAVA: relatorio novo panic-full-2026-12-03' "$T/w.log")" = 1 ] && ok "trava panic 1x" || bad "trava panic"

# 6) pasta de relatórios ilegível na 1ª leitura de um estado novo: nao-sei, e a próxima leitura boa não acusa tudo como novo
export DISPLAY_WATCH_STATE_DIR="$T/state2"
DIAG_DIR="$T/nao-existe" run t7 "printf '%s' '$ONE'"
grep -q "\[t7\] relatorios: nao-sei" "$T/w.log" && ok "pasta ilegivel = nao-sei" || bad "pasta ilegivel"
run t8 "printf '%s' '$ONE'"
grep -q "\[t8\] TRAVA" "$T/w.log" && bad "tudo virou trava depois da falha" || ok "sem trava falsa apos falha"

# 7) instância única: lock recente faz sair sem gravar
mkdir -p "$T/state2/lock"
run t9 "printf ''"
grep -q "\[t9\]" "$T/w.log" && bad "rodou com lock" || ok "lock respeitado"

exit $FAIL
