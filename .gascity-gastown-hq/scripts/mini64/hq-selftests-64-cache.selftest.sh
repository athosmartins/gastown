#!/bin/bash
# hq-selftests-64-cache.selftest.sh — a cópia persistente do repositório do motor dos selftests do hq no mini 64 (ga-svly3kb.2.5.1). O teste que reproduz o defeito está em
# hq-selftests-64-clone.selftest.sh (travado); aqui ficam as garantias do conserto: a isolação, o que acontece quando a cópia some, quebra ou o repositório não responde, e o `semear`.
#
# Contents
#   O que prova · Como roda
#
# O QUE PROVA (repositório de mentira e um git que registra cada chamada, tudo sob um diretório temporário):
#   C1 a árvore da rodada empresta os objetos de uma cópia FORA do scratch (o sandbox só grava dentro dele) e nenhum objeto da cópia é hardlink do repositório de produção;
#   C2 uma sobra de semeadura que morreu no meio some e não atrapalha; uma pasta da cópia sem HEAD é refeita, não aceita;
#   C3 (e C3b) o fetch que falha porque o repositório de produção não responde NÃO apaga a cópia (nada diz que ela está ruim) e a rodada diz cache-falhou — nunca segue com árvore velha;
#   C4 uma cópia que nem abre como repositório é refeita UMA vez e a rodada segue;
#   C5 um sha que o repositório de produção não tem: cache-falhou, nenhuma árvore;
#   C6 `semear` faz a cópia sem rodar selftest (uma linha HQ64-CACHE, rc 0), repete como delta, `--refazer` apaga e semeia de novo, e recusa com a trava ocupada (rc 4) e com o disco baixo (rc 3);
#   C7 remover_cache só apaga os dois nomes do motor, direto dentro da pasta de estado, e nunca através de um elo.
# COMO RODA: bash scripts/mini64/hq-selftests-64-cache.selftest.sh   (HQ64_ENGINE=<arquivo> aponta para outro motor). Sem rede, sem sandbox, sem a cidade.
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ENGINE="${HQ64_ENGINE:-$HERE/hq-selftests-64.py}"
PY="${HQ64_TEST_PYTHON:-python3}"
REALGIT="$(command -v git)"
PASS=0; FAIL=0
ok() { PASS=$((PASS + 1)); printf '  ok: %s\n' "$1"; }
bad() { FAIL=$((FAIL + 1)); printf '  BAD: %s\n     %s\n' "$1" "$(printf '%s' "${2:-}" | tr '\n' ' ' | cut -c1-400)"; }
eq() { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1" "esperado [$2] obtido [$3]"; fi; }
has() { case "$3" in *"$2"*) ok "$1" ;; *) bad "$1" "faltou [$2] em: $3" ;; esac; }
# mktemp: vazio/não-pasta → sai 2; falhou/ilegível (mktemp, cd ou pwd -P) → sai 2 antes de armar o trap, nunca T vazio (bash 5.3) nem $PWD (bash 3.2) (ga-t37co63)
T=$(mktemp -d "${TMPDIR:-/tmp}/hq64-cache.XXXXXX") && [ -n "$T" ] && [ -d "$T" ] && T=$(cd "$T" && pwd -P) || { echo "mktemp falhou: sem diretório de trabalho" >&2; exit 2; }
trap 'rm -rf "$T"' EXIT
# O estado do motor MORA DENTRO do repositório de produção (<cidade>/.gc/hq-selftests-mini64 sob o ~/gt): o teste faz o mesmo, com um repositório «de fora» à volta do estado. Gate da
# ga-svly3kb.2.5.1: em /tmp (fora de qualquer repositório) um git que sobe sem querer não acha nada e o defeito passava 34/34.
mkdir -p "$T/bin" "$T/outer"
OUTER="$T/outer"; STATE="$OUTER/state"; mkdir -p "$STATE"
CACHE="$STATE/repo-cache.git"

cat > "$T/bin/git" <<EOF
#!/bin/bash
echo "\$*" >> "$T/git.log"
# FAKE_FETCH_NOOP=1: o fetch "dá certo" sem trazer nada (o caso que a conferência do commit depois do fetch existe para pegar)
[ -n "\${FAKE_FETCH_NOOP:-}" ] && for a; do [ "\$a" = fetch ] && exit 0; done
# FAKE_PROBE="<rc>|<mensagem>": a sonda da cópia (rev-parse --git-dir) responde assim, sem tocar no git de verdade (prazo estourado, git que recusa a cópia...)
if [ -n "\${FAKE_PROBE:-}" ]; then case "\$*" in *rev-parse*--git-dir*) printf '%s\n' "\${FAKE_PROBE#*|}" >&2; exit "\${FAKE_PROBE%%|*}" ;; esac; fi
exec "$REALGIT" "\$@"
EOF
chmod +x "$T/bin/git"

export GIT_CONFIG_NOSYSTEM=1 GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@t
"$REALGIT" init -q -b main "$OUTER"        # o repositório que envolve o estado (o ~/gt de produção)
PROD="$T/prod"
"$REALGIT" init -q -b main "$PROD"
mkdir -p "$PROD/.gascity-gastown-hq/scripts"
for i in $(seq 1 40); do printf 'arquivo %s\n' "$i" > "$PROD/.gascity-gastown-hq/scripts/f$i.txt"; done
"$REALGIT" -C "$PROD" add -A && "$REALGIT" -C "$PROD" commit -q -m um
"$REALGIT" -C "$PROD" update-ref refs/remotes/origin/main HEAD
SHA1="$("$REALGIT" -C "$PROD" rev-parse HEAD)"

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
motivo = eng.clonar(cfg, os.environ["HQ64_REPO"], rod, sys.argv[1])
out = {"motivo": motivo, "scratch": rod.scratch}
if not motivo:
    out["head"] = subprocess.run([cfg.git, "-C", rod.tree_root, "rev-parse", "HEAD"], capture_output=True, text=True).stdout.strip()
    try:
        out["alternates"] = open(os.path.join(rod.tree_root, ".git", "objects", "info", "alternates")).read().strip()
    except OSError:
        out["alternates"] = ""
eng.remover_scratch(rod)
print(json.dumps(out))
PYEOF
REPO_USE="$PROD"
drive() {  # <sha> → JSON em $OUT
  OUT="$(ENGINE="$ENGINE" HQ64_STATE="$STATE" HQ64_REPO="$REPO_USE" HQ64_GIT="$T/bin/git" HQ64_RUN_ID="r$RANDOM" HOME="$T" "$PY" -I "$T/drive.py" "$1" 2>"$T/drive.err")" || OUT="$("$PY" -I -c 'import json,sys; print(json.dumps({"motivo": "drive-falhou: " + open(sys.argv[1]).read()[-200:].replace(chr(10), " ")}))' "$T/drive.err")"
}
jf() { "$PY" -I -c 'import json,sys; d=json.loads(sys.argv[1]); v=d.get(sys.argv[2], ""); print(v)' "$OUT" "$1"; }
semear() { SEMEAR_OUT="$(ENGINE_RUN=1 HQ64_STATE="$STATE" HQ64_REPO="$PROD" HQ64_GIT="$T/bin/git" HQ64_DF_MB_FILE="${DF_FILE:-$T/df-ok}" HOME="$T" "$PY" -I "$ENGINE" semear "$@" 2>"$T/semear.err")"; SEMEAR_RC=$?; }
printf '100000\n' > "$T/df-ok"; printf '100\n' > "$T/df-baixo"

echo "=== C1: a árvore empresta objetos de FORA do scratch e a cópia não é hardlink do repositório de produção ==="
drive "$SHA1"
eq "C1 a rodada segue (sem motivo)" "" "$(jf motivo)"
eq "C1 o alternates da árvore aponta para a cópia persistente" "$CACHE/objects" "$(jf alternates)"
case "$(jf alternates)" in "$(jf scratch)"/*) bad "C1 os objetos emprestados estão fora do scratch" "$(jf alternates)" ;; *) ok "C1 os objetos emprestados estão fora do scratch (o sandbox não grava lá)" ;; esac
n=0; ruim=0
for f in "$CACHE"/objects/*/*; do [ -f "$f" ] || continue; n=$((n + 1)); [ "$(ls -ld "$f" | awk '{print $2}')" = 1 ] || ruim=$((ruim + 1)); done
[ "$n" -gt 0 ] && eq "C1 nenhum objeto da cópia é hardlink do repositório de produção (link count 1; $n objetos soltos medidos)" "0" "$ruim" || bad "C1 havia objetos soltos para medir" "n=$n"
eq "C1 a cópia é bare" "true" "$("$REALGIT" -C "$CACHE" rev-parse --is-bare-repository)"

echo "=== C2: sobra de semeadura que morreu no meio e pasta sem HEAD ==="
"$REALGIT" -C "$CACHE" update-ref -d refs/hq64/ponta
rm -rf "$CACHE"; mkdir -p "$CACHE.semeando/lixo"; echo x > "$CACHE.semeando/lixo/f"
drive "$SHA1"
eq "C2 sobra de semeadura anterior + sem cópia: a rodada segue" "" "$(jf motivo)"
[ -d "$CACHE.semeando" ] && bad "C2 a sobra .semeando sumiu" "ainda existe" || ok "C2 a sobra .semeando sumiu"
rm -f "$CACHE/HEAD"
drive "$SHA1"
eq "C2 pasta da cópia SEM HEAD é refeita (não aceita como cópia): a rodada segue" "" "$(jf motivo)"
[ -f "$CACHE/HEAD" ] && ok "C2 a cópia voltou com HEAD" || bad "C2 a cópia voltou com HEAD" "sem HEAD"

echo "=== C3: o repositório de produção não responde: a cópia NÃO é apagada; sha que ela tem segue, sha que falta diz cache-falhou ==="
printf 'novo\n' > "$PROD/.gascity-gastown-hq/scripts/novo.txt"
"$REALGIT" -C "$PROD" add -A && "$REALGIT" -C "$PROD" commit -q -m tres
SHA3="$("$REALGIT" -C "$PROD" rev-parse HEAD)"
REPO_USE="$T/nao-existe.git"
: > "$T/git.log"
drive "$SHA3"
has "C3 sha que a cópia NÃO tem e o repositório de produção não responde: a rodada diz cache-falhou (nunca segue com árvore velha)" "cache-falhou" "$(jf motivo)"
eq "C3 nenhuma árvore foi montada" "" "$(jf head)"
[ -f "$CACHE/HEAD" ] && ok "C3 a cópia continua lá (um fetch que falha não a apaga por reflexo)" || bad "C3 a cópia continua lá" "sumiu"
[ "$(grep -c 'clone --bare' "$T/git.log")" = 0 ] && ok "C3 nenhuma semeadura foi disparada (a cópia abre como repositório)" || bad "C3 nenhuma semeadura foi disparada" "$(tr '\n' '|' < "$T/git.log" | cut -c1-300)"
drive "$SHA1"
eq "C3 sha que a cópia JÁ tem não precisa do repositório de produção: a rodada segue" "$SHA1" "$(jf head)"
REPO_USE="$PROD"

echo "=== C3b: fetch que diz ok sem trazer o commit: cache-falhou, nunca uma árvore sem o sha ==="
printf 'quatro\n' > "$PROD/.gascity-gastown-hq/scripts/quatro.txt"
"$REALGIT" -C "$PROD" add -A && "$REALGIT" -C "$PROD" commit -q -m quatro
SHA4="$("$REALGIT" -C "$PROD" rev-parse HEAD)"
FAKE_FETCH_NOOP=1 drive "$SHA4"
has "C3b fetch rc 0 sem o commit na cópia: a rodada diz cache-falhou e o motivo diz que o commit não chegou" "não está na cópia" "$(jf motivo)"
eq "C3b nenhuma árvore foi montada" "" "$(jf head)"

echo "=== C4: uma cópia que nem abre como repositório é refeita UMA vez ==="
printf 'lixo\n' > "$CACHE/HEAD"
: > "$T/git.log"
drive "$SHA1"
eq "C4 a rodada segue depois de refazer a cópia" "" "$(jf motivo)"
eq "C4 exatamente UMA semeadura (clone --bare) foi feita" "1" "$(grep -c 'clone --bare' "$T/git.log")"
eq "C4 a cópia refeita abre e tem a ponta" "$SHA1" "$("$REALGIT" --git-dir="$CACHE" rev-parse refs/hq64/ponta)"
eq "C4 NENHUM ref do motor vazou para o repositório que envolve o estado (o ~/gt de produção)" "" "$("$REALGIT" -C "$OUTER" for-each-ref refs/hq64)"

echo "=== C4b: a sonda que NÃO respondeu 'não é um repositório' NÃO apaga a cópia (prazo estourado, git que não executa, dono suspeito) ==="
printf 'cinco\n' > "$PROD/.gascity-gastown-hq/scripts/cinco.txt"
"$REALGIT" -C "$PROD" add -A && "$REALGIT" -C "$PROD" commit -q -m cinco
SHA5="$("$REALGIT" -C "$PROD" rev-parse HEAD)"          # um sha que a cópia (refeita no C4) NÃO tem: o fetch tem de falhar para a sonda ser consultada
REPO_USE="$T/nao-existe.git"
for sonda in "124|timeout" "127|git: not found" "128|fatal: detected dubious ownership in repository at '$CACHE'" "1|erro qualquer"; do
  : > "$T/git.log"
  FAKE_PROBE="$sonda" drive "$SHA5"
  has "C4b sonda [$sonda]: a rodada diz cache-falhou" "cache-falhou" "$(jf motivo)"
  [ -f "$CACHE/HEAD" ] && ok "C4b sonda [$sonda]: a cópia continua lá" || bad "C4b sonda [$sonda]: a cópia continua lá" "sumiu"
  [ "$(grep -c 'clone --bare' "$T/git.log")" = 0 ] && ok "C4b sonda [$sonda]: nenhuma semeadura (nada foi apagado e refeito)" || bad "C4b sonda [$sonda]: nenhuma semeadura" "$(tr '\n' '|' < "$T/git.log" | cut -c1-200)"
done
REPO_USE="$PROD"

echo "=== C5: um sha que o repositório de produção não tem: cache-falhou e nenhuma árvore ==="
drive "0123456789012345678901234567890123456789"
has "C5 sha que o repositório não tem: cache-falhou" "cache-falhou" "$(jf motivo)"
eq "C5 nenhuma árvore foi montada (sem head)" "" "$(jf head)"

echo "=== C6: o subcomando semear ==="
rm -rf "$CACHE"
semear
eq "C6 semear sem cópia: rc 0" "0" "$SEMEAR_RC"
has "C6 a linha HQ64-CACHE diz cache-pronto" '"result": "cache-pronto"' "$SEMEAR_OUT"
[ -f "$CACHE/HEAD" ] && ok "C6 a cópia existe" || bad "C6 a cópia existe" "sem $CACHE/HEAD"
: > "$T/git.log"
semear
eq "C6 semear de novo (com cópia): rc 0 e sem semeadura (só o delta)" "0 0" "$SEMEAR_RC $(grep -c 'clone --bare' "$T/git.log")"
: > "$T/git.log"
semear --refazer
eq "C6 semear --refazer: rc 0 e UMA semeadura" "0 1" "$SEMEAR_RC $(grep -c 'clone --bare' "$T/git.log")"
DF_FILE="$T/df-baixo" semear
eq "C6 disco abaixo do piso: recusa (rc 3), nada foi feito" "3" "$SEMEAR_RC"
# a trava: um processo que a segura (flock) faz o semear sair 4
"$PY" -I -c '
import fcntl, os, sys, time
fd = os.open(sys.argv[1] + "/lock", os.O_RDWR | os.O_CREAT, 0o644)
fcntl.flock(fd, fcntl.LOCK_EX)
print("pronto", flush=True)
time.sleep(30)' "$STATE" > "$T/holder.out" &
HOLDER=$!
for i in 1 2 3 4 5 6 7 8 9 10; do grep -q pronto "$T/holder.out" 2>/dev/null && break; sleep 0.3; done
semear
eq "C6 com a trava ocupada: rc 4" "4" "$SEMEAR_RC"
kill "$HOLDER" 2>/dev/null; wait "$HOLDER" 2>/dev/null

echo "=== C7: remover_cache só apaga o que é do motor ==="
cat > "$T/rm.py" <<'PYEOF'
import argparse, importlib.util, os, sys
spec = importlib.util.spec_from_file_location("eng", os.environ["ENGINE"])
eng = importlib.util.module_from_spec(spec)
spec.loader.exec_module(eng)
cfg = eng.Config(argparse.Namespace())
alvo = sys.argv[1]
print("1" if eng.remover_cache(cfg, alvo) else "0")
PYEOF
rmc() { ENGINE="$ENGINE" HQ64_STATE="$STATE" "$PY" -I "$T/rm.py" "$1" 2>/dev/null; }
mkdir -p "$STATE/outra-pasta"; echo x > "$STATE/outra-pasta/f"
eq "C7 uma pasta que não tem o nome do motor NÃO é apagada" "0" "$(rmc "$STATE/outra-pasta")"
[ -f "$STATE/outra-pasta/f" ] && ok "C7 ...e continua lá" || bad "C7 ...e continua lá" "sumiu"
mkdir -p "$T/fora/dentro"; echo y > "$T/fora/dentro/f"; ln -s "$T/fora" "$STATE/repo-cache.git.semeando"
eq "C7 um elo com o nome do motor NÃO é seguido nem apagado" "0" "$(rmc "$STATE/repo-cache.git.semeando")"
[ -f "$T/fora/dentro/f" ] && ok "C7 ...o alvo do elo continua intacto" || bad "C7 ...o alvo do elo continua intacto" "sumiu"
rm -f "$STATE/repo-cache.git.semeando"
mkdir -p "$T/outro-estado"; mkdir -p "$T/outro-estado/repo-cache.git"; echo z > "$T/outro-estado/repo-cache.git/f"
eq "C7 o nome certo mas FORA da pasta de estado NÃO é apagado" "0" "$(rmc "$T/outro-estado/repo-cache.git")"
eq "C7 o que não existe já 'sumiu' (True)" "1" "$(rmc "$STATE/repo-cache.git.semeando")"

printf '\n%s ok, %s FAIL\n' "$PASS" "$FAIL"
[ "$FAIL" = 0 ]
