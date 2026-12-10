#!/usr/bin/env bash
# dolt-health-age-edge.selftest.sh — ga-xy9rwp3: as bordas da idade (`cache_age_s`) do teste de saúde do Dolt compartilhado nos chamadores. São os 3 achados RARO do gate em ga-6dh445f.
#
# Contents
#   O que prova · Como
#
# O QUE PROVA (o gatilho dos três é um produtor FORA do contrato: o dolt-health-cached.sh de verdade sempre carimba um inteiro, e uma variável de ambiente posta à mão):
#   (E) gate_dolt_reading_too_old: idade PRESENTE mas em branco ("", só quebra de linha, dígitos com quebra de linha no fim) é velha, idade «?», e NÃO «sem idade» (a leitura ao vivo, que vale). A saída
#       vazia do jq servia aos dois casos, e o `$( )` do shell ainda engole a quebra de linha do fim.
#   (F) o bloco do gate: leitura velha demais tira da conta o PID junto com a latência (o Dolt pode ter reiniciado depois da leitura e o pid ido para outro processo: o CPU lido seria o dele);
#       leitura dentro do prazo, ou sem idade (gc ao vivo), mantém os dois.
#   (G) o `_dolt_probe` do Pilot: PILOT_DOLT_HEALTH_STALE_S de 10 dígitos ou mais volta a 300, como o prazo do gate (o `[ -le ]` erra com 20 e o log disparava em TODA idade); idade presente que não é
#       um inteiro curto (em branco, null, texto, fração, negativa, 10+ dígitos) é dita no log, como o gate a trata como velha; a decisão do Pilot não muda (a latência segue lida).
# COMO: o código VIVO (funções e linhas extraídas dos scripts de verdade, não cópias) roda contra o dolt-health-cached.sh de verdade, com a atualização em segundo plano FALHANDO (o JSON antigo segue
#   sendo servido), e contra um produtor de mentira que imprime a idade torta que o de verdade nunca imprimiria. EDGE_GATE / EDGE_PILOT / EDGE_CACHED apontam para outra cópia; EDGE_BASH=<bash> roda
#   o código extraído nele (EDGE_BASH=/bin/bash é o 3.2.57 do mini).
set -u
SELF_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
GATE="${EDGE_GATE:-$SELF_DIR/quality-gate-dispatcher.sh}"
PILOT="${EDGE_PILOT:-$SELF_DIR/pilot-dispatcher.sh}"
CACHED="${EDGE_CACHED:-$SELF_DIR/../../../scripts/dolt-health-cached.sh}"
EBASH="${EDGE_BASH:-bash}"
PASS=0; FAIL=0; FAILED=""   # FAILED: o rótulo de cada ✗ (a 1ª palavra), para a linha «falhas:» do fim (a cauda de 12 linhas que o repro-lock e o log do gate mostram não alcança os primeiros grupos)
ok()  { echo "  ✓ $*"; PASS=$((PASS+1)); }
bad() { echo "  ✗ $*"; FAIL=$((FAIL+1)); FAILED="$FAILED ${1%% *}"; }
eq()  { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1 — got [$2], want [$3]"; fi; }
WORK="$(mktemp -d "${TMPDIR:-/tmp}/dolt-health-age-edge.XXXXXX")"; trap 'rm -rf "$WORK"' EXIT
LOGF="$WORK/log.txt"; mkdir "$WORK/bin"
printf '#!/bin/bash\nexit 3\n' > "$WORK/failgc"; chmod +x "$WORK/failgc"
PAYLOAD='{"server":{"running":true,"reachable":true,"pid":99999999,"port":1,"latency_ms":42}}'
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
logn()  { grep -c -F -- "$1" "$LOGF" 2>/dev/null || true; }
# logre: por REGEX. A idade que o código lê é a do mtime posto pelo mkcity MAIS o tempo até o código ler: a idade entra no log como faixa [N, N+49], nunca no segundo exato.
logre() { grep -c -E -- "$1" "$LOGF" 2>/dev/null || true; }
mkcity() { # $1 nome, $2 idade do cache em s (vazio = sem cache), $3 = "nocache" tira o script de cache → imprime o caminho da cidade (o produtor de VERDADE, que sempre carimba um inteiro)
  local c="$WORK/$1"; mkdir -p "$c/scripts" "$c/.gc/runtime/dolt-health-cache"
  if [ "${3:-}" != nocache ]; then cp "$CACHED" "$c/scripts/dolt-health-cached.sh"; chmod +x "$c/scripts/dolt-health-cached.sh"; fi
  if [ -n "${2:-}" ]; then
    printf '%s\n' "$PAYLOAD" > "$c/.gc/runtime/dolt-health-cache/health.json"
    python3 -I -c 'import os,sys,time; t=time.time()-float(sys.argv[2]); os.utime(sys.argv[1],(t,t))' "$c/.gc/runtime/dolt-health-cache/health.json" "$2"
  fi
  printf '%s' "$c"
}
mkstub() { # $1 nome, $2 JSON que o produtor de MENTIRA imprime (fora do contrato: o de verdade nunca imprime isto) → imprime o caminho da cidade
  local c="$WORK/$1"; mkdir -p "$c/scripts"
  printf '#!/bin/bash\ncat <<'"'"'EOF_STUB'"'"'\n%s\nEOF_STUB\n' "$2" > "$c/scripts/dolt-health-cached.sh"; chmod +x "$c/scripts/dolt-health-cached.sh"
  printf '%s' "$c"
}
stubage() { printf '{"server":{"running":true,"reachable":true,"pid":99999999,"port":1,"latency_ms":42},"cache_age_s":%s}' "$1"; }   # $1 = o literal JSON da idade
N=0; nextn() { N=$((N+1)); printf '%s' "$N"; }

GATE_JSC="$(extract "$GATE" gc_json_or_unknown)"; GATE_OLD="$(extract "$GATE" gate_dolt_reading_too_old)"; GATE_CPU="$(extract "$GATE" gate_dolt_cpu)"
GATE_HR="$(sed -n '/^    HR_H_CMD=(/,/^    HR_PID=/p' "$GATE")"
GATE_AGE="$(sed -n '/SELFTEST-EXTRACT gate-dolt-reading-age: BEGIN/,/SELFTEST-EXTRACT gate-dolt-reading-age: END/p' "$GATE")"
if [ -z "$GATE_JSC" ] || [ -z "$GATE_OLD" ] || [ -z "$GATE_CPU" ] || [ -z "$GATE_HR" ] || [ -z "$GATE_AGE" ]; then echo "FATAL: não extraí do gate gc_json_or_unknown / gate_dolt_reading_too_old / gate_dolt_cpu / o bloco HR / o bloco da idade"; exit 1; fi
tooold() { local o r; o=$("$EBASH" -c "$GATE_OLD"$'\n''gate_dolt_reading_too_old "$@"' _ "$@"); r=$?; echo "rc=$r out=[$o]"; }
echo "(E) gate_dolt_reading_too_old — idade presente e em branco é velha (idade ?), não «sem idade»"
while IFS='|' read -r label payload max want; do eq "$label" "$(tooold "$payload" "$max")" "$want"; done <<'EOF'
(e1) idade em branco ("") → velha, idade ?|{"cache_age_s":""}|180|rc=0 out=[?]
(e2) idade só de quebra de linha → velha, idade ?|{"cache_age_s":"\n"}|180|rc=0 out=[?]
(e3) dígitos com quebra de linha no fim ("100\n") → velha, idade ? (o $( ) a engolia e valia 100)|{"cache_age_s":"100\n"}|180|rc=0 out=[?]
(e4) idade só de espaço → velha, idade ?|{"cache_age_s":" "}|180|rc=0 out=[?]
(e5) dígitos com espaço em volta (" 30 ") → velha, idade ?|{"cache_age_s":" 30 "}|180|rc=0 out=[?]
(e6) texto numérico dentro do prazo ("30") segue valendo|{"cache_age_s":"30"}|180|rc=1 out=[]
(e7) texto numérico acima do prazo ("400") segue velho, com a idade|{"cache_age_s":"400"}|180|rc=0 out=[400s]
(e8) idade 0 vale|{"cache_age_s":0}|180|rc=1 out=[]
(e9) sem o campo, com OUTRO campo em branco → vale (a leitura ao vivo)|{"other":""}|180|rc=1 out=[]
EOF
run_gate() { # $1 = cidade, resto = VAR=valor → "LAT=[..] PID=[..] CPU=[..]"; as linhas de log vão para $LOGF. CPU = o que o gate lê com o pid que sobrou (as amostras vêm da env: não há `ps`)
  : > "$LOGF"
  env -i PATH="$SHIMPATH" HOME="$HOME" GC_CITY="$1" DOLT_HEALTH_CACHE_GC="$WORK/failgc" GATE_DOLT_CPU_SAMPLES="150 150 150" LOGF="$LOGF" "${@:2}" \
    "$EBASH" -c 'log() { echo "$*" >> "$LOGF"; }'$'\n'"$GATE_JSC"$'\n'"$GATE_OLD"$'\n'"$GATE_CPU"$'\n'"$GATE_HR"$'\n'"$GATE_AGE"$'\n''printf "LAT=[%s] PID=[%s] CPU=[%s]" "$HR_LAT" "$HR_PID" "$(gate_dolt_cpu "${HR_PID:-}")"'
  settle
}
echo "(F) bloco do gate — a leitura velha demais tira o pid junto com a latência (o CPU de outro processo não entra na conta)"
eq "(f1) leitura de 400 s → latência, pid e CPU vazios (sem sinal)"          "$(run_gate "$(mkcity g400 400)")" "LAT=[] PID=[] CPU=[]"
eq "(f1) …e o log diz a idade (1 linha)"                                     "$(logre 'idade 4[0-4][0-9]s \(prazo 180s\)')" "1"
eq "(f2) leitura de 30 s → latência, pid e CPU lidos"                        "$(run_gate "$(mkcity g30 30)")" "LAT=[42] PID=[99999999] CPU=[150]"
eq "(f3) GATE_DOLT_HEALTH_MAX_AGE_S=500 aceita 400 s: os três lidos"         "$(run_gate "$(mkcity g500 400)" GATE_DOLT_HEALTH_MAX_AGE_S=500)" "LAT=[42] PID=[99999999] CPU=[150]"
eq "(f4) sem o script de cache (gc ao vivo, sem idade) → os três lidos"      "$(run_gate "$(mkcity glive '' nocache)")" "LAT=[42] PID=[99999999] CPU=[150]"
for v in '""' '"\n"' 'null'; do
  eq "(f5) cache_age_s=$v (produtor fora do contrato) → velha: latência, pid e CPU vazios" "$(run_gate "$(mkstub "gs$(nextn)" "$(stubage "$v")")")" "LAT=[] PID=[] CPU=[]"
  eq "(f5) …e o log diz a idade ? (1 linha)"                                 "$(logre 'idade \? \(prazo 180s\)')" "1"
done

PILOT_FNS="$(extract "$PILOT" gc_json_or_unknown; extract "$PILOT" _dolt_probe)"
if [ -z "$(extract "$PILOT" _dolt_probe)" ] || [ -z "$(extract "$PILOT" gc_json_or_unknown)" ]; then echo "FATAL: não extraí do Pilot _dolt_probe / gc_json_or_unknown"; exit 1; fi
run_pilot() { # $1 = cidade, resto = VAR=valor → "LAT=[..]"; as linhas de log vão para $LOGF
  : > "$LOGF"
  env -i PATH="$SHIMPATH" HOME="$HOME" GC_CITY="$1" DOLT_HEALTH_CACHE_GC="$WORK/failgc" LOGF="$LOGF" PILOT_DOLT_LATENCY_OVERRIDE_MS= "${@:2}" \
    "$EBASH" -c 'log() { echo "$*" >> "$LOGF"; }; warn() { :; }'$'\n'"$PILOT_FNS"$'\n''DOLT_LATENCY_MS=""; DOLT_PID=""; _dolt_probe; printf "LAT=[%s]" "$DOLT_LATENCY_MS"'
  settle
}
echo "(G) _dolt_probe do Pilot — prazo torto volta a 300; idade presente e fora do contrato é dita no log; a decisão não muda"
eq "(g1) PILOT_DOLT_HEALTH_STALE_S de 20 dígitos = 300: leitura de 200 s, nada no log"  "$(run_pilot "$(mkcity pw200 200)" PILOT_DOLT_HEALTH_STALE_S=99999999999999999999)|$(logn 'Dolt health')" "LAT=[42]|0"
eq "(g2) …e a de 400 s é registrada com o prazo APLICADO (300s), não com o texto cru da env"  "$(run_pilot "$(mkcity pw400 400)" PILOT_DOLT_HEALTH_STALE_S=99999999999999999999)|$(logre 'tem 4[0-4][0-9]s \(> 300s\)')|$(logn '99999999999999999999')" "LAT=[42]|1|0"
eq "(g3) de 10 dígitos = 300 (o mesmo corte do gate): 400 s é registrada"                   "$(run_pilot "$(mkcity pt400 400)" PILOT_DOLT_HEALTH_STALE_S=9999999999)|$(logre 'tem 4[0-4][0-9]s \(> 300s\)')" "LAT=[42]|1"
eq "(g4) de 9 dígitos vale como está: 400 s não é registrada"                               "$(run_pilot "$(mkcity pn400 400)" PILOT_DOLT_HEALTH_STALE_S=999999999)|$(logn 'Dolt health')" "LAT=[42]|0"
eq "(g5) idade inteira dentro do prazo (produtor de mentira, 30 s) → nada no log"           "$(run_pilot "$(mkstub "ps$(nextn)" "$(stubage 30)")")|$(logn 'Dolt health')" "LAT=[42]|0"
eq "(g6) sem o campo (gc ao vivo) → nada no log"                                            "$(run_pilot "$(mkstub "ps$(nextn)" "$PAYLOAD")")|$(logn 'Dolt health')" "LAT=[42]|0"
for v in '""' '"\n"' '"abc"' 'null' '12.5' '-3' '99999999999' 'true'; do
  eq "(g7) cache_age_s=$v → a latência segue lida e o log diz que a idade está fora do contrato (1 linha)" "$(run_pilot "$(mkstub "ps$(nextn)" "$(stubage "$v")")")|$(logre 'cache_age_s fora do contrato')" "LAT=[42]|1"
done
echo
echo "dolt-health-age-edge.selftest: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ] || echo "falhas: $(printf '%s\n' $FAILED | sort -u | tr '\n' ' ')"
[ "$FAIL" -eq 0 ]
