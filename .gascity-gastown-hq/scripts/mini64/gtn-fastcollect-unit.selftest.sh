#!/usr/bin/env bash
# gtn-fastcollect-unit.selftest.sh — ga-svly3kb.2.4: o plugin gtn_fastcollect.py sozinho (a troca de Session._collect_one_node) e o que o driver faz quando o plugin falta.
#
# ## Contents
#   Casos · Requisito
#
# CASOS: (U) `instalar` com módulos de mentira: troca só pasta (Directory) com handle_dupes=False, deixa arquivo como estava, é idempotente, e fica INERTE (não toca em nada, motivo no texto) quando falta
#   Session._collect_one_node, falta nodes.Directory ou a assinatura não é (self, node, handle_dupes) · (H) o gancho `pytest_configure`/`pytest_terminal_summary` contra o _pytest de verdade: a linha
#   `GTN-COLLECT: ativo`, e `inerte: pytest_configure nao rodou` quando o gancho de configuração não rodou · (D) o driver SEM o plugin (T64_FASTCOLLECT inexistente, ou um caminho que não dá para copiar): o lote roda,
#   diz `GTN-RUN: AVISO` e não há linha `GTN-COLLECT` (a coleta rápida NÃO está ativa; este arquivo não mede a velocidade, quem mede é gtn-fastcollect.selftest.sh com o plugin): plugin que falta nunca recusa o lote nem some em silêncio.
# REQUISITO: um python com pytest, pytest-xdist e pytest-timeout (GTN_PYTHON; padrão o venv do WA). Sem ele sai 3 («NÃO RODOU»), nunca 0.
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"
RUN="${T64_UNDER_RUN:-$HERE/testes-noturnos-run.py}"; FC="${T64_UNDER_FC:-$HERE/gtn_fastcollect.py}"
for f in "$RUN" "$FC"; do [ -f "$f" ] || { echo "FATAL: falta $f"; exit 1; }; done
PY=${GTN_PYTHON:-}; P3=$(command -v python3)
[ -n "$PY" ] || for c in /Users/athos/gt/whatsapp_automation/venv/bin/python "$HOME/gt-remote/venv-wa/bin/python"; do [ -x "$c" ] && { PY=$c; break; }; done
"$PY" -c 'import pytest, xdist, pytest_timeout' 2>/dev/null || { echo "SELFTEST NÃO RODOU: $PY não tem pytest + xdist + pytest-timeout (defina GTN_PYTHON)"; exit 3; }
# mktemp: vazio/não-pasta → sai 2; falhou/ilegível (mktemp, cd ou pwd -P) → sai 2 antes de armar o trap, nunca T vazio (bash 5.3) nem $PWD (bash 3.2) (ga-t37co63)
T=$(mktemp -d "${TMPDIR:-/tmp}/t64-fcunit.XXXXXX") && [ -n "$T" ] && [ -d "$T" ] && T=$(cd "$T" && pwd -P) || { echo "mktemp falhou: sem diretório de trabalho" >&2; exit 2; }
trap 'chmod -R u+rwx "$T" 2>/dev/null; find "$T" -mindepth 1 -delete 2>/dev/null; rmdir "$T" 2>/dev/null' EXIT
n=0; fails=0
ck() { local l=$1; shift; n=$((n+1)); if "$@"; then echo "ok   $l"; else echo "FAIL $l"; fails=$((fails+1)); fi; }

# ---- (U) e (H): o plugin em processo próprio, um caso por linha `CASO ok|FAIL <rótulo>`
"$PY" -I - "$FC" > "$T/unit.out" 2>&1 <<'EOF'
import importlib.util, sys, types

spec = importlib.util.spec_from_file_location("gtn_fastcollect", sys.argv[1])
fc = importlib.util.module_from_spec(spec)
spec.loader.exec_module(fc)


def caso(rot, cond):
    print("CASO %s %s" % ("ok" if cond else "FAIL", rot))


class Dir:                 # faz o papel de nodes.Directory
    pass


class Arq:                 # qualquer coletor que NÃO é pasta (um módulo)
    pass


def montar():
    chamadas = []

    class Session:
        def _collect_one_node(self, node, handle_dupes=True):
            chamadas.append((type(node).__name__, handle_dupes))
            return ("rep", False)

    return types.SimpleNamespace(Session=Session), types.SimpleNamespace(Directory=Dir), chamadas


m, nd, chamadas = montar()
orig = m.Session._collect_one_node
ok, txt = fc.instalar(m, nd)
caso("instalar: ok=True e o texto diz «ativo»", ok is True and txt == "ativo")
s = m.Session()
s._collect_one_node(Dir(), False)
s._collect_one_node(Arq(), False)
s._collect_one_node(Dir(), True)
s._collect_one_node(Arq(), True)
caso("pasta com handle_dupes=False vira True (usa o cache); arquivo com False continua False; os True ficam True",
     chamadas == [("Dir", True), ("Arq", False), ("Dir", True), ("Arq", True)])
caso("o retorno do original passa intacto", s._collect_one_node(Dir(), False) == ("rep", False))
atual = m.Session._collect_one_node
ok2, txt2 = fc.instalar(m, nd)
caso("2ª instalação: ok=True, «ja instalado» e a função NÃO é embrulhada de novo", ok2 is True and "ja instalado" in txt2 and m.Session._collect_one_node is atual)

m, nd, _ = montar()
del m.Session._collect_one_node
ok, txt = fc.instalar(m, nd)
caso("sem Session._collect_one_node: ok=False, inerte, nada criado", ok is False and txt.startswith("inerte") and not hasattr(m.Session, "_collect_one_node"))

m, nd, _ = montar()
orig = m.Session._collect_one_node
ok, txt = fc.instalar(m, types.SimpleNamespace())
caso("sem nodes.Directory: ok=False, inerte, o método segue o original", ok is False and txt.startswith("inerte") and m.Session._collect_one_node is orig)

m, nd, _ = montar()


class Outra:
    def _collect_one_node(self, node):   # assinatura de outra versão do pytest
        return None


m.Session = Outra
orig = Outra._collect_one_node
ok, txt = fc.instalar(m, nd)
caso("assinatura diferente de (self, node, handle_dupes): ok=False, inerte, o texto mostra a assinatura e o método segue o original",
     ok is False and txt.startswith("inerte") and "['self', 'node']" in txt and Outra._collect_one_node is orig)

m, nd, _ = montar()


class Opaco:
    def __call__(self, *a):
        return None

    @property
    def __signature__(self):
        raise ValueError("sem assinatura legivel")


m.Session._collect_one_node = Opaco()   # inspect.signature levanta ValueError → «não sei», nunca «é a certa»
ok, txt = fc.instalar(m, nd)
caso("assinatura ilegível (inspect falha): ok=False, inerte", ok is False and txt.startswith("inerte"))

# (H) contra o _pytest de verdade
from _pytest import main as pm
antes = pm.Session._collect_one_node
cfg = types.SimpleNamespace()
fc.pytest_configure(cfg)
caso("pytest_configure no _pytest de verdade: ativo, e o método carrega a marca", cfg._gtn_fastcollect in ("ativo", "ativo (ja instalado)") and getattr(pm.Session._collect_one_node, "_gtn_fastcollect", False))
linhas = []
tr = types.SimpleNamespace(config=cfg, write_line=linhas.append)
fc.pytest_terminal_summary(tr)
caso("resumo: GTN-COLLECT: ativo", linhas == ["GTN-COLLECT: %s" % cfg._gtn_fastcollect] and linhas[0].startswith("GTN-COLLECT: ativo"))
linhas2 = []
fc.pytest_terminal_summary(types.SimpleNamespace(config=types.SimpleNamespace(), write_line=linhas2.append))
caso("resumo sem pytest_configure: «inerte: pytest_configure nao rodou», nunca «ativo»", linhas2 == ["GTN-COLLECT: inerte: pytest_configure nao rodou"])
EOF
while IFS= read -r l; do
  case "$l" in
    "CASO ok "*) ck "${l#CASO ok }" true ;;
    "CASO FAIL "*) ck "${l#CASO FAIL }" false ;;
  esac
done < "$T/unit.out"
ck "(U/H) o processo dos casos terminou sem traceback e rodou os 11 casos" eval '! grep -q Traceback "$T/unit.out" && [ "$(grep -c "^CASO " "$T/unit.out")" = 11 ]'

# ---- (D) o driver sem o plugin
TREE="$T/tree"; mkdir -p "$TREE/tests" "$T/run" "$T/home" "$T/b"
printf 'def test_ok():\n    assert True\n' > "$TREE/tests/test_um.py"
cat > "$T/b/sandbox-exec" <<'EOS'
#!/bin/sh
# só emula a regra de escrita do perfil para o touch da sonda (escrever fora do scratch falha); o resto executa direto
prof=$2; shift 2
if [ "$1" = /usr/bin/touch ]; then
  sub=$(printf '%s\n' "$prof" | sed -n 's/^(allow file-write\* (subpath "\([^"]*\)").*/\1/p')
  case "$2" in "$sub"/*) exec "$@" ;; *) exit 1 ;; esac
fi
exec "$@"
EOS
printf '#!/bin/sh\necho "System-wide memory free percentage: 62%% "\n' > "$T/b/memory_pressure"
printf '#!/bin/sh\ncase "$2" in hw.memsize) echo 68719476736 ;; hw.ncpu) echo 16 ;; *) exit 1 ;; esac\n' > "$T/b/sysctl"
printf '#!/bin/sh\nif [ "$1" = -I ] && [ "$2" = -c ]; then case "$3" in *GTN-PROBE*) echo "GTN-PROBE: isolated 4"; exit 0 ;; esac; fi\nexec "%s" "$@"\n' "$PY" > "$T/b/fakepy"
chmod +x "$T/b"/*
drv() { env T64_SANDBOX_EXEC="$T/b/sandbox-exec" T64_MEMORY_PRESSURE="$T/b/memory_pressure" T64_SYSCTL="$T/b/sysctl" T64_PYTHON="$T/b/fakepy" T64_RUN_ROOT="$T/run" T64_MAX_WORKERS=2 \
  HETZNER_ISOLATE=1 MBP_RUN_TIMEOUT_S=120 HOME="$T/home" "$@" "$P3" -I "$RUN" --host linux --repo wa --dir "$TREE" -- tests/test_um.py -n auto -p gtn_stable_ids --timeout=300 -q > "$T/out" 2>&1; RC=$?; }
drv T64_X=1
ck "driver com o plugin: rc 0, linha «GTN-COLLECT: ativo» no resumo e nenhum AVISO" eval '[ "$RC" = 0 ] && grep -q "^GTN-COLLECT: ativo" "$T/out" && ! grep -q "GTN-RUN: AVISO" "$T/out"'
drv T64_FASTCOLLECT="$T/nao-existe.py"
ck "driver SEM o plugin (arquivo inexistente): o lote RODA (rc 0), diz «GTN-RUN: AVISO: sem o plugin» e não há linha GTN-COLLECT" \
  eval '[ "$RC" = 0 ] && grep -q "^GTN-RUN: AVISO: sem o plugin .*nao-existe.py" "$T/out" && ! grep -q "^GTN-COLLECT" "$T/out"'
mkdir "$T/pasta.py"
drv T64_FASTCOLLECT="$T/pasta.py"
ck "driver com um CAMINHO que é pasta (a cópia falha): o lote RODA e o AVISO diz que não conseguiu copiar" eval '[ "$RC" = 0 ] && grep -q "^GTN-RUN: AVISO: nao consegui copiar" "$T/out" && ! grep -q "^GTN-COLLECT" "$T/out"'
echo "── $((n - fails))/$n ok"; [ "$fails" = 0 ]
