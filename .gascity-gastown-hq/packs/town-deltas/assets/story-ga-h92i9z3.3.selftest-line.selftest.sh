#!/usr/bin/env bash
# story-ga-h92i9z3.3.selftest-line.selftest.sh — ga-7f3ukaa (RARO do gate em ga-h92i9z3.3.2).
# O item 4 de prod-tests/gascity/story-ga-h92i9z3.3.sh rodava o boot-token-meter.selftest.py e confiava só no exit code. Um selftest que sai 0
# SEM rodar as checagens (nada impresso) ou que imprime falhas e mesmo assim sai 0 passava como verde. As stories irmãs (story-ga-57e7l0.sh,
# story-ga-0nz1wi.sh) exigem também a linha de resultado com 0 falha(s); esta bateria prova que a h92i9z3.3 passa a exigir o mesmo.
# Como: um shim de `python3` no PATH troca SÓ a chamada do boot-token-meter.selftest.py (que leva ~2 min de verdade) por uma saída controlada;
# o resto da story roda de verdade contra a árvore deste worktree. O caso A é o controle (linha boa → a story tem de seguir verde); B/C/D são
# os que a story tem de recusar. Hermético quanto ao selftest; a story lê o ledger vivo (first-action), como sempre.
# CITY / REPO podem ser sobrescritos. Saída: "== result: N ok, M failure(s) ==" e exit 1 se M > 0.

set -uo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
CITY="${CITY:-$(cd "$HERE/../../.." && pwd)}"
REPO="${REPO:-$(cd "$CITY/.." && pwd)}"
STORY="$CITY/packs/town-deltas/assets/prod-tests/gascity/story-ga-h92i9z3.3.sh"
[ -f "$STORY" ] || { echo "FATAL: story ausente: $STORY" >&2; exit 2; }
REAL_PY="$(command -v python3)" || { echo "FATAL: python3 fora do PATH" >&2; exit 2; }

S="$(mktemp -d "${TMPDIR:-/tmp}/story-h92i9z33-selftest-line.XXXXXX")" || { echo "FATAL: sem scratch" >&2; exit 2; }
case "$S" in /?*) ;; *) echo "FATAL: mktemp devolveu caminho inutilizável ('$S')" >&2; exit 2 ;; esac
trap 'rm -rf "$S"' EXIT

NOK=0; NFAIL=0
ok()  { NOK=$((NOK + 1)); echo "  ✓ $*"; }
bad() { NFAIL=$((NFAIL + 1)); echo "  ✗ FAIL: $*" >&2; }

# shim: $FAKE_SELFTEST_OUT é impresso (se houver) e o shim sai 0 — só quando o alvo é o boot-token-meter.selftest.py.
mkdir -p "$S/bin"
cat > "$S/bin/python3" <<SHIM
#!/bin/sh
for a in "\$@"; do
  case "\$a" in
    *boot-token-meter.selftest.py)
      [ -n "\${FAKE_SELFTEST_OUT:-}" ] && printf '%s\n' "\$FAKE_SELFTEST_OUT"
      exit 0 ;;
  esac
done
exec "$REAL_PY" "\$@"
SHIM
chmod +x "$S/bin/python3"

# run_story <rótulo> <saída falsa do selftest> → grava $S/<rótulo>.{out,err}, devolve o exit da story em RC
RC=0
run_story() {
  local label="$1" fake="$2"
  RC=0
  PATH="$S/bin:$PATH" FAKE_SELFTEST_OUT="$fake" CITY="$CITY" REPO="$REPO" \
    timeout -k 5 600 bash "$STORY" > "$S/$label.out" 2> "$S/$label.err" || RC=$?
}

echo "== story-ga-h92i9z3.3 item 4: o selftest do medidor precisa dar a linha de resultado, não só exit 0 =="

# A (controle): selftest sai 0 COM a linha boa → a story inteira tem de passar (prova que o resto está verde e que o conserto não recusa demais).
run_story A $'  ✓ algum caso\n\n68 ok, 0 falha(s)'
if [ "$RC" -eq 0 ] && grep -q 'PASS$' "$S/A.out"; then
  ok "A: selftest com '68 ok, 0 falha(s)' → story PASS (controle)"
else
  bad "A: controle quebrado (rc=$RC) — o resto da story não está verde, os outros casos não provam nada: $(tail -n 3 "$S/A.err" | tr '\n' '|')"
fi

# B: selftest sai 0 sem imprimir nada (não rodou as checagens) → a story tem de FALHAR, dizendo que falta a linha de resultado.
run_story B ""
if [ "$RC" -ne 0 ] && grep -q 'falha(s)' "$S/B.err"; then
  ok "B: selftest silencioso (exit 0, sem linha de resultado) → story falha citando 'falha(s)'"
else
  bad "B: selftest silencioso passou como verde (rc=$RC) — o item 4 confia só no exit code"
fi

# C: selftest imprime falhas e mesmo assim sai 0 → a story tem de FALHAR.
run_story C $'68 ok, 3 falha(s)'
if [ "$RC" -ne 0 ] && grep -q 'falha(s)' "$S/C.err"; then
  ok "C: '68 ok, 3 falha(s)' com exit 0 → story falha citando 'falha(s)'"
else
  bad "C: selftest com 3 falhas e exit 0 passou como verde (rc=$RC)"
fi

# D: armadilha de substring — '10 falha(s)' CONTÉM '0 falha(s)'. Um grep solto por '0 falha' aprovaria; a linha tem de ser casada inteira.
run_story D $'58 ok, 10 falha(s)'
if [ "$RC" -ne 0 ] && grep -q 'falha(s)' "$S/D.err"; then
  ok "D: '58 ok, 10 falha(s)' (contém '0 falha(s)' como substring) → story falha"
else
  bad "D: '10 falha(s)' foi lido como '0 falha(s)' (rc=$RC) — o casamento não é da linha inteira"
fi

echo "== result: $NOK ok, $NFAIL failure(s) =="
[ "$NFAIL" -eq 0 ]
