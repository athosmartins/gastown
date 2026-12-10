#!/bin/bash
# crew-status.selftest.sh — ga-iklv818: a barra das crews consulta o correio no máximo 1x a cada 5 min (enquanto o gc responde) e nunca bloqueia.
#
# Contents
#   O que prova · Como
#
# O QUE PROVA: 2 ticks seguidos → 1 `gc mail check` só · o tick volta na hora mesmo com `gc` lento (5 s) · `gc` que falha não
#   apaga o número de e-mails já em cache, o tick sai 0 e a consulta só se repete depois de ~60 s, não a cada tick (ga-z4oexn5) ·
#   cache mais velho que 300 s → nova consulta · to() sem timeout/gtimeout não roda o comando · o trinco só é solto depois do
#   prazo do gc + o -k · stat que não dá a idade: cache vale como velho (refaz), carimbo e trinco sem idade esperam.
#   Os casos que reproduzem os 5 achados do gate (ga-z4oexn5) estão em crew-status-ga-z4oexn5-repro.selftest.sh.
# COMO: PATH com `gc`/`bd`/`tmux` falsos; cache isolado via GC_FOOTER_CACHE; idade por touch -t (vale no date GNU e no BSD).
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"; EXE="${EXE:-$HERE/crew-status.sh}"
T=$(mktemp -d "${TMPDIR:-/tmp}/crewst.XXXXXX"); AG="selftest$$x"; C="$T/cache"; export GC_FOOTER_CACHE="$C"
trap 'rm -rf "$T"' EXIT
mkdir -p "$T/bin" "$T/nobound" "$T/failstat" "$T/junkstat"
# gc falso com a semântica REAL (gc mail check --help: sai 0 com "<N> unread…" se há correio, 1 com saída vazia se a caixa está vazia)
printf '#!/bin/sh\necho x >> "%s/calls"\nsleep "${FAKE_SLEEP:-0}"\n[ "${FAKE_FAIL:-}" = 1 ] && exit 3\n[ "${FAKE_WARN:-}" = 1 ] && echo "warning: builtin pack \"dolt\" on disk differs" >&2\n[ "${FAKE_ERR:-}" = 1 ] && { echo "not a city directory" >&2; exit 1; }\n[ "${FAKE_EMPTY:-}" = 1 ] && exit 1\necho "7 unread message(s)"\n' "$T" > "$T/bin/gc"
printf '#!/bin/sh\nexit 0\n' > "$T/bin/bd"; printf '#!/bin/sh\nexit 0\n' > "$T/bin/tmux"
# o script só roda gc/bd por um timeout de verdade (to()); se o PATH de quem roda este teste não tem coreutils, um stand-in que só repassa
if ! command -v timeout >/dev/null 2>&1 && ! command -v gtimeout >/dev/null 2>&1; then
  printf '#!/bin/sh\nwhile [ "${1#-}" != "$1" ]; do case "$1" in -k) shift 2 ;; *) shift ;; esac; done\nshift\nexec "$@"\n' > "$T/bin/timeout"
fi
# stat que não consegue ler o carimbo de falha (*.fail) e repassa o resto ao stat do host
printf '#!/bin/sh\ncase "$*" in *.fail*) exit 1 ;; esac\nexec "%s" "$@"\n' "$(command -v stat)" > "$T/failstat/stat"
# stat que responde lixo com rc 0 (nenhuma idade é lida)
printf '#!/bin/sh\necho abc\n' > "$T/junkstat/stat"
chmod +x "$T/bin/"* "$T/failstat/stat" "$T/junkstat/stat"
pass=0; fail=0; chk() { if [ "$1" = 0 ]; then pass=$((pass+1)); echo "ok   $2"; else fail=$((fail+1)); echo "FAIL $2"; fi; }
tick() { PATH="$T/bin:$PATH" sh "$EXE" sess "x.$AG" "$T" >/dev/null 2>&1; }
tickfs() { PATH="$T/failstat:$T/bin:$PATH" sh "$EXE" sess "x.$AG" "$T" >/dev/null 2>&1; }
tickjs() { PATH="$T/junkstat:$T/bin:$PATH" sh "$EXE" sess "x.$AG" "$T" >/dev/null 2>&1; }
waitlock() { for _ in $(seq 1 60); do [ -d "$C/mail-$AG.lock" ] || break; sleep 0.1; done; }
calls() { [ -f "$T/calls" ] && wc -l < "$T/calls" | tr -d ' ' || echo 0; }
age() { local e s; e=$(( $(date +%s) - $2 )); s=$(date -r "$e" +%Y%m%d%H%M.%S 2>/dev/null) || s=$(date -d "@$e" +%Y%m%d%H%M.%S); touch -t "$s" "$1"; }
oldcache() { age "$C/mail-$AG" "$1"; rm -f "$C/mail-$AG.fail"; }   # cenário novo: cache com a idade $1 s e sem carimbo de falha
tick; waitlock; tick; waitlock
chk $([ "$(calls)" = 1 ] && [ "$(cat $C/mail-$AG)" = 7 ]; echo $?) "2 ticks seguidos → 1 consulta; o cache guarda 7"
oldcache 200; tick; waitlock
chk $([ "$(calls)" = 1 ]; echo $?) "cache de 200 s ainda vale (TTL 300 s) → nenhuma consulta nova"
oldcache 400; s=$(date +%s); FAKE_SLEEP=5 tick; e=$(date +%s)
chk $([ $((e - s)) -le 2 ]; echo $?) "tick com gc lento (5 s) volta na hora"
for _ in $(seq 1 100); do [ "$(calls)" = 2 ] && break; sleep 0.1; done; waitlock; chk $([ "$(calls)" = 2 ]; echo $?) "cache de 400 s → uma consulta nova em segundo plano"
oldcache 400; FAKE_FAIL=1 tick; rc=$?; sleep 1; waitlock
chk $([ $rc = 0 ] && [ "$(cat $C/mail-$AG)" = 7 ]; echo $?) "gc que falha → tick sai 0 e o número em cache não é apagado"
# a falha espera: o carimbo mail-<base>.fail segura a consulta seguinte por ~60 s (ga-z4oexn5); com a idade dele em 120 s volta a tentar
n1=$(calls); FAKE_FAIL=1 tick; waitlock
chk $([ "$(calls)" = "$n1" ] && [ -f "$C/mail-$AG.fail" ]; echo $?) "gc que falhou agora há pouco → o tick seguinte NÃO consulta de novo (carimbo .fail)"
age "$C/mail-$AG.fail" 120; FAKE_FAIL=1 tick; waitlock
chk $([ "$(calls)" = $((n1 + 1)) ]; echo $?) "carimbo de 120 s → volta a tentar"
# carimbo que o stat não consegue ler = espera (não martela o Dolt): com a idade em 120 s o stat normal deixaria tentar
age "$C/mail-$AG.fail" 120; n2=$(calls); FAKE_FAIL=1 tickfs; waitlock
chk $([ "$(calls)" = "$n2" ]; echo $?) "carimbo que o stat não consegue ler → espera, não consulta"
# stat que responde lixo (rc 0): a idade do cache não é lida → vale como velho e refaz (com o stat normal, 10 s ainda valeria); o trinco que não dá
# para datar NÃO é solto (um refresher vivo pode estar com ele)
oldcache 10; n3=$(calls); tickjs; waitlock
chk $([ "$(calls)" = $((n3 + 1)) ]; echo $?) "stat com lixo: a idade do cache não é lida → cache velho, refaz"
rm -f "$C/mail-$AG" "$C/mail-$AG.fail"; mkdir "$C/mail-$AG.lock"; n4=$(calls); tickjs; sleep 1
chk $([ "$(calls)" = "$n4" ] && [ -d "$C/mail-$AG.lock" ]; echo $?) "stat com lixo: o trinco que não dá para datar não é solto"
rmdir "$C/mail-$AG.lock" 2>/dev/null; echo 7 > "$C/mail-$AG"
# caixa vazia (rc 1, saída vazia) é a resposta NORMAL: vira 0 no cache e o TTL vale (revisão do gate ga-9gry7wk)
oldcache 400; n0=$(calls); FAKE_EMPTY=1 tick; sleep 1; waitlock
chk $([ "$(cat $C/mail-$AG)" = 0 ]; echo $?) "caixa vazia (gc sai 1 sem texto) → cache 0, a barra sai do alerta"
FAKE_EMPTY=1 tick; waitlock; FAKE_EMPTY=1 tick; waitlock
chk $([ "$(calls)" = $((n0 + 1)) ]; echo $?) "caixa vazia → o TTL vale: 2 ticks seguidos não consultam de novo"
# gc que sai 1 com ERRO no stderr (stdout vazio) NÃO é caixa vazia: o cache fica (gate ga-3lykciu, issue 1/2)
echo 7 > "$C/mail-$AG"; oldcache 400; FAKE_ERR=1 tick; sleep 1; waitlock
chk $([ "$(cat $C/mail-$AG)" = 7 ]; echo $?) "gc sai 1 com erro no stderr → o número em cache (7) não vira 0"
# fetch_title: bd que falha, estoura ou devolve sem título NÃO troca o título em cache (gate ga-3lykciu, issue 3)
FT="$T/ft.sh"; { echo 'to() { shift; "$@"; }'; sed -n '/^fetch_title()/p' "$EXE"; } > "$FT"
ft() { PATH="$T/bin:$PATH" FAKE_BD="$1" sh -c ". '$FT'; fetch_title ga-zz1"; }
cat > "$T/bin/bd" <<'FAKEBD'
#!/bin/sh
case "$FAKE_BD" in ok) echo '[{"title":"GOOD TITLE"}]' ;; fail) echo boom >&2; exit 1 ;; notitle) echo '[{}]' ;; esac
FAKEBD
chmod +x "$T/bin/bd"
o=$(ft ok); r=$?; chk $([ $r = 0 ] && [ "$o" = "GOOD TITLE" ]; echo $?) "fetch_title com bd ok → devolve o título"
o=$(ft fail); r=$?; chk $([ $r != 0 ] && [ -z "$o" ]; echo $?) "fetch_title com bd que falha → rc≠0 (o cache não é trocado)"
o=$(ft notitle); r=$?; chk $([ $r != 0 ] && [ -z "$o" ]; echo $?) "fetch_title sem título → rc≠0 (o cache não é trocado)"
# o gc REAL imprime "warning: builtin pack …" no stderr em toda chamada: caixa vazia com esse aviso continua sendo 0 e o TTL vale
echo 7 > "$C/mail-$AG"; oldcache 400; n0=$(calls); FAKE_WARN=1 FAKE_EMPTY=1 tick; sleep 1; waitlock
chk $([ "$(cat $C/mail-$AG)" = 0 ]; echo $?) "caixa vazia com 'warning:' no stderr (o gc real) → cache 0"
FAKE_WARN=1 FAKE_EMPTY=1 tick; waitlock; FAKE_WARN=1 FAKE_EMPTY=1 tick; waitlock
chk $([ "$(calls)" = $((n0 + 1)) ]; echo $?) "caixa vazia com 'warning:' → o TTL vale (sem nova consulta)"
oldcache 400; FAKE_WARN=1 tick; sleep 1; waitlock
chk $([ "$(cat $C/mail-$AG)" = 7 ]; echo $?) "correio com 'warning:' no stderr (rc 0) → lê 7"
# to(): sem timeout nem gtimeout não há como pôr prazo, então o comando NÃO roda (rc 127); com timeout roda e devolve a saída (ga-z4oexn5)
TO="$T/to.sh"; sed -n '/^to() {/,/^}/p' "$EXE" > "$TO"; ln -s "$(command -v sleep)" "$T/nobound/sleep"
printf '#!/bin/sh\necho ran > "%s/ran"\n' "$T" > "$T/ran.sh"; chmod +x "$T/ran.sh"
env PATH="$T/nobound" /bin/sh -c ". '$TO'; to 1 '$T/ran.sh'" >/dev/null 2>&1; rc=$?
chk $([ "$rc" = 127 ] && [ ! -e "$T/ran" ]; echo $?) "sem timeout nem gtimeout, to() não roda o comando e sai 127"
o=$(env PATH="$T/bin:$PATH" /bin/sh -c ". '$TO'; to 5 /bin/echo hi" 2>/dev/null)
chk $([ "$o" = hi ]; echo $?) "com timeout, to() roda o comando e devolve a saída"
# o trinco velho só é solto depois do prazo do gc + o -k: senão um refresher ainda vivo perderia o trinco para um 2º
dl=$(sed -n 's/.*to \([0-9][0-9]*\) gc mail check.*/\1/p' "$EXE" | head -1)
kg=$(sed -n 's/.*timeout -k \([0-9][0-9]*\) .*/\1/p' "$EXE" | head -1)
th=$(sed -n '/now - lm/s/.*-gt \([0-9][0-9]*\).*/\1/p' "$EXE" | head -1)
chk $([ -n "$dl" ] && [ -n "$kg" ] && [ -n "$th" ] && [ "$th" -gt $((dl + kg)) ]; echo $?) "o trinco velho (${th:-?} s) é maior que o prazo do gc (${dl:-?} s) + o -k (${kg:-?} s)"
echo "crew-status selftest: PASS=$pass FAIL=$fail"; [ "$fail" = 0 ]
