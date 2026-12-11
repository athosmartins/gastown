#!/bin/bash
# crew-status-ga-nppi7iv-repro.selftest.sh — ga-nppi7iv: os 3 RARO do gate em ga-z4oexn5 (crew-status.sh); teste que REPRODUZ o bug.
#
# Contents
#   O que prova · Como · Casos
#
# O QUE PROVA (cada achado vira casos vermelhos em HEAD e verdes com o conserto, mais CONTROLES que já passam e matam os mutantes):
#   R1  refresher morto (kill -9, reboot) antes de gravar qualquer coisa, sem cache e sem marcador .fail: com o carimbo .tried de mais de ~90 s e
#       sem trinco vivo a barra diz '📬 ?', não fica calada igual a «sem correio» até o carimbo vencer (5 min). Sem retentar antes do TTL.
#   R2  mktemp que falha no refresher (diretório de cache cheio ou sem escrita): grava o marcador .fail antes de sair, senão sem cache a barra
#       fica calada em vez de '📬 ?'
#   R3  mtime no FUTURO (relógio voltou mais de 5 min): idade negativa não vale «fresco». Cache e carimbo com idade < 0 contam como velhos (o
#       refresh roda) e a contagem leva '?'; trinco datado mais de 90 s à frente é de refresher morto e cai (pequeno avanço de relógio, não)
# COMO: PATH com gc/bd/git/tmux falsos, cache isolado (GC_FOOTER_CACHE), idade por touch -t (idade NEGATIVA = data no futuro). EXE=<script>
#   troca o script sob teste (A/B e mutantes). A ÚLTIMA linha é «RESULTADO falhas=N de M: <ids>».
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"; EXE="${EXE:-$HERE/crew-status.sh}"
T=$(mktemp -d "${TMPDIR:-/tmp}/crewst-np.XXXXXX"); AG="np$$x"; C="$T/cache"; CST="$T"; export GC_FOOTER_CACHE="$C" CST
trap 'rm -rf "$T"' EXIT
mkdir -p "$T/bin" "$T/badmktemp"
# gc falso: conta as chamadas; FAKE_FAIL=1 falha (rc 3); senão responde com a contagem de correio
cat > "$T/bin/gc" <<'EOF'
#!/bin/sh
echo x >> "$CST/calls"
[ "${FAKE_FAIL:-}" = 1 ] && exit 3
echo "7 unread message(s)"
EOF
printf '#!/bin/sh\nexit 0\n' > "$T/bin/bd"
printf '#!/bin/sh\nexit 0\n' > "$T/bin/git"
cat > "$T/bin/tmux" <<'EOF'
#!/bin/sh
case "$*" in *display-message*) echo "$CST" ;; esac
exit 0
EOF
printf '#!/bin/sh\nexit 1\n' > "$T/badmktemp/mktemp"     # mktemp que falha (diretório de cache cheio ou sem escrita)
# o script só roda gc/bd por um timeout de verdade (to()); se o PATH de quem roda este teste não tem coreutils, um stand-in que só repassa
if ! command -v timeout >/dev/null 2>&1 && ! command -v gtimeout >/dev/null 2>&1; then
  printf '#!/bin/sh\nwhile [ "${1#-}" != "$1" ]; do case "$1" in -k) shift 2 ;; *) shift ;; esac; done\nshift\nexec "$@"\n' > "$T/bin/timeout"
fi
chmod +x "$T/bin/"* "$T/badmktemp/mktemp"
pass=0; fail=0; failed=""
chk() { if [ "$2" = 0 ]; then pass=$((pass+1)); echo "ok   $1 $3"; else fail=$((fail+1)); failed="$failed $1"; echo "FAIL $1 $3"; fi; }
has() { case "$1" in *"$2"*) return 0 ;; esac; return 1; }
tick() { PATH="${TICKPRE:+$TICKPRE:}$T/bin:$PATH" sh "$EXE" sess "x.$AG" "$T" 2>/dev/null; }
waitall() { local _; for _ in $(seq 1 100); do ls "$C"/*.lock >/dev/null 2>&1 || break; sleep 0.1; done; }
# espera até $1 consultas ao gc (ou 3 s): para os casos em que o trinco pode NÃO cair e o waitall esperaria 10 s à toa
waitcalls() { local _; for _ in $(seq 1 30); do [ "$(calls)" -ge "$1" ] && break; sleep 0.1; done; sleep 0.3; }
# age <arquivo> <segundos>: mtime = agora - segundos (idade NEGATIVA = data no futuro)
age() { local e s; e=$(( $(date +%s) - $2 )); s=$(date -r "$e" +%Y%m%d%H%M.%S 2>/dev/null) || s=$(date -d "@$e" +%Y%m%d%H%M.%S); touch -t "$s" "$1"; }
calls() { [ -f "$T/calls" ] && wc -l < "$T/calls" | tr -d ' ' || echo 0; }
reset() { rm -f "$T/calls" "$C"/* 2>/dev/null; rmdir "$C"/*.lock 2>/dev/null; mkdir -p "$C"; }
seed() { reset; echo "$1" > "$C/mail-$AG"; age "$C/mail-$AG" "$2"; }   # cache de correio com o valor $1 e a idade $2 s
stamp() { : > "$C/mail-$AG.tried"; age "$C/mail-$AG.tried" "$1"; }      # carimbo de tentativa com a idade $1 s
# restos no cache: tudo que não é o cache, o trinco, o marcador, o carimbo de tentativa ou o título
strays() { local f n=0; for f in "$C"/*; do case "${f##*/}" in "mail-$AG"|"mail-$AG.lock"|"mail-$AG.fail"|"mail-$AG.tried"|title-*) ;; *) [ -e "$f" ] && n=$((n+1)) ;; esac; done; echo "$n"; }
# mtime em segundos (GNU primeiro, BSD depois), só para conferir que o carimbo deixou de estar no futuro
mt() { stat -c %Y "$1" 2>/dev/null || stat -f %m "$1" 2>/dev/null; }

# ---- R1: refresher morto antes de gravar, sem cache e sem .fail ----
reset; stamp 200; bar=$(tick); waitall
has "$bar" "📬 ?" && [ "$(calls)" = 0 ]; chk R1a $? "sem cache, sem .fail, carimbo .tried de 200 s, sem trinco: '📬 ?' (e sem retentar antes do TTL) — barra: [$bar]"
reset; stamp 30; bar=$(tick); waitall
! has "$bar" "📬" && [ "$(calls)" = 0 ]; chk R1b $? "controle: carimbo de 30 s (o refresher pode estar começando) → sem '📬' — barra: [$bar]"
reset; stamp 200; mkdir "$C/mail-$AG.lock"; bar=$(tick); sleep 0.3
! has "$bar" "📬" && [ -d "$C/mail-$AG.lock" ]; chk R1c $? "controle: com o trinco vivo (refresher rodando) NÃO se declara morto: sem '📬' — barra: [$bar]"
rmdir "$C/mail-$AG.lock" 2>/dev/null
seed 7 10; stamp 200; bar=$(tick); waitall
has "$bar" "📬 7" && ! has "$bar" "📬 7?"; chk R1d $? "controle: com cache de 10 s o carimbo velho não põe '?' (a regra vale só quando não há cache) — barra: [$bar]"
reset; stamp 200; : > "$C/mail-$AG.fail"; bar=$(tick); waitall
has "$bar" "📬 ?"; chk R1e $? "controle: carimbo velho e .fail (a última tentativa falhou) → '📬 ?', como já era — barra: [$bar]"

# ---- R2: mktemp que falha no refresher grava o .fail ----
reset; TICKPRE="$T/badmktemp" tick >/dev/null; waitall; bar=$(TICKPRE="$T/badmktemp" tick); waitall
has "$bar" "📬 ?" && [ -f "$C/mail-$AG.fail" ]; chk R2a $? "mktemp falha, sem cache: o refresher grava o .fail e o tick seguinte diz '📬 ?' — barra: [$bar]"
reset; TICKPRE="$T/badmktemp" tick >/dev/null; waitall
[ "$(calls)" = 0 ] && [ ! -d "$C/mail-$AG.lock" ] && [ "$(strays)" = 0 ]; chk R2b $? "controle: mktemp falha → não chama o gc, solta o trinco e não deixa resto (consultas $(calls), restos $(strays))"
seed 7 400; TICKPRE="$T/badmktemp" tick >/dev/null; waitall; bar=$(TICKPRE="$T/badmktemp" tick); waitall
[ "$(cat "$C/mail-$AG")" = 7 ] && has "$bar" "📬 7" && ! has "$bar" "📬 7?"; chk R2c $? "controle: com cache de 400 s (dentro de 2×TTL) o mktemp que falha não apaga o 7 nem põe '?' — barra: [$bar]"

# ---- R3: mtime no futuro (relógio voltou) não vale «fresco» ----
seed 7 -86400; bar=$(FAKE_FAIL=1 tick); waitall
has "$bar" "📬 7?"; chk R3a $? "cache de 7 datado +1 dia, gc falhando: '📬 7?' (idade < 0 é desconhecida) — barra: [$bar]"
[ "$(calls)" = 1 ]; chk R3b $? "cache datado +1 dia: a consulta É tentada (idade < 0 é velho; antes: nada por ~1 dia) — consultas $(calls)"
seed 7 -86400; tick >/dev/null; waitall; bar=$(tick); waitall
[ "$(calls)" = 1 ] && [ "$(mt "$C/mail-$AG")" -le "$(date +%s)" ] && has "$bar" "📬 7" && ! has "$bar" "📬 7?"; chk R3c $? "cache datado +1 dia, gc responde: refaz UMA vez, o cache volta à data de agora e o '?' some — consultas $(calls), barra: [$bar]"
seed 7 400; stamp -86400; FAKE_FAIL=1 tick >/dev/null; waitall
[ "$(calls)" = 1 ] && [ "$(mt "$C/mail-$AG.tried")" -le "$(date +%s)" ]; chk R3d $? "cache velho + carimbo .tried datado +1 dia: a consulta roda e o carimbo volta à data de agora (consultas $(calls))"
seed 7 400; mkdir "$C/mail-$AG.lock"; age "$C/mail-$AG.lock" -300; FAKE_FAIL=1 tick >/dev/null; waitcalls 1
[ "$(calls)" = 1 ]; chk R3e $? "trinco datado 300 s à frente (refresher morto, relógio voltou): cai e a consulta roda (consultas $(calls))"
waitall
seed 7 400; mkdir "$C/mail-$AG.lock"; age "$C/mail-$AG.lock" -30; FAKE_FAIL=1 tick >/dev/null; waitcalls 1
[ "$(calls)" = 0 ] && [ -d "$C/mail-$AG.lock" ]; chk R3f $? "controle: trinco datado só 30 s à frente (pequeno acerto de relógio) NÃO cai: pode ser de refresher vivo (consultas $(calls))"
seed 7 400; mkdir "$C/mail-$AG.lock"; age "$C/mail-$AG.lock" 100; FAKE_FAIL=1 tick >/dev/null; waitcalls 1
[ "$(calls)" = 1 ]; chk R3g $? "controle: trinco de 100 s no passado cai e a consulta roda, como já era (consultas $(calls))"
waitall
seed 7 0; bar=$(FAKE_FAIL=1 tick); waitall
has "$bar" "📬 7" && ! has "$bar" "📬 7?" && [ "$(calls)" = 0 ]; chk R3h $? "controle: cache gravado agora (idade 0, não é futuro) → sem '?' e sem consulta — consultas $(calls), barra: [$bar]"
seed 7 10; bar=$(FAKE_FAIL=1 tick); waitall
has "$bar" "📬 7" && ! has "$bar" "📬 7?" && [ "$(calls)" = 0 ]; chk R3i $? "controle: cache de 10 s → sem '?' e sem consulta — consultas $(calls), barra: [$bar]"

echo "crew-status ga-nppi7iv repro: PASS=$pass FAIL=$fail"
echo "RESULTADO falhas=$fail de $((pass + fail)):${failed:- nenhuma}"
[ "$fail" = 0 ]
