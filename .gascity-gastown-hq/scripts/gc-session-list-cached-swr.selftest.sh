#!/usr/bin/env bash
# gc-session-list-cached-swr.selftest.sh (ga-9m8pn3b.2) — opt-in serve-stale + detached refresh.
#
# ## Contents
# - O que prova · Como roda
#
# O que prova: com GC_SESSION_STALE_OK_SEC=N, um cache velho (> TTL, <= N) volta NA HORA e o
# refresh roda destacado (publica depois, solta a trava, não segura o stdout de quem chamou);
# refresh que falha mantém o cache e diz FALHOU no log; cache mais velho que N, ou a chave
# desligada (padrão), = refresh inline de hoje; valor torto = desligado.
# Como roda: um `gc` de mentira no PATH (dorme e responde, ou falha), cache numa pasta temporária.
set -uo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
SHIM="${SHIM_PATH:-$HERE/gc-session-list-cached.sh}"
pass=0; fail=0
ok(){ pass=$((pass+1)); echo "  ok   - $1"; }
bad(){ fail=$((fail+1)); echo "  FAIL - $1"; }
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
mkdir -p "$T/bin" "$T/c"
cat > "$T/bin/gc" <<'EOF'
#!/bin/bash
sleep "${FAKE_GC_SLEEP:-3}"
[ "${FAKE_GC_FAIL:-0}" = 1 ] && { echo "boom" >&2; exit 7; }
echo '{"sessions":[{"id":"NOVO"}]}'
EOF
chmod +x "$T/bin/gc"
export PATH="$T/bin:$PATH" GC_SESSION_CACHE_DIR="$T/c" GC_SESSION_CACHE_TTL=8
C="$T/c/session-list.json"; LK="$T/c/session-list.refresh.lock.d"; LOG="$T/c/session-list.bg-refresh.log"
old_cache(){ printf '%s' '{"sessions":[{"id":"VELHO"}]}' > "$C"; touch -t "$(date -v-"$1"S +%Y%m%d%H%M.%S 2>/dev/null || date -d "-$1 sec" +%Y%m%d%H%M.%S)" "$C"; }
ms(){ python3 -c 'import time;print(int(time.time()*1000))'; }
wait_for(){ local i=0; while [ $i -lt 40 ]; do eval "$1" && return 0; sleep 0.25; i=$((i+1)); done; return 1; }

echo "── 1: cache velho (20 s), chave 60: volta na hora com o cache, refresh destacado publica ──"
old_cache 20; rm -f "$LOG"
t0=$(ms); out="$(GC_SESSION_STALE_OK_SEC=60 bash "$SHIM")"; rc=$?; t1=$(ms)
[ $rc = 0 ] && ok "rc 0" || bad "rc $rc"
printf '%s' "$out" | grep -q VELHO && ok "serviu o cache que havia" || bad "não serviu o cache ($out)"
[ $((t1-t0)) -lt 2000 ] && ok "voltou em $((t1-t0)) ms (não esperou o gc de 3 s, nem pelo stdout)" || bad "demorou $((t1-t0)) ms"
wait_for 'grep -q NOVO "$C"' && ok "refresh destacado publicou o novo" || bad "cache não foi refrescado"
wait_for '[ ! -d "$LK" ]' && ok "trava solta pelo refresher" || bad "trava ficou presa"
grep -q "bg-refresh ok" "$LOG" 2>/dev/null && ok "log diz ok" || bad "log sem ok"

echo "── 2: refresh destacado falha: cache mantido, FALHOU no log, trava solta ──"
old_cache 20; rm -f "$LOG"
out="$(FAKE_GC_FAIL=1 FAKE_GC_SLEEP=1 GC_SESSION_STALE_OK_SEC=60 bash "$SHIM")"
printf '%s' "$out" | grep -q VELHO && ok "serviu o cache" || bad "não serviu ($out)"
wait_for 'grep -q FALHOU "$LOG" 2>/dev/null' && ok "log diz FALHOU" || bad "log não diz FALHOU"
grep -q VELHO "$C" && ok "cache anterior intacto" || bad "cache sumiu ou mudou"
wait_for '[ ! -d "$LK" ]' && ok "trava solta" || bad "trava presa"

echo "── 3: cache mais velho que a chave (120 s > 60): refresh inline de hoje ──"
old_cache 120
out="$(FAKE_GC_SLEEP=1 GC_SESSION_STALE_OK_SEC=60 bash "$SHIM")"
printf '%s' "$out" | grep -q NOVO && ok "esperou e serviu o novo" || bad "serviu velho ($out)"

echo "── 4: chave desligada (padrão) e chave torta: inline de hoje ──"
old_cache 20
out="$(FAKE_GC_SLEEP=1 bash "$SHIM")"
printf '%s' "$out" | grep -q NOVO && ok "padrão: inline" || bad "padrão serviu velho ($out)"
old_cache 20
out="$(FAKE_GC_SLEEP=1 GC_SESSION_STALE_OK_SEC=abc bash "$SHIM")"
printf '%s' "$out" | grep -q NOVO && ok "valor torto = desligado" || bad "valor torto serviu velho ($out)"

echo "── 5: sem cache: inline (nada para servir) ──"
rm -f "$C"
out="$(FAKE_GC_SLEEP=1 GC_SESSION_STALE_OK_SEC=60 bash "$SHIM")"
printf '%s' "$out" | grep -q NOVO && ok "sem cache: inline" || bad "sem cache falhou ($out)"

echo "── 6: cache corrompido e velho: não serve lixo, vai inline ──"
printf 'LIXO{{' > "$C"; touch -t "$(date -v-20S +%Y%m%d%H%M.%S 2>/dev/null || date -d '-20 sec' +%Y%m%d%H%M.%S)" "$C"
out="$(FAKE_GC_SLEEP=1 GC_SESSION_STALE_OK_SEC=60 bash "$SHIM")"
printf '%s' "$out" | grep -q NOVO && ok "corrompido: inline" || bad "serviu lixo ($out)"

echo "── 7: (ga-9m8pn3b.3) o gc é chamado com GC_NO_API=1 — leitura direta, a rota da API não traz session_key/command/resume_* ──"
# Um gc de mentira que age como o engine novo: SEM GC_NO_API truthy devolve a linha FINA da API (sem session_key); com ele, a linha cheia.
cat > "$T/bin/gc" <<'EOF'
#!/bin/bash
echo "${GC_NO_API-<unset>}" >> "${FAKE_GC_ENVLOG:-/dev/null}"
case "${GC_NO_API:-}" in 1|true|yes) echo '{"sessions":[{"id":"x","session_key":"KEY-FULL"}]}' ;; *) echo '{"sessions":[{"id":"x"}]}' ;; esac
EOF
chmod +x "$T/bin/gc"
export FAKE_GC_ENVLOG="$T/envlog"
rm -f "$C" "$FAKE_GC_ENVLOG"
out="$(env -u GC_NO_API bash "$SHIM")"
printf '%s' "$out" | grep -q KEY-FULL && ok "refresh inline: a linha traz session_key (a chamada forçou a leitura direta)" || bad "refresh inline sem session_key: $out"
grep -qx 1 "$FAKE_GC_ENVLOG" && ok "o gc viu GC_NO_API=1 no ambiente" || bad "o gc não viu GC_NO_API=1: $(cat "$FAKE_GC_ENVLOG" 2>/dev/null)"
grep -q KEY-FULL "$C" && ok "o cache publicado guarda a linha cheia (os consumidores do cache não recebem a fina)" || bad "cache sem session_key: $(cat "$C" 2>/dev/null)"
old_cache 20; rm -f "$LOG" "$FAKE_GC_ENVLOG"
out="$(env -u GC_NO_API GC_SESSION_STALE_OK_SEC=60 bash "$SHIM")"
wait_for 'grep -q KEY-FULL "$C"' && ok "refresh destacado (serve-stale): publica a linha cheia" || bad "refresh destacado publicou linha fina: $(cat "$C" 2>/dev/null)"
wait_for '[ ! -d "$LK" ]' || true

echo "gc-session-list-cached-swr selftest: PASS=$pass FAIL=$fail"
[ "$fail" -eq 0 ]
