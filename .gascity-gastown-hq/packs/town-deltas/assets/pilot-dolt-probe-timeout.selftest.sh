#!/usr/bin/env bash
# pilot-dolt-probe-timeout.selftest.sh (ga-seethsh) — the Pilot's Dolt health probe waits PILOT_DOLT_HEALTH_TIMEOUT_SECS.
#
# ## Contents
# - O que prova · Como roda
#
# O que prova: com um `gc dolt health --json` que demora 3 s (no mini 64 o de verdade leva ~25 s), prazo de 1 s = sonda vazia
# (fail-safe "unreadable", como antes); prazo de 6 s = latência e pid lidos ("healthy"); valor torto = o padrão (45 s), que lê.
# O padrão sem a variável também lê (o prazo fixo de 15 s de antes não cobria os ~25 s medidos).
# Como roda: extrai do pilot-dispatcher.sh VIVO as funções gc_json_or_unknown, _dolt_probe, _dolt_cpu e _dolt_saturated
# (não cópias) e põe um `gc` falso no PATH.
set -uo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
SRC="${PILOT_SRC:-$HERE/pilot-dispatcher.sh}"
pass=0; fail=0
ok(){ pass=$((pass+1)); echo "  ok   - $1"; }
bad(){ fail=$((fail+1)); echo "  FAIL - $1"; }
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
mkdir -p "$T/bin"
cat > "$T/bin/gc" <<'EOF'
#!/bin/bash
sleep "${FAKE_GC_SLEEP:-3}"
echo '{"server":{"running":true,"reachable":true,"pid":4242,"port":1,"latency_ms":218}}'
EOF
chmod +x "$T/bin/gc"
fn(){ awk -v f="$1" '$0 ~ "^"f"\\(\\) *\\{" {on=1} on {print} on && /^}/ {exit}' "$SRC"; }
for f in gc_json_or_unknown _dolt_probe _dolt_cpu _dolt_saturated; do
  body="$(fn "$f")"
  [ -n "$body" ] || { bad "função $f não achada no pilot-dispatcher.sh"; echo "PASS=$pass FAIL=$fail"; exit 1; }
  printf '%s\n' "$body" >> "$T/fns.sh"
done
run(){  # run <timeout env or "-"> → prints "lat|pid|reason"
  env PATH="$T/bin:$PATH" GC_CITY="$T" FAKE_GC_SLEEP=3 ${1:+$1} bash -c '
    PILOT_DOLT_LATENCY_OVERRIDE_MS=""; PILOT_DOLT_CPU_OVERRIDE=""; PILOT_DOLT_LATENCY_MAX_MS=5000; PILOT_DOLT_CPU_MAX=300
    DOLT_PID=""; DOLT_LATENCY_MS=""
    source "'"$T"'/fns.sh"
    _dolt_probe; _dolt_saturated; echo "${DOLT_LATENCY_MS}|${DOLT_PID}|${DOLT_SAT_REASON}"'
}
r=$(run "PILOT_DOLT_HEALTH_TIMEOUT_SECS=1")
[ "$r" = "||unreadable" ] && ok "prazo 1 s < 3 s do gc: sonda vazia, fail-safe unreadable ($r)" || bad "prazo curto deveria dar unreadable ($r)"
r=$(run "PILOT_DOLT_HEALTH_TIMEOUT_SECS=6")
[ "$r" = "218|4242|healthy" ] && ok "prazo 6 s: latência e pid lidos, healthy ($r)" || bad "prazo 6 s deveria ler ($r)"
r=$(run "PILOT_DOLT_HEALTH_TIMEOUT_SECS=abc")
[ "$r" = "218|4242|healthy" ] && ok "valor torto = padrão 45 s, lê ($r)" || bad "valor torto ($r)"
r=$(run "PILOT_DOLT_HEALTH_TIMEOUT_SECS=0")
[ "$r" = "218|4242|healthy" ] && ok "zero = padrão, lê ($r)" || bad "zero ($r)"
r=$(run "")
[ "$r" = "218|4242|healthy" ] && ok "sem a variável: padrão lê ($r)" || bad "padrão não leu ($r)"
grep -q 'PILOT_DOLT_HEALTH_TIMEOUT_SECS:-45' "$SRC" && ok "padrão no código é 45 s (o gc real leva ~25 s no mini 64)" || bad "padrão não é 45"
echo "pilot-dolt-probe-timeout selftest: PASS=$pass FAIL=$fail"
[ "$fail" -eq 0 ]
