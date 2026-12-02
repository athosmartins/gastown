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
grep -E "\[t9\] (monitores|relatorios|TRAVA)" "$T/w.log" >/dev/null && bad "rodou com lock" || ok "lock respeitado"

# 8) estado anterior ilegível: nao-sei, sem MUDOU falso
export DISPLAY_WATCH_STATE_DIR="$T/state3"
run t10 "printf '%s' '$ONE'"
chmod 000 "$T/state3/displays"
run t11 "printf ''"
grep -q "\[t11\] monitores: nao-sei (estado anterior ilegivel" "$T/w.log" && ok "estado ilegivel = nao-sei" || bad "estado ilegivel"
grep -q "\[t11\] monitores: \(PERDEU\|MUDOU\)" "$T/w.log" && bad "estado ilegivel virou mudanca" || ok "sem mudanca falsa"
chmod 644 "$T/state3/displays"

# 9) lock velho de execução morta é retomado; lock cuja idade não dá para medir (find falha) não é roubado
export DISPLAY_WATCH_STATE_DIR="$T/state4"
mkdir -p "$T/state4/lock"; touch -t 202601010000 "$T/state4/lock"
run t12 "printf '%s' '$ONE'"
grep -q "\[t12\] monitores: inicio" "$T/w.log" && ok "lock velho retomado" || bad "lock velho"
mkdir -p "$T/state4/lock"; touch -t 202601010000 "$T/state4/lock"
PATH="$T/nofind:$PATH"; mkdir -p "$T/nofind"; printf '#!/bin/sh\nexit 1\n' > "$T/nofind/find"; chmod +x "$T/nofind/find"
run t13 "printf ''"
grep -E "\[t13\] (monitores|relatorios|TRAVA)" "$T/w.log" >/dev/null && bad "roubou lock com find falhando" || ok "find falhando = inerte"
PATH="${PATH#$T/nofind:}"; rmdir "$T/state4/lock"

# 10) pasta Retired ausente: a principal ainda é lida
export DISPLAY_WATCH_STATE_DIR="$T/state5"; mkdir -p "$T/diag2"
DIAG_DIR="$T/diag2" run t14 "printf '%s' '$ONE'"
touch "$T/diag2/WindowServer-2026-12-04-000000.ips"
DIAG_DIR="$T/diag2" run t15 "printf '%s' '$ONE'"
grep -q "\[t15\] TRAVA: relatorio novo WindowServer-2026-12-04" "$T/w.log" && ok "sem Retired ainda acha trava" || bad "sem Retired"

# 11) lista de vistos ilegível: nao-sei, sem TRAVA falsa e sem regravar
export DISPLAY_WATCH_STATE_DIR="$T/state6"; mkdir -p "$T/diag3/Retired"; touch "$T/diag3/WindowServer-a.ips"
DIAG_DIR="$T/diag3" run t16 "printf '%s' '$ONE'"
chmod 000 "$T/state6/seen-reports"
DIAG_DIR="$T/diag3" run t17 "printf '%s' '$ONE'"
grep -q "\[t17\] relatorios: nao-sei (lista de vistos ilegivel)" "$T/w.log" && ok "vistos ilegivel = nao-sei" || bad "vistos ilegivel"
grep -q "\[t17\] TRAVA" "$T/w.log" && bad "vistos ilegivel virou trava" || ok "sem trava com vistos ilegivel"
chmod 644 "$T/state6/seen-reports"

# 12) Retired existe e não lista: nao-sei, não semeia; a leitura boa seguinte não acusa os antigos
export DISPLAY_WATCH_STATE_DIR="$T/state7"; mkdir -p "$T/diag4/Retired"; touch "$T/diag4/Retired/panic-full-old.panic"
chmod 000 "$T/diag4/Retired"
DIAG_DIR="$T/diag4" run t18 "printf '%s' '$ONE'"
grep -q "\[t18\] relatorios: nao-sei (nao consegui listar:" "$T/w.log" && ok "Retired ilegivel = nao-sei" || bad "Retired ilegivel"
[ -e "$T/state7/seen-reports" ] && bad "semeou com listagem falha" || ok "nao semeou na falha"
chmod 755 "$T/diag4/Retired"
DIAG_DIR="$T/diag4" run t19 "printf '%s' '$ONE'"
grep -q "\[t19\] TRAVA" "$T/w.log" && bad "antigo virou trava apos falha" || ok "semeia so na leitura boa"

# 13) arquivo de monitores vazio (gravação interrompida): sem MUDOU falso
export DISPLAY_WATCH_STATE_DIR="$T/state8"; mkdir -p "$T/state8"; : > "$T/state8/displays"
run t20 "printf '%s' '$ONE'"
grep -q "\[t20\] monitores: MUDOU" "$T/w.log" && bad "vazio virou MUDOU" || ok "vazio sem MUDOU falso"

# 14) lock ativo deixa uma linha visível (no máx. 1x a cada 5 min)
export DISPLAY_WATCH_STATE_DIR="$T/state9"; mkdir -p "$T/state9/lock"
run t21 "printf ''"; run t22 "printf ''"
[ "$(grep -cE "\[t2[12]\] lock ativo" "$T/w.log")" = 1 ] && ok "lock ativo registrado 1x" || bad "lock ativo"

exit $FAIL
