#!/usr/bin/env bash
# gtn-fastcollect.selftest.sh — ga-svly3kb.2.4: o lote noturno do 64 (testes-noturnos-run.py) NÃO pode varrer de novo a pasta dos testes a cada arquivo que recebe na linha de comando.
#
# ## Contents
#   O bug · O que mede · Requisito
#
# O BUG: o lote chega ao pytest como uma lista de ARQUIVOS (525 por lote, todos em tests/, que tem ~6000 entradas). O pytest 9 (`Session.collect`) recoleta a pasta-pai de CADA arquivo dado na linha de comando
#   (`handle_dupes=False`, para quem passa o mesmo arquivo duas vezes) e, a cada varredura, chama `pytest_ignore_collect` em cada entrada da pasta. Custo por worker do xdist ≈ arquivos × entradas
#   (525 × 6000 ≈ 3 milhões de chamadas); no 64 isso rodou 3600 s por lote em 03/12 e 04/12 sem NENHUM teste sair (cada worker coleta o lote inteiro ANTES de o primeiro teste rodar), e o prazo matou os 12 lotes.
# O QUE MEDE: roda o DRIVER de verdade (pytest + xdist reais, sandbox-exec/memory_pressure/sysctl de mentira, como em testes-noturnos.selftest.sh) numa árvore sintética com 200 arquivos em tests/ e
#   um lote de 40 deles; um conftest conta cada chamada de `pytest_ignore_collect` (um byte por chamada, um arquivo por processo). Com a pasta varrida UMA vez por worker a conta é ~200-400 no total; com a
#   varredura por arquivo é ~13000. O teto de 1200 deixa folga larga para uma 2ª varredura, e o piso de 100 impede que «o gancho nunca rodou» (conftest não carregado) passe por «poucas varreduras».
# REQUISITO: um python com pytest, pytest-xdist e pytest-timeout (GTN_PYTHON; padrão o venv do WA). Sem ele sai 3 («NÃO RODOU»), nunca 0. T64_UNDER_RUN aponta para a cópia do runner a testar.
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"
RUN="${T64_UNDER_RUN:-$HERE/testes-noturnos-run.py}"
[ -f "$RUN" ] || { echo "FATAL: falta $RUN"; exit 1; }
PY=${GTN_PYTHON:-}; P3=$(command -v python3)
[ -n "$PY" ] || for c in /Users/athos/gt/whatsapp_automation/venv/bin/python "$HOME/gt-remote/venv-wa/bin/python"; do [ -x "$c" ] && { PY=$c; break; }; done
"$PY" -c 'import pytest, xdist, pytest_timeout' 2>/dev/null || { echo "SELFTEST NÃO RODOU: $PY não tem pytest + xdist + pytest-timeout (defina GTN_PYTHON)"; exit 3; }
# mktemp: vazio/não-pasta → sai 2; falhou/ilegível (mktemp, cd ou pwd -P) → sai 2 antes de armar o trap, nunca T vazio (bash 5.3) nem $PWD (bash 3.2) (ga-t37co63)
T=$(mktemp -d "${TMPDIR:-/tmp}/t64-fastcollect.XXXXXX") && [ -n "$T" ] && [ -d "$T" ] && T=$(cd "$T" && pwd -P) || { echo "mktemp falhou: sem diretório de trabalho" >&2; exit 2; }
trap 'chmod -R u+rwx "$T" 2>/dev/null; find "$T" -mindepth 1 -delete 2>/dev/null; rmdir "$T" 2>/dev/null' EXIT
n=0; fails=0
ck() { local l=$1; shift; n=$((n+1)); if "$@"; then echo "ok   $l"; else echo "FAIL $l"; fails=$((fails+1)); fi; }
B="$T/bin"; mkdir -p "$B" "$T/run" "$T/home" "$T/count"
cat > "$B/sandbox-exec" <<'EOF'
#!/bin/sh
# só emula a regra de escrita do perfil para o touch da sonda (escrever fora do scratch falha); o resto executa direto
prof=$2; shift 2
if [ "$1" = /usr/bin/touch ]; then
  sub=$(printf '%s\n' "$prof" | sed -n 's/^(allow file-write\* (subpath "\([^"]*\)").*/\1/p')
  case "$2" in "$sub"/*) exec "$@" ;; *) exit 1 ;; esac
fi
exec "$@"
EOF
printf '#!/bin/sh\necho "System-wide memory free percentage: 62%% "\n' > "$B/memory_pressure"
printf '#!/bin/sh\ncase "$2" in hw.memsize) echo 68719476736 ;; hw.ncpu) echo 16 ;; *) exit 1 ;; esac\n' > "$B/sysctl"
printf '#!/bin/sh\nif [ "$1" = -I ] && [ "$2" = -c ]; then case "$3" in *GTN-PROBE*) echo "GTN-PROBE: isolated 4"; exit 0 ;; esac; fi\nexec "%s" "$@"\n' "$PY" > "$B/fakepy"
chmod +x "$B"/*
export T64_SANDBOX_EXEC="$B/sandbox-exec" T64_MEMORY_PRESSURE="$B/memory_pressure" T64_SYSCTL="$B/sysctl" T64_PYTHON="$B/fakepy" T64_RUN_ROOT="$T/run" T64_MAX_WORKERS=2 \
  HETZNER_ISOLATE=1 MBP_RUN_TIMEOUT_S=240 HOME="$T/home"
D=200; NSEL=40; WORKERS=2
TREE="$T/tree"; mkdir -p "$TREE/tests"
i=0; FILES=""
while [ "$i" -lt "$D" ]; do
  f=$(printf 'tests/test_g%03d.py' "$i"); printf 'def test_ok():\n    assert True\n' > "$TREE/$f"
  [ "$i" -ge "$NSEL" ] || FILES="$FILES $f"
  i=$((i+1))
done
# o contador: um byte por chamada de pytest_ignore_collect, um arquivo por processo (os workers do xdist são processos distintos)
printf 'import os\n\n\ndef pytest_ignore_collect(collection_path, config):\n    with open("%s/%%d" %% os.getpid(), "ab") as f:\n        f.write(b".")\n    return None\n' "$T/count" > "$TREE/tests/conftest.py"
# FILES fica sem aspas de propósito: uma palavra por arquivo (como o "${BF[@]}" do nightly), nunca UM argumento com espaços
env "$P3" -I "$RUN" --host linux --repo wa --dir "$TREE" -- $FILES -n auto -p gtn_stable_ids --timeout=300 -q -rfE --tb=line > "$T/out" 2>&1; RC=$?
CALLS=$(cat "$T/count"/* 2>/dev/null | wc -c | tr -d ' ')
echo "info: rc=$RC, $CALLS chamadas de pytest_ignore_collect em $(ls "$T/count" 2>/dev/null | wc -l | tr -d ' ') processo(s) (pasta com $D arquivos, lote de $NSEL, $WORKERS workers)"
ck "o lote roda de verdade: rc 0 e os $NSEL testes passaram" eval '[ "$RC" = 0 ] && grep -q -E "^$NSEL passed" "$T/out"'
ck "o gancho de coleta foi alcançado (piso: >= 100 chamadas; 0 seria o conftest não carregado, não «pouca varredura»)" eval '[ "${CALLS:-0}" -ge 100 ]'
ck "a pasta dos testes é varrida ~1 vez por worker, não 1 vez por arquivo do lote (teto: 3 x $D x $WORKERS = $((3 * D * WORKERS)) chamadas; varredura por arquivo dá ~$((NSEL * (D - NSEL) * WORKERS)))" \
  eval '[ "${CALLS:-0}" -le $((3 * D * WORKERS)) ]'
echo "── $((n - fails))/$n ok"; [ "$fails" = 0 ]
