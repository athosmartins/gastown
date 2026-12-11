#!/bin/bash
# crew-status-ga-f5878ll-repro.selftest.sh — ga-f5878ll: os 2 RARO do gate em ga-nppi7iv (crew-status.sh); teste que REPRODUZ o bug.
#
# Contents
#   O que prova · Como · Casos
#
# O QUE PROVA (cada achado vira casos vermelhos em HEAD e verdes com o conserto, mais CONTROLES que já passam e matam os mutantes):
#   F1  `: > "$ff"` (marcador .fail, ramo em que o gc falhou, dentro do refresher): `:` é builtin ESPECIAL, então um redirecionamento que
#       falha MATA o sh. O refresher morre antes do `rmdir "$lock"` e o trinco fica de pé até o LOCK_MAX (90 s). Com printf '' > "$ff" 2>/dev/null
#       só o printf falha e o trinco cai.
#   F2  `: > "$cf.tried"` (carimbo de tentativa, shell PRINCIPAL, logo depois do mkdir do trinco): o mesmo mecanismo mata o TICK inteiro:
#       a barra sai VAZIA (sem '📬 7', sem alerta), o sh sai ≠ 0 e o trinco fica de pé. Com printf o tick segue, imprime a barra e o refresh roda.
#   F3  a CLASSE: nenhuma linha de código do script usa `: >` (redirecionamento em builtin especial); quem reintroduzir a família noutro ponto cai aqui.
#   Como o disco cheio/sem escrita não dá para forjar de um jeito que ainda deixe o rmdir passar, o redirecionamento que falha é forjado com um
#   DIRETÓRIO no lugar do arquivo (<chave>.fail ou <chave>.tried): `> diretório` falha sempre (também como root) e o resto do cache segue gravável.
# COMO: PATH com gc/bd/git/tmux falsos, cache isolado (GC_FOOTER_CACHE), idade por touch -t. EXE=<script> troca o script sob teste (A/B e
#   mutantes). A ÚLTIMA linha é «RESULTADO falhas=N de M: <ids>».
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"; EXE="${EXE:-$HERE/crew-status.sh}"
T=$(mktemp -d "${TMPDIR:-/tmp}/crewst-f58.XXXXXX"); AG="f58$$x"; C="$T/cache"; CST="$T"; export GC_FOOTER_CACHE="$C" CST
trap 'rm -rf "$T"' EXIT
mkdir -p "$T/bin"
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
# o script só roda gc/bd por um timeout de verdade (to()); se o PATH de quem roda este teste não tem coreutils, um stand-in que só repassa
if ! command -v timeout >/dev/null 2>&1 && ! command -v gtimeout >/dev/null 2>&1; then
  printf '#!/bin/sh\nwhile [ "${1#-}" != "$1" ]; do case "$1" in -k) shift 2 ;; *) shift ;; esac; done\nshift\nexec "$@"\n' > "$T/bin/timeout"
fi
chmod +x "$T/bin/"*
pass=0; fail=0; failed=""
chk() { if [ "$2" = 0 ]; then pass=$((pass+1)); echo "ok   $1 $3"; else fail=$((fail+1)); failed="$failed $1"; echo "FAIL $1 $3"; fi; }
has() { case "$1" in *"$2"*) return 0 ;; esac; return 1; }
# tick devolve a barra no stdout e o rc do sh no rc (o stderr do script é descartado: o erro de redirecionamento sai lá)
tick() { PATH="$T/bin:$PATH" sh "$EXE" sess "x.$AG" "$T" 2>/dev/null; }
# espera o trinco cair (até 5 s): se o refresher morreu antes do rmdir ele NUNCA cai, e o laço acaba no limite
waitlock() { local _; for _ in $(seq 1 50); do [ -d "$C/mail-$AG.lock" ] || break; sleep 0.1; done; }
# espera até $1 consultas ao gc (ou 3 s): para os casos em que o refresher pode nem chegar a chamar o gc
waitcalls() { local _; for _ in $(seq 1 30); do [ "$(calls)" -ge "$1" ] && break; sleep 0.1; done; sleep 0.3; }
age() { local e s; e=$(( $(date +%s) - $2 )); s=$(date -r "$e" +%Y%m%d%H%M.%S 2>/dev/null) || s=$(date -d "@$e" +%Y%m%d%H%M.%S); touch -t "$s" "$1"; }
calls() { [ -f "$T/calls" ] && wc -l < "$T/calls" | tr -d ' ' || echo 0; }
# cenário limpo: sem consultas, sem arquivo no cache, sem diretório-obstáculo, sem trinco
reset() { rm -f "$T/calls" "$C"/* 2>/dev/null; rmdir "$C"/*.fail "$C"/*.tried "$C"/*.lock 2>/dev/null; mkdir -p "$C"; }
seed() { reset; echo "$1" > "$C/mail-$AG"; age "$C/mail-$AG" "$2"; }   # cache de correio com o valor $1 e a idade $2 s
# restos no cache: tudo que não é o cache, o trinco, o marcador, o carimbo de tentativa ou o título
strays() { local f n=0; for f in "$C"/*; do case "${f##*/}" in "mail-$AG"|"mail-$AG.lock"|"mail-$AG.fail"|"mail-$AG.tried"|title-*) ;; *) [ -e "$f" ] && n=$((n+1)) ;; esac; done; echo "$n"; }

# ---- F1: `: > "$ff"` no refresher (ramo do gc que falha) ----
seed 7 400; mkdir "$C/mail-$AG.fail"; FAKE_FAIL=1 tick >/dev/null; waitcalls 1; waitlock
[ "$(calls)" = 1 ] && [ ! -d "$C/mail-$AG.lock" ]; chk F1a $? "gc falha e o .fail não grava (redirecionamento falha): o refresher ainda solta o trinco — consultas $(calls), trinco $([ -d "$C/mail-$AG.lock" ] && echo de pé || echo solto)"
[ "$(strays)" = 0 ]; chk F1b $? "controle: com o .fail que não grava o temporário é apagado e não sobra resto (restos $(strays))"
seed 7 400; mkdir "$C/mail-$AG.fail"; FAKE_FAIL=1 tick >/dev/null; waitcalls 1; waitlock
[ "$(cat "$C/mail-$AG")" = 7 ]; chk F1c $? "controle: o número em cache (7) não some quando o gc falha e o .fail não grava"
seed 7 400; FAKE_FAIL=1 tick >/dev/null; waitcalls 1; waitlock
[ -f "$C/mail-$AG.fail" ] && [ ! -d "$C/mail-$AG.lock" ] && [ "$(strays)" = 0 ]; chk F1d $? "controle: gc falha com o cache gravável → grava o .fail, solta o trinco, sem resto (restos $(strays))"

# ---- F2: `: > "$cf.tried"` no shell principal (logo depois do mkdir do trinco) ----
seed 7 400; mkdir "$C/mail-$AG.tried"; bar=$(tick); rc=$?; waitcalls 1; waitlock
[ "$rc" = 0 ] && has "$bar" "📬 7" && ! has "$bar" "📬 7?"; chk F2a $? "carimbo .tried que não grava (redirecionamento falha): o tick sai 0 e imprime a barra com '📬 7' — rc $rc, barra: [$bar]"
[ "$(calls)" = 1 ] && [ ! -d "$C/mail-$AG.lock" ]; chk F2b $? "carimbo .tried que não grava: o refresh roda (1 consulta) e o trinco cai — consultas $(calls), trinco $([ -d "$C/mail-$AG.lock" ] && echo de pé || echo solto)"
seed 7 400; tick >/dev/null; waitcalls 1; waitlock
[ -f "$C/mail-$AG.tried" ] && [ "$(calls)" = 1 ] && [ ! -d "$C/mail-$AG.lock" ]; chk F2c $? "controle: com o cache gravável o carimbo .tried é gravado e o refresh roda uma vez (consultas $(calls))"
seed 7 400; bar=$(tick); rc=$?; waitcalls 1; waitlock
[ "$rc" = 0 ] && has "$bar" "📬 7" && [ "$(cat "$C/mail-$AG")" = 7 ]; chk F2d $? "controle: caminho normal → tick sai 0, barra com '📬 7' e o cache fica em 7 — rc $rc, barra: [$bar]"

# ---- F3: a classe — redirecionamento em builtin especial (':') no código do script ----
# vazio → nenhuma linha achada (o conserto vale); falhou/ilegível (grep rc ≥ 2, ex.: o script não abre) → o caso FALHA, nunca passa calado
raw=$(grep -nE '(^|[;&|(]|then|else|do)[[:space:]]*:[[:space:]]*>' "$EXE" 2>/dev/null); gr=$?   # o rc é o do PRIMEIRO grep (sem pipe), senão arquivo ilegível = «nada achado»
hits=$(printf '%s\n' "$raw" | grep -vE '^[0-9]+:[[:space:]]*#' | grep -E '.')
n=$(printf '%s\n' "$hits" | grep -c '.')
[ "$gr" -le 1 ] && [ "$n" = 0 ]; chk F3 $? "nenhuma linha de código usa ': >' (builtin especial que mata o sh quando o redirecionamento falha) — grep rc $gr, achadas $n: $(printf '%s' "$hits" | cut -c1-60 | tr '\n' ' ')"

echo "crew-status ga-f5878ll repro: PASS=$pass FAIL=$fail"
echo "RESULTADO falhas=$fail de $((pass + fail)):${failed:- nenhuma}"
[ "$fail" = 0 ]
