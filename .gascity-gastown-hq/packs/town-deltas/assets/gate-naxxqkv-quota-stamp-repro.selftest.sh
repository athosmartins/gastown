#!/usr/bin/env bash
# gate-naxxqkv-quota-stamp-repro.selftest.sh (ga-naxxqkv) — REPRODUZ 3 defeitos de gate_quota_state / gate_quota_limited que o gate achou ao aprovar ga-kzulj9w.6 (run ga-r8l9cxg).
# O texto REAL do bloco `gate-quota-state` do dispatcher, extraído, numa casca nova sob `set -euo pipefail` (o call site do headroom é `HR_QSTATE=$(gate_quota_state)`, uma atribuição
# simples); o verificador de cota, o timeout(1) e o relógio são falsos.
#
#   A  carimbo de espera (.gc/runtime/gate-quota-timeout-at) só com dígitos e zero à esquerda: o `$(( _now - _then ))` o lê como OCTAL. Com 8 ou 9 em qualquer posição ("0900", "08", uma
#      época preenchida com zeros) é erro fatal de expansão: a função morre com rc 1 e saída vazia, o carimbo nunca é regravado e, sob `set -e`, a atribuição do call site derruba a varredura
#      inteira. Sem 8/9 o erro é MUDO: o valor em octal vira outra idade (A4: um carimbo de 10 s lido como velho, o que desliga a espera sem aviso).
#   K  GATE_QUOTA_TIMEOUT_SECS=00 ou 000: o filtro do knob só barra o "0" literal; "00" chega ao timeout(1), que lê zero de qualquer grafia como SEM prazo (o comentário da função promete o contrário).
#   B  o carimbo é de quem perguntou primeiro e vale para todos: gate_quota_limited (Phase C: requeue ou FAIL do estouro; freio do E5) lê "unknown" por até GATE_QUOTA_BACKOFF_SECS depois de
#      QUALQUER 124. Um `limited` real fica invisível à Phase C por esse tempo, e ela trata o estouro como genuíno. O conserto pedido aqui: `fresh` em gate_quota_limited / gate_quota_state
#      pergunta ao verificador qualquer que seja o carimbo (e ainda o grava ou limpa, para a admissão ouvir a notícia); só quem decide um veredito o usa.
# Controles (C, K3-K7, D3-D5) já passam hoje e têm de continuar passando. Linha final: `RESULTADO falhas=N de M: <ids>`; exit 0 iff N = 0.
# Seams: QG_NAXXQKV_DISPATCHER (outro dispatcher), QG_NAXXQKV_SHELL (a casca que roda o bloco; padrão /bin/bash, 3.2 no mini).
set -uo pipefail

SELF_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
DISPATCHER="${QG_NAXXQKV_DISPATCHER:-$SELF_DIR/quality-gate-dispatcher.sh}"
SUT_SH="${QG_NAXXQKV_SHELL:-/bin/bash}"
unset GATE_QUOTA_OVERRIDE GATE_QUOTA_TIMEOUT_SECS GATE_QUOTA_BACKOFF_SECS

[ -r "$DISPATCHER" ] || { echo "FATAL: missing $DISPATCHER"; exit 2; }
REALT="$(command -v timeout)" || { echo "FATAL: timeout(1) missing"; exit 2; }

ROOT="$(mktemp -d "${TMPDIR:-/tmp}/gate-naxxqkv-repro.XXXXXX")"
trap '[ -n "${ROOT:-}" ] && rm -rf "$ROOT"' EXIT
CITY="$ROOT/city"; QC="$CITY/scripts/claude-quota-check.sh"; STAMP="$CITY/.gc/runtime/gate-quota-timeout-at"
export CALLS="$ROOT/calls" MODE="$ROOT/mode" TLOG="$ROOT/tlog"
mkdir -p "$ROOT/bin" "$CITY/scripts" "$CITY/.gc/runtime"
BLK="$ROOT/blk.txt"
sed -n '/# SELFTEST-EXTRACT gate-quota-state: BEGIN/,/# SELFTEST-EXTRACT gate-quota-state: END/p' "$DISPATCHER" > "$BLK"
[ -s "$BLK" ] || { echo "FATAL: o bloco gate-quota-state não está em $DISPATCHER"; exit 2; }

# verificador falso: conta a chamada e responde pelo modo (ok → 0, limited → 2, err → 1, t124 → 124)
cat > "$QC" <<'EOF'
#!/bin/bash
echo x >> "$CALLS"
case "$(cat "$MODE")" in ok) exit 0 ;; limited) exit 2 ;; err) exit 1 ;; t124) exit 124 ;; esac
exit 1
EOF
# timeout(1) falso: anota o prazo que recebeu e entrega ao de verdade
printf '#!/bin/bash\necho "$1" >> "$TLOG"\nexec "%s" "$@"\n' "$REALT" > "$ROOT/bin/timeout"
chmod +x "$QC" "$ROOT/bin/timeout"

FAILED=""; TOTAL=0
chk() { # <id> <o que vale> <esperado> <obtido>
  TOTAL=$((TOTAL+1))
  if [ "$3" = "$4" ]; then echo "  ok $1 $2 (=$4)"; else echo "  FAIL $1 $2: esperado [$3], obtido [$4]"; FAILED="$FAILED $1"; fi
}
reset() { rm -f "$STAMP" "$STAMP".* "$TLOG"; : > "$CALLS"; printf '%s' "${1:-ok}" > "$MODE"; FAKE_NOW=""; }
ncalls() { wc -l < "$CALLS" | tr -d ' '; }
targ_dec() { # o prazo que o timeout(1) recebeu, em decimal ("none" se ele não foi chamado ou o que recebeu não é só dígitos)
  local v; v="$(head -n 1 "$TLOG" 2>/dev/null)"
  case "$v" in ''|*[!0-9]*) echo none ;; *) echo "$((10#$v))" ;; esac
}
now() { date +%s; }
stamp_rel() { # <época anterior do carimbo> → gone | newer | same | junk
  local n
  [ -e "$STAMP" ] || { echo gone; return 0; }
  n="$(head -n 1 "$STAMP" 2>/dev/null)"
  case "$n" in ''|*[!0-9]*) echo junk ;; *) if [ "$n" -gt "$1" ]; then echo newer; else echo same; fi ;; esac
}
# u [ENV=val ...] -- <trecho>: o bloco REAL + o trecho numa casca nova sob set -euo pipefail. A saída fica em UOUT, o rc em URC. FAKE_NOW fixa o relógio do bloco.
u() {
  local envs=""
  while [ "$1" != -- ]; do envs="$envs $1"; shift; done
  shift
  {
    echo 'set -euo pipefail'
    echo "export GC_CITY=\"$CITY\""
    [ -z "$FAKE_NOW" ] || echo "date() { printf '%s\\n' $FAKE_NOW; }"
    cat "$BLK"
    echo "$1"
  } > "$ROOT/unit.sh"
  UOUT="$(env $envs PATH="$ROOT/bin:$PATH" "$SUT_SH" "$ROOT/unit.sh" 2>/dev/null)"; URC=$?
}
GOT_A() { echo "rc=$URC out=$UOUT calls=$(ncalls)"; }
STATE='R=$(gate_quota_state); echo "$R"'
LIMITED='R=$(gate_quota_limited); echo "$R"'
LIMITED_F='R=$(gate_quota_limited fresh); echo "$R"'
STATE_F='R=$(gate_quota_state fresh); echo "$R"'

echo "== gate-naxxqkv-quota-stamp-repro (ga-naxxqkv) — casca: $SUT_SH =="

echo "── A. carimbo com zero à esquerda ──"
reset ok; echo 0900 > "$STAMP";                     u -- "$STATE"; chk A1 'carimbo "0900" (decimal 900 = velho): pergunta e ouve ok, a função não morre' "rc=0 out=ok calls=1" "$(GOT_A)"
reset ok; echo 08 > "$STAMP";                       u -- "$STATE"; chk A2 'carimbo "08" (velho): pergunta e ouve ok' "rc=0 out=ok calls=1" "$(GOT_A)"
reset ok; printf '000%s\n' "$(( $(now) - 10 ))" > "$STAMP"; u -- "$STATE"; chk A3 'época de 10 s preenchida com zeros (traz 8/9): lida como decimal = jovem, sem perguntar' "rc=0 out=unknown calls=0" "$(GOT_A)"
reset ok; echo 01111111101 > "$STAMP"; FAKE_NOW=1111111111; u -- "$STATE"; chk A4 'relógio 1111111111, carimbo "01111111101" (decimal: 10 s, sem 8/9 = octal válido): jovem, sem perguntar' "rc=0 out=unknown calls=0" "$(GOT_A)"
echo "── C. carimbos que já eram tratados (controles) ──"
reset ok; echo abc > "$STAMP";                      u -- "$STATE"; chk C1 'lixo: pergunta' "rc=0 out=ok calls=1" "$(GOT_A)"
reset ok; : > "$STAMP";                             u -- "$STATE"; chk C2 'vazio: pergunta' "rc=0 out=ok calls=1" "$(GOT_A)"
reset ok; echo "$(( $(now) - 10 ))" > "$STAMP";     u -- "$STATE"; chk C3 'decimal jovem: unknown sem perguntar' "rc=0 out=unknown calls=0" "$(GOT_A)"
reset ok; echo "$(( $(now) - 1000 ))" > "$STAMP";   u -- "$STATE"; chk C4 'decimal velho: pergunta' "rc=0 out=ok calls=1" "$(GOT_A)"
reset ok; echo "$(( $(now) + 5000 ))" > "$STAMP";   u -- "$STATE"; chk C5 'no futuro: pergunta' "rc=0 out=ok calls=1" "$(GOT_A)"

echo "── K. GATE_QUOTA_TIMEOUT_SECS com zeros ──"
reset ok; u GATE_QUOTA_TIMEOUT_SECS=00 -- "$STATE";  chk K1 '"00" não chega ao timeout(1) (0 = sem prazo): vale o padrão' "15" "$(head -n 1 "$TLOG" 2>/dev/null)"
reset ok; u GATE_QUOTA_TIMEOUT_SECS=000 -- "$STATE"; chk K2 '"000" idem' "15" "$(head -n 1 "$TLOG" 2>/dev/null)"
reset ok; u GATE_QUOTA_TIMEOUT_SECS=0 -- "$STATE";   chk K3 '"0" (já barrado): padrão' "15" "$(head -n 1 "$TLOG" 2>/dev/null)"
reset ok; u GATE_QUOTA_TIMEOUT_SECS=abc -- "$STATE"; chk K4 'texto: padrão' "15" "$(head -n 1 "$TLOG" 2>/dev/null)"
reset ok; u GATE_QUOTA_TIMEOUT_SECS=08 -- "$STATE";  chk K5 '"08" é 8 s decimais (zero à esquerda não zera o prazo)' "8" "$(targ_dec)"
reset ok; u GATE_QUOTA_TIMEOUT_SECS=30 -- "$STATE";  chk K6 '"30" passa como está' "30" "$(head -n 1 "$TLOG" 2>/dev/null)"
reset ok; u GATE_QUOTA_TIMEOUT_SECS=1m -- "$STATE";  chk K7 '"1m" é sintaxe do timeout(1) (60 s), não número: vale o padrão' "15" "$(head -n 1 "$TLOG" 2>/dev/null)"

echo "── B. a Phase C não pode ficar cega pelo carimbo da admissão ──"
reset limited; O=$(( $(now) - 10 )); echo "$O" > "$STAMP"; u -- "$LIMITED_F"
chk B1 'carimbo jovem + verificador limited: gate_quota_limited fresh pergunta e diz 1 (e limpa o carimbo)' "rc=0 out=1 calls=1 stamp=gone" "$(GOT_A) stamp=$(stamp_rel "$O")"
reset ok; O=$(( $(now) - 10 )); echo "$O" > "$STAMP"; u -- "$LIMITED_F"
chk B2 'carimbo jovem + verificador ok: fresh pergunta, diz 0 e limpa o carimbo (a admissão ouve o verificador que voltou)' "rc=0 out=0 calls=1 stamp=gone" "$(GOT_A) stamp=$(stamp_rel "$O")"
reset t124; O=$(( $(now) - 10 )); echo "$O" > "$STAMP"; u -- "$LIMITED_F"
chk B3 'carimbo jovem + verificador que estoura o prazo: fresh pergunta, diz 0 e RENOVA o carimbo' "rc=0 out=0 calls=1 stamp=newer" "$(GOT_A) stamp=$(stamp_rel "$O")"
reset limited; O=$(( $(now) - 10 )); echo "$O" > "$STAMP"; u -- "$STATE_F"
chk B4 'gate_quota_state fresh: carimbo jovem + limited → limited' "rc=0 out=limited calls=1 stamp=gone" "$(GOT_A) stamp=$(stamp_rel "$O")"
echo "── D. fresh não estraga o resto (controles) ──"
reset limited; O=0; u -- "$LIMITED_F";               chk D3 'sem carimbo + limited: fresh diz 1' "rc=0 out=1 calls=1 stamp=gone" "$(GOT_A) stamp=$(stamp_rel "$O")"
reset limited; O=$(( $(now) - 10 )); echo "$O" > "$STAMP"; u GATE_QUOTA_OVERRIDE=2 -- "$LIMITED_F"
chk D4 'GATE_QUOTA_OVERRIDE=2 vence o fresh: limited sem consultar o verificador, carimbo intocado' "rc=0 out=1 calls=0 stamp=same" "$(GOT_A) stamp=$(stamp_rel "$O")"
reset ok; O=$(( $(now) - 1000 )); echo "$O" > "$STAMP"; u -- "$LIMITED_F"
chk D5 'carimbo velho + ok: fresh diz 0, uma pergunta, carimbo limpo' "rc=0 out=0 calls=1 stamp=gone" "$(GOT_A) stamp=$(stamp_rel "$O")"

N=0; for _ in $FAILED; do N=$((N+1)); done
echo
echo "RESULTADO falhas=$N de $TOTAL:$FAILED"
[ "$N" -eq 0 ]
