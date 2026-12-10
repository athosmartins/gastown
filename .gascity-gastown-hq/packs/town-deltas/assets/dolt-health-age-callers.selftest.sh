#!/usr/bin/env bash
# dolt-health-age-callers.selftest.sh — ga-6dh445f: o que o gate e o Pilot fazem com a idade (`cache_age_s`) do teste de saúde do Dolt compartilhado.
#
# Contents
#   O que prova · Como · Mutantes
#
# O QUE PROVA (achado RARO do gate em ga-2pqvaep: leitura velha entregue como se fosse de agora): (A) gate_dolt_reading_too_old: dentro do prazo, no limite, acima, sem idade, idade
#   ilegível, prazo torto. (B) o bloco do gate (HR_H..HR_PID + a regra da idade): leitura de 400 s → latência vazia (sem sinal) e uma linha de log com a idade; de 30 s → vale; sem o script
#   de cache (gc ao vivo, sem idade) → vale; GATE_DOLT_HEALTH_MAX_AGE_S é obedecido e valor torto = 180. (C) o `_dolt_probe` do Pilot: acima de PILOT_DOLT_HEALTH_STALE_S (300) a leitura é
#   registrada no log e a decisão NÃO muda (a latência segue lida); abaixo, e sem idade, nada. (D) o refino NÃO muda (fail-open, sem log da leitura): só o ramo do cache dele, que também não
#   tinha teste, com o campo novo no payload.
# COMO: o código VIVO (funções e linhas extraídas dos scripts de verdade, não cópias) roda contra o dolt-health-cached.sh de verdade, com a atualização em segundo plano FALHANDO (o gatilho do
#   achado: o JSON antigo segue sendo servido). Este é o ramo do cache dos chamadores que nenhum teste cobria (dolt-health-unreachable roda sem o script de cache). DHA_GATE / DHA_PILOT /
#   DHA_CACHED apontam para outra cópia (os mutantes abaixo as usam); DHA_ONLY=gate|pilot roda só uma metade; DHA_BASH=<bash> roda o código extraído nele (o 3.2.57 do mini).
# MUTANTES: uma troca por vez numa cópia do gate ou do Pilot; só conta como morto se a linha de falha ESPERADA aparecer (quebrar à toa não vale). Os marcados «edge» (ga-xy9rwp3: idade em branco, pid de leitura
#   velha, prazo torto e idade torta no Pilot) são mortos pelo dolt-health-age-edge.selftest.sh, que roda sobre a cópia mutada (DHA_EDGE aponta para outra cópia dele).
set -u
SELF_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
GATE="${DHA_GATE:-$SELF_DIR/quality-gate-dispatcher.sh}"
PILOT="${DHA_PILOT:-$SELF_DIR/pilot-dispatcher.sh}"
REFINO="${DHA_REFINO:-$SELF_DIR/auto-refino-dispatcher.sh}"
EDGE="${DHA_EDGE:-$SELF_DIR/dolt-health-age-edge.selftest.sh}"
CACHED="${DHA_CACHED:-$SELF_DIR/../../../scripts/dolt-health-cached.sh}"
ONLY="${DHA_ONLY:-all}"
PASS=0; FAIL=0
ok()  { echo "  ✓ $*"; PASS=$((PASS+1)); }
bad() { echo "  ✗ $*"; FAIL=$((FAIL+1)); }
eq()  { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1 — got [$2], want [$3]"; fi; }
WORK="$(mktemp -d "${TMPDIR:-/tmp}/dolt-health-age.XXXXXX")"; trap 'rm -rf "$WORK"' EXIT
LOGF="$WORK/log.txt"; mkdir "$WORK/bin"
printf '#!/bin/bash\nexit 3\n' > "$WORK/failgc"; chmod +x "$WORK/failgc"
PAYLOAD='{"server":{"running":true,"reachable":true,"pid":99999999,"port":1,"latency_ms":42}}'
HOT_PAYLOAD='{"server":{"running":true,"reachable":true,"pid":99999999,"port":1,"latency_ms":9000}}'
printf '#!/bin/bash\nprintf %%s '"'"'%s'"'"'\n' "$PAYLOAD" > "$WORK/bin/gc"; chmod +x "$WORK/bin/gc"
BASEPATH="/opt/homebrew/bin:/usr/bin:/bin"   # o PATH que o código sob teste enxerga (env -i): é o stat DELE que decide se precisa do de mentira, não o de quem chama
REAL_STAT="$(PATH="$BASEPATH" command -v stat)"
# vazio/ilegível (o stat de lá não imprime o mtime: GNU) → o stat de mentira que traduz `-f %m`; número (BSD/macOS) → o de verdade
if [ -z "$("$REAL_STAT" -f %m "$WORK" 2>/dev/null | head -n 1 | grep -E '^[0-9]+$')" ]; then
cat > "$WORK/bin/stat" <<EOF
#!/bin/bash
if [ "\${1:-}" = "-f" ] && [ "\${2:-}" = "%m" ]; then shift 2; exec "$REAL_STAT" -c %Y "\$@"; fi
exec "$REAL_STAT" "\$@"
EOF
chmod +x "$WORK/bin/stat"
fi
SHIMPATH="$WORK/bin:$BASEPATH"
extract() { awk -v n="$2" '$0 ~ "^"n"\\(\\) \\{" {c=1} c{print} c&&/^}$/{exit}' "$1"; }
settle() { for _ in $(seq 1 30); do [ -z "$(find "$WORK" -name refresh.lock.d -type d 2>/dev/null)" ] && break; sleep 0.1; done; }
logn() { grep -c -F -- "$1" "$LOGF" 2>/dev/null || true; }
# logre: conta linhas por REGEX. A idade que o código lê é a do mtime posto pelo mkcity MAIS o tempo até o código ler (a virada do segundo dá +1; máquina carregada, mais): afirmar a idade EXATA ("idade 400s")
# reprova ao acaso (medido pelo gate em ga-6dh445f: 6 de 10 rodadas). A idade entra no log como faixa [N, N+49]; o que a regra decide (velha ou não) não depende do segundo e segue exato nos outros checks.
logre() { grep -c -E -- "$1" "$LOGF" 2>/dev/null || true; }
mkcity() { # $1 nome, $2 idade do cache em s (vazio = sem cache), $3 = "nocache" tira o script de cache / "hot" põe latência de 9000 ms → imprime o caminho da cidade
  local c="$WORK/$1" body="$PAYLOAD"; mkdir -p "$c/scripts" "$c/.gc/runtime/dolt-health-cache"
  [ "${3:-}" != hot ] || body="$HOT_PAYLOAD"
  if [ "${3:-}" != nocache ]; then cp "$CACHED" "$c/scripts/dolt-health-cached.sh"; chmod +x "$c/scripts/dolt-health-cached.sh"; fi
  if [ -n "${2:-}" ]; then
    printf '%s\n' "$body" > "$c/.gc/runtime/dolt-health-cache/health.json"
    python3 -I -c 'import os,sys,time; t=time.time()-float(sys.argv[2]); os.utime(sys.argv[1],(t,t))' "$c/.gc/runtime/dolt-health-cache/health.json" "$2"
  fi
  printf '%s' "$c"
}

if [ "$ONLY" != pilot ]; then
GATE_JSC="$(extract "$GATE" gc_json_or_unknown)"; GATE_OLD="$(extract "$GATE" gate_dolt_reading_too_old)"
GATE_HR="$(sed -n '/^    HR_H_CMD=(/,/^    HR_PID=/p' "$GATE")"
GATE_AGE="$(sed -n '/SELFTEST-EXTRACT gate-dolt-reading-age: BEGIN/,/SELFTEST-EXTRACT gate-dolt-reading-age: END/p' "$GATE")"
if [ -z "$GATE_JSC" ] || [ -z "$GATE_OLD" ] || [ -z "$GATE_HR" ] || [ -z "$GATE_AGE" ]; then echo "FATAL: não extraí do gate gc_json_or_unknown / gate_dolt_reading_too_old / o bloco HR / o bloco da idade"; exit 1; fi
tooold() { local o r; o=$("${DHA_BASH:-bash}" -c "$GATE_OLD"$'\n''gate_dolt_reading_too_old "$@"' _ "$@"); r=$?; echo "rc=$r out=[$o]"; }
echo "(A) gate_dolt_reading_too_old — a leitura velha demais sai do sinal; sem idade vale"
while IFS='|' read -r label payload max want; do eq "$label" "$(tooold "$payload" "$max")" "$want"; done <<'EOF'
(a1) dentro do prazo (30 s)|{"cache_age_s":30}|180|rc=1 out=[]
(a2) no limite (180 s) ainda vale|{"cache_age_s":180}|180|rc=1 out=[]
(a3) um segundo acima (181 s) é velha, e diz a idade|{"cache_age_s":181}|180|rc=0 out=[181s]
(a4) sem cache_age_s (gc ao vivo) vale|{"server":{"reachable":true}}|180|rc=1 out=[]
(a5) idade que não é número ("abc") → velha, idade ?|{"cache_age_s":"abc"}|180|rc=0 out=[?]
(a6) idade null → velha, idade ?|{"cache_age_s":null}|180|rc=0 out=[?]
(a7) idade negativa → velha, idade ?|{"cache_age_s":-3}|180|rc=0 out=[?]
(a8) idade fracionária → velha, idade ?|{"cache_age_s":12.5}|180|rc=0 out=[?]
(a9) idade de 11 dígitos → velha, idade ?|{"cache_age_s":99999999999}|180|rc=0 out=[?]
(a10) JSON vazio → vale (sem leitura a latência já fica vazia)||180|rc=1 out=[]
(a11) JSON que não é objeto → vale|[1]|180|rc=1 out=[]
(a12) prazo torto (abc) = 180: 200 s é velha|{"cache_age_s":200}|abc|rc=0 out=[200s]
(a13) prazo torto (abc) = 180: 100 s vale|{"cache_age_s":100}|abc|rc=1 out=[]
(a14) prazo vazio = 180: 200 s é velha|{"cache_age_s":200}||rc=0 out=[200s]
(a15) prazo de 10 dígitos = 180: 200 s é velha|{"cache_age_s":200}|9999999999|rc=0 out=[200s]
(a16) prazo de 20 dígitos (o [ -gt ] erraria) = 180: 200 s é velha|{"cache_age_s":200}|99999999999999999999|rc=0 out=[200s]
(a17) prazo 0 NÃO desliga: 1 s já é velha|{"cache_age_s":1}|0|rc=0 out=[1s]
EOF
run_gate() { # $1 = cidade, resto = VAR=valor → "LAT=[..]"; as linhas de log vão para $LOGF
  : > "$LOGF"
  env -i PATH="$SHIMPATH" HOME="$HOME" GC_CITY="$1" DOLT_HEALTH_CACHE_GC="$WORK/failgc" LOGF="$LOGF" "${@:2}" \
    "${DHA_BASH:-bash}" -c 'log() { echo "$*" >> "$LOGF"; }'$'\n'"$GATE_JSC"$'\n'"$GATE_OLD"$'\n'"$GATE_HR"$'\n'"$GATE_AGE"$'\n''printf "LAT=[%s]" "$HR_LAT"'
  settle
}
echo "(B) bloco do gate com o script de cache de verdade e a atualização falhando"
eq "(b1) leitura de 400 s → latência vazia (sem sinal)"                "$(run_gate "$(mkcity g400 400)")" "LAT=[]"
eq "(b1) …e o log diz a idade (1 linha)"                               "$(logre 'idade 4[0-4][0-9]s \(prazo 180s\)')" "1"
eq "(b2) leitura de 30 s → latência lida"                              "$(run_gate "$(mkcity g30 30)")" "LAT=[42]"
eq "(b2) …e nada no log"                                               "$(logn 'Dolt health')" "0"
eq "(b3) sem cache nenhum → vazio, sem linha de leitura velha"         "$(run_gate "$(mkcity gnone '')")" "LAT=[]"
eq "(b3) …e nada no log (não havia o que envelhecer)"                  "$(logn 'Dolt health')" "0"
eq "(b4) GATE_DOLT_HEALTH_MAX_AGE_S=500 aceita 400 s"                  "$(run_gate "$(mkcity g500 400)" GATE_DOLT_HEALTH_MAX_AGE_S=500)" "LAT=[42]"
eq "(b5) GATE_DOLT_HEALTH_MAX_AGE_S=abc volta a 180: 400 s é velha"    "$(run_gate "$(mkcity gabc 400)" GATE_DOLT_HEALTH_MAX_AGE_S=abc)" "LAT=[]"
eq "(b5) …e o log diz o prazo APLICADO (180s), não o texto cru da env"  "$(logre 'idade 4[0-4][0-9]s \(prazo 180s\)')" "1"
eq "(b6) sem o script de cache (gc ao vivo, sem idade) → latência lida" "$(run_gate "$(mkcity glive '' nocache)")" "LAT=[42]"
eq "(b6) …e nada no log"                                               "$(logn 'Dolt health')" "0"
fi

if [ "$ONLY" != gate ]; then
PILOT_FNS="$(extract "$PILOT" gc_json_or_unknown; extract "$PILOT" _dolt_probe)"
if [ -z "$(extract "$PILOT" _dolt_probe)" ] || [ -z "$(extract "$PILOT" gc_json_or_unknown)" ]; then echo "FATAL: não extraí do Pilot _dolt_probe / gc_json_or_unknown"; exit 1; fi
run_pilot() { # $1 = cidade, resto = VAR=valor → "LAT=[..]"; as linhas de log vão para $LOGF
  : > "$LOGF"
  env -i PATH="$SHIMPATH" HOME="$HOME" GC_CITY="$1" DOLT_HEALTH_CACHE_GC="$WORK/failgc" LOGF="$LOGF" PILOT_DOLT_LATENCY_OVERRIDE_MS= "${@:2}" \
    "${DHA_BASH:-bash}" -c 'log() { echo "$*" >> "$LOGF"; }; warn() { :; }'$'\n'"$PILOT_FNS"$'\n''DOLT_LATENCY_MS=""; DOLT_PID=""; _dolt_probe; printf "LAT=[%s]" "$DOLT_LATENCY_MS"'
  settle
}
echo "(C) _dolt_probe do Pilot — a leitura velha é registrada, a decisão não muda"
eq "(c1) leitura de 400 s (> 300) → latência ainda lida"                "$(run_pilot "$(mkcity p400 400)")" "LAT=[42]"
eq "(c1) …e o log diz a idade e o prazo (1 linha)"                      "$(logre 'tem 4[0-4][0-9]s \(> 300s\)')" "1"
eq "(c2) leitura de 200 s (<= 300) → latência lida, nada no log"        "$(run_pilot "$(mkcity p200 200)")|$(logn 'Dolt health')" "LAT=[42]|0"
eq "(c3) PILOT_DOLT_HEALTH_STALE_S=100: 200 s é registrada"             "$(run_pilot "$(mkcity p100 200)" PILOT_DOLT_HEALTH_STALE_S=100)|$(logre 'tem 2[0-4][0-9]s \(> 100s\)')" "LAT=[42]|1"
eq "(c4) PILOT_DOLT_HEALTH_STALE_S=abc volta a 300: 200 s não registra" "$(run_pilot "$(mkcity pabc 200)" PILOT_DOLT_HEALTH_STALE_S=abc)|$(logn 'Dolt health')" "LAT=[42]|0"
eq "(c5) sem o script de cache (gc ao vivo, sem idade) → nada no log"   "$(run_pilot "$(mkcity plive '' nocache)")|$(logn 'Dolt health')" "LAT=[42]|0"
fi

if [ "$ONLY" = all ]; then
REFINO_FNS="$(extract "$REFINO" gc_json_or_unknown; extract "$REFINO" _ar_dolt_hot)"
if [ -z "$(extract "$REFINO" _ar_dolt_hot)" ] || [ -z "$(extract "$REFINO" gc_json_or_unknown)" ]; then echo "FATAL: não extraí do refino _ar_dolt_hot / gc_json_or_unknown"; exit 1; fi
run_refino() { # $1 = cidade → "HOT=[0|1]" (o CPU não entra: o pid do payload não existe)
  env -i PATH="$SHIMPATH" HOME="$HOME" GC_CITY="$1" DOLT_HEALTH_CACHE_GC="$WORK/failgc" AUTO_REFINO_DOLT_LATENCY_MAX_MS=2500 AUTO_REFINO_DOLT_CPU_MAX=200 \
    AUTO_REFINO_DOLT_LATENCY_OVERRIDE_MS= AUTO_REFINO_DOLT_CPU_OVERRIDE= "${DHA_BASH:-bash}" -c "$REFINO_FNS"$'\n''printf "HOT=[%s]" "$(_ar_dolt_hot)"'
  settle
}
echo "(D) _ar_dolt_hot do refino — o ramo do cache com o campo novo no payload (a decisão do refino não muda: fail-open, ritmo próprio de 300 s)"
eq "(d1) leitura de 30 s, latência 9000 → quente"                       "$(run_refino "$(mkcity r30hot 30 hot)")" "HOT=[1]"
eq "(d2) leitura de 30 s, latência 42 → não quente"                     "$(run_refino "$(mkcity r30 30)")"        "HOT=[0]"
eq "(d3) leitura de 400 s com latência 9000 segue valendo → quente"     "$(run_refino "$(mkcity r400hot 400 hot)")" "HOT=[1]"
eq "(d4) sem cache nenhum → não quente (fail-open: cego não trava o refino)" "$(run_refino "$(mkcity rnone '')")"  "HOT=[0]"
fi

if [ -z "${DHA_NO_MUT:-}" ] && [ "$ONLY" = all ]; then
echo "(M) mutantes — cada troca tem de derrubar a linha de falha esperada"
mut() { # nome, arquivo (gate|pilot), trecho (1 ocorrência), troca, linha esperada [, edge = quem mata o mutante é o dolt-health-age-edge.selftest.sh e não este arquivo]
  local src M="$WORK/mut-$1.sh" out
  case "$2" in gate) src="$GATE" ;; pilot) src="$PILOT" ;; esac
  rm -f "$M"
  if ! python3 -I - "$src" "$M" "$3" "$4" <<'PY'
import sys
s = open(sys.argv[1]).read(); a, b = sys.argv[3], sys.argv[4]
assert s.count(a) == 1, "ocorrências: %d" % s.count(a)
open(sys.argv[2], "w").write(s.replace(a, b))
PY
  then bad "mutante $1: trecho ausente ou repetido no $2"; return; fi
  if [ "${6:-}" = edge ]; then
    if [ "$2" = gate ]; then out=$(EDGE_BASH="${DHA_BASH:-bash}" EDGE_GATE="$M" bash "$EDGE" 2>&1); else out=$(EDGE_BASH="${DHA_BASH:-bash}" EDGE_PILOT="$M" bash "$EDGE" 2>&1); fi
  elif [ "$2" = gate ]; then out=$(DHA_NO_MUT=1 DHA_ONLY=gate DHA_GATE="$M" bash "${BASH_SOURCE[0]}" 2>&1); else out=$(DHA_NO_MUT=1 DHA_ONLY=pilot DHA_PILOT="$M" bash "${BASH_SOURCE[0]}" 2>&1); fi
  if printf '%s\n' "$out" | grep -qF "✗ $5"; then ok "mutante $1 morto por «$5»"; else bad "mutante $1 SOBREVIVEU (esperava ✗ $5)"; fi
}
mut limite-vira-velho   gate  '[ "$_age" -gt "$_max" ] || return 1'           '[ "$_age" -ge "$_max" ] || return 1'      '(a2)'
mut idade-torta-vale    gate  "*[!0-9]*|??????????*) printf '?'; return 0 ;;" "*[!0-9]*|??????????*) return 1 ;;"         '(a5)'
mut prazo-torto-1800    gate  '_max=180 ;; esac'                              '_max=1800 ;; esac'                        '(a12)'
mut nao-esvazia-lat     gate  '(ga-6dh445f)."
      HR_LAT=""'                                                              '(ga-6dh445f)."
      :'                                                                      '(b1) leitura de 400 s'
mut nao-loga            gate  'log "Dolt health: a leitura do teste compartilhado tem idade'  ': "Dolt health: a leitura do teste compartilhado tem idade'  '(b1) …e o log'
mut prazo-fixo          gate  'gate_dolt_reading_too_old "$HR_H" "$HR_MAX"'  'gate_dolt_reading_too_old "$HR_H" 180'  '(b4)'
mut nunca-velho         gate  'gate_dolt_reading_too_old "$HR_H" "$HR_MAX"'  'gate_dolt_reading_too_old "" 180'      '(b1) leitura de 400 s'
mut prazo-longo-vale    gate  "''|*[!0-9]*|??????????*) _max=180 ;; esac"     "''|*[!0-9]*) _max=180 ;; esac"            '(a16)'
mut log-prazo-cru       gate  '(prazo ${HR_MAX}s)'                            '(prazo ${GATE_DOLT_HEALTH_MAX_AGE_S:-180}s)'  '(b5) …e o log diz o prazo APLICADO'
mut pilot-limite-torto  pilot '[ "$_age" -le "$_stale" ] || log'              '[ "$_age" -ge "$_stale" ] || log'         '(c2)'
mut pilot-prazo-zero    pilot '*) _stale=300 ;; esac'                         '*) _stale=0 ;; esac'                      '(c4)'
mut pilot-nao-loga      pilot '|| log "Dolt health: a leitura do teste compartilhado tem'  '|| : "Dolt health: a leitura do teste compartilhado tem'  '(c1) …e o log'
# ga-xy9rwp3 — o conserto das bordas, mutante por mutante (a linha esperada é a do dolt-health-age-edge.selftest.sh):
mut pid-fica            gate  '      HR_PID=""'                                   '      :'                                          '(f1) leitura de 400 s' edge
mut branco-vale         gate  '(.cache_age_s | tostring | if length > 0 and (explode | all(. >= 48 and . <= 57)) then . else "?" end)'  '(.cache_age_s | tostring)'  '(e1)' edge
mut so-vazio-trata      gate  'if length > 0 and (explode | all(. >= 48 and . <= 57)) then . else "?" end'  'if length > 0 then . else "?" end'  '(e3)' edge
mut pilot-prazo-longo   pilot "''|*[!0-9]*|??????????*) _stale=300 ;; esac"      "''|*[!0-9]*) _stale=300 ;; esac"                '(g1)' edge
mut pilot-torta-calada  pilot '*[!0-9]*|??????????*) log "Dolt health: o teste compartilhado trouxe cache_age_s'  '*[!0-9]*|??????????*) : "Dolt health: o teste compartilhado trouxe cache_age_s'  '(g7)' edge
mut pilot-branco-calado pilot '(.cache_age_s | tostring | if length > 0 and (explode | all(. >= 48 and . <= 57)) then . else "?" end)'  '(.cache_age_s | tostring | if length > 0 and (explode | all(. >= 48 and . <= 57)) then . else empty end)'  '(g7) cache_age_s=""' edge
fi
echo
echo "dolt-health-age-callers.selftest: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
