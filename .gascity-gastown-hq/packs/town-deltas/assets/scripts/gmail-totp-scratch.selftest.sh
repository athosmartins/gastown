#!/usr/bin/env bash
# gmail-totp-scratch.selftest.sh (ga-5em7pzr, gate-fix 1) — os dois selftests do gmail-totp param sem apagar nada e sem chamar o script sob teste quando não há
# scratch (mktemp sai 1, ou sai 0 sem imprimir caminho) ou quando o bw serve falso não sobe. Cada um roda com o cwd numa pasta-isca dentro do scratch daqui,
# no /bin/bash (no mini, 3.2: `cd ""` sai 0 e fica onde está) e no bash do PATH.
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"
# vazio ou falhou → FATAL, nada é criado nem apagado
W=$(mktemp -d /tmp/gts.XXXXXX) && [ -n "$W" ] || { echo "FATAL: sem scratch" >&2; exit 2; }
W=$(cd "$W" && pwd -P) || exit 2
case "$W" in /tmp/gts.*|/private/tmp/gts.*) ;; *) echo "FATAL: scratch inutilizavel: $W" >&2; exit 2 ;; esac
trap 'find "$W" -mindepth 1 -delete 2>/dev/null; rmdir "$W" 2>/dev/null' EXIT
n=0; fails=0
ok() { n=$((n+1)); if [ "$1" = 0 ]; then echo "ok   $2"; else echo "FAIL $2"; fails=$((fails+1)); fi; }
mkdir -p "$W/mktemp-sai-1" "$W/mktemp-mudo" "$W/sem-servidor" || exit 2
printf '#!/bin/sh\nexit 1\n' > "$W/mktemp-sai-1/mktemp"
printf '#!/bin/sh\nexit 0\n' > "$W/mktemp-mudo/mktemp"
printf '#!/bin/sh\nexit 1\n' > "$W/sem-servidor/python3"
# o espião no lugar do gmail-totp: registra que foi chamado e com que porta
printf 'echo "porta=[${BW_SERVE_PORT-}]" >> "%s/calls"\nexit 5\n' "$W" > "$W/spy"
chmod +x "$W/mktemp-sai-1/mktemp" "$W/mktemp-mudo/mktemp" "$W/sem-servidor/python3" || exit 2
B="$W/isca"
run() { # <pasta do falso> <selftest> <bash> → RC
  mkdir -p "$B/sub/deep" || exit 2
  find "$B" -mindepth 1 -delete; mkdir -p "$B/sub/deep" && echo canary > "$B/canary.txt" && echo deep > "$B/sub/deep/f.txt" || exit 2
  rm -f "$W/calls"
  ( cd "$B" || exit 97; env PATH="$1:$PATH" GMAIL_TOTP_UNDER_TEST="$W/spy" "$3" "$2" >"$W/out" 2>&1 ); RC=$?
}
# vazio (sem bash no PATH) ou igual ao /bin/bash → roda só no /bin/bash
SHELLS=/bin/bash; P=$(command -v bash) && [ -n "$P" ] && [ "$P" != /bin/bash ] && SHELLS="$SHELLS $P"
# vazio ou ilegível (isca sumiu, arquivo mudou, sobrou lixo) → não está intacta
intact() { [ "$(cat "$B/canary.txt" 2>/dev/null)" = canary ] && [ "$(cat "$B/sub/deep/f.txt" 2>/dev/null)" = deep ] && [ "$(find "$B" | wc -l | tr -d ' ')" = 5 ]; }
for s in gmail-totp.selftest.sh gmail-totp-tiers.selftest.sh; do
  [ -f "$HERE/$s" ]; ok $? "$s existe"
  for sh in $SHELLS; do
    for f in mktemp-sai-1 mktemp-mudo sem-servidor; do
      run "$W/$f" "$HERE/$s" "$sh"
      [ "$RC" = 2 ]; ok $? "$sh $s com $f: para com FATAL (rc=$RC)"
      intact; ok $? "$sh $s com $f: o diretório de quem rodou continua intacto"
      [ ! -e "$W/calls" ]; ok $? "$sh $s com $f: o script sob teste não é chamado ($(head -n 1 "$W/calls" 2>/dev/null))"
    done
  done
done
echo "== $((n-fails))/$n ok =="
[ "$n" -gt 0 ] && [ "$fails" = 0 ]
