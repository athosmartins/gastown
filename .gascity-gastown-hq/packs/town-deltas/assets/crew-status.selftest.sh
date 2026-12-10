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
printf '#!/bin/sh\necho x >> "%s/calls"\nsleep "${FAKE_SLEEP:-0}"\n[ "${FAKE_FAIL:-}" = 1 ] && exit 3\n[ "${FAKE_EMPTY:-}" = 1 ] && exit 1\necho "7 unread message(s)"\n' "$T" > "$T/bin/gc"
printf '#!/bin/sh\nexit 0\n' > "$T/bin/bd"; printf '#!/bin/sh\nexit 0\n' > "$T/bin/tmux"; chmod +x "$T/bin/"*
pass=0; fail=0; chk() { if [ "$1" = 0 ]; then pass=$((pass+1)); echo "ok   $2"; else fail=$((fail+1)); echo "FAIL $2"; fi; }
tick() { PATH="$T/bin:$PATH" sh "$EXE" sess "x.$AG" "$T" >/dev/null 2>&1; }
waitlock() { for _ in $(seq 1 60); do [ -d "$C/mail-$AG.lock" ] || break; sleep 0.1; done; }
calls() { [ -f "$T/calls" ] && wc -l < "$T/calls" | tr -d ' ' || echo 0; }
tick; waitlock; tick; waitlock
chk $([ "$(calls)" = 1 ] && [ "$(cat $C/mail-$AG)" = 7 ]; echo $?) "2 ticks seguidos → 1 consulta; o cache guarda 7"
touch -t "$(date -r $(( $(date +%s) - 200 )) +%Y%m%d%H%M.%S)" "$C/mail-$AG"; tick; waitlock
chk $([ "$(calls)" = 1 ]; echo $?) "cache de 200 s ainda vale (TTL 300 s) → nenhuma consulta nova"
touch -t "$(date -r $(( $(date +%s) - 400 )) +%Y%m%d%H%M.%S)" "$C/mail-$AG"; s=$(date +%s); FAKE_SLEEP=5 tick; e=$(date +%s)
chk $([ $((e - s)) -le 2 ]; echo $?) "tick com gc lento (5 s) volta na hora"
sleep 5.5; waitlock; chk $([ "$(calls)" = 2 ]; echo $?) "cache de 400 s → uma consulta nova em segundo plano"
touch -t "$(date -r $(( $(date +%s) - 400 )) +%Y%m%d%H%M.%S)" "$C/mail-$AG"; FAKE_FAIL=1 tick; rc=$?; sleep 1; waitlock
chk $([ $rc = 0 ] && [ "$(cat $C/mail-$AG)" = 7 ]; echo $?) "gc que falha → tick sai 0 e o número em cache não é apagado"
# caixa vazia (rc 1, saída vazia) é a resposta NORMAL: vira 0 no cache e o TTL vale (revisão do gate ga-9gry7wk)
touch -t "$(date -r $(( $(date +%s) - 400 )) +%Y%m%d%H%M.%S)" "$C/mail-$AG"; n0=$(calls); FAKE_EMPTY=1 tick; sleep 1; waitlock
chk $([ "$(cat $C/mail-$AG)" = 0 ]; echo $?) "caixa vazia (gc sai 1 sem texto) → cache 0, a barra sai do alerta"
FAKE_EMPTY=1 tick; waitlock; FAKE_EMPTY=1 tick; waitlock
chk $([ "$(calls)" = $((n0 + 1)) ]; echo $?) "caixa vazia → o TTL vale: 2 ticks seguidos não consultam de novo"
echo "crew-status selftest: PASS=$pass FAIL=$fail"; [ "$fail" = 0 ]
