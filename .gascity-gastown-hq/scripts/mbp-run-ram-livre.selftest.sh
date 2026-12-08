#!/usr/bin/env bash
# mbp-run-ram-livre.selftest.sh — ga-o01cub8: com o MBP LIVRE (tela bloqueada, Athos fora) o mínimo de RAM disponível é MENOR que o de sempre.
# Hermético: o `ssh` do PATH é um script que lê o script remoto do stdin e responde como o preflight do MBP, com campos como os medidos ao vivo (07/12, 16:41-17:00); nada toca o MBP, o Dolt nem a rede.
# MBP_RUN_UNDER_TEST=<script> roda o mesmo teste contra outro mbp-run.sh.
# DEFEITO: o porteiro `ram` do preflight() valia 3072 MB com a tela bloqueada ou não. Num MBP de 16 GB com os apps do Athos abertos (2921 MB disponíveis, tela bloqueada)
#   `mbp-run.sh --check` saía 98 «MBP sem RAM livre (2921 MB < 3072)», o `gc-session-ssh gate mbp` recusava o host e o Pilot não levava nem 1 bead ao MBP, com o Athos fora.
# PROVA: livre + 2921 MB → --check sai 0 com tudo que o gate_check do gc-session-ssh lê (presence=livre, paused=0, paused_local=0, offload_flag=on, slot_cap >= 1) e slot_cap=1;
#   em uso os mesmos 2921 MB seguem recusando por RAM (98); livre recusa 1 MB abaixo do mínimo novo (2047) e libera nele (2048).
# NÃO PROVA: o MBP de verdade, nem a pressão de memória (aqui pressure=1; o dado ao vivo trazia pressure=2, que o porteiro `pressao` recusa depois: é outro porteiro).
set -u
HERE=$(cd "$(dirname "$0")" && pwd); RUN="${MBP_RUN_UNDER_TEST:-$HERE/mbp-run.sh}"
T=$(mktemp -d "${TMPDIR:-/tmp}/mbp-ram-livre-st.XXXXXX"); trap 'rm -rf "$T"' EXIT
mkdir -p "$T/bin" "$T/home" "$T/city/.gc/logs"; : > "$T/city/.gc/mbp-offload.on"
# o ambiente de quem chama não vale aqui: cada limiar volta ao padrão do script
unset MBP_MIN_AVAIL_MB MBP_MIN_AVAIL_MB_LIVRE MBP_MAX_PRESSURE_LEVEL MBP_MAX_SWAP_MB MBP_MAX_SWAP_MB_LIVRE MBP_MAX_SWAP_GROWTH_MB MBP_MIN_BATT MBP_MAX_SLOTS MBP_USE_SLOTS MBP_SLOT_MEM_MB MBP_FORCE_PRESENCE MBP_SWAP_SAMPLE_S
PASS=0 FAIL=0
ok() { PASS=$((PASS + 1)); echo "ok   $1"; }
no() { FAIL=$((FAIL + 1)); echo "FAIL $1 :: ${2:-}"; }
cat > "$T/bin/ssh" <<'EOF'
#!/bin/sh
cat >/dev/null
printf '%s\n' "avail_mb=$FAKE_AVAIL_MB" "compressed_mb=5920" "pressure=1" "power=ac" "batt=100" "load=16" "ncpu=12" "presence=$FAKE_PRESENCE" "presence_why=$FAKE_WHY" "paused=0" "swap_mb=1000" "swap_delta_mb=0"
EOF
chmod +x "$T/bin/ssh"
RC=0; OUT=""; ERR=""
check() { # presença avail_mb → RC, OUT (stdout do --check), ERR (stderr)
  local why=bloqueada; [ "$1" = uso ] && why=input_recente
  OUT=$(FAKE_PRESENCE="$1" FAKE_WHY="$why" FAKE_AVAIL_MB="$2" HOME="$T/home" MBP_CITY="$T/city" MBP_SSH="$T/bin/ssh" MBP_HOST=fake-mbp "$RUN" --check 2>"$T/err"); RC=$?
  ERR=$(cat "$T/err")
}
kv() { printf '%s\n' "$OUT" | sed -n "s/^$1=//p" | tail -1; }
# o veredito do gate_check (gc-session-ssh): rc 0, presence=livre, paused=0, paused_local=0, offload_flag=on e slot_cap inteiro >= 1
gate_libera() { [ "$RC" = 0 ] && [ "$(kv presence)" = livre ] && [ "$(kv paused)" = 0 ] && [ "$(kv paused_local)" = 0 ] && [ "$(kv offload_flag)" = on ] && [ "$(kv slot_cap)" -ge 1 ] 2>/dev/null; }
recusa_ram() { [ "$RC" = 98 ] && printf '%s' "$ERR" | grep -q 'sem RAM livre'; }

check livre 2921
if gate_libera; then ok "livre + 2921 MB: o gate libera (rc 0, presence=livre, paused=0, offload_flag=on, slot_cap>=1)"; else no "livre + 2921 MB: o gate libera" "rc=$RC presence=$(kv presence) slot_cap=$(kv slot_cap) :: $ERR"; fi
if [ "$(kv slot_cap)" = 1 ]; then ok "livre + 2921 MB: slot_cap=1 (o mínimo menor admite o MBP, não multiplica slots)"; else no "livre + 2921 MB: slot_cap=1" "slot_cap=$(kv slot_cap)"; fi
check uso 2921
if recusa_ram; then ok "em uso + 2921 MB: segue recusando por RAM (rc 98)"; else no "em uso + 2921 MB: segue recusando por RAM" "rc=$RC :: $ERR"; fi
check livre 2047
if recusa_ram; then ok "livre + 2047 MB (1 MB abaixo do mínimo novo): recusa por RAM"; else no "livre + 2047 MB: recusa por RAM" "rc=$RC :: $ERR"; fi
check livre 2048
if gate_libera; then ok "livre + 2048 MB (o mínimo novo): o gate libera"; else no "livre + 2048 MB: o gate libera" "rc=$RC presence=$(kv presence) slot_cap=$(kv slot_cap) :: $ERR"; fi

echo "mbp-run-ram-livre.selftest: $PASS ok, $FAIL falha(s)"
[ "$FAIL" -eq 0 ]
