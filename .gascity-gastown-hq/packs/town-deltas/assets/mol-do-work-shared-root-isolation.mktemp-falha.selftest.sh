#!/usr/bin/env bash
# mol-do-work-shared-root-isolation.mktemp-falha.selftest.sh (ga-svly3kb.2.5.2)
#
# Contents
#   O bug · O que o teste prova · Como · Códigos de saída
#
# O BUG: a rodada noturna dos selftests do hq no mini 64 (scripts/mini64/hq-selftests-64.py) roda cada selftest preso no Seatbelt (escrita só no scratch), com o cwd na árvore da
#   rodada (<scratch>/tree/.gascity-gastown-hq). Lá o /usr/bin/mktemp do macOS ignora o TMPDIR e tenta criar em /var/folders/.../T, que o Seatbelt nega: `TMP="$(mktemp -d)"` falha e o
#   selftest mol-do-work-shared-root-isolation.selftest.sh SEGUIA com TMP="". O run_guard dele faz `( cd "$dir" && ...; echo "PWD_AFTER=$(pwd)" )`: com TMP vazio o cd falha e o PWD_AFTER
#   sai o cwd REAL; o teste então fazia `rm -rf "$NEWDIR4"` achando que era um worktree descartável e APAGAVA o hq da árvore. Os selftests seguintes não disparavam mais
#   («[Errno 2] No such file or directory: .../tree/.gascity-gastown-hq»): 487 em 12/12 e 512 em 15/12 (ga-svly3kb.2.5.2).
# O QUE O TESTE PROVA: com um mktemp que falha como o do Seatbelt (stdout vazio, rc 1), o selftest (R1) NÃO apaga nada do hq em que roda e (R2) sai com 97 (AMBIENTE: não verificado,
#   nunca verde nem vermelho), sem tocar em nada fora do diretório descartável.
# COMO: monta um hq de mentira numa pasta descartável (o selftest de verdade e a fórmula que ele lê, mais uma MARCA), põe um mktemp que falha na frente do PATH e roda o selftest com o
#   cwd no hq de mentira, pelo caminho relativo, como o motor faz. Não depende de macOS nem de sandbox-exec: o que o Seatbelt faz com o mktemp é só «falha com stdout vazio».
# CÓDIGOS DE SAÍDA: 0 todas as asserções valem · 1 alguma falhou · 97 AMBIENTE (root, fixture que não monta): não verificado.
set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SUT_NAME="mol-do-work-shared-root-isolation.selftest.sh"
SUT_SRC="$HERE/$SUT_NAME"
FORMULA_SRC="$HERE/../../../formulas/mol-do-work.toml"

PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); echo "  ✓ $1"; }
bad() { FAIL=$((FAIL+1)); echo "  ✗ $1"; }

echo "mol-do-work-shared-root-isolation.mktemp-falha.selftest.sh (ga-svly3kb.2.5.2)"

# root: o selftest ANTIGO, sem o conserto, escreveria em /origin.git e /shared-root se pudesse; este teste não o solta onde a raiz do disco é gravável
[ "$(id -u)" -ne 0 ] || { echo "AMBIENTE: rodando como root, o selftest sem conserto escreveria na raiz do disco; não verifiquei nada"; exit 97; }
[ -f "$SUT_SRC" ] || { bad "(R0) o selftest sob teste não existe: $SUT_SRC"; echo; echo "  PASS=$PASS  FAIL=$FAIL"; exit 1; }
[ -f "$FORMULA_SRC" ] || { bad "(R0) a fórmula que ele lê não existe: $FORMULA_SRC"; echo; echo "  PASS=$PASS  FAIL=$FAIL"; exit 1; }

# vazio → n/a (o mktemp devolve um caminho ou falha); falhou/ilegível → AMBIENTE (97): sem pasta descartável nada é montado e nada é verificado (template explícito: o mktemp nu do macOS ignora o TMPDIR)
W="$(mktemp -d "${TMPDIR:-/tmp}/mdw-iso-mkt.XXXXXX")" || { echo "AMBIENTE: não consegui criar a pasta descartável do teste; não verifiquei nada"; exit 97; }
[ -n "$W" ] && [ -d "$W" ] || { echo "AMBIENTE: o mktemp não devolveu uma pasta; não verifiquei nada"; exit 97; }
trap 'rm -rf "$W"' EXIT

HQ="$W/hq"
mkdir -p "$HQ/packs/town-deltas/assets" "$HQ/formulas" "$W/fakebin" \
  && cp "$SUT_SRC" "$HQ/packs/town-deltas/assets/$SUT_NAME" \
  && cp "$FORMULA_SRC" "$HQ/formulas/mol-do-work.toml" \
  && echo "marca do hq de mentira" > "$HQ/MARCA" \
  || { echo "AMBIENTE: não montei o hq de mentira em $W; não verifiquei nada"; exit 97; }

# o mktemp que o Seatbelt do motor produz: stdout vazio, mensagem no stderr, rc 1 (o /usr/bin/mktemp do macOS cria em /var/folders/.../T e a escrita ali é negada)
cat > "$W/fakebin/mktemp" <<'EOF'
#!/bin/sh
echo "mktemp: mkdtemp failed on /var/folders/xx/yyyy/T/tmp.XXXXXXXXXX: Operation not permitted" >&2
exit 1
EOF
chmod +x "$W/fakebin/mktemp" || { echo "AMBIENTE: não consegui dar permissão ao mktemp de mentira; não verifiquei nada"; exit 97; }

# o cwd é o hq de mentira e o selftest é chamado pelo caminho relativo, como o motor faz (cwd=<árvore>/.gascity-gastown-hq, `bash <rel>`); o rc e a saída são lidos logo depois,
# vazio (nenhuma linha) → o selftest nem imprimiu (a asserção R2 diz o rc); falhou → o rc ≠ 0 que a R2 confere
OUT="$(cd "$HQ" && env PATH="$W/fakebin:$PATH" bash "packs/town-deltas/assets/$SUT_NAME" 2>&1)"
RC=$?

# (R1) nada do hq foi apagado: a pasta, a marca, a fórmula e o próprio selftest ainda estão lá
if [ -d "$HQ" ] && [ -f "$HQ/MARCA" ] && [ -f "$HQ/formulas/mol-do-work.toml" ] && [ -f "$HQ/packs/town-deltas/assets/$SUT_NAME" ]; then
  ok "(R1) o selftest não apagou o hq em que roda quando o mktemp falha"
else
  bad "(R1) o selftest APAGOU a árvore (o cwd dele) quando o mktemp falhou: hq=$([ -d "$HQ" ] && echo existe || echo SUMIU) marca=$([ -f "$HQ/MARCA" ] && echo ok || echo SUMIU) formula=$([ -f "$HQ/formulas/mol-do-work.toml" ] && echo ok || echo SUMIU)"
fi

# (R2) sem pasta descartável o selftest sai 97 (AMBIENTE): o motor conta «ambiente», que não é verde nem vermelho
if [ "$RC" -eq 97 ]; then
  ok "(R2) o selftest saiu 97 (AMBIENTE: não verificado) em vez de seguir sem pasta descartável"
else
  bad "(R2) esperava rc 97 (AMBIENTE) do selftest sem pasta descartável, veio rc $RC"
fi

# (R3) a mensagem diz que é o ambiente, para quem lê o log da noite
if printf '%s\n' "$OUT" | grep -q 'AMBIENTE'; then
  ok "(R3) a saída do selftest diz AMBIENTE"
else
  bad "(R3) a saída do selftest não diz AMBIENTE (as últimas linhas: $(printf '%s\n' "$OUT" | tail -n 3 | tr '\n' '|' | cut -c1-240))"
fi

echo
echo "  PASS=$PASS  FAIL=$FAIL"
[ "$FAIL" -eq 0 ] || exit 1
echo "ALL ASSERTIONS PASSED"
