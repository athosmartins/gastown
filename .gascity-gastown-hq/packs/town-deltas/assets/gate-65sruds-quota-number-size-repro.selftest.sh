#!/usr/bin/env bash
# gate-65sruds-quota-number-size-repro.selftest.sh (ga-65sruds) — REPRODUZ o achado RARO que o gate deixou ao aprovar ga-naxxqkv (run ga-862h0f8) em gate_quota_state, e os irmãos que a sonda de formas achou.
# O texto REAL do bloco `gate-quota-state` do dispatcher, extraído, numa casca nova sob `set -euo pipefail` (o call site do headroom é `HR_QSTATE=$(gate_quota_state)`); o verificador de cota e o relógio são
# falsos, e o stderr da casca é CAPTURADO (os testes irmãos o descartam, e o defeito é justamente ruído no stderr).
#
# O filtro «só dígitos» deixa passar um número de qualquer tamanho. O `[ … -le/-lt … ]` que vem depois só lê até 9223372036854775807: acima disso imprime «[: N: integer expression expected» e sai 2 (medido no
# bash 5.2.21 e no 3.2.57), e o `&&` cai na pergunta. O `$(( 10#N ))` não avisa: dá a volta calado (10#9999999999999999999 → -8446744073709551617). O teto de tamanho tem de vir antes de qualquer conta.
#   S  carimbo (.gc/runtime/gate-quota-timeout-at) com mais de 18 dígitos significativos (só por edição à mão: a função grava época): ruído no stderr, e a pergunta ao verificador, que é a resposta certa (inerte).
#      Os zeros à esquerda NÃO contam: a ga-naxxqkv prometeu «decimal seja qual for a grafia», então um carimbo jovem de 19 ou 28 caracteres com 10 dígitos significativos continua valendo, sem perguntar (S8, S9).
#   B  GATE_QUOTA_BACKOFF_SECS com 19+ dígitos: o mesmo ruído, e o «valor torto cai no padrão» do README não vale (o padrão, 900, pularia a pergunta de um carimbo de 10 s; ele pergunta).
#   N  relógio (date +%s) com 19+ dígitos: a função GRAVA o que o relógio disse como carimbo (S mostra o que esse carimbo faz na leitura seguinte) e, com carimbo jovem, o `[` faz ruído.
# Controles (S1-S3, S8-S9, S11-S13, B3-B5, N4-N5) já passam hoje e têm de continuar passando: cada alternativa do `case` que o conserto reescreve (vazio, lixo, tamanho) tem o seu. Linha final: `RESULTADO falhas=N de M: <ids>`; exit 0 iff N = 0.
# Seams: QG_65SRUDS_DISPATCHER (outro dispatcher), QG_65SRUDS_SHELL (a casca que roda o bloco; padrão /bin/bash, 3.2 no mini).
set -uo pipefail

SELF_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
DISPATCHER="${QG_65SRUDS_DISPATCHER:-$SELF_DIR/quality-gate-dispatcher.sh}"
SUT_SH="${QG_65SRUDS_SHELL:-/bin/bash}"
unset GATE_QUOTA_OVERRIDE GATE_QUOTA_TIMEOUT_SECS GATE_QUOTA_BACKOFF_SECS

[ -r "$DISPATCHER" ] || { echo "FATAL: missing $DISPATCHER"; exit 2; }

ROOT="$(mktemp -d "${TMPDIR:-/tmp}/gate-65sruds-repro.XXXXXX")"
trap '[ -n "${ROOT:-}" ] && rm -rf "$ROOT"' EXIT
CITY="$ROOT/city"; QC="$CITY/scripts/claude-quota-check.sh"; STAMP="$CITY/.gc/runtime/gate-quota-timeout-at"; ERRF="$ROOT/err"
export CALLS="$ROOT/calls" MODE="$ROOT/mode"
mkdir -p "$CITY/scripts" "$CITY/.gc/runtime"
BLK="$ROOT/blk.txt"
sed -n '/# SELFTEST-EXTRACT gate-quota-state: BEGIN/,/# SELFTEST-EXTRACT gate-quota-state: END/p' "$DISPATCHER" > "$BLK"
[ -s "$BLK" ] || { echo "FATAL: o bloco gate-quota-state não está em $DISPATCHER"; exit 2; }

# verificador falso: conta a chamada e responde pelo modo (ok → 0, t124 → 124)
cat > "$QC" <<'EOF'
#!/bin/bash
echo x >> "$CALLS"
case "$(cat "$MODE")" in ok) exit 0 ;; t124) exit 124 ;; esac
exit 1
EOF
chmod +x "$QC"

NOW0=1796984217   # o relógio de todos os casos (um número fixo: nenhum depende da hora em que o teste roda)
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
# u [ENV=val ...]: o bloco REAL + `R=$(gate_quota_state)` numa casca nova sob set -euo pipefail. stdout em UOUT, rc em URC, stderr em $ERRF. FAKE_NOW fixa o relógio do bloco.
u() {
  { echo 'set -euo pipefail'; echo "export GC_CITY=\"$CITY\""; echo "date() { printf '%s\\n' $FAKE_NOW; }"; cat "$BLK"; echo 'R=$(gate_quota_state); echo "$R"'; } > "$ROOT/unit.sh"
  UOUT="$(env "$@" "$SUT_SH" "$ROOT/unit.sh" 2>"$ERRF")"; URC=$?
}
GOT() { local e=-; [ ! -s "$ERRF" ] || e=noise; echo "rc=$URC out=$UOUT calls=$(ncalls) err=$e"; }
STAMP_NOW() { if [ -e "$STAMP" ]; then head -n 1 "$STAMP"; else echo none; fi; }

echo "== gate-65sruds-quota-number-size-repro (ga-65sruds) — casca: $SUT_SH =="

echo "── S. tamanho do carimbo ──"
reset ok; put "$((NOW0 - 10))";    u; chk S1 'ctrl: 10 dígitos, 10 s: jovem, pula a pergunta' "rc=0 out=unknown calls=0 err=-" "$(GOT)"
reset ok; put "$((NOW0 - 2000))";  u; chk S2 'ctrl: 10 dígitos, 2000 s: velho, pergunta e ouve ok' "rc=0 out=ok calls=1 err=-" "$(GOT)"
reset ok; put 999999999999999999;  u; chk S3 'ctrl: 18 noves (cabe em int64, no futuro): pergunta, sem ruído' "rc=0 out=ok calls=1 err=-" "$(GOT)"
reset ok; put 9223372036854775808; u; chk S4 '19 dígitos que estouram int64: pergunta, sem ruído' "rc=0 out=ok calls=1 err=-" "$(GOT)"
reset ok; put 9999999999999999999; u; chk S5 '19 noves: pergunta, sem ruído' "rc=0 out=ok calls=1 err=-" "$(GOT)"
reset ok; put 99999999999999999999; u; chk S6 '20 dígitos: pergunta, sem ruído' "rc=0 out=ok calls=1 err=-" "$(GOT)"
reset ok; put 9999999999999999999999999999999999999999; u; chk S7 '40 dígitos: pergunta, sem ruído' "rc=0 out=ok calls=1 err=-" "$(GOT)"
reset ok; printf '000000000%s\n' "$((NOW0 - 10))" > "$STAMP";         u; chk S8 'ctrl: 19 caracteres, 9 zeros + época de 10 s: decimal jovem, pula a pergunta' "rc=0 out=unknown calls=0 err=-" "$(GOT)"
reset ok; printf '000000000000000000%s\n' "$((NOW0 - 10))" > "$STAMP"; u; chk S9 'ctrl: 28 caracteres, 18 zeros + época de 10 s: decimal jovem, pula a pergunta' "rc=0 out=unknown calls=0 err=-" "$(GOT)"
reset ok; put 0009999999999999999999; u; chk S10 'zeros + 19 dígitos significativos (22 caracteres): pergunta, sem ruído' "rc=0 out=ok calls=1 err=-" "$(GOT)"
reset ok; : > "$STAMP";          u; chk S11 'ctrl: carimbo vazio: pergunta, sem ruído' "rc=0 out=ok calls=1 err=-" "$(GOT)"
reset ok; put abc;                u; chk S12 'ctrl: carimbo com lixo: pergunta, sem ruído' "rc=0 out=ok calls=1 err=-" "$(GOT)"
reset ok; put 000;                u; chk S13 'ctrl: carimbo só de zeros (época 0): pergunta, sem ruído' "rc=0 out=ok calls=1 err=-" "$(GOT)"

echo "── B. tamanho do GATE_QUOTA_BACKOFF_SECS ──"
reset ok; put "$((NOW0 - 10))";   u GATE_QUOTA_BACKOFF_SECS=9223372036854775808;  chk B1 '19 dígitos que estouram int64: vale o padrão (900), o carimbo de 10 s pula a pergunta, sem ruído' "rc=0 out=unknown calls=0 err=-" "$(GOT)"
reset ok; put "$((NOW0 - 10))";   u GATE_QUOTA_BACKOFF_SECS=99999999999999999999; chk B2 '20 dígitos: vale o padrão (900), pula a pergunta, sem ruído' "rc=0 out=unknown calls=0 err=-" "$(GOT)"
reset ok; put "$((NOW0 - 1000))"; u GATE_QUOTA_BACKOFF_SECS=1800;                  chk B3 'ctrl: 1800 é honrado (carimbo de 1000 s ainda é jovem): pula a pergunta' "rc=0 out=unknown calls=0 err=-" "$(GOT)"
reset ok; put "$((NOW0 - 10))";   u GATE_QUOTA_BACKOFF_SECS=0;                     chk B4 'ctrl: 0 é honrado (nenhum carimbo é mais novo que 0 s): pergunta' "rc=0 out=ok calls=1 err=-" "$(GOT)"
reset ok; put "$((NOW0 - 10))";   u GATE_QUOTA_BACKOFF_SECS=oops;                  chk B5 'ctrl: valor com lixo: vale o padrão (900), pula a pergunta, sem ruído' "rc=0 out=unknown calls=0 err=-" "$(GOT)"

echo "── N. tamanho do relógio ──"
reset t124; FAKE_NOW=99999999999999999999;                            u; chk N1 'relógio de 20 dígitos + verificador que estoura o prazo: nenhum carimbo é gravado' "rc=0 out=unknown calls=1 err=- stamp=none" "$(GOT) stamp=$(STAMP_NOW)"
reset t124; FAKE_NOW=9223372036854775808;                             u; chk N2 'relógio de 19 dígitos que estouram int64 + prazo estourado: nenhum carimbo é gravado' "rc=0 out=unknown calls=1 err=- stamp=none" "$(GOT) stamp=$(STAMP_NOW)"
reset ok; put "$((NOW0 - 10))"; FAKE_NOW=99999999999999999999;        u; chk N3 'relógio de 20 dígitos + carimbo jovem: relógio ilegível, pergunta, sem ruído' "rc=0 out=ok calls=1 err=- stamp=none" "$(GOT) stamp=$(STAMP_NOW)"
reset t124;                                                           u; chk N4 'ctrl: relógio são + prazo estourado: grava o relógio como carimbo' "rc=0 out=unknown calls=1 err=- stamp=$NOW0" "$(GOT) stamp=$(STAMP_NOW)"
reset ok; put "$((NOW0 - 10))"; FAKE_NOW=abc;                         u; chk N5 'ctrl: relógio com lixo + carimbo jovem: relógio ilegível, pergunta, sem ruído' "rc=0 out=ok calls=1 err=- stamp=none" "$(GOT) stamp=$(STAMP_NOW)"

N=0; for _ in $FAILED; do N=$((N+1)); done
echo
echo "RESULTADO falhas=$N de $TOTAL:$FAILED"
[ "$N" -eq 0 ]
