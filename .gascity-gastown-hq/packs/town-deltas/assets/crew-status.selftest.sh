#!/bin/bash
# crew-status.selftest.sh — ga-iklv818: a barra das crews consulta o correio no máximo 1x a cada 5 min e nunca bloqueia.
#
# Contents
#   O que prova · Como
#
# O QUE PROVA: 2 ticks seguidos → 1 `gc mail check` só · o tick volta na hora mesmo com `gc` lento (5 s) · `gc` que falha não
#   apaga o número de e-mails já em cache e o tick sai 0 · cache mais velho que 300 s → nova consulta.
# COMO: PATH com `gc`/`bd`/`tmux` falsos; cache isolado via GC_FOOTER_CACHE.
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"; EXE="${EXE:-$HERE/crew-status.sh}"
T=$(mktemp -d "${TMPDIR:-/tmp}/crewst.XXXXXX"); AG="selftest$$x"; C="$T/cache"; export GC_FOOTER_CACHE="$C"
trap 'rm -rf "$T"' EXIT
mkdir -p "$T/bin"
# gc falso com a semântica REAL (gc mail check --help: sai 0 com "<N> unread…" se há correio, 1 com saída vazia se a caixa está vazia)
printf '#!/bin/sh\necho x >> "%s/calls"\nsleep "${FAKE_SLEEP:-0}"\n[ "${FAKE_FAIL:-}" = 1 ] && exit 3\n[ "${FAKE_WARN:-}" = 1 ] && echo "warning: builtin pack \"dolt\" on disk differs" >&2\n[ "${FAKE_ERR:-}" = 1 ] && { echo "not a city directory" >&2; exit 1; }\n[ "${FAKE_EMPTY:-}" = 1 ] && exit 1\necho "7 unread message(s)"\n' "$T" > "$T/bin/gc"
printf '#!/bin/sh\nexit 0\n' > "$T/bin/bd"; printf '#!/bin/sh\nexit 0\n' > "$T/bin/tmux"; chmod +x "$T/bin/"*
pass=0; fail=0; chk() { if [ "$1" = 0 ]; then pass=$((pass+1)); echo "ok   $2"; else fail=$((fail+1)); echo "FAIL $2"; fi; }
tick() { PATH="$T/bin:$PATH" sh "$EXE" sess "x.$AG" "$T" >/dev/null 2>&1; }
waitlock() { for _ in $(seq 1 60); do [ -d "$C/mail-$AG.lock" ] || break; sleep 0.1; done; }
agecache() { for _f in "$C/mail-$AG" "$C/mail-$AG.tried"; do [ -e "$_f" ] && touch -t "$(date -r $(( $(date +%s) - $1 )) +%Y%m%d%H%M.%S)" "$_f"; done; }
calls() { [ -f "$T/calls" ] && wc -l < "$T/calls" | tr -d ' ' || echo 0; }
tick; waitlock; tick; waitlock
chk $([ "$(calls)" = 1 ] && [ "$(cat $C/mail-$AG)" = 7 ]; echo $?) "2 ticks seguidos → 1 consulta; o cache guarda 7"
agecache 200; tick; waitlock
chk $([ "$(calls)" = 1 ]; echo $?) "cache de 200 s ainda vale (TTL 300 s) → nenhuma consulta nova"
agecache 400; s=$(date +%s); FAKE_SLEEP=5 tick; e=$(date +%s)
chk $([ $((e - s)) -le 2 ]; echo $?) "tick com gc lento (5 s) volta na hora"
for _ in $(seq 1 100); do [ "$(calls)" = 2 ] && break; sleep 0.1; done; waitlock; chk $([ "$(calls)" = 2 ]; echo $?) "cache de 400 s → uma consulta nova em segundo plano"
agecache 400; FAKE_FAIL=1 tick; rc=$?; sleep 1; waitlock
chk $([ $rc = 0 ] && [ "$(cat $C/mail-$AG)" = 7 ]; echo $?) "gc que falha → tick sai 0 e o número em cache não é apagado"
# caixa vazia (rc 1, saída vazia) é a resposta NORMAL: vira 0 no cache e o TTL vale (revisão do gate ga-9gry7wk)
agecache 400; n0=$(calls); FAKE_EMPTY=1 tick; sleep 1; waitlock
chk $([ "$(cat $C/mail-$AG)" = 0 ]; echo $?) "caixa vazia (gc sai 1 sem texto) → cache 0, a barra sai do alerta"
FAKE_EMPTY=1 tick; waitlock; FAKE_EMPTY=1 tick; waitlock
chk $([ "$(calls)" = $((n0 + 1)) ]; echo $?) "caixa vazia → o TTL vale: 2 ticks seguidos não consultam de novo"
# gc que sai 1 com ERRO no stderr (stdout vazio) NÃO é caixa vazia: o cache fica (gate ga-3lykciu, issue 1/2)
echo 7 > "$C/mail-$AG"; agecache 400; FAKE_ERR=1 tick; sleep 1; waitlock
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
echo 7 > "$C/mail-$AG"; agecache 400; n0=$(calls); FAKE_WARN=1 FAKE_EMPTY=1 tick; sleep 1; waitlock
chk $([ "$(cat $C/mail-$AG)" = 0 ]; echo $?) "caixa vazia com 'warning:' no stderr (o gc real) → cache 0"
FAKE_WARN=1 FAKE_EMPTY=1 tick; waitlock; FAKE_WARN=1 FAKE_EMPTY=1 tick; waitlock
chk $([ "$(calls)" = $((n0 + 1)) ]; echo $?) "caixa vazia com 'warning:' → o TTL vale (sem nova consulta)"
agecache 400; FAKE_WARN=1 tick; sleep 1; waitlock
chk $([ "$(cat $C/mail-$AG)" = 7 ]; echo $?) "correio com 'warning:' no stderr (rc 0) → lê 7"
# consulta que FALHA também espera o TTL (10/12: falha a cada tick = 1 consulta contínua por crew, abandonos 306 -> 641/h)
agecache 400; n0=$(calls); FAKE_FAIL=1 tick; sleep 1; waitlock; FAKE_FAIL=1 tick; waitlock; FAKE_FAIL=1 tick; waitlock
chk $([ "$(calls)" = $((n0 + 1)) ]; echo $?) "consulta que falha → as seguintes esperam o TTL (1 consulta, não 3)"
rm -f "$C/mail-$AG" "$C/mail-$AG.tried"; n0=$(calls); FAKE_FAIL=1 tick; sleep 1; waitlock; FAKE_FAIL=1 tick; waitlock
chk $([ "$(calls)" = $((n0 + 1)) ]; echo $?) "sem cache nenhum e consulta que falha → também espera o TTL"
# cor da crew: o tema usa o nome CURTO (sem -wa/-ps); a chave do cache usa o nome inteiro. Crew com sufixo NÃO pode cair no cinza (gate ga-2isfytj)
mkdir -p "$T/assets"; printf 'batista|x|#7a2e2e|#f0d0d0\n' > "$T/assets/crew-theme.conf"
printf '#!/bin/sh\necho "$*" >> "%s/tmux.log"\n' "$T" > "$T/bin/tmux"; chmod +x "$T/bin/tmux"
cat > "$T/bin/gc" <<'FAKEGC'
#!/bin/sh
exit 1
FAKEGC
chmod +x "$T/bin/gc"
SAG="batista-wa"; rm -f "$T/tmux.log"; PATH="$T/bin:$PATH" sh "$EXE" sess "x.$SAG" "$T" >/dev/null 2>&1; sleep 1
for _ in $(seq 1 30); do [ -d "$C/mail-$SAG.lock" ] || break; sleep 0.1; done
rm -f "$T/tmux.log"; PATH="$T/bin:$PATH" sh "$EXE" sess "x.$SAG" "$T" >/dev/null 2>&1
chk $(grep -q 'status-style bg=#7a2e2e,fg=#f0d0d0' "$T/tmux.log" 2>/dev/null; echo $?) "crew com sufixo (batista-wa) sem correio → barra na cor dela, não no cinza padrão"
echo "crew-status selftest: PASS=$pass FAIL=$fail"; [ "$fail" = 0 ]
