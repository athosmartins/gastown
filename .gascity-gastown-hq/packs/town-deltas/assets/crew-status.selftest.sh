#!/bin/bash
# crew-status.selftest.sh — ga-iklv818: a barra das crews consulta o correio no máximo 1x a cada 5 min e nunca bloqueia.
#
# Contents
#   O que prova · Como
#
# O QUE PROVA: 2 ticks seguidos → 1 `gc mail check` só · o tick volta na hora mesmo com `gc` lento (5 s) · `gc` que falha não
#   apaga o número de e-mails já em cache e o tick sai 0 · cache mais velho que 300 s → nova consulta.
# COMO: PATH com `gc`/`bd`/`tmux` falsos; cache isolado (CACHE é /tmp/gc-footer-cache no script: o teste usa um AGENT único).
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"; EXE="${EXE:-$HERE/crew-status.sh}"
T=$(mktemp -d "${TMPDIR:-/tmp}/crewst.XXXXXX"); AG="selftest$$x"; C=/tmp/gc-footer-cache
trap 'rm -rf "$T" "$C/mail-$AG" "$C/mail-$AG.lock" "$C/mail-$AG.tmp"' EXIT
mkdir -p "$T/bin"
printf '#!/bin/sh\necho x >> "%s/calls"\nsleep "${FAKE_SLEEP:-0}"\n[ "${FAKE_FAIL:-}" = 1 ] && exit 3\necho "7 unread"\n' "$T" > "$T/bin/gc"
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
echo "crew-status selftest: PASS=$pass FAIL=$fail"; [ "$fail" = 0 ]
