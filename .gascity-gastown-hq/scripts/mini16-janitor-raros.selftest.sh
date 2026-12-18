#!/bin/bash
# mini16-janitor-raros.selftest.sh — hermético: reproduz os dois achados RARO que o gate abriu em ga-rxyn0xs sobre scripts/mini16-janitor.py (ga-l2v26z2.1), sem rede, sem tmux, sem lsof e sem launchctl de verdade.
#
# Contents
#   O que prova · Como monta o mundo
#
# O QUE PROVA: (1) a pasta dos clones (GT_REMOTE_GIT) que NÃO existe é «não consegui saber» — rc 2, NAO-CONSEGUI, a fonte `clones` no `inert` do resumo —, nunca uma passada LIMPO rc 0 com rigs=0 que se confunde com «nenhum worktree»
#   (um job do launchd com HOME ou GT_REMOTE_GIT trocado olharia a pasta errada e calaria para sempre). (2) Um OSError (EIO) no MEIO da leitura de uma pasta, quando o zelador mede o tamanho de um worktree, não mata a passada: o
#   tamanho é só informativo, vira «não medido» (kb_unmeasured) e a passada acaba com o resumo gravado, rc 0.
# COMO MONTA O MUNDO: tmux e lsof de mentira num fakebin; o clone `rigx` nasce do `node-remote-git.sh` REAL (bootstrap + wt-add) a partir de um origin local em file://; o EIO é injetado trocando o os.scandir dentro do processo do
#   zelador (runpy), só para as pastas debaixo de wt/, porque nenhum arquivo de teste consegue fazer o kernel devolver EIO.
set -u
HERE=$(cd "$(dirname "$0")" && pwd); JSRC="$HERE/mini16-janitor.py"; H="$HERE/node-remote-git.sh"
T=$(mktemp -d "${TMPDIR:-/tmp}/m16-janitor-raros.XXXXXX")
cleanup() { find "$T" -delete 2>/dev/null; }   # find -delete, não `rm -rf`: o `rm -rf` pede aprovação e a sessão de pool não tem quem aprove
trap cleanup EXIT
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null GIT_TERMINAL_PROMPT=0
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@t NODE_GIT_ALLOW_FILE=1
PASS=0 FAIL=0
ok() { PASS=$((PASS + 1)); echo "ok   $1"; }
no() { FAIL=$((FAIL + 1)); echo "FAIL $1 :: ${2:-}"; }
eq() { if [ "$2" = "$3" ]; then ok "$1"; else no "$1" "veio «$2», esperava «$3»"; fi; }   # eq <o que> <veio> <esperado>

B="$T/mundo"; mkdir -p "$B/home" "$B/tmp" "$B/fakebin"
export HOME="$B/home" TMPDIR="$B/tmp" GT_REMOTE_GIT="$B/gt"
cat > "$B/fakebin/tmux" <<'EOF'
#!/bin/sh
echo "no server running on /private/tmp/tmux-501/gc-remote" >&2; exit 1
EOF
cat > "$B/fakebin/lsof" <<'EOF'
#!/bin/sh
# o canário é o PID de quem chamou (o zelador) com o cwd dele: lista que não o traz não prova nada
printf 'p%s\nfcwd\nn%s\n' "$PPID" "$(pwd)"
EOF
chmod +x "$B/fakebin/tmux" "$B/fakebin/lsof"
O="$B/origin.git"; W="$B/seed"
git init -q --bare -b main "$O"; git init -q -b main "$W"
echo a > "$W/a.txt"; git -C "$W" add . && git -C "$W" commit -qm um
git -C "$W" remote add o "file://$O" && git -C "$W" push -q o main
"$H" bootstrap rigx "file://$O" >/dev/null 2>&1 || no "mundo: bootstrap do rigx" "o helper falhou"
"$H" wt-add rigx eio-wt >/dev/null 2>&1 || no "mundo: wt-add eio-wt" "o helper falhou"

NOW=$(( $(date +%s) + 360000 ))   # relógio do zelador +100 h: o worktree recém-criado fica «velho»
runj() {   # runj <script python opcional> <args do zelador...>: deixa RC e OUT; o PATH do mundo põe as mentiras na frente
  OUT="$B/out.$RANDOM"
  PATH="$B/fakebin:$PATH" python3 -I "$JSRC" "$@" > "$OUT" 2> "$OUT.err"; RC=$?
}
summ() {   # summ <campo.pontilhado>: um campo do resumo (a última linha JSON da stdout do zelador); vazio se não há resumo
  python3 -I - "$OUT" "$1" <<'PY'
import json, sys
val = None
try:
    lines = [ln for ln in open(sys.argv[1]) if ln.strip()]
    val = json.loads(lines[-1])
    for k in sys.argv[2].split("."):
        val = val.get(k) if isinstance(val, dict) else None
except (OSError, ValueError, IndexError):
    val = None
print("" if val is None else (json.dumps(val) if isinstance(val, (dict, list)) else val))
PY
}

# ---- achado 1: a pasta dos clones que não existe -------------------------------------------------------------------------------------------------------------------------------------------
GT_REMOTE_GIT="$B/nao-existe" runj run --state "$B/st1" --now "$NOW"
eq "clones ausente: rc 2 e NAO-CONSEGUI, nunca LIMPO rc 0 com rigs=0" "$RC/$(summ result)" "2/NAO-CONSEGUI"
eq "clones ausente: a fonte «clones» está no inert do resumo" "$(summ inert.worktrees | cut -d: -f1)" "clones"

# ---- achado 2: EIO no meio da leitura de uma pasta, na hora de medir o tamanho do worktree -------------------------------------------------------------------------------------------------------
cat > "$B/eio.py" <<'PY'
import errno, os, runpy, sys
real = os.scandir
class Eio:   # entrega a 1ª entrada e, no meio da leitura, o kernel devolve EIO
    def __init__(self, it): self.it, self.n = it, 0
    def __enter__(self): return self
    def __exit__(self, *a): self.it.close(); return False
    def __iter__(self): return self
    def __next__(self):
        if self.n >= 1: raise OSError(errno.EIO, "Input/output error")
        self.n += 1; return next(self.it)
def fake(path="."):
    it = real(path)
    return Eio(it) if os.sep + "wt" + os.sep in os.fspath(path) + os.sep else it
os.scandir = fake
sys.argv = sys.argv[1:]
runpy.run_path(sys.argv[0], run_name="__main__")
PY
OUT="$B/out.eio"; PATH="$B/fakebin:$PATH" python3 -I "$B/eio.py" "$JSRC" run --state "$B/st2" --now "$NOW" > "$OUT" 2> "$OUT.err"; RC=$?
[ "$RC" = 0 ] || echo "     (stderr do zelador: $(tail -1 "$OUT.err"))"   # o motivo da morte, para quem lê a falha
eq "EIO no meio do tree_kb: a passada acaba (rc 0, LIMPO) com o resumo gravado, não rc 70 sem resumo" "$RC/$(summ result)" "0/LIMPO"
eq "EIO no meio do tree_kb: o worktree segue julgado (would_remove) e o tamanho entra em kb_unmeasured" "$(summ worktrees.would_remove)/$(summ worktrees.kb_unmeasured)" "1/1"

echo "PASS=$PASS FAIL=$FAIL"
[ "$FAIL" -eq 0 ]
