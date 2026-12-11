#!/usr/bin/env bash
# gate-fuxjvbl-backoff-zeros-repro.selftest.sh (ga-fuxjvbl) — REPRODUZ o achado RARO que o gate deixou ao aprovar ga-65sruds (run ga-wg0wcl0) em gate_quota_state:
# GATE_QUOTA_BACKOFF_SECS escrito com 19+ CARACTERES que são zeros à esquerda + um valor pequeno (ex.: 0000000000000000900, ou 19 zeros = «sem espera») cai no padrão (900).
# O carimbo ganhou a isenção dos zeros à esquerda (o teto conta dígitos SIGNIFICATIVOS; a ga-naxxqkv prometeu «decimal seja qual for a grafia») e o knob não: o teto de 19 caracteres olha a grafia.
# O texto REAL do bloco `gate-quota-state` do dispatcher, extraído, numa casca nova sob `set -euo pipefail`; o verificador de cota e o relógio são falsos, o stderr da casca é CAPTURADO.
#   Z  knob com zeros à esquerda e 19+ caracteres: vale o número que ele escreve (decimal), não o padrão. Cada caso escolhe um valor ≠ 900 e uma idade de carimbo que separa «honrado» de «padrão».
#   L  fronteira do teto: zeros + 18 dígitos significativos ainda cabem e valem; zeros + 19 significativos não leem: padrão (900), sem ruído.
#   C  controles (já passam hoje e têm de continuar passando): grafia curta, lixo, 19 significativos sem zeros, vazio.
# Linha final: `RESULTADO falhas=N de M: <ids>`; exit 0 iff N = 0.
# Seams: QG_FUXJVBL_DISPATCHER (outro dispatcher), QG_FUXJVBL_SHELL (a casca que roda o bloco; padrão /bin/bash, 3.2 no mini).
set -uo pipefail

SELF_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
DISPATCHER="${QG_FUXJVBL_DISPATCHER:-$SELF_DIR/quality-gate-dispatcher.sh}"
SUT_SH="${QG_FUXJVBL_SHELL:-/bin/bash}"
unset GATE_QUOTA_OVERRIDE GATE_QUOTA_TIMEOUT_SECS GATE_QUOTA_BACKOFF_SECS

[ -r "$DISPATCHER" ] || { echo "FATAL: missing $DISPATCHER"; exit 2; }

ROOT="$(mktemp -d "${TMPDIR:-/tmp}/gate-fuxjvbl-repro.XXXXXX")"
trap '[ -n "${ROOT:-}" ] && rm -rf "$ROOT"' EXIT
CITY="$ROOT/city"; QC="$CITY/scripts/claude-quota-check.sh"; STAMP="$CITY/.gc/runtime/gate-quota-timeout-at"; ERRF="$ROOT/err"
export CALLS="$ROOT/calls" MODE="$ROOT/mode"
mkdir -p "$CITY/scripts" "$CITY/.gc/runtime"
BLK="$ROOT/blk.txt"
sed -n '/# SELFTEST-EXTRACT gate-quota-state: BEGIN/,/# SELFTEST-EXTRACT gate-quota-state: END/p' "$DISPATCHER" > "$BLK"
[ -s "$BLK" ] || { echo "FATAL: o bloco gate-quota-state não está em $DISPATCHER"; exit 2; }

# verificador falso: conta a chamada e responde pelo modo (ok → 0)
cat > "$QC" <<'EOF'
#!/bin/bash
echo x >> "$CALLS"
case "$(cat "$MODE")" in ok) exit 0 ;; t124) exit 124 ;; esac
exit 1
EOF
chmod +x "$QC"

NOW0=1796984217   # o relógio de todos os casos (número fixo: nenhum depende da hora em que o teste roda)
FAILED=""; TOTAL=0
chk() { # <id> <o que vale> <esperado> <obtido>
  TOTAL=$((TOTAL+1))
  if [ "$3" = "$4" ]; then
    echo "  ok $1 $2 (=$4)"
  else
    echo "  FAIL $1 $2: esperado [$3], obtido [$4]"; FAILED="$FAILED $1"
    [ ! -s "$ERRF" ] || echo "       stderr: $(head -n 1 "$ERRF" | sed "s|$ROOT|<tmp>|g" | cut -c1-150)"
  fi
}
reset() { rm -f "$STAMP" "$STAMP".*; : > "$CALLS"; printf '%s' "${1:-ok}" > "$MODE"; FAKE_NOW=$NOW0; }
ncalls() { wc -l < "$CALLS" | tr -d ' '; }
put() { printf '%s\n' "$1" > "$STAMP"; }
# u [ENV=val ...]: o bloco REAL + `R=$(gate_quota_state)` numa casca nova sob set -euo pipefail. stdout em UOUT, rc em URC, stderr em $ERRF.
u() {
  { echo 'set -euo pipefail'; echo "export GC_CITY=\"$CITY\""; echo "date() { printf '%s\\n' $FAKE_NOW; }"; cat "$BLK"; echo 'R=$(gate_quota_state); echo "$R"'; } > "$ROOT/unit.sh"
  UOUT="$(env "$@" "$SUT_SH" "$ROOT/unit.sh" 2>"$ERRF")"; URC=$?
}
GOT() { local e=-; [ ! -s "$ERRF" ] || e=noise; echo "rc=$URC out=$UOUT calls=$(ncalls) err=$e"; }
SKIP="rc=0 out=unknown calls=0 err=-"   # o carimbo é mais novo que a espera: pula a pergunta
ASK="rc=0 out=ok calls=1 err=-"         # o carimbo é mais velho que a espera (ou a espera é 0): pergunta ao verificador

echo "== gate-fuxjvbl-backoff-zeros-repro (ga-fuxjvbl) — casca: $SUT_SH =="

echo "── Z. zeros à esquerda + 19 ou mais caracteres: vale o número escrito ──"
reset ok; put "$((NOW0 - 100))";  u GATE_QUOTA_BACKOFF_SECS=0000000000000000030;               chk Z1 '19 car., vale 30: carimbo de 100 s é velho, pergunta' "$ASK" "$(GOT)"
reset ok; put "$((NOW0 - 1000))"; u GATE_QUOTA_BACKOFF_SECS=0000000000000001800;               chk Z2 '19 car., vale 1800: carimbo de 1000 s é jovem, pula a pergunta' "$SKIP" "$(GOT)"
reset ok; put "$((NOW0 - 10))";   u GATE_QUOTA_BACKOFF_SECS=0000000000000000000;               chk Z3 '19 zeros = «sem espera» (0): nenhum carimbo é mais novo que 0 s, pergunta' "$ASK" "$(GOT)"
reset ok; put "$((NOW0 - 10))";   u GATE_QUOTA_BACKOFF_SECS=0000000000000000000000000000;      chk Z4 '28 zeros = 0: pergunta' "$ASK" "$(GOT)"
reset ok; put "$((NOW0 - 100))";  u GATE_QUOTA_BACKOFF_SECS=0000000000000000000000000000030;   chk Z5 '31 car., vale 30: carimbo de 100 s é velho, pergunta' "$ASK" "$(GOT)"
reset ok; put "$((NOW0 - 1000))"; u GATE_QUOTA_BACKOFF_SECS=0000000000000000900;               chk Z6 '19 car., vale 900 (o exemplo do achado): carimbo de 1000 s é velho, pergunta' "$ASK" "$(GOT)"
reset ok; put "$((NOW0 - 600))";  u GATE_QUOTA_BACKOFF_SECS=0000000000000000900;               chk Z7 '19 car., vale 900: carimbo de 600 s é jovem, pula a pergunta' "$SKIP" "$(GOT)"

echo "── L. fronteira: zeros + 18 significativos valem; zeros + 19 significativos não leem ──"
reset ok; put "$((NOW0 - 1000))"; u GATE_QUOTA_BACKOFF_SECS=0999999999999999999;               chk L1 'zero + 18 noves (19 car.): vale 10^18-1, carimbo de 1000 s é jovem, pula a pergunta' "$SKIP" "$(GOT)"
reset ok; put "$((NOW0 - 1000))"; u GATE_QUOTA_BACKOFF_SECS=0009999999999999999999;            chk L2 'zeros + 19 noves: ilegível, vale o padrão (900): carimbo de 1000 s é velho, pergunta, sem ruído' "$ASK" "$(GOT)"
reset ok; put "$((NOW0 - 10))";   u GATE_QUOTA_BACKOFF_SECS=0009999999999999999999;            chk L3 'zeros + 19 noves: vale o padrão (900): carimbo de 10 s é jovem, pula a pergunta, sem ruído' "$SKIP" "$(GOT)"

echo "── C. controles ──"
reset ok; put "$((NOW0 - 100))";  u GATE_QUOTA_BACKOFF_SECS=30;                                chk C1 'grafia curta, vale 30: carimbo de 100 s é velho, pergunta' "$ASK" "$(GOT)"
reset ok; put "$((NOW0 - 1000))"; u GATE_QUOTA_BACKOFF_SECS=0000001800;                        chk C2 '10 car. com zeros, vale 1800: pula a pergunta' "$SKIP" "$(GOT)"
reset ok; put "$((NOW0 - 10))";   u GATE_QUOTA_BACKOFF_SECS=0;                                 chk C3 'zero simples: pergunta' "$ASK" "$(GOT)"
reset ok; put "$((NOW0 - 10))";   u GATE_QUOTA_BACKOFF_SECS=oops;                              chk C4 'lixo: vale o padrão (900), pula a pergunta, sem ruído' "$SKIP" "$(GOT)"
reset ok; put "$((NOW0 - 10))";   u GATE_QUOTA_BACKOFF_SECS=9999999999999999999;               chk C5 '19 noves sem zeros: ilegível, vale o padrão (900), pula a pergunta, sem ruído' "$SKIP" "$(GOT)"
reset ok; put "$((NOW0 - 10))";   u GATE_QUOTA_BACKOFF_SECS=;                                  chk C6 'vazio: vale o padrão (900), pula a pergunta' "$SKIP" "$(GOT)"
reset ok; put "$((NOW0 - 1000))"; u GATE_QUOTA_BACKOFF_SECS=1800;                              chk C7 '1800 simples: carimbo de 1000 s é jovem, pula a pergunta' "$SKIP" "$(GOT)"

N=0; for _ in $FAILED; do N=$((N+1)); done
echo
echo "RESULTADO falhas=$N de $TOTAL:$FAILED"
[ "$N" -eq 0 ]
