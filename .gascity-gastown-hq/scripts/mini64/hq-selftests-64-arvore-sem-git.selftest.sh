#!/bin/bash
# hq-selftests-64-arvore-sem-git.selftest.sh — o teste que REPRODUZ o defeito da ga-km5kon6 (trava de reprodução: este arquivo não muda depois do conserto; casos novos vão em outro arquivo).
#
# Contents
#   O defeito · O que prova · Como roda
#
# O DEFEITO (achado RARO do gate em ga-svly3kb.2.5.2): o comentário de executar (hq-selftests-64.py) e o runbook dizem que, quando a cura da árvore falha, o disparo falha como antes e a
#   rodada fica `incompleto`, nunca verde. Isso vale quando o hq da árvore sumiu (o cwd do Popen falha e iniciar devolve None), mas NÃO quando só o .git da raiz da árvore sumiu e o hq
#   continua lá: arvore_ok dá False, a cura falha (teto de curas, erro de git ou de disco), vigiar_arvore devolve False, e executar IGNORA esse retorno: dispara o selftest numa árvore
#   sem .git e a rodada pode fechar `completo`.
# O QUE PROVA (repositório de mentira; o teto de curas é posto em 0 para a cura falhar sem depender de git ou de disco): um selftest apaga SÓ o .git da raiz da árvore (o hq fica de pé) e o
#   seguinte NÃO pode disparar numa árvore sem .git: a rodada sai `incompleto` (rc 3) com 1 não disparado e o motivo da cura no resumo (arvore_cura_erro).
# COMO RODA: bash scripts/mini64/hq-selftests-64-arvore-sem-git.selftest.sh   (HQ64_ENGINE=<arquivo> aponta para outro motor). Sem rede, sem a cidade, sem o Seatbelt de verdade: tudo sob um
#   diretório temporário, com sandbox-exec, taskpolicy e nice de mentira (copiados de hq-selftests-64.selftest.sh).
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ENGINE="${HQ64_ENGINE:-$HERE/hq-selftests-64.py}"
PY="${HQ64_TEST_PYTHON:-python3}"
PASS=0; FAIL=0
ok() { PASS=$((PASS + 1)); printf '  ok: %s\n' "$1"; }
bad() { FAIL=$((FAIL + 1)); printf '  BAD: %s\n     %s\n' "$1" "$(printf '%s' "${2:-}" | tr '\n' ' ' | cut -c1-400)"; }
eq() { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1" "esperado [$2] obtido [$3]"; fi; }
# tmo <segundos> <comando...>: o comando com prazo (rc 124 ao estourar): um motor torto que trave reprova o caso em vez de travar o teste
tmo() { "$PY" -I -c 'import subprocess, sys
try:
    sys.exit(subprocess.run(sys.argv[2:], timeout=int(sys.argv[1])).returncode)
except subprocess.TimeoutExpired:
    sys.stderr.write("tmo: o comando estourou o prazo\n"); sys.exit(124)' "$@"; }

TMP="$(mktemp -d "${TMPDIR:-/tmp}/hq64-sg.XXXXXX")" && TMP="$(cd "$TMP" && pwd -P)" || { echo "FATAL: mktemp" >&2; exit 1; }
cleanup() { chmod -R u+rwX "$TMP" 2>/dev/null; rm -rf "$TMP"; true; }; trap cleanup EXIT; trap 'exit 143' TERM INT HUP
BIN="$TMP/bin"; CTL="$TMP/ctl"; LOGD="$TMP/log"; RAN="$TMP/ran"; STATE="$TMP/state"; PUSHER="$TMP/pusher"
mkdir -p "$BIN" "$CTL" "$LOGD" "$RAN" "$TMP/home"
export HOME="$TMP/home" HQ64_STATE="$STATE" HQ64_REPO="$TMP/repo" HQ64_SANDBOX_EXEC="$BIN/sandbox-exec" HQ64_TASKPOLICY="$BIN/taskpolicy" HQ_SELFTEST_TIMEOUT=3
export HQ64_GRACA_S=0.1 HQ64_PULL_ESPERA_S=0.01
export GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL=/dev/null GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@t
export USER="${USER:-hq64-teste}" GC_CITY_PATH="$TMP/cidade-que-nao-existe"
mkfake() { sed -e "s|__CTL__|$CTL|g" -e "s|__LOG__|$LOGD|g" -e "s|__RAN__|$RAN|g" > "$1"; chmod +x "$1"; }
# sandbox-exec falso: guarda o perfil e EMULA a negação de escrita só na sonda (touch fora do scratch falha); o resto passa direto
mkfake "$BIN/sandbox-exec" <<'EOF'
#!/bin/bash
[ "${1:-}" = "-p" ] || { echo "sandbox-exec falso: uso" >&2; exit 64; }
prof="$2"; shift 2
echo "$*" >> __LOG__/sbx.calls; printf '%s' "$prof" > __LOG__/profile.last
allowed="$(printf '%s\n' "$prof" | sed -n 's/.*(allow file-write\* (subpath "\([^"]*\)").*/\1/p' | head -n 1)"
case "${1:-}" in
  */touch) case "${2:-}" in "$allowed"/*) ;; *) exit 1 ;; esac ;;
esac
exec "$@"
EOF
mkfake "$BIN/taskpolicy" <<'EOF'
#!/bin/bash
[ "${1:-}" = "-b" ] || { echo "taskpolicy falso: só entendo -b" >&2; exit 64; }
shift; exec "$@"
EOF
mkfake "$BIN/nice" <<'EOF'
#!/bin/bash
[ "${1:-}" = -n ] && [ "${2:-}" = 10 ] || { echo "nice falso: só entendo -n 10" >&2; exit 64; }
shift 2; exec "$@"
EOF
# um selftest de mentira: fake_st <caminho relativo ao hq> (o corpo vem no stdin; __RAN__ vira a pasta de marcadores)
fake_st() { local f="$PUSHER/.gascity-gastown-hq/$1"; mkdir -p "$(dirname "$f")"; { printf '#!/bin/bash\n'; sed -e "s|__RAN__|$RAN|g"; } > "$f"; chmod +x "$f"; }
begin_repo() {
  rm -rf "$TMP/origin.git" "$TMP/repo" "$PUSHER"
  git init -q --bare "$TMP/origin.git" && git -C "$TMP/origin.git" symbolic-ref HEAD refs/heads/main
  git init -q "$PUSHER" && git -C "$PUSHER" symbolic-ref HEAD refs/heads/main && git -C "$PUSHER" remote add origin "$TMP/origin.git"
}
end_repo() {
  git -C "$PUSHER" add -A && git -C "$PUSHER" commit -q -m "mundo de mentira" && git -C "$PUSHER" push -q origin main
  git clone -q "$TMP/origin.git" "$TMP/repo"
}
reset_state() { rm -rf "$STATE"; rm -f "$RAN"/* "$CTL"/* "$LOGD"/*.calls; }
# runP <código python>: roda o código com o motor importado como `m` (argparse e sys já importados); o código termina com sys.exit(m.cmd_run(...)) e o rc é o dele
runP() { OUT="$(tmo "${HQ64_TEST_PRAZO:-150}" "$PY" -I -c 'import argparse, importlib.util, sys
spec = importlib.util.spec_from_file_location("hq64", sys.argv[1]); m = importlib.util.module_from_spec(spec); spec.loader.exec_module(m)
exec(sys.argv[2])' "$ENGINE" "$1" 2>"$TMP/err")"; RC=$?; ERR="$(cat "$TMP/err")"; SUM="$(printf '%s\n' "$OUT" | sed -n 's/^BALLAST-SUMMARY: //p' | tail -n 1)"; }
# jf <campo>: um campo do resumo da última rodada ($SUM); "<ausente>" quando o JSON ou o campo não existem
jf() { "$PY" -I -c 'import json, sys
try:
    v = json.loads(sys.argv[1])[sys.argv[2]]
except Exception:
    print("<ausente>"); sys.exit(0)
print(json.dumps(v) if isinstance(v, (list, dict, bool)) else ("null" if v is None else v))' "$SUM" "$1"; }
nl() { if [ -f "$1" ]; then wc -l < "$1" | tr -d ' '; else echo 0; fi; }   # quantas execuções o selftest de mentira registrou (0 = nunca rodou)

echo "=== X1: um selftest apaga SÓ o .git da raiz da árvore, o hq fica de pé, e a cura falha (teto de curas = 0) ==="
begin_repo
fake_st scripts/a-apaga-git.selftest.sh <<'EOF'
echo x >> __RAN__/a-apaga-git
rm -rf "$(cd .. && pwd -P)/.git"
EOF
fake_st scripts/b-depois.selftest.sh <<'EOF'
echo x >> __RAN__/b-depois
EOF
end_repo
reset_state
runP 'm.MAX_CURAS = 0
sys.exit(m.cmd_run(argparse.Namespace(jobs=1, budget_s=None, per_test_s=None, sha=None, forcar=False)))'
eq "X1 o b-depois NÃO dispara numa árvore sem .git (a cura falhou: o disparo falha, como o comentário de executar promete)" "0" "$(nl "$RAN/b-depois")"
eq "X1 a rodada sai incompleto (rc 3) com 1 não disparado, nunca completo" "3 incompleto 1" "$RC $(jf result) $(jf nao_disparados)"
eq "X1 o motivo da cura que não houve fica no resumo (arvore_cura_erro)" "limite-de-curas" "$(jf arvore_cura_erro)"
eq "X1 a linha de base não anda" "" "$(ls "$STATE/last" "$STATE/failed" "$STATE/durations" 2>/dev/null)"

printf '\n%s ok, %s FAIL\n' "$PASS" "$FAIL"
[ "$FAIL" = 0 ]
