#!/bin/bash
# gate-mum7z0a-latch-fs-error-ttl-and-phasec-child-mutants.selftest.sh — ga-mum7z0a: mutantes do conserto dos 3 achados RARO do gate em ga-wvfj70r (trinco de reserva e marca da instância declarada).
#
# Contents
#   O que prova · Como · O que NÃO prova
#
# O QUE PROVA: cada linha nova do dispatcher, trocada por uma versão quebrada, derruba o caso da reprodução travada que a guarda (a coluna «esperado» é o id do caso). A reprodução travada
#   (gate-mum7z0a-latch-fs-error-ttl-and-phasec-child-repro) é o oráculo; os mutantes ficam AQUI, fora do arquivo travado, porque a âncora de cada um só existe depois do conserto.
# COMO: python3 troca o trecho (que tem de aparecer UMA vez) numa cópia do dispatcher, e a reprodução roda com DISPATCHER=<cópia>; o mutante morre se ela reprova e o id esperado está entre os vermelhos.
#   O dispatcher sem troca tem de passar inteiro (controle do próprio teste).
# O QUE NÃO PROVA: o bash da Apple (roda no bash da máquina e, quando o chamador o põe à frente, no 3.2.57); a escolha do padrão de 180 s (só que o do ambiente vale e que o lixo cai num padrão).
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"
DISP="${DISPATCHER:-$HERE/quality-gate-dispatcher.sh}"
REPRO="$HERE/gate-mum7z0a-latch-fs-error-ttl-and-phasec-child-repro.selftest.sh"
T=$(mktemp -d "${TMPDIR:-/tmp}/mum7z0a-mut.XXXXXX") || { echo "FATAL: mktemp falhou" >&2; exit 2; }
trap 'chmod -R u+w "$T" 2>/dev/null; rm -rf "$T"' EXIT
pass=0; fail=0
cat > "$T/mut.py" <<'PY'
import sys
src, dst, a, b = sys.argv[1:]
s = open(src, encoding="utf-8").read()
assert s.count(a) == 1, "trecho %d vezes (esperado 1)" % s.count(a)
open(dst, "w", encoding="utf-8").write(s.replace(a, b))
PY
# repro <dispatcher> → a última linha RESULTADO da reprodução travada (vazio = não rodou até o resumo, nunca «zero falhas»)
repro() { DISPATCHER="$1" "${BASH:-bash}" "$REPRO" 2>&1 | grep -E '^RESULTADO' | tail -n 1; }

line=$(repro "$DISP")
case "$line" in "RESULTADO falhas=0 de "*) pass=$((pass+1)); echo "ok   controle: o dispatcher sem troca passa a reprodução inteira ($line)" ;; *) fail=$((fail+1)); echo "FAIL controle: o dispatcher sem troca não passou a reprodução: [${line:-sem RESULTADO}]" ;; esac

# mutant <nome> <id esperado> <trecho> <troca>
mutant() {
  local M="$T/mut-$1.sh" out
  if ! out=$(python3 -I "$T/mut.py" "$DISP" "$M" "$3" "$4" 2>&1); then fail=$((fail+1)); echo "FAIL mutante $1: $(printf '%s' "$out" | tail -n 1 | cut -c1-120)"; return 0; fi
  line=$(repro "$M")
  case "$line" in
    "RESULTADO falhas=0 de "*) fail=$((fail+1)); echo "FAIL mutante $1 SOBREVIVEU (a reprodução passou inteira)" ;;
    RESULTADO*) case "$line" in *" $2"|*" $2 "*) pass=$((pass+1)); echo "ok   mutante $1 morto por $2 ($line)" ;; *) fail=$((fail+1)); echo "FAIL mutante $1: morreu, mas não pelo caso $2 ($line)" ;; esac ;;
    *) fail=$((fail+1)); echo "FAIL mutante $1: a reprodução não rodou até o resumo" ;;
  esac
}
# o rc dos erros de FS na retomada
mutant mkdir-pos-rmdir-volta-a-ocupado M1 '    mkdir "$d" 2>/dev/null || { [ -d "$d" ] && return 1; return 2; }' '    mkdir "$d" 2>/dev/null || return 1'
mutant mkdir-pos-rmdir-sempre-2 K5 '{ [ -d "$d" ] && return 1; return 2; }' 'return 2'
mutant rmdir-recusado-vazio-vira-ocupado M3 '      [ -n "$left" ] || return 2' '      [ -n "$left" ] || return 1'
mutant ls-que-falha-vira-ocupado M4 '      left=$(ls -A "$d" 2>/dev/null) || left=""' '      left=$(ls -A "$d" 2>/dev/null) || return 1'
mutant pasta-sumida-nao-e-ocupado K9 '      [ -d "$d" ] || return 1' '      :'
# o aviso do trinco que não sai
mutant aviso-nunca W1 '      [ -z "$stuck" ] || warn "ga-mum7z0a:' '      [ -z "$stuck" ] || : "ga-mum7z0a:'
mutant aviso-por-qualquer-sobra K4 "case \"\$seen\" in (*\" \$f \"*) printf ' %s' \"\$f\" ;; esac" "printf ' %s' \"\$f\""
mutant aviso-lista-o-que-saiu W3 'for f in $left; do case "$seen" in' 'for f in $seen; do case "$seen" in'
mutant nome-alheio-vira-glob W4 'stuck=$(set -f; for f in $left' 'stuck=$(for f in $left'
# o irmão: a conferência da tomada e o relógio
mutant conferencia-que-falha-vira-ocupado M5 "$(printf '  else\n    rc=2\n  fi')" "$(printf '  else\n    rc=1\n  fi')"
mutant relogio-ilegivel-vira-ocupado M6 "    case \"\$now\" in ''|*[!0-9]*) return 2 ;; esac" '    :'
# o TTL
mutant ttl-sem-normalizar T1 'case "$GATE_CLAIM_LATCH_TTL" in '"''"'|*[!0-9]*|??????????*) GATE_CLAIM_LATCH_TTL=180 ;; esac' ':'
mutant ttl-sem-limite-de-digitos T1 'case "$GATE_CLAIM_LATCH_TTL" in '"''"'|*[!0-9]*|??????????*) GATE_CLAIM_LATCH_TTL=180 ;; esac' 'case "$GATE_CLAIM_LATCH_TTL" in '"''"'|*[!0-9]*) GATE_CLAIM_LATCH_TTL=180 ;; esac'
mutant ttl-zero-vale T2 'case "$GATE_CLAIM_LATCH_TTL" in *[!0]*) ;; *) GATE_CLAIM_LATCH_TTL=180 ;; esac' ':'
mutant ttl-ignora-o-ambiente K3 'GATE_CLAIM_LATCH_TTL="${GATE_CLAIM_LATCH_TTL:-180}"' 'GATE_CLAIM_LATCH_TTL=180'
mutant ttl-da-marca-sem-limite-de-digitos T3 "case \"\$GATE_ADMIT_DECLARED_TTL\" in ''|*[!0-9]*|??????????*) GATE_ADMIT_DECLARED_TTL=1800 ;; esac" "case \"\$GATE_ADMIT_DECLARED_TTL\" in ''|*[!0-9]*) GATE_ADMIT_DECLARED_TTL=1800 ;; esac"
# o filho de Phase C do -2
mutant filho-de-fase-c-refaz-a-checagem P1 'if [ -n "$GATE_ADMIT_INSTANCE_EFF" ] && [ "${GATE_PHASE_C_ONLY:-0}" != "1" ]; then' 'if [ -n "$GATE_ADMIT_INSTANCE_EFF" ]; then'
mutant job-2-deixa-de-exigir-a-marca K7 'if [ -n "$GATE_ADMIT_INSTANCE_EFF" ] && [ "${GATE_PHASE_C_ONLY:-0}" != "1" ]; then' 'if false; then'

echo "gate-mum7z0a-latch-fs-error-ttl-and-phasec-child-mutants selftest: PASS=$pass FAIL=$fail"
[ "$fail" = 0 ]
