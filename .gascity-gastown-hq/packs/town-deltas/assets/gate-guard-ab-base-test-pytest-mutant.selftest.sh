#!/usr/bin/env bash
# gate-guard-ab-base-test-pytest-mutant.selftest.sh — reproduz o bug ga-xz8lshy. Trava do repro-lock: casos novos vão em OUTRO arquivo.
# Bug: no braço B do gate (ga-rstae) uma mudança só-de-teste que ENDURECE um teste pytest vácuo passa na base POR CONSTRUÇÃO (nenhum código de
# produção muda) e era recusada (passou-na-base) sem saída honesta: teste:endurece-mutantes só vale para *.selftest.sh. Medido 02/11 (marker
# ga-sd76o8l, wa-23u09n): um caso A/B que comparava [] == [] trocado por um que devolve conjunto.
# Contrato fixado aqui: o construtor anexa o mutante num trailer de commit  Gate-Mutant: {"test":…,"file":…,"old":…,"new":…}; o guard o aplica
# numa cópia da base; o teste novo fica VERMELHO com ele e o velho segue verde → o arquivo conta como killed, veredito matou-mutantes, sem recusa.
set -uo pipefail
SELF_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
GUARD="$SELF_DIR/quality-gate-guard.sh"
PASS=0; FAIL=0
ok()  { echo "  ok $*"; PASS=$((PASS+1)); }
bad() { echo "  FAIL $*"; FAIL=$((FAIL+1)); }
[ -f "$GUARD" ] || { echo "FATAL: missing $GUARD"; exit 1; }

# vazio → nenhum venv com pytest neste host: SKIP visível, nada foi medido (exit 0); falhou ao importar pytest → o venv não conta, tenta o próximo
VENV=""
for c in "${GATE_TEST_PYTEST_VENV:-}" /Users/athos/gt/whatsapp_automation/venv /home/runner/gt-remote/venv-wa /home/runner/gt-remote/venv-ps; do
  if [ -n "$c" ] && [ -x "$c/bin/python" ] && "$c/bin/python" -c 'import pytest' >/dev/null 2>&1; then VENV="$c"; break; fi
done
[ -n "$VENV" ] || { echo "  SKIP no pytest-capable venv on this host: nothing measured"; exit 0; }

T="$(mktemp -d "${TMPDIR:-/tmp}/gate-xz8lshy-repro.XXXXXX")"; T="$(cd "$T" && pwd -P)"
trap 'rm -rf "$T"' EXIT
# sem /usr/bin/sandbox-exec (nó Linux) entra um stand-in que só honra o que a sonda do guard confere: escrita fora do scratch é recusada
SBX=/usr/bin/sandbox-exec
if [ ! -x "$SBX" ]; then
  SBX="$T/sandbox-exec"
  cat > "$SBX" <<'SBXEOF'
#!/bin/bash
[ "${1-}" = "-p" ] || exit 64
prof=$2; shift 2
scratch=$(printf '%s\n' "$prof" | sed -n 's/.*(allow file-write\* (subpath "\([^"]*\)").*/\1/p')
if [ "${1-}" = /usr/bin/touch ]; then case "${2-}" in "$scratch"/*) ;; *) exit 1 ;; esac; fi
exec "$@"
SBXEOF
  chmod +x "$SBX"
fi

# shellcheck disable=SC1090
GATE_GUARD_LIB_ONLY=1 . "$GUARD"
set +e  # o guard liga -euo pipefail e isso vaza para este shell

RIG="$T/rig"; mkdir -p "$RIG/lib" "$RIG/tests"
git -C "$RIG" init -q . && git -C "$RIG" config user.email t@t && git -C "$RIG" config user.name t
printf '[pytest]\npythonpath = . lib\ntestpaths = tests\n' > "$RIG/pytest.ini"
: > "$RIG/lib/__init__.py"
printf 'def dedupe(xs):\n    return sorted(set(xs))\n' > "$RIG/lib/mod.py"
ln -s "$VENV" "$RIG/venv"; printf '/venv\n' > "$RIG/.gitignore"
printf 'from mod import dedupe\n\n\ndef test_dedupe():\n    assert dedupe([]) == []\n' > "$RIG/tests/test_mod.py"   # o teste vácuo: [] == []
git -C "$RIG" add -A && git -C "$RIG" commit -qm base
BASE=$(git -C "$RIG" rev-parse HEAD)
printf 'from mod import dedupe\n\n\ndef test_dedupe():\n    assert dedupe([3, 1, 3]) == [1, 3]\n' > "$RIG/tests/test_mod.py"  # endurecido; produção intacta
git -C "$RIG" commit -qam "harden test_mod" \
  -m 'Gate-Mutant: {"test":"tests/test_mod.py","file":"lib/mod.py","old":"sorted(set(xs))","new":"list(xs)"}'
TIP=$(git -C "$RIG" rev-parse HEAD)

OUT=$(GATE_ABT_SANDBOX_EXEC="$SBX" gate_base_test_pyjs_scan "$RIG" "$BASE" "$TIP")
# o veredito sai dos contadores do TOTALS, como no ponto de chamada do guard; uma chave que o scan não imprime lê 0 (é o bug: nada conta a morte)
f() { gate_base_test_totals_field "$OUT" "$1" || echo 0; }
V=$(gate_base_test_verdict "$(f counted)" "$(f copy_ok)" "$(f ran)" "$(f failed)" "$(f repaired)" "$(f unclassified)" 0 "$(f killed)")
if [ "$V" = "matou-mutantes" ]; then
  ok "hardening-only pytest change with a declared mutant the new test kills -> matou-mutantes (not refused)"
else
  bad "hardening-only pytest change with a declared, killed mutant is REFUSED: verdict '$V' (want matou-mutantes); $(printf '%s\n' "$OUT" | tail -1)"
fi
echo "  PASS=$PASS  FAIL=$FAIL"
[ "$FAIL" -eq 0 ]
