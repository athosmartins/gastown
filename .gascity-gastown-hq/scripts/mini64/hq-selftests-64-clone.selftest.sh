#!/bin/bash
# hq-selftests-64-clone.selftest.sh — o teste que REPRODUZ o defeito da ga-svly3kb.2.5.1 (trava de reprodução: este arquivo não muda depois do conserto; casos novos vão em
# hq-selftests-64-cache.selftest.sh).
#
# Contents
#   O defeito · O que prova · Como roda
#
# O DEFEITO: 05/12 04:07 a primeira rodada noturna do hq no mini 64 saiu `clone-falhou` ("git estourou o prazo de 900 s"). clonar() copiava o repositório INTEIRO (~/gt: .git de 880 MB,
#   23,5 mil objetos soltos + packs) a cada rodada, sob taskpolicy -b, enquanto os testes noturnos do WA rodam no mesmo mini: 143 s de dia, mais de 900 s de madrugada. O custo da cópia
#   cresce com o repositório; o que a rodada precisa é só o que mudou desde a noite anterior.
# O QUE PROVA (com um repositório de mentira e um git que registra cada chamada): (R1, controle) a árvore da rodada sai no sha pedido; (R2) a árvore da rodada NÃO carrega cópia dos
#   objetos do repositório: ela lê de uma cópia persistente (alternates) e não tem objeto próprio; (R3) na segunda rodada, com a cópia persistente já feita, o repositório de produção NÃO
#   é clonado de novo (só o que mudou entra, por fetch) e a árvore sai no sha novo.
# COMO RODA: bash scripts/mini64/hq-selftests-64-clone.selftest.sh   (HQ64_ENGINE=<arquivo> aponta para outro motor). Sem rede, sem sandbox, sem a cidade: tudo sob um diretório temporário.
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ENGINE="${HQ64_ENGINE:-$HERE/hq-selftests-64.py}"
PY="${HQ64_TEST_PYTHON:-python3}"
REALGIT="$(command -v git)"
PASS=0; FAIL=0
ok() { PASS=$((PASS + 1)); printf '  ok: %s\n' "$1"; }
bad() { FAIL=$((FAIL + 1)); printf '  BAD: %s\n     %s\n' "$1" "$(printf '%s' "${2:-}" | tr '\n' ' ' | cut -c1-400)"; }
eq() { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1" "esperado [$2] obtido [$3]"; fi; }
# mktemp: vazio/não-pasta → sai 2; falhou/ilegível (mktemp, cd ou pwd -P) → sai 2 antes de armar o trap, nunca T vazio (bash 5.3) nem $PWD (bash 3.2) (ga-t37co63)
T=$(mktemp -d "${TMPDIR:-/tmp}/hq64-clone.XXXXXX") && [ -n "$T" ] && [ -d "$T" ] && T=$(cd "$T" && pwd -P) || { echo "mktemp falhou: sem diretório de trabalho" >&2; exit 2; }
trap 'rm -rf "$T"' EXIT
mkdir -p "$T/bin" "$T/state"

# um git que registra cada chamada e entrega ao de verdade
cat > "$T/bin/git" <<EOF
#!/bin/bash
echo "\$*" >> "$T/git.log"
exec "$REALGIT" "\$@"
EOF
chmod +x "$T/bin/git"

# o repositório de "produção" de mentira: vários objetos soltos, com a ponta em refs/remotes/origin/main como o ~/gt de verdade
export GIT_CONFIG_NOSYSTEM=1 GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@t
PROD="$T/prod"
"$REALGIT" init -q -b main "$PROD"
mkdir -p "$PROD/.gascity-gastown-hq/scripts"
for i in $(seq 1 60); do printf 'arquivo %s\n' "$i" > "$PROD/.gascity-gastown-hq/scripts/f$i.txt"; done
printf '#!/bin/bash\nexit 0\n' > "$PROD/.gascity-gastown-hq/scripts/a.selftest.sh"
"$REALGIT" -C "$PROD" add -A && "$REALGIT" -C "$PROD" commit -q -m um
"$REALGIT" -C "$PROD" update-ref refs/remotes/origin/main HEAD
SHA1="$("$REALGIT" -C "$PROD" rev-parse HEAD)"

# o motor, chamado como biblioteca: uma rodada de verdade do scratch, e só o clonar() de dentro dela
cat > "$T/drive.py" <<'PYEOF'
import argparse, importlib.util, json, os, subprocess, sys
spec = importlib.util.spec_from_file_location("eng", os.environ["ENGINE"])
eng = importlib.util.module_from_spec(spec)
spec.loader.exec_module(eng)
cfg = eng.Config(argparse.Namespace())
cfg.numeros()
base = os.path.join(cfg.state, "scratch")
os.makedirs(base, exist_ok=True)
rod = eng.Rodada(cfg, base)
assert eng.criar_scratch(rod), "scratch não criou"
sha = sys.argv[1]
motivo = eng.clonar(cfg, os.environ["HQ64_REPO"], rod, sha)
out = {"motivo": motivo}
if not motivo:
    r = subprocess.run([cfg.git, "-C", rod.tree_root, "rev-parse", "HEAD"], capture_output=True, text=True)
    out["head"] = r.stdout.strip()
    objdir = os.path.join(rod.tree_root, ".git", "objects")
    out["objetos_proprios"] = sum(len(fs) for d, _, fs in os.walk(objdir) if os.path.relpath(d, objdir).split(os.sep)[0] != "info")
    out["arquivos"] = len(os.listdir(os.path.join(rod.tree_root, ".gascity-gastown-hq", "scripts")))
eng.remover_scratch(rod)
print(json.dumps(out))
PYEOF
drive() {  # <sha> → JSON em $OUT
  OUT="$(ENGINE="$ENGINE" HQ64_STATE="$T/state" HQ64_REPO="$PROD" HQ64_GIT="$T/bin/git" HQ64_RUN_ID="r$RANDOM" HOME="$T" "$PY" -I "$T/drive.py" "$1" 2>"$T/drive.err")" || OUT="$("$PY" -I -c 'import json,sys; print(json.dumps({"motivo": "drive-falhou: " + open(sys.argv[1]).read()[-200:].replace(chr(10), " ")}))' "$T/drive.err")"
}
jf() { "$PY" -I -c 'import json,sys; d=json.loads(sys.argv[1]); v=d.get(sys.argv[2], ""); print(v)' "$OUT" "$1"; }

echo "=== R1: a árvore da rodada sai no sha pedido (controle: vale antes e depois do conserto) ==="
: > "$T/git.log"
drive "$SHA1"
eq "R1 clonar devolve sem motivo (rodada pode seguir)" "" "$(jf motivo)"
eq "R1 a árvore está no sha pedido" "$SHA1" "$(jf head)"
eq "R1 os arquivos do hq chegaram à árvore (60 txt + 1 selftest)" "61" "$(jf arquivos)"

echo "=== R2: a árvore da rodada NÃO carrega cópia dos objetos do repositório (lê de uma cópia persistente) ==="
eq "R2 a árvore não tem objeto próprio (o custo da rodada não cresce com o repositório)" "0" "$(jf objetos_proprios)"

echo "=== R3: com a cópia persistente já feita, o repositório de produção NÃO é clonado de novo ==="
for i in 1 2 3; do printf 'novo %s\n' "$i" > "$PROD/.gascity-gastown-hq/scripts/n$i.txt"; done
"$REALGIT" -C "$PROD" add -A && "$REALGIT" -C "$PROD" commit -q -m dois
"$REALGIT" -C "$PROD" update-ref refs/remotes/origin/main HEAD
SHA2="$("$REALGIT" -C "$PROD" rev-parse HEAD)"
: > "$T/git.log"
drive "$SHA2"
eq "R3 a segunda rodada devolve sem motivo" "" "$(jf motivo)"
eq "R3 a árvore da segunda rodada está no sha NOVO (o que mudou chegou)" "$SHA2" "$(jf head)"
eq "R3 os 3 arquivos novos estão na árvore (61 + 3)" "64" "$(jf arquivos)"
eq "R3 nenhum 'git clone' do repositório de produção na segunda rodada" "0" "$(grep -c "clone .*$PROD" "$T/git.log")"
[ "$(grep -c 'fetch' "$T/git.log")" -ge 1 ] && ok "R3 o que mudou entrou por fetch" || bad "R3 o que mudou entrou por fetch" "git.log: $(tr '\n' '|' < "$T/git.log" | cut -c1-300)"

printf '\n%s ok, %s FAIL\n' "$PASS" "$FAIL"
[ "$FAIL" = 0 ]
