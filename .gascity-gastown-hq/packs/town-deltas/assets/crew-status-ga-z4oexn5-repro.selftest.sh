#!/bin/bash
# crew-status-ga-z4oexn5-repro.selftest.sh — ga-z4oexn5: os 5 RARO do gate em ga-iklv818 (crew-status.sh); teste que REPRODUZ o bug.
#
# Contents
#   O que prova · Como · Casos
#
# O QUE PROVA (cada achado vira casos vermelhos em HEAD e verdes com o conserto, mais CONTROLES que já passam e matam os mutantes):
#   F1  falha de refresh (gc mail check OU bd show) não é refeita a cada tick de 5 s: espera o TTL (carimbo <chave>.tried, ga-iklv818/ac63d33a2,
#       já em main: F1 é CONTROLE do que main já faz; o marcador <chave>.fail só diz que a última tentativa falhou e não segura nada)
#   F2  contagem de correio velha ou desconhecida não parece fresca: '📬 N?' (cache com mais de 2×TTL), '📬 ?' (velho em 0, texto que não é número, ou nunca leu e a última falhou)
#   F3  rc 1 + stdout vazio só é caixa vazia se o stderr SEM as linhas 'warning: builtin pack' também está vazio, e se o grep conseguiu ler
#   F4  to() nunca roda sem prazo: sem timeout/gtimeout não roda; com timeout o prazo vale também para quem ignora TERM (-k)
#   F5  refresher morto não deixa temporário para sempre (o próximo refresh varre os de mais de 10 min) e o mtime vale no stat GNU e no BSD
# COMO: PATH com gc/bd/git/tmux/stat falsos, cache isolado (GC_FOOTER_CACHE), idade por touch -t; roda no GNU e no BSD (o stat é emulado nos
#   dois sabores). EXE=<script> troca o script sob teste (A/B e mutantes). A ÚLTIMA linha é «RESULTADO falhas=N de M: <ids>».
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"; EXE="${EXE:-$HERE/crew-status.sh}"
T=$(mktemp -d "${TMPDIR:-/tmp}/crewst-z4.XXXXXX"); AG="z4x$$"; C="$T/cache"; CST="$T"; export GC_FOOTER_CACHE="$C" CST
trap 'rm -rf "$T"' EXIT
mkdir -p "$T/bin" "$T/gnu" "$T/nobound" "$T/gonly" "$T/badgrep" "$T/badmv" "$T/junkstat"
# gc falso: modos por variável de ambiente (herdada pelo refresher em segundo plano). rc 1 com stdout vazio é a caixa vazia REAL.
cat > "$T/bin/gc" <<'EOF'
#!/bin/sh
echo x >> "$CST/calls"
[ -n "${FAKE_KILLPAT:-}" ] && pkill -9 -f "$FAKE_KILLPAT"
sleep "${FAKE_SLEEP:-0}"
[ "${FAKE_FAIL:-}" = 1 ] && exit 3
if [ "${FAKE_WARN:-}" = 1 ]; then
  echo 'warning: builtin pack "dolt" on disk differs from the copy embedded in this gc binary (2 files: commands/restart/run.sh, commands/sql/run.sh)' >&2
  echo 'warning: builtin pack "gastown" on disk differs from the copy embedded in this gc binary (1 file: template-fragments/operational-awareness.template.md)' >&2
  echo 'warning: builtin pack "maintenance" on disk differs from the copy embedded in this gc binary (1 file: orders/x.toml)' >&2
fi
[ "${FAKE_WARNERR:-}" = 1 ] && { echo "warning: dolt connection refused" >&2; exit 1; }
[ "${FAKE_ERR:-}" = 1 ] && { echo "not a city directory" >&2; exit 1; }
[ "${FAKE_EMPTY:-}" = 1 ] && exit 1
echo "7 unread message(s)"
EOF
cat > "$T/bin/bd" <<'EOF'
#!/bin/sh
echo x >> "$CST/bdcalls"
case "${FAKE_BD:-ok}" in ok) echo '[{"title":"GOOD TITLE"}]' ;; *) echo boom >&2; exit 1 ;; esac
EOF
cat > "$T/bin/git" <<'EOF'
#!/bin/sh
case "$*" in *"branch --show-current"*) echo "${FAKE_BRANCH:-}" ;; esac
exit 0
EOF
cat > "$T/bin/tmux" <<'EOF'
#!/bin/sh
case "$*" in *display-message*) echo "$CST" ;; *set-option*) echo "$*" >> "$CST/tmux.log" ;; esac
exit 0
EOF
# stat: o do nó é GNU e o do mini é BSD; os dois sabores são EMULADOS por cima do stat de verdade, então o teste vale nos dois lados.
CST_RSTAT=$(command -v stat); if "$CST_RSTAT" -c %Y "$T" >/dev/null 2>&1; then CST_RMODE=gnu; else CST_RMODE=bsd; fi; export CST_RSTAT CST_RMODE
# BSD: -f %m devolve o mtime, -c é opção ilegal (rc 1)
cat > "$T/bin/stat" <<'EOF'
#!/bin/sh
case "$1" in
  -c) echo "stat: illegal option -- c" >&2; exit 1 ;;
  -f) if [ "$2" = "%m" ]; then shift 2; if [ "$CST_RMODE" = gnu ]; then exec "$CST_RSTAT" -c %Y "$@"; else exec "$CST_RSTAT" -f %m "$@"; fi; fi ;;
esac
exec "$CST_RSTAT" "$@"
EOF
# GNU: -c %Y devolve o mtime; -f é "filesystem": %m vira nome de arquivo (erro), imprime o resto e sai 1
cat > "$T/gnu/stat" <<'EOF'
#!/bin/sh
case "$1" in
  -f) echo "  File: \"$3\""; echo "    ID: 0 Namelen: 255 Type: ext2/ext3"; exit 1 ;;
  -c) shift 2; if [ "$CST_RMODE" = gnu ]; then exec "$CST_RSTAT" -c %Y "$@"; else exec "$CST_RSTAT" -f %m "$@"; fi ;;
esac
exec "$CST_RSTAT" "$@"
EOF
# o script só roda gc/bd por um timeout de verdade (to()); se o PATH de quem roda este teste não tem coreutils, um stand-in que só repassa
if ! command -v timeout >/dev/null 2>&1 && ! command -v gtimeout >/dev/null 2>&1; then
  printf '#!/bin/sh\nwhile [ "${1#-}" != "$1" ]; do case "$1" in -k) shift 2 ;; *) shift ;; esac; done\nshift\nexec "$@"\n' > "$T/bin/timeout"
fi
printf '#!/bin/sh\nexit 2\n' > "$T/badgrep/grep"        # grep que não consegue ler
printf '#!/bin/sh\nexit 1\n' > "$T/badmv/mv"            # mv que falha (cache não gravável)
printf '#!/bin/sh\necho abc\n' > "$T/junkstat/stat"     # stat que responde lixo com rc 0
printf "#!/bin/sh\ntrap '' TERM\nsleep 12\n" > "$T/stubborn.sh"
ln -s "$(command -v sleep)" "$T/nobound/sleep"; ln -s "$(command -v sleep)" "$T/gonly/sleep"
# só gtimeout (o mini sem o gnubin do coreutils): o timeout de verdade sob outro nome
RT=$(command -v timeout || true); [ -n "$RT" ] && ln -s "$RT" "$T/gonly/gtimeout"
chmod +x "$T/bin/"* "$T/gnu/stat" "$T/badgrep/grep" "$T/badmv/mv" "$T/junkstat/stat" "$T/stubborn.sh"
pass=0; fail=0; failed=""
chk() { if [ "$2" = 0 ]; then pass=$((pass+1)); echo "ok   $1 $3"; else fail=$((fail+1)); failed="$failed $1"; echo "FAIL $1 $3"; fi; }
has() { case "$1" in *"$2"*) return 0 ;; esac; return 1; }
tick() { PATH="${TICKPRE:+$TICKPRE:}$T/bin:$PATH" sh "$EXE" sess "x.$AG" "$T" 2>/dev/null; }
waitall() { local _; for _ in $(seq 1 100); do ls "$C"/*.lock >/dev/null 2>&1 || break; sleep 0.1; done; }
age() { local e s; e=$(( $(date +%s) - $2 )); s=$(date -r "$e" +%Y%m%d%H%M.%S 2>/dev/null) || s=$(date -d "@$e" +%Y%m%d%H%M.%S); touch -t "$s" "$1"; }
calls() { [ -f "$T/calls" ] && wc -l < "$T/calls" | tr -d ' ' || echo 0; }
bdcalls() { [ -f "$T/bdcalls" ] && wc -l < "$T/bdcalls" | tr -d ' ' || echo 0; }
reset() { rm -f "$T/calls" "$T/bdcalls" "$T/tmux.log" "$C"/* 2>/dev/null; rmdir "$C"/*.lock 2>/dev/null; mkdir -p "$C"; }
lastbg() { tail -1 "$T/tmux.log" 2>/dev/null | sed -n 's/.*bg=\(#[0-9a-f]*\).*/\1/p'; }
seed() { reset; echo "$1" > "$C/mail-$AG"; age "$C/mail-$AG" "$2"; }   # cache de correio com o valor $1 e a idade $2 s
# restos no cache: tudo que não é o cache, o trinco, o marcador, o carimbo de tentativa ou o título (os temporários de um refresher morto)
strays() { local f n=0; for f in "$C"/*; do case "${f##*/}" in "mail-$AG"|"mail-$AG.lock"|"mail-$AG.fail"|"mail-$AG.tried"|title-*) ;; *) [ -e "$f" ] && n=$((n+1)) ;; esac; done; echo "$n"; }
# estado de um refresher morto (kill -9 entre o mktemp e o rm): temporários no cache e o trinco ainda lá
#   O kill é de verdade quando o pkill roda (nó Linux). Em sessão de agente do mini o pkill é BLOQUEADO (rc 77), nada morre e o refresher termina limpo
#   (0 resto): aí o mesmo resto é montado à mão (2 temporários e o trinco), o que o kill -9 deixaria.
leak() {
  seed 7 400; FAKE_KILLPAT="crew-status.sh sess x.$AG" FAKE_FAIL=1 tick >/dev/null; sleep 1
  if [ "$(strays)" = 0 ]; then rmdir "$C/mail-$AG.lock" 2>/dev/null; : > "$C/tmp.mail-$AG.dead1"; : > "$C/tmp.mail-err.dead2"; mkdir "$C/mail-$AG.lock"; fi
}
secs() { local s e; s=$(date +%s); "$@" >/dev/null 2>&1; e=$(date +%s); echo $((e - s)); }

# ---- F1: a falha não é refeita a cada tick ----
seed 7 400; FAKE_FAIL=1 tick >/dev/null; waitall; FAKE_FAIL=1 tick >/dev/null; waitall
[ "$(calls)" = 1 ]; chk F1a $? "gc que falha: o 2º tick seguido NÃO consulta de novo (a falha espera)"
reset; for _ in 1 2; do FAKE_BD=fail FAKE_BRANCH=crew/ga-abc123 tick >/dev/null; waitall; done
[ "$(bdcalls)" = 1 ]; chk F1b $? "bd show que falha (branch com cara de bead): o 2º tick NÃO consulta de novo"
seed 7 400; FAKE_FAIL=1 tick >/dev/null; waitall; [ -f "$C/mail-$AG.tried" ] && age "$C/mail-$AG.tried" 400; FAKE_FAIL=1 tick >/dev/null; waitall
[ "$(calls)" = 2 ]; chk F1c $? "controle: passado o TTL (carimbo de tentativa de 400 s) volta a tentar"
seed 7 400; FAKE_FAIL=1 tick >/dev/null; waitall; [ -f "$C/mail-$AG.tried" ] && age "$C/mail-$AG.tried" 120; FAKE_FAIL=1 tick >/dev/null; waitall
[ "$(calls)" = 1 ]; chk F1d $? "carimbo de tentativa de 120 s ainda segura a nova tentativa (o recuo é o TTL de 300 s, não os ~60 s de antes de ga-iklv818)"
seed 7 400; FAKE_FAIL=1 tick >/dev/null; waitall; [ -f "$C/mail-$AG.tried" ] && age "$C/mail-$AG.tried" 400; tick >/dev/null; waitall
n=$(calls); tick >/dev/null; waitall
[ "$(calls)" = "$n" ] && [ ! -e "$C/mail-$AG.fail" ] && [ "$(cat "$C/mail-$AG")" = 7 ]; chk F1e $? "controle: falha e depois sucesso → cache novo, sem carimbo, e o TTL normal volta a valer"
seed 7 400; TICKPRE="$T/badmv" tick >/dev/null; waitall; TICKPRE="$T/badmv" tick >/dev/null; waitall
[ "$(calls)" = 1 ] && [ "$(cat "$C/mail-$AG")" = 7 ] && [ "$(strays)" = 0 ]; chk F1f $? "mv que falha conta como falha: a consulta não é refeita no tick seguinte, o 7 fica e não sobra temporário"

# ---- F2: contagem velha ou desconhecida não parece fresca ----
seed 7 700; bar=$(FAKE_FAIL=1 tick); waitall
has "$bar" "📬 7?" && [ "$(lastbg)" = "#c0392b" ]; chk F2a $? "gc falhando, 7 com 700 s (> 2×TTL): '📬 7?' e a barra segue em alerta"
seed 7 400; bar=$(FAKE_FAIL=1 tick); waitall
has "$bar" "📬 7" && ! has "$bar" "📬 7?"; chk F2b $? "controle: 7 com 400 s (dentro de 2×TTL) → '📬 7' sem '?'"
seed 0 700; bar=$(FAKE_FAIL=1 tick); waitall
has "$bar" "📬 ?" && ! has "$bar" "PRECISA" && [ "$(lastbg)" != "#c0392b" ]; chk F2c $? "gc falhando, 0 com 700 s: '📬 ?' (não vale 'sem correio') e sem alerta"
reset; FAKE_FAIL=1 tick >/dev/null; waitall; bar=$(FAKE_FAIL=1 tick); waitall
has "$bar" "📬 ?"; chk F2d $? "nunca leu e a última tentativa falhou → '📬 ?'"
reset; bar=$(tick); waitall
! has "$bar" "📬"; chk F2e $? "controle: 1º tick, sem cache e sem falha registrada → sem '📬' (o refresh só foi disparado)"
seed 7 700; FAKE_FAIL=1 tick >/dev/null; waitall; [ -f "$C/mail-$AG.tried" ] && age "$C/mail-$AG.tried" 400; tick >/dev/null; waitall; bar=$(tick); waitall
has "$bar" "📬 7" && ! has "$bar" "📬 7?"; chk F2f $? "controle: o gc volta → '📬 7' sem '?'"
seed abc 10; bar=$(tick); waitall
has "$bar" "📬 ?"; chk F2g $? "cache com texto que não é número (ilegível) → '📬 ?', não 'sem correio'"

# ---- F3: o que conta como caixa vazia ----
seed 7 400; FAKE_WARNERR=1 tick >/dev/null; waitall
[ "$(cat "$C/mail-$AG")" = 7 ]; chk F3a $? "rc 1 + stdout vazio + stderr 'warning: dolt connection refused' (erro com cara de aviso) → FALHA: o 7 não vira 0"
seed 7 400; FAKE_WARN=1 FAKE_EMPTY=1 tick >/dev/null; waitall
[ "$(cat "$C/mail-$AG")" = 0 ]; chk F3b $? "controle: caixa vazia com 3 linhas 'warning: builtin pack' (no formato do gc real) → 0"
seed 7 400; FAKE_WARN=1 FAKE_ERR=1 tick >/dev/null; waitall
[ "$(cat "$C/mail-$AG")" = 7 ]; chk F3c $? "controle: as linhas do pack + um erro de verdade no stderr → falha, o 7 fica"
seed 7 400; FAKE_EMPTY=1 TICKPRE="$T/badgrep" tick >/dev/null; waitall
[ "$(cat "$C/mail-$AG")" = 7 ]; chk F3d $? "grep que não consegue ler o stderr (rc 2) → falha, NÃO caixa vazia: o 7 fica"

# ---- F4: to() nunca roda sem prazo ----
TOF="$T/to.sh"; sed -n '/^to() {/,/^}/p' "$EXE" > "$TOF"
[ -s "$TOF" ]; chk F4x $? "a função to() foi extraída do script"
s=$(secs env PATH="$T/nobound" /bin/sh -c ". '$TOF'; to 1 sleep 6")
[ "$s" -le 4 ]; chk F4a $? "sem timeout nem gtimeout no PATH: 'to 1 sleep 6' NÃO fica 6 s rodando sem prazo (voltou em $s s)"
s=$(secs /bin/sh -c ". '$TOF'; to 1 '$T/stubborn.sh'")
[ "$s" -le 9 ]; chk F4b $? "com timeout: o filho que IGNORA TERM (dorme 12 s) é morto de qualquer jeito: voltou em $s s"
s=$(secs /bin/sh -c ". '$TOF'; to 1 sleep 6")
[ "$s" -le 4 ]; chk F4c $? "controle: com timeout, 'to 1 sleep 6' volta em ~1 s (voltou em $s s)"
s=$(secs env PATH="$T/gonly" /bin/sh -c ". '$TOF'; to 1 '$T/stubborn.sh'")
[ "$s" -le 9 ]; chk F4d $? "só gtimeout no PATH: o filho que ignora TERM também é morto de qualquer jeito (voltou em $s s)"

# ---- F5: temporário de refresher morto e o mtime nos dois stat ----
leak; s0=$(strays)
for f in "$C"/*; do case "${f##*/}" in "mail-$AG"|"mail-$AG.fail"|title-*) ;; *) age "$f" 1200 ;; esac; done
FAKE_FAIL=1 tick >/dev/null; waitall
[ "$s0" -ge 1 ] && [ "$(calls)" = 2 ] && [ "$(strays)" = 0 ]; chk F5a $? "refresher morto deixou $s0 resto(s) e o trinco; o próximo refresh varre os de 20 min (restos agora: $(strays))"
leak; s0=$(strays); [ -d "$C/mail-$AG.lock" ] && age "$C/mail-$AG.lock" 200; [ -f "$C/mail-$AG.tried" ] && age "$C/mail-$AG.tried" 400
FAKE_FAIL=1 tick >/dev/null; waitall
[ "$s0" -ge 1 ] && [ "$(calls)" = 2 ] && [ "$(strays)" = "$s0" ]; chk F5b $? "controle: temporário NOVO (podia ser de um refresher vivo) NÃO é varrido (restos antes $s0, depois $(strays))"
reset; TICKPRE="$T/gnu" tick > "$T/o1"; r1=$?; waitall; TICKPRE="$T/gnu" tick > "$T/o2"; r2=$?; waitall
[ "$r1" = 0 ] && [ "$r2" = 0 ] && [ "$(calls)" = 1 ] && [ -s "$T/o2" ]; chk F5c $? "stat GNU (-f é filesystem): 2 ticks seguidos → 1 consulta, os dois saem 0 e o 2º imprime a barra (rc $r1/$r2, consultas $(calls))"
reset; tick >/dev/null; waitall; tick >/dev/null; waitall
[ "$(calls)" = 1 ]; chk F5d $? "controle: stat BSD (só -f %m; -c é ilegal): 2 ticks seguidos → 1 consulta"
seed 7 1500; echo x > "$C/title-ga-old1"; age "$C/title-ga-old1" 1500; : > "$C/mail-$AG.fail"; age "$C/mail-$AG.fail" 1500
FAKE_FAIL=1 tick >/dev/null; waitall
[ "$(cat "$C/mail-$AG")" = 7 ] && [ -f "$C/title-ga-old1" ]; chk F5e $? "controle: a varredura leva só os temporários: o cache e o título de 25 min continuam lá"
reset; TICKPRE="$T/junkstat" tick >/dev/null; waitall; TICKPRE="$T/junkstat" tick > "$T/o3"; r3=$?; waitall
[ "$r3" = 0 ] && has "$(cat "$T/o3")" "📬 7?"; chk F5f $? "stat que responde lixo com rc 0: o tick sai 0 e a idade que não deu para ler vale '📬 7?' (rc $r3)"

echo "crew-status ga-z4oexn5 repro: PASS=$pass FAIL=$fail"
echo "RESULTADO falhas=$fail de $((pass + fail)):${failed:- nenhuma}"
[ "$fail" = 0 ]
