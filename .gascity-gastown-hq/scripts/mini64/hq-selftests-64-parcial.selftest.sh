#!/bin/bash
# hq-selftests-64-parcial.selftest.sh — o teste que REPRODUZ o defeito da ga-aftv2ps (trava de reprodução: este arquivo não muda depois do conserto; casos novos vão em outro arquivo).
#
# Contents
#   O defeito · O que prova · Como roda
#
# O DEFEITO: de 04/12 a 19/12 a rodada noturna dos selftests do hq no mini 64 rodou 16 vezes e NENHUMA completou (feitos 179 a 833 de 691 a 897; a janela fechava com selftest por começar). Só uma
#   rodada COMPLETA grava o durations, e sem ele a ordem é a alfabética: toda noite que fecha pela janela repete a mesma ordem e deixa sem rodar o mesmo fim da lista (os «p…» a «w…» de
#   scripts/ e packs/). Uma rodada que nunca completa nunca aprende a ordem; o fim da lista nunca é testado e os selftests do hq não protegem nada.
# O QUE PROVA (com um repositório de mentira, sandbox-exec e taskpolicy de mentira, sem a cidade): (P1) a noite que fecha pela janela guarda o que mediu de quem rodou, e só de quem rodou, em
#   durations-parcial (selftest TAB segundos TAB rodada TAB veredito), sem mexer na linha de base (last, failed, durations); (P2) a noite seguinte começa por quem a anterior não alcançou;
#   (P3) a rodada que completa apaga o parcial e grava a linha de base; (P4) o que não rodou nesta noite mantém a linha velha e o que saiu da lista é descartado; (P5) a rodada com --sha não
#   grava o parcial; (P6) parcial que não abre (aqui, uma pasta) não muda o desfecho e o stderr diz; (P7) a ordem tem três faixas: nunca rodou, fora da última rodada, o resto (do mais lento ao mais rápido).
# COMO RODA: bash scripts/mini64/hq-selftests-64-parcial.selftest.sh   (HQ64_ENGINE=<arquivo> aponta para outro motor). Sem rede e sem a cidade: tudo sob um diretório temporário.
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ENGINE="${HQ64_ENGINE:-$HERE/hq-selftests-64.py}"
PY="${HQ64_TEST_PYTHON:-python3}"
PASS=0; FAIL=0
ok() { PASS=$((PASS + 1)); printf '  ok: %s\n' "$1"; }
bad() { FAIL=$((FAIL + 1)); printf '  BAD: %s\n     %s\n' "$1" "$(printf '%s' "${2:-}" | tr '\n' ' ' | cut -c1-400)"; }
eq() { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1" "esperado [$2] obtido [$3]"; fi; }
has() { case "$3" in *"$2"*) ok "$1" ;; *) bad "$1" "faltou [$2] em: $3" ;; esac; }
# mktemp: vazio/não-pasta → sai 2; falhou/ilegível (mktemp, cd ou pwd -P) → sai 2 antes de armar o trap, nunca T vazio nem $PWD
T=$(mktemp -d "${TMPDIR:-/tmp}/hq64-parcial.XXXXXX") && [ -n "$T" ] && [ -d "$T" ] && T=$(cd "$T" && pwd -P) || { echo "mktemp falhou: sem diretório de trabalho" >&2; exit 2; }
trap 'chmod -R u+rwX "$T" 2>/dev/null; rm -rf "$T"' EXIT
BIN="$T/bin"; RAN="$T/ran"; STATE="$T/state"; PUSHER="$T/pusher"; PARCIAL="$STATE/durations-parcial"
mkdir -p "$BIN" "$RAN" "$T/home"
export HOME="$T/home" HQ64_STATE="$STATE" HQ64_REPO="$T/repo" HQ64_SANDBOX_EXEC="$BIN/sandbox-exec" HQ64_TASKPOLICY="$BIN/taskpolicy" HQ_SELFTEST_TIMEOUT=3
export HQ64_GRACA_S=0.1 HQ64_PULL_ESPERA_S=0.01
export GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL=/dev/null GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@t
export USER="${USER:-hq64-teste}" GC_CITY_PATH="$T/cidade-que-nao-existe"
# sandbox-exec falso: -p PERFIL cmd...; emula a negação de escrita só na sonda (touch fora do scratch falha). taskpolicy falso: só -b.
cat > "$BIN/sandbox-exec" <<'EOF'
#!/bin/bash
[ "${1:-}" = "-p" ] || { echo "sandbox-exec falso: uso" >&2; exit 64; }
prof="$2"; shift 2
allowed="$(printf '%s\n' "$prof" | sed -n 's/.*(allow file-write\* (subpath "\([^"]*\)").*/\1/p' | head -n 1)"
case "${1:-}" in
  */touch) case "${2:-}" in "$allowed"/*) ;; *) exit 1 ;; esac ;;
esac
exec "$@"
EOF
cat > "$BIN/taskpolicy" <<'EOF'
#!/bin/bash
[ "${1:-}" = "-b" ] || { echo "taskpolicy falso: só entendo -b" >&2; exit 64; }
shift; exec "$@"
EOF
chmod +x "$BIN/sandbox-exec" "$BIN/taskpolicy"
# prazo para um comando (rc 124 ao estourar): um motor torto que travasse reprova o caso em vez de travar o teste
tmo() { "$PY" -I -c 'import subprocess, sys
try:
    sys.exit(subprocess.run(sys.argv[2:], timeout=int(sys.argv[1])).returncode)
except subprocess.TimeoutExpired:
    sys.stderr.write("tmo: o comando estourou o prazo\n"); sys.exit(124)' "$@"; }
runE() { OUT="$(tmo "${HQ64_TEST_PRAZO:-150}" "$PY" -I "$ENGINE" "$@" 2>"$T/err")"; RC=$?; ERR="$(cat "$T/err")"; SUM="$(printf '%s\n' "$OUT" | sed -n 's/^BALLAST-SUMMARY: //p' | tail -n 1)"; }
jf() { "$PY" -I -c 'import json, sys
try:
    v = json.loads(sys.argv[1])
    for k in sys.argv[2].split("."):
        v = v[int(k)] if isinstance(v, list) else v[k]
except Exception:
    print("<ausente>"); sys.exit(0)
print(json.dumps(v) if isinstance(v, (list, dict, bool)) else ("null" if v is None else v))' "$SUM" "$1"; }
reset_state() { rm -rf "$STATE"; rm -f "$RAN"/*; }
ordem() { tr '\n' ' ' < "$RAN/order" 2>/dev/null | sed 's/ $//'; }
# o repositório de mentira: origin (bare) + pusher + o clone que faz as vezes de ~/gt. fake_st <caminho relativo ao hq> <marcador>: um selftest que só anota o marcador em $RAN/order
begin_repo() {
  rm -rf "$T/origin.git" "$T/repo" "$PUSHER"
  git init -q --bare "$T/origin.git" && git -C "$T/origin.git" symbolic-ref HEAD refs/heads/main
  git init -q "$PUSHER" && git -C "$PUSHER" symbolic-ref HEAD refs/heads/main && git -C "$PUSHER" remote add origin "$T/origin.git"
}
end_repo() { git -C "$PUSHER" add -A && git -C "$PUSHER" commit -q -m "mundo de mentira" && git -C "$PUSHER" push -q origin main && git clone -q "$T/origin.git" "$T/repo"; }
fake_st() {   # <caminho> <marcador> [segundos de sleep]
  local f="$PUSHER/.gascity-gastown-hq/$1"; mkdir -p "$(dirname "$f")"
  { printf '#!/bin/bash\necho %s >> %s/order\n' "$2" "$RAN"; [ -n "${3:-}" ] && printf 'sleep %s\n' "$3"; printf 'exit 0\n'; } > "$f"; chmod +x "$f"
}

# o mundo A: a-lento (2 s) fecha a janela de 1 s antes do b-depois
begin_repo; fake_st scripts/a-lento.selftest.sh a 2; fake_st scripts/b-depois.selftest.sh b; end_repo
reset_state; runE run --jobs 1 --budget-s 1
eq "P1 noite 1: incompleta pela janela, a-lento fez e b-depois ficou" "3 incompleto 1 scripts/b-depois.selftest.sh" "$RC $(jf result) $(jf feitos) $(jf primeiro_pendente)"
eq "P1 ...guarda o que mediu de quem rodou (selftest, segundos, rodada, veredito) e só de quem rodou" "1 scripts/a-lento.selftest.sh num $(jf round) pass" "$(wc -l < "$PARCIAL" 2>/dev/null | tr -d ' ') $(awk -F'\t' '{ print $1, ($2 ~ /^[0-9]+$/ ? "num" : "BAD:" $2), $3, $4 }' "$PARCIAL" 2>/dev/null)"
eq "P1 ...e a linha de base NÃO anda (o parcial não é a linha de base)" "" "$(ls "$STATE/last" "$STATE/failed" "$STATE/durations" 2>/dev/null)"
eq "P1 ...e não sobra arquivo temporário do parcial" "" "$(ls "$STATE"/*.tmp 2>/dev/null)"
rm -f "$RAN/order"; runE run --jobs 1
eq "P2 noite 2: começa por quem a noite 1 não alcançou (b-depois), não pelo mesmo a-lento" "b a" "$(ordem)"
eq "P3 ...e completa: o parcial some e o durations (a linha de base) nasce com os 2 selftests" "0 completo no 2" "$RC $(jf result) $([ -e "$PARCIAL" ] && echo sim || echo no) $(wc -l < "$STATE/durations" 2>/dev/null | tr -d ' ')"
# P4 carrega o que não rodou nesta noite (b-depois mantém a linha da noite velha) e descarta o que a lista não tem mais (c-velho)
reset_state; mkdir -p "$STATE"
printf 'scripts/b-depois.selftest.sh\t5\t20200101T000000Z-1\tpass\nscripts/c-velho.selftest.sh\t9\t20200101T000000Z-1\tpass\n' > "$PARCIAL"
runE run --jobs 1 --budget-s 1
eq "P4 noite incompleta: quem não rodou mantém a linha velha, quem saiu da lista é descartado" "scripts/a-lento.selftest.sh scripts/b-depois.selftest.sh" "$(cut -f1 "$PARCIAL" 2>/dev/null | sort | tr '\n' ' ' | sed 's/ $//')"
eq "P4 ...a linha velha de b-depois ficou como estava (5 s, da rodada velha)" "5 20200101T000000Z-1" "$(awk -F'\t' '$1 == "scripts/b-depois.selftest.sh" { print $2, $3 }' "$PARCIAL" 2>/dev/null)"
# P5 --sha não move estado nenhum
reset_state; runE run --jobs 1 --budget-s 1 --sha "$(git -C "$T/repo" rev-parse origin/main)"
eq "P5 rodada com --sha não grava o parcial" "3 incompleto no" "$RC $(jf result) $([ -e "$PARCIAL" ] && echo sim || echo no)"
# P6 parcial que não abre (uma pasta): roda na ordem de sempre, diz no stderr, e o desfecho não muda (nunca um «completo» inventado nem um parcial lido pela metade)
reset_state; mkdir -p "$PARCIAL"; rm -f "$RAN/order"
runE run --jobs 1 --budget-s 1
eq "P6 parcial ilegível: roda na ordem de sempre, e o desfecho é o de sempre (incompleto, rc 3)" "3 incompleto a" "$RC $(jf result) $(head -n 1 "$RAN/order" 2>/dev/null)"
has "P6 ...e o stderr diz que não leu nem gravou o parcial" "durations-parcial" "$ERR"
# P7 as três faixas, com o parcial montado à mão: nunca rodou (w) → não rodou na última rodada (y) → o resto, do mais lento ao mais rápido (x 100 s, z 50 s)
begin_repo; for n in w x y z; do fake_st "scripts/$n.selftest.sh" "$n"; done; end_repo
reset_state; mkdir -p "$STATE"
printf 'scripts/x.selftest.sh\t100\t20261219T000000Z-2\tpass\nscripts/y.selftest.sh\t1\t20261218T000000Z-1\tpass\nscripts/z.selftest.sh\t50\t20261219T000000Z-2\tpass\n' > "$PARCIAL"
runE run --jobs 1
eq "P7 as faixas: w (nunca rodou), y (fora da última rodada), depois x (100 s) e z (50 s)" "w y x z" "$(ordem)"

printf '== %d ok, %d BAD\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
