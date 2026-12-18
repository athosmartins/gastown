#!/bin/bash
# hq-selftests-64.selftest.sh — o teste de hq-selftests-64.{sh,py} (ga-ke5w2ie.24, F2 do 09-hetzner.md). Sem a máquina e sem rede: sandbox-exec, taskpolicy, gc, ssh e
# heavy-guard de MENTIRA (arquivos de controle em $CTL, porque o motor roda cada selftest sob `env -i`), um repositório git de mentira com selftests de mentira, HOME de mentira.
# Cada guarda do motor tem um caso que fica VERMELHO se ela for tirada (prova: a bateria de mutantes no comentário da bead).
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ENGINE="${HQ64_ENGINE:-$HERE/hq-selftests-64.py}"; WRAP="${HQ64_WRAPPER:-$HERE/hq-selftests-64.sh}"
GUARD="${HQ64_GATE_GUARD:-$HERE/../../packs/town-deltas/assets/quality-gate-guard.sh}"
PY="${HQ64_TEST_PYTHON:-python3}"
ORIG_HOME="$HOME"   # o HOME de verdade (o mundo de mentira troca o HOME): é onde moram o bash 3.2.57 e o python 3.9 de conferência, quando existem
PASS=0; FAIL=0
ok() { PASS=$((PASS + 1)); printf '  ok: %s\n' "$1"; }
bad() { FAIL=$((FAIL + 1)); printf '  BAD: %s\n     %s\n' "$1" "$(printf '%s' "${2:-}" | tr '\n' ' ' | cut -c1-400)"; }
eq() { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1" "esperado [$2] obtido [$3]"; fi; }
has() { case "$3" in *"$2"*) ok "$1" ;; *) bad "$1" "faltou [$2] em: $3" ;; esac; }
hasnt() { case "$3" in *"$2"*) bad "$1" "não devia ter [$2] em: $3" ;; *) ok "$1" ;; esac; }
eng() { "$PY" -I "$ENGINE" "$@"; }
# tmo <segundos> <comando...>: o comando com prazo (rc 124 ao estourar). Uma rodada sob teste que TRAVAR (laço sem fim num motor torto) reprova o caso em vez de travar o teste inteiro.
tmo() { "$PY" -I -c 'import subprocess, sys
try:
    sys.exit(subprocess.run(sys.argv[2:], timeout=int(sys.argv[1])).returncode)
except subprocess.TimeoutExpired:
    sys.stderr.write("tmo: o comando estourou o prazo\n"); sys.exit(124)' "$@"; }
CMP_SHA="1111111111111111111111111111111111111111"; CMP_OUT="2222222222222222222222222222222222222222"   # as pontas das fixtures do S7 e do S8
# HQ64_SECOES="S3 S7" roda só essas seções (o mundo, as fakes e os helpers de cima rodam sempre); vazio = todas. Uma passada filtrada NÃO prova o arquivo inteiro.
quer() { [ -z "${HQ64_SECOES:-}" ] || case " $HQ64_SECOES " in *" $1 "*) return 0 ;; *) return 1 ;; esac; }
# o perfil que o GATE gera: a função REAL, extraída do guard (usada pelo S1, pelo S9 e pelo S10)
gate_profile() { ( eval "$(sed -n '/^gate_base_test_sandbox_profile() {$/,/^}$/p' "$GUARD")"; gate_base_test_sandbox_profile "$@" ); }
# o bash 3.2 de verdade (o /bin/bash do macOS, o que o plist chama), quando a máquina tem um: o S9 roda o wrapper nele e o S10 confere a sintaxe. Vazio = esta máquina não tem.
B32=""; for c in /bin/bash "${HQ64_BASH32:-/nao/existe}" "$ORIG_HOME/gt-remote/tools/bash-3.2.57/bin/bash"; do if [ -x "$c" ] && "$c" --version 2>/dev/null | head -n 1 | grep -q 'version 3\.2'; then B32="$c"; break; fi; done

if quer S1; then
# ---------------------------------------------------------------------------------------------------------------------------------------------------------------
# S1 — o perfil do Seatbelt é BYTE A BYTE o do gate (quality-gate-guard.sh: gate_base_test_sandbox_profile). O bash extrai a função REAL do guard e compara a saída e o
# status com os do motor: o gate reprova quando um dos dois muda sozinho. Recusa (status 1, nada impresso) também tem de bater: scratch vazio/relativo, aspas, barra
# invertida, quebra de linha, home relativo.
[ -f "$GUARD" ] && grep -q '^gate_base_test_sandbox_profile() {$' "$GUARD" && ok "S1 a função do gate existe no guard" || bad "S1 a função do gate existe no guard" "$GUARD"
s1() {  # <nome> <scratch> [<home>]
  local nome="$1" g gr m mr; shift
  g="$(gate_profile "$@"; echo "rc=$?")"; m="$(eng perfil "$@"; echo "rc=$?")"
  eq "S1 perfil == gate: $nome" "$g" "$m"
}
s1 "só scratch" /scratch/a ""
s1 "scratch e home (nega leitura das pastas do TCC)" /scratch/a /Users/athos
s1 "scratch vazio" "" /Users/athos
s1 "scratch relativo" scratch/a ""
s1 "aspas no scratch" '/s"x' ""
s1 "barra invertida no home" /scratch/a '/Users\x'
s1 "quebra de linha no scratch" "$(printf '/s\nx')" ""
s1 "home relativo" /scratch/a Users/athos
# a saída de verdade tem as 4 coisas que fazem o sandbox ser sandbox (rede fora, escrita só no scratch, launchctl/osascript fora, TCC fora do ler):
P="$(eng perfil /scratch/a /Users/athos)"
has "S1 nega a rede inteira" "(deny network*)" "$P"
has "S1 nega toda escrita" "(deny file-write*)" "$P"
has "S1 escrita só no scratch" '(allow file-write* (subpath "/scratch/a")' "$P"
has "S1 launchctl e osascript fora" '(deny process-exec (literal "/bin/launchctl") (literal "/usr/bin/osascript"))' "$P"
has "S1 não lê as pastas do TCC" '(deny file-read* (subpath "/Users/athos/Documents"))' "$P"

fi
# ---------------------------------------------------------------------------------------------------------------------------------------------------------------
# O MUNDO DE MENTIRA. Tudo sob $TMP (caminho real): HOME, estado do motor, o "origin" e o clone que faz as vezes de ~/gt, os falsos e os marcadores que os selftests de
# mentira deixam em $RAN. O motor roda cada selftest sob `env -i`: o que o falso precisa saber vai embutido no texto dele (__CTL__, __LOG__, __RAN__) ou em arquivo de $CTL.
TMP="$(mktemp -d "${TMPDIR:-/tmp}/hq64-st.XXXXXX")" && TMP="$(cd "$TMP" && pwd -P)" || { echo "FATAL: mktemp" >&2; exit 1; }
# os selftests de mentira que deixam um `sleep` vivo usam um número ÚNICO desta execução (SL_E, SL_D): o `alive` conta só os nossos, e um mutante que não mata o vazamento
# não deixa órfão que contamine a rodada seguinte (o trap mata, por argumento exato e nunca por padrão, o que sobrar)
SL_E=$((30000 + $$ % 9000)); SL_D=$((40000 + $$ % 9000))
cleanup() { chmod -R u+rwX "$TMP" 2>/dev/null; rm -rf "$TMP"; ps -axo pid=,args= | awk -v a="sleep $SL_E" -v b="sleep $SL_D" '{ p = $1; sub(/^ *[0-9]+ +/, ""); if ($0 == a || $0 == b) print p }' | xargs kill -KILL 2>/dev/null; true; }; trap cleanup EXIT; trap 'exit 143' TERM INT HUP   # TERM, INT e HUP viram um exit: sem isso o prazo estourado de quem roda este teste deixaria os `sleep` de mentira órfãos
BIN="$TMP/bin"; CTL="$TMP/ctl"; LOGD="$TMP/log"; RAN="$TMP/ran"; STATE="$TMP/state"; PUSHER="$TMP/pusher"; RH="$TMP/rhome"   # RH: a casa do «mini 16» do S12
mkdir -p "$BIN" "$CTL" "$LOGD" "$RAN" "$TMP/home" "$RH"
export HOME="$TMP/home" HQ64_STATE="$STATE" HQ64_REPO="$TMP/repo" HQ64_SANDBOX_EXEC="$BIN/sandbox-exec" HQ64_TASKPOLICY="$BIN/taskpolicy" HQ_SELFTEST_TIMEOUT=3
export HQ64_GRACA_S=0.1   # a espera antes de olhar o que ficou vivo no grupo é de 1 s de verdade; o selftest a encurta (só o teste da graça, S3c, usa a de verdade)
export HQ64_PULL_ESPERA_S=0.01   # a espera entre as tentativas do git fetch é de 10 s de verdade; sem isto cada caso de fetch que falha custaria 30 s
export HQ16_SSH="$TMP/nao-existe-ssh"   # nenhum caso fala com o mini 16 de verdade (no 64 o tailnet o alcança): um wrapper que chamasse o orquestrador real cairia em 16-ssh-falhou. O S12 troca por o ssh falso
export HQ16_ESPERA_S=0.05   # a espera entre as 3 tentativas do ssh é de 20 s de verdade: um wrapper que caísse no orquestrador real gastaria 40 s por chamada; assim a regressão falha rápido
unset MINI16_SSH HQ16_MOTOR HQ16_PRIORIDADE   # os padrões do orquestrador são o que o S12 mede: nada herdado de quem roda o selftest muda o alvo, o motor ou a prioridade
export GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL=/dev/null GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@t
export USER="${USER:-hq64-teste}" GC_CITY_PATH="$TMP/cidade-que-nao-existe" HQ64_SEGREDO=do-pai   # o motor limpa o ambiente do selftest (env -i): estas duas NÃO podem chegar lá
REALGIT="$(command -v git)"
mkfake() { sed -e "s|__CTL__|$CTL|g" -e "s|__LOG__|$LOGD|g" -e "s|__RAN__|$RAN|g" -e "s|__SCRATCH__|$STATE/scratch|g" -e "s|__REALGIT__|$REALGIT|g" -e "s|__NODE__|$TMP/node|g" -e "s|__RHOME__|$RH|g" > "$1"; chmod +x "$1"; }
# sandbox-exec falso: -p PERFIL cmd...; guarda o perfil que recebeu e EMULA a negação de escrita só na sonda (touch fora do scratch falha), a menos que $CTL/sbx.leaky exista
mkfake "$BIN/sandbox-exec" <<'EOF'
#!/bin/bash
[ "${1:-}" = "-p" ] || { echo "sandbox-exec falso: uso" >&2; exit 64; }
prof="$2"; shift 2
[ -e __CTL__/sbx.broken ] && { echo "sandbox-exec falso: quebrado" >&2; exit 1; }
echo "$*" >> __LOG__/sbx.calls; printf '%s' "$prof" > __LOG__/profile.last
allowed="$(printf '%s\n' "$prof" | sed -n 's/.*(allow file-write\* (subpath "\([^"]*\)").*/\1/p' | head -n 1)"
case "${1:-}" in
  */touch) case "${2:-}" in "$allowed"/*) ;; *) [ -e __CTL__/sbx.leaky ] || { [ -e __CTL__/sbx.loop ] && ln -s "$(basename "$2")" "$2"; [ -e __CTL__/sbx.noaccess ] && chmod 000 "$(dirname "$allowed")"; exit 1; } ;; esac ;;
esac
exec "$@"
EOF
mkfake "$BIN/taskpolicy" <<'EOF'
#!/bin/bash
[ -e __CTL__/tp.broken ] && { echo "taskpolicy falso: recusou" >&2; exit 71; }
echo "$*" >> __LOG__/taskpolicy.calls
[ "${1:-}" = "-b" ] || { echo "taskpolicy falso: só entendo -b" >&2; exit 64; }
shift; exec "$@"
EOF
mkfake "$BIN/nice" <<'EOF'
#!/bin/bash
echo "$*" >> __LOG__/nice.calls
[ "${1:-}" = -n ] && [ "${2:-}" = 10 ] || { echo "nice falso: só entendo -n 10" >&2; exit 64; }
shift 2; exec "$@"
EOF
# um selftest de mentira: fake_st <caminho relativo ao hq> (o corpo vem no stdin; __RAN__ vira a pasta de marcadores)
fake_st() { local f="$PUSHER/.gascity-gastown-hq/$1"; mkdir -p "$(dirname "$f")"; { printf '#!/bin/bash\n'; sed -e "s|__RAN__|$RAN|g" -e "s|__CTL__|$CTL|g" -e "s|__SCRATCH__|$STATE/scratch|g" -e "s|__SL_E__|$SL_E|g" -e "s|__SL_D__|$SL_D|g" -e "s|__USER__|$USER|g"; } > "$f"; chmod +x "$f"; }
begin_repo() {   # origin (bare) e pusher vazios; end_repo commita o que os fake_st puseram, empurra e clona para $TMP/repo (o que faz as vezes de ~/gt)
  rm -rf "$TMP/origin.git" "$TMP/repo" "$PUSHER"
  git init -q --bare "$TMP/origin.git" && git -C "$TMP/origin.git" symbolic-ref HEAD refs/heads/main
  git init -q "$PUSHER" && git -C "$PUSHER" symbolic-ref HEAD refs/heads/main && git -C "$PUSHER" remote add origin "$TMP/origin.git"
}
end_repo() {
  git -C "$PUSHER" add -A && git -C "$PUSHER" commit -q -m "${1:-mundo de mentira}" && git -C "$PUSHER" push -q origin main
  git clone -q "$TMP/origin.git" "$TMP/repo"
}
mk_repo() {
  begin_repo
  fake_st scripts/a-pass.selftest.sh <<'EOF'
echo x >> __RAN__/a-pass
exit 0
EOF
  fake_st scripts/b-fail.selftest.sh <<'EOF'
echo x >> __RAN__/b-fail
echo "falhou de proposito"
exit 1
EOF
  fake_st scripts/c-ambiente.selftest.sh <<'EOF'
echo x >> __RAN__/c-ambiente
exit 97
EOF
  fake_st scripts/d-prazo.selftest.sh <<'EOF'
echo x >> __RAN__/d-prazo
( trap '' TERM; exec sleep __SL_D__ ) &
sleep 60
EOF
  fake_st scripts/e-vaza.selftest.sh <<'EOF'
echo x >> __RAN__/e-vaza
sleep __SL_E__ &
exit 0
EOF
  fake_st scripts/f-flaky.selftest.sh <<'EOF'
echo x >> __RAN__/f-flaky
[ -e .flaky-mark ] && exit 0
touch .flaky-mark
exit 1
EOF
  # g-env sai 0 só se o ambiente é o contratado: HOME e TMPDIR dentro do scratch e graváveis, a árvore é o cwd, nada da cidade nem do pai, identidade git fixa
  fake_st scripts/g-env.selftest.sh <<'EOF'
S="__SCRATCH__"; bad=""
case "$HOME" in "$S"/*/home) ;; *) bad="$bad HOME=$HOME" ;; esac
[ -d "$HOME" ] && [ -w "$HOME" ] || bad="$bad HOME-nao-gravavel"
case "${TMPDIR:-}" in "$S"/*/tmp/*) ;; *) bad="$bad TMPDIR=${TMPDIR:-}" ;; esac
[ -d "${TMPDIR:-/nao}" ] && [ -w "${TMPDIR:-/nao}" ] || bad="$bad TMPDIR-nao-gravavel"
case "$PWD" in "$S"/*/tree/.gascity-gastown-hq) ;; *) bad="$bad PWD=$PWD" ;; esac
[ -z "${GC_CITY_PATH:-}" ] || bad="$bad GC_CITY_PATH"
[ -z "${HQ64_SEGREDO:-}" ] || bad="$bad HQ64_SEGREDO"
[ "${GIT_AUTHOR_NAME:-}" = gt ] && [ "${GIT_COMMITTER_EMAIL:-}" = gt@no ] || bad="$bad identidade-git"
[ "${USER:-}" = "__USER__" ] && [ "${LOGNAME:-}" = "__USER__" ] || bad="$bad USER/LOGNAME"
[ "${CI:-}" = 1 ] && [ "${PYTHONDONTWRITEBYTECODE:-}" = 1 ] && [ "${GIT_CONFIG_NOSYSTEM:-}" = 1 ] || bad="$bad CI/PYTHONDONTWRITEBYTECODE/GIT_CONFIG_NOSYSTEM"
case ":$PATH:" in *:/usr/bin:*:/usr/sbin:*) ;; *) bad="$bad PATH=$PATH" ;; esac
echo x >> __RAN__/g-env
[ -z "$bad" ] || { echo "$bad" > __RAN__/g-env.bad; exit 1; }
exit 0
EOF
  fake_st scripts/h-so-macos.selftest.sh <<'EOF'
echo x >> __RAN__/h-so-macos
exit 0
EOF
  printf '# a lista só-macOS que o nó respeita e o 64 NÃO tem\nscripts/h-so-macos.selftest.sh\n' > "$PUSHER/.gascity-gastown-hq/scripts/hetzner-mac-only.hq.txt"
  fake_st packs/town-deltas/assets/i-fundo.selftest.sh <<'EOF'
echo x >> __RAN__/i-fundo
exit 0
EOF
  fake_st scripts/j-nao-e.sh <<'EOF'
echo x >> __RAN__/j-nao-e
EOF
  fake_st scripts/k.selftest.sh.bak <<'EOF'
echo x >> __RAN__/k-bak
EOF
  end_repo
}
reset_state() { rm -rf "$STATE"; rm -f "$RAN"/* "$CTL"/* "$LOGD"/*.calls; }   # o estado do motor, os marcadores, os controles e os registros de chamada dos falsos (uma seção não herda os da outra)
runE() { OUT="$(tmo "${HQ64_TEST_PRAZO:-150}" "$PY" -I "$ENGINE" "$@" 2>"$TMP/err")"; RC=$?; ERR="$(cat "$TMP/err")"; SUM="$(printf '%s\n' "$OUT" | sed -n 's/^BALLAST-SUMMARY: //p' | tail -n 1)"; }
# runP <código python>: como runE, mas roda o código com o motor importado como `m` (argparse e sys já importados): para trocar UMA função do motor por um falso (o disparo do reteste que
# falha, a troca de estado que falha) sem pôr gatilho de teste no código de produção. O código termina com sys.exit(m.cmd_run(argparse.Namespace(...))) e o rc é o dele.
runP() { OUT="$(tmo "${HQ64_TEST_PRAZO:-150}" "$PY" -I -c 'import argparse, importlib.util, sys
spec = importlib.util.spec_from_file_location("hq64", sys.argv[1]); m = importlib.util.module_from_spec(spec); spec.loader.exec_module(m)
exec(sys.argv[2])' "$ENGINE" "$1" 2>"$TMP/err")"; RC=$?; ERR="$(cat "$TMP/err")"; SUM="$(printf '%s\n' "$OUT" | sed -n 's/^BALLAST-SUMMARY: //p' | tail -n 1)"; }
modo() { "$PY" -I -c 'import os, sys; print("%o" % (os.stat(sys.argv[1]).st_mode & 0o777))' "$1"; }   # as permissões (octal) de um caminho
# jj <json> <campo[.sub]>: um campo de um JSON dado; "<ausente>" quando o JSON ou o campo não existem. jf <campo>: o mesmo sobre o resumo da última rodada ($SUM)
jj() { "$PY" -I -c 'import json, sys
try:
    v = json.loads(sys.argv[1])
    for k in sys.argv[2].split("."):
        v = v[int(k)] if isinstance(v, list) else v[k]
except Exception:
    print("<ausente>"); sys.exit(0)
print(json.dumps(v) if isinstance(v, (list, dict, bool)) else ("null" if v is None else v))' "$1" "$2"; }
jf() { jj "$SUM" "$1"; }
ranlist() { ls "$RAN" | tr '\n' ' ' | sed 's/ $//'; }
# mascara <texto>: «sim» se a credencial da URL saiu mascarada (://***@github.com), «nao» se não. Função, e não um `case` dentro de $( ): o bash 3.2 do macOS fecha o $( no `)` do padrão e imprime o resto do comando como texto
mascara() { case "$1" in *'://***@github.com'*) echo sim ;; *) echo nao ;; esac; }
# helpers que mais de uma seção usa
alive() { ps -axo args= | grep -c "^sleep $1\$"; }   # quantos processos "sleep N" ainda vivem (a sobra que o selftest de mentira deixou; N é único desta execução)
nl() { if [ -f "$1" ]; then wc -l < "$1" | tr -d ' '; else echo 0; fi; }   # quantas execuções o selftest de mentira registrou (0 = nunca rodou)
newc() { git -C "$PUSHER" add -A && git -C "$PUSHER" commit -q -m "$1" && git -C "$PUSHER" push -q origin main; }
mk_mini() { begin_repo; fake_st scripts/a-pass.selftest.sh <<'EOF'
echo x >> __RAN__/a-pass
exit 0
EOF
end_repo; }

if quer S2; then
# ---------------------------------------------------------------------------------------------------------------------------------------------------------------
# S2 — recusas do preflight. "Sem prova de que o sandbox prende, de que a baixa prioridade existe e de que o HOME é legível" é o estado INERTE: rc 3, o resumo diz por quê e
# NENHUM selftest roda (quem roda código de builder sem sandbox roda com a rede e os arquivos da máquina).
mk_repo
reset_state; HQ64_SANDBOX_EXEC="$BIN/nao-existe" runE run
eq "S2 sem sandbox-exec: rc 3" 3 "$RC"; eq "S2 sem sandbox-exec: resultado" sem-sandbox "$(jf result)"; eq "S2 sem sandbox-exec: nenhum selftest rodou" "" "$(ranlist)"
reset_state; : > "$CTL/sbx.leaky"; runE run
eq "S2 sandbox que NÃO prende a escrita: rc 3" 3 "$RC"; eq "S2 sandbox que não prende: resultado" sandbox-nao-prende "$(jf result)"; eq "S2 sandbox que não prende: nenhum selftest rodou" "" "$(ranlist)"
eq "S2 a sonda não deixa arquivo fora do scratch" "" "$(ls -A "$STATE/scratch" 2>/dev/null)"
# o lugar de FORA que o stat não resolve não é «não foi criado»: o os.path.exists dá False para QUALQUER erro de stat e a sonda dizia «prende» (gate ga-yze28yr, low: a classe
# exists-colapsa-erro-de-stat). Só FileNotFoundError é ausente. (1) o falso deixa lá um elo para ele mesmo (o stat que segue elo dá ELOOP, o lstat vê a ENTRADA): o sandbox deixou criar algo fora,
# então não prende; (2) a pasta fica sem permissão no meio da sonda (o lstat mesmo falha, EACCES): «não sei», e sem prova de que prende nada roda.
reset_state; : > "$CTL/sbx.loop"; runE run
eq "S2 o lugar de fora tem um elo que o stat não resolve (ELOOP): é uma entrada que o sandbox deixou criar, sandbox-nao-prende (escrita-fora-passou), nunca «prende», e nada roda" "3 sandbox-nao-prende escrita-fora-passou " "$RC $(jf result) $(jf motivo) $(ranlist)"
eq "S2 ...e a sonda não deixa o elo para trás" "" "$(ls -A "$STATE/scratch" 2>/dev/null)"
if [ "$(id -u)" != 0 ]; then   # como root o chmod 000 não impede o stat
  reset_state; : > "$CTL/sbx.noaccess"; runE run; chmod -R u+rwX "$STATE/scratch" 2>/dev/null
  eq "S2 a sonda não consegue nem LER o lugar de fora (stat com EACCES): sandbox-nao-prende (escrita-fora-ilegivel), nunca «prende», e nada roda" "3 sandbox-nao-prende escrita-fora-ilegivel " "$RC $(jf result) $(jf motivo) $(ranlist)"
fi
reset_state; : > "$CTL/sbx.broken"; runE run
eq "S2 sandbox que nem deixa escrever DENTRO do scratch: sandbox-nao-prende (escrita-dentro-falhou), nada roda" "3 sandbox-nao-prende escrita-dentro-falhou " "$RC $(jf result) $(jf motivo) $(ranlist)"
# o prefixo INTEIRO tem de executar: um taskpolicy que recusa (rc 71) faria TODOS os selftests saírem iguais e a rodada ficaria «completa» com tudo vermelho
reset_state; : > "$CTL/tp.broken"; runE run
eq "S2 prefixo que não executa (taskpolicy recusa): prefixo-nao-roda (rc 3), nenhum selftest roda e nada vira vermelho de mentira" "3 prefixo-nao-roda prefixo-rc-71 " "$RC $(jf result) $(jf motivo) $(ranlist)"
reset_state; HQ64_BASH="$BIN/nao-existe" runE run
eq "S2 sem bash para os selftests: sem-bash (rc 3), nada roda" "3 sem-bash " "$RC $(jf result) $(ranlist)"
printf '#!/bin/bash\nexit 70\n' > "$BIN/bash-ruim"; chmod +x "$BIN/bash-ruim"
reset_state; HQ64_BASH="$BIN/bash-ruim" runE run
eq "S2 o bash que não executa um 'exit 0' sob o prefixo: prefixo-nao-roda (prefixo-rc-70), nada roda" "3 prefixo-nao-roda prefixo-rc-70 " "$RC $(jf result) $(jf motivo) $(ranlist)"
reset_state; HQ64_TASKPOLICY="$BIN/nao-existe" runE run
eq "S2 sem taskpolicy: rc 3" 3 "$RC"; eq "S2 sem taskpolicy: resultado" sem-taskpolicy "$(jf result)"; eq "S2 sem taskpolicy: nenhum selftest rodou" "" "$(ranlist)"
reset_state; HOME="" runE run
eq "S2 HOME vazio: rc 3" 3 "$RC"; eq "S2 HOME vazio: resultado" home-ilegivel "$(jf result)"; eq "S2 HOME vazio: nenhum selftest rodou" "" "$(ranlist)"
reset_state; HOME="/" runE run
eq "S2 HOME '/': resultado" home-ilegivel "$(jf result)"
reset_state; HOME="$TMP/nao-existe" runE run
eq "S2 HOME que não é pasta: resultado" home-ilegivel "$(jf result)"

# configuração torta recusa a rodada (rc 2) em vez de virar o padrão calado: vazio é o padrão, lixo não
for kv in HQ_SELFTESTS_JOBS=abc HQ_SELFTESTS_JOBS=0 HQ_SELFTEST_TIMEOUT=-5 HQ_SELFTESTS_BUDGET_S=1x HQ_SELFTEST_TIMEOUT=1234567890; do
  reset_state; tmo 60 env "$kv" "$PY" -I "$ENGINE" run > "$TMP/o" 2>"$TMP/err"; RC=$?; SUM="$(sed -n 's/^BALLAST-SUMMARY: //p' "$TMP/o" | tail -n 1)"
  eq "S2 $kv: rc 2, config-invalida e nada rodou" "2 config-invalida " "$RC $(jf result) $(ranlist)"
done
reset_state; tmo 60 "$PY" -I "$ENGINE" run --jobs 0 > "$TMP/o" 2>/dev/null; RC=$?
eq "S2 --jobs 0 também recusa (rc 2)" 2 "$RC"

fi
if quer S3; then
# ---------------------------------------------------------------------------------------------------------------------------------------------------------------
# S3 — uma rodada inteira no mundo de mentira. Os números saem DOS SELFTESTS DE MENTIRA, contados à mão: 9 *.selftest.sh (a-pass, b-fail, c-ambiente, d-prazo, e-vaza,
# f-flaky, g-env, h-so-macos, i-fundo); j-nao-e.sh e k.selftest.sh.bak NÃO são selftest. passam 5 (a, e, g, h, i), reprova 1 (b, nas duas tentativas), ambiente 1 (c, rc 97),
# prazo 1 (d), flaky 1 (f: reprova, passa na 2ª). Com os 2 retestes (b e f) são 11 execuções, cada uma sob `taskpolicy -b` e sob o sandbox.
mk_repo
reset_state; HQ_SELFTEST_TIMEOUT=2 runE run
eq "S3 rodada completa: rc 0 (selftest que reprova é dado, não falha da rodada)" 0 "$RC"
eq "S3 resultado" completo "$(jf result)"
eq "S3 total: os 9 *.selftest.sh, o da lista só-macOS e o do subdiretório incluídos" 9 "$(jf total)"
eq "S3 passaram" 5 "$(jf pass)"; eq "S3 reprovou" 1 "$(jf fail)"; eq "S3 ambiente (rc 97)" 1 "$(jf ambiente)"; eq "S3 prazo" 1 "$(jf timeout)"; eq "S3 flaky" 1 "$(jf flaky)"
eq "S3 quem reprovou" '["scripts/b-fail.selftest.sh"]' "$(jf fail_names)"
eq "S3 quem estourou o prazo" '["scripts/d-prazo.selftest.sh"]' "$(jf timeout_names)"
eq "S3 quem é flaky" '["scripts/f-flaky.selftest.sh"]' "$(jf flaky_names)"
eq "S3 o 64 roda o selftest da lista só-macOS" 1 "$(nl "$RAN/h-so-macos")"
eq "S3 acha selftest em subdiretório" 1 "$(nl "$RAN/i-fundo")"
eq "S3 o que não termina em .selftest.sh não roda (j-nao-e.sh, k.selftest.sh.bak)" "" "$(ls "$RAN" | grep -E '^(j-nao-e|k-bak)$')"
eq "S3 quem reprova roda UMA vez de novo (b: 2 execuções)" 2 "$(nl "$RAN/b-fail")"
eq "S3 o flaky também (f: 2 execuções)" 2 "$(nl "$RAN/f-flaky")"
eq "S3 ambiente (97) e prazo NÃO são reexecutados" "1 1" "$(nl "$RAN/c-ambiente") $(nl "$RAN/d-prazo")"
eq "S3 quem passa roda UMA vez (a: 1)" 1 "$(nl "$RAN/a-pass")"
eq "S3 o ambiente do selftest é o contratado (g-env saiu 0 e não deixou queixa)" "1 " "$(nl "$RAN/g-env") $(cat "$RAN/g-env.bad" 2>/dev/null)"
eq "S3 leitura do vazamento: 1 selftest deixou processo vivo" 1 "$(jf leaked)"
eq "S3 nome do vazamento (selftest:quantos)" '["scripts/e-vaza.selftest.sh:1"]' "$(jf leak_names)"
eq "S3 o processo que o e-vaza deixou foi morto" 0 "$(alive "$SL_E")"
eq "S3 o prazo mata o GRUPO inteiro (o filho do d-prazo, que ignora o TERM, também)" 0 "$(alive "$SL_D")"
eq "S3 cada execução de selftest passou por taskpolicy -b (11), mais as duas sondas do comando: a do prefixo e a do mktemp (2)" 13 "$(grep -c '^-b ' "$LOGD/taskpolicy.calls")"
eq "S3 cada execução de selftest passou pelo sandbox (11)" 11 "$(grep -c '\.selftest\.sh' "$LOGD/sbx.calls")"
P="$(cat "$LOGD/profile.last")"
has "S3 o perfil que o selftest recebeu prende a escrita no scratch da rodada" "(allow file-write* (subpath \"$STATE/scratch/" "$P"
has "S3 e nega a leitura das pastas do TCC do HOME real" "(deny file-read* (subpath \"$HOME/Documents\"))" "$P"
eq "S3 o scratch some no fim" "" "$(ls -A "$STATE/scratch" 2>/dev/null)"
SHA="$(git -C "$TMP/repo" rev-parse origin/main)"
eq "S3 o resumo diz a ponta testada (9 caracteres)" "${SHA:0:9}" "$(jf main)"
eq "S3 e o sha inteiro" "$SHA" "$(jf sha)"
eq "S3 o fetch deu certo" ok "$(jf pull)"
eq "S3 paralelismo padrão" 4 "$(jf jobs)"

# ---------------------------------------------------------------------------------------------------------------------------------------------------------------
# S3b — o paralelismo é o pedido. (1) dois selftests que só passam se o OUTRO começou enquanto eles esperam: rodam ao mesmo tempo. (2) três que se excluem por mkdir: com
# --jobs 1 nenhum colide. (3) o reteste usa METADE dos núcleos (4 → 2): três selftests que reprovam na 1ª e, na 2ª, só passam se no máximo 2 estão rodando.
begin_repo
for n in 1 2; do o=$((3 - n))
fake_st "scripts/p$n.selftest.sh" <<EOF
touch __RAN__/p$n.up; i=0
while [ ! -e __RAN__/p$o.up ] && [ \$i -lt 40 ]; do sleep 0.1; i=\$((i + 1)); done
[ -e __RAN__/p$o.up ]
EOF
done
end_repo
reset_state; runE run
eq "S3b rodam ao mesmo tempo (cada um viu o outro começar)" "2 0" "$(jf pass) $(jf fail)"
begin_repo
for n in 1 2 3; do
fake_st "scripts/q$n.selftest.sh" <<'EOF'
mkdir __RAN__/lock 2>/dev/null || { echo colisao; exit 1; }
sleep 0.6
rmdir __RAN__/lock
EOF
done
end_repo
reset_state; runE run --jobs 1
eq "S3b --jobs 1: um de cada vez (3 passam, nenhuma colisão) e o resumo diz jobs=1" "3 0 1" "$(jf pass) $(jf fail) $(jf jobs)"
begin_repo
for n in 1 2 3; do
fake_st "scripts/r$n.selftest.sh" <<'EOF'
me="$(basename "$0" .selftest.sh)"
if [ ! -e __RAN__/$me.first ]; then touch __RAN__/$me.first; exit 1; fi
touch __RAN__/$me.run; sleep 1; n=$(ls __RAN__/*.run | wc -l); rm -f __RAN__/$me.run
[ "$n" -le 2 ]
EOF
done
end_repo
reset_state; runE run
eq "S3b o reteste roda com metade dos núcleos (4 → 2): os 3 viram flaky, nenhum fica reprovado" "3 0 0" "$(jf flaky) $(jf fail) $(jf pass)"

# S3c — a tabela de rc de um selftest (a do item do nó): 0 passou · 97 ambiente · 124 e 137 prazo (não reprovam) · qualquer outro reprova. 5 selftests, contados à mão:
# r2 (exit 2) e r255 (exit 255) reprovam; r143 morre de TERM (143) e reprova; r124 (exit 124) e r137 (kill -9 em si mesmo) são prazo.
begin_repo
fake_st scripts/r2.selftest.sh <<'EOF'
exit 2
EOF
fake_st scripts/r255.selftest.sh <<'EOF'
exit 255
EOF
fake_st scripts/r143.selftest.sh <<'EOF'
kill -TERM $$
EOF
fake_st scripts/r124.selftest.sh <<'EOF'
exit 124
EOF
fake_st scripts/r137.selftest.sh <<'EOF'
kill -KILL $$
EOF
fake_st scripts/rcurto.selftest.sh <<'EOF'
sleep 0.3 &
exit 0
EOF
end_repo
reset_state; HQ64_GRACA_S=2 HQ_SELFTEST_TIMEOUT=5 runE run
eq "S3c total, passam, reprovam, prazo" "6 1 3 2" "$(jf total) $(jf pass) $(jf fail) $(jf timeout)"
eq "S3c um filho que acaba logo depois do selftest (0,3 s, dentro da graça) NÃO é vazamento" "0 []" "$(jf leaked) $(jf leak_names)"
eq "S3c reprovam: exit 2, exit 255 e morte por TERM" '["scripts/r143.selftest.sh", "scripts/r2.selftest.sh", "scripts/r255.selftest.sh"]' "$(jf fail_names)"
eq "S3c prazo: exit 124 e morte por KILL (137)" '["scripts/r124.selftest.sh", "scripts/r137.selftest.sh"]' "$(jf timeout_names)"

# S3d — ps ilegível NÃO é "ninguém vazou": o motor diz que não leu (leaked null, nome:?) e NÃO mata o que não conseguiu ver (estado inerte). O vazamento do e-vaza fica vivo
# (o trap deste teste o recolhe) — se o motor matasse às cegas, o `alive` abaixo daria 0.
begin_repo
fake_st scripts/e-vaza.selftest.sh <<'EOF'
echo x >> __RAN__/e-vaza
sleep __SL_E__ &
exit 0
EOF
end_repo
mkdir -p "$TMP/psfalso"; printf '#!/bin/bash\necho "ps: nao consegui ler" >&2\nexit 1\n' > "$TMP/psfalso/ps"; chmod +x "$TMP/psfalso/ps"
reset_state; PATH="$TMP/psfalso:$PATH" HQ_SELFTEST_TIMEOUT=2 HQ64_AMOSTRA_S=0.2 runE run
eq "S3d a rodada completa mesmo sem ler o ps" completo "$(jf result)"
eq "S3d leaked é null (não li), nunca 0" null "$(jf leaked)"
case "$(jf leak_names)" in *':?"'*) ok "S3d os nomes dizem :? (não sei quantos)" ;; *) bad "S3d os nomes dizem :?" "$(jf leak_names)" ;; esac
eq "S3d sem ler o ps o pico de memória é null (nunca 0) e as amostras cegas são contadas" "null 1" "$(jf peak_rss_mb) $([ "$(jf rss_cego)" -ge 1 ] 2>/dev/null && echo 1)"
eq "S3d o que não consegui ver NÃO foi morto" 1 "$(alive "$SL_E")"
ps -axo pid=,args= | awk -v a="sleep $SL_E" '{ p = $1; sub(/^ *[0-9]+ +/, ""); if ($0 == a) print p }' | xargs kill 2>/dev/null
printf '#!/bin/bash\necho "isto nao e saida de ps"\nexit 0\n' > "$TMP/psfalso/ps"; chmod +x "$TMP/psfalso/ps"
reset_state; PATH="$TMP/psfalso:$PATH" HQ_SELFTEST_TIMEOUT=2 HQ64_AMOSTRA_S=0.2 runE run
eq "S3d ps que sai 0 e imprime lixo também é 'não sei': o pico é null (nunca 0)" "completo null" "$(jf result) $(jf peak_rss_mb)"
ps -axo pid=,args= | awk -v a="sleep $SL_E" '{ p = $1; sub(/^ *[0-9]+ +/, ""); if ($0 == a) print p }' | xargs kill 2>/dev/null

fi
if quer S4; then
# ---------------------------------------------------------------------------------------------------------------------------------------------------------------
# S4 — o estado entre rodadas. Mundo "st": a (passa), b (reprova sempre), c (reprova se existir $CTL/c.fail), z (dorme 1 s). A linha de base é a da ÚLTIMA rodada completa na
# ponta do main: `last` (o sha), `failed` (quem reprovou) e `durations` (segundos de cada um). Os fakes anotam a ordem em que começam em $RAN/order.
begin_repo
fake_st scripts/a-pass.selftest.sh <<'EOF'
echo a >> __RAN__/order
exit 0
EOF
fake_st scripts/b-fail.selftest.sh <<'EOF'
echo b >> __RAN__/order
echo "falhou de proposito"
exit 1
EOF
fake_st scripts/c-muda.selftest.sh <<'EOF'
echo c >> __RAN__/order
[ -e __CTL__/c.fail ] && exit 1
exit 0
EOF
fake_st scripts/z-lento.selftest.sh <<'EOF'
echo z >> __RAN__/order
sleep 1
exit 0
EOF
end_repo
C1="$(git -C "$TMP/repo" rev-parse origin/main)"
reset_state; runE run --jobs 1
eq "S4 1ª rodada: completa, sem comparação (primeira), nenhuma falha NOVA" "completo primeira 0" "$(jf result) $(jf compare) $(jf new_fail_n)"
eq "S4 sem durations a ordem é a alfabética" "a b c z" "$(head -n 4 "$RAN/order" | tr '\n' ' ' | sed 's/ $//')"
eq "S4 grava a ponta da rodada (last)" "$C1" "$(cat "$STATE/last" 2>/dev/null)"
eq "S4 grava quem reprovou (failed)" "scripts/b-fail.selftest.sh" "$(cat "$STATE/failed" 2>/dev/null)"
# z dorme 1 s, mas sob carga o relógio de segundos inteiros mede MAIS (mini a load 65: b, que sai na hora, mediu >= z): o que se prova é que gravou um inteiro >= 1, não que mediu exatamente 1
eq "S4 grava a duração de cada um (durations: 4 linhas, z com >= 1 s)" "4 ok" "$(wc -l < "$STATE/durations" | tr -d ' ') $(awk -F'\t' '$1 == "scripts/z-lento.selftest.sh" { print ($2 ~ /^[0-9]+$/ && $2 >= 1) ? "ok" : "BAD:" $2 }' "$STATE/durations")"
NR1="$(ls "$STATE/rounds" | wc -l | tr -d ' ')"
rm -f "$RAN/order"; runE run
eq "S4 mesma ponta, sem --forcar: sem-novidade (rc 0)" "0 sem-novidade" "$RC $(jf result)"
eq "S4 sem-novidade não roda selftest nenhum" "" "$(ranlist)"
eq "S4 sem-novidade não cria pasta de rodada" "$NR1" "$(ls "$STATE/rounds" | wc -l | tr -d ' ')"
: > "$CTL/c.fail"; rm -f "$RAN/order"
# as durações da rodada anterior entram FIXAS (z lento, os outros iguais): as medidas de verdade oscilam com a carga (b mediu >= z no mini a load 65) e o que este caso prova é a ORDEM, que vem do arquivo
printf 'scripts/z-lento.selftest.sh\t90\nscripts/a-pass.selftest.sh\t1\nscripts/b-fail.selftest.sh\t1\nscripts/c-muda.selftest.sh\t1\n' > "$STATE/durations"
runE run --forcar --jobs 1
eq "S4 --forcar roda de novo na mesma ponta" completo "$(jf result)"
eq "S4 os mais lentos da rodada anterior primeiro" "z a b c" "$(head -n 4 "$RAN/order" | tr '\n' ' ' | sed 's/ $//')"
eq "S4 falha NOVA = reprovou agora e não estava na última rodada completa (c)" "ok 1" "$(jf compare) $(jf new_fail_n)"
eq "S4 e diz quem" '["scripts/c-muda.selftest.sh"]' "$(jf new_fail)"
eq "S4 a linha de base anda: failed agora tem b e c" "scripts/b-fail.selftest.sh scripts/c-muda.selftest.sh" "$(tr '\n' ' ' < "$STATE/failed" | sed 's/ $//')"
runE run --forcar
eq "S4 quem já reprovava na rodada anterior não é falha nova" "0 []" "$(jf new_fail_n) $(jf new_fail)"
rm -f "$CTL/c.fail"
fake_st scripts/n-novo.selftest.sh <<'EOF'
echo n >> __RAN__/order
exit 0
EOF
newc "selftest novo"
C2="$(git -C "$PUSHER" rev-parse HEAD)"
rm -f "$RAN/order"; runE run --jobs 1
eq "S4 ponta nova (o fetch trouxe): roda; o selftest SEM duração conhecida vai primeiro" "$C2 n z a b c" "$(jf sha) $(head -n 5 "$RAN/order" | tr '\n' ' ' | sed 's/ $//')"
eq "S4 o c voltou a passar: sai da lista de reprovados" "scripts/b-fail.selftest.sh" "$(cat "$STATE/failed")"
BEFORE="$(cat "$STATE/last"; cat "$STATE/failed"; cat "$STATE/durations")"
runE run --sha "${C1:0:9}"
eq "S4 --sha testa ESSA árvore (a de 4 selftests, sem o novo), 9 caracteres bastam" "$C1 4" "$(jf sha) $(jf total)"
eq "S4 rodada com --sha diz que é fixada" true "$(jf fixado)"
eq "S4 rodada com --sha NÃO move a linha de base (last, failed, durations)" "$BEFORE" "$(cat "$STATE/last"; cat "$STATE/failed"; cat "$STATE/durations")"
runE run --sha "$C2"
eq "S4 --sha IGUAL à ponta da linha de base roda (uma rodada fixada nunca vira sem-novidade)" "completo true" "$(jf result) $(jf fixado)"
runE run --sha 0000000000000000000000000000000000000000
eq "S4 --sha que o clone não tem: sha-ausente (rc 3), nada roda" "3 sha-ausente" "$RC $(jf result)"
for ruim in xyz --foo 12345 ""; do runE run "--sha=$ruim"; eq "S4 --sha '$ruim' é recusado (rc 2, config-invalida)" "2 config-invalida" "$RC $(jf result)"; done

# S4b — o histórico (results.jsonl: uma linha por desfecho, o formato das linhas que o nó guarda) e a pasta de cada rodada (rounds/<id>/: results.tsv, summary.json e o log de quem
# NÃO passou — só o de quem não passou).
runE run --forcar --jobs 4
RID="$(jf round)"
LAST="$(tail -n 1 "$STATE/results.jsonl")"
SUM="$LAST"
eq "S4b results.jsonl: item, host e desfecho da última linha" "hq-selftests mini64 completo" "$("$PY" -I -c 'import json,sys; d=json.loads(sys.argv[1]); print(d["item"], d["host"], d["summary"]["result"])' "$LAST")"
eq "S4b e o run bate com o da rodada" "$RID" "$("$PY" -I -c 'import json,sys; print(json.loads(sys.argv[1])["run"])' "$LAST")"
case "$("$PY" -I -c 'import json,sys; print(json.loads(sys.argv[1])["ts"])' "$LAST")" in 20[0-9][0-9]-[01][0-9]-[0-3][0-9]T[0-2][0-9]:[0-5][0-9]:[0-6][0-9][+-][0-9][0-9][0-9][0-9]) ok "S4b o ts é o do nó (AAAA-MM-DDTHH:MM:SS+0000)" ;; *) bad "S4b o ts" "$LAST" ;; esac
RD="$STATE/rounds/$RID"
eq "S4b results.tsv: b reprovou (rc 1) e a coluna do veredito" "scripts/b-fail.selftest.sh	1	0	fail" "$(grep 'b-fail' "$RD/results.tsv" | cut -f1-2,4 | sed 's/\t1\t/\t1\t0\t/')"
eq "S4b o resumo da rodada está em summary.json" completo "$("$PY" -I -c 'import json,sys; print(json.load(open(sys.argv[1]))["result"])' "$RD/summary.json")"
has "S4b o log de quem reprovou fica (a saída do b)" "falhou de proposito" "$(cat "$RD/logs/scripts_b-fail.selftest.sh.log" 2>/dev/null)"
has "S4b e o do reteste também (.retry)" "falhou de proposito" "$(cat "$RD/logs/scripts_b-fail.selftest.sh.retry.log" 2>/dev/null)"
[ ! -e "$RD/logs/scripts_a-pass.selftest.sh.log" ] && ok "S4b o log de quem passou NÃO fica" || bad "S4b o log de quem passou NÃO fica" "$(ls "$RD/logs")"

fi
if quer S4c; then
# ---------------------------------------------------------------------------------------------------------------------------------------------------------------
# S4c — o git e o disco dizem "não" de formas diferentes, e cada uma tem o seu desfecho (rc 3, nada roda, o resumo diz qual): fetch que falha NÃO para a rodada (código velho não
# é código errado: pull=falhou); sem origin/main = sem-main; git que não executa = git-falhou; repo que não se acha = repo-ilegivel; clone e checkout que falham; sem nenhum
# selftest; árvore sem scripts/; pasta que não abre na listagem (uma lista parcial NUNCA vale); estado que não grava (a ponta não anda).
REALGIT="$(command -v git)"
mkfake "$BIN/git-ruim" <<'EOF'
#!/bin/bash
REAL=__REALGIT__
case "${FAKE_GIT_MODE:-}" in
  clone)    for a; do [ "$a" = clone ] && { echo "fatal: clone de mentira" >&2; exit 128; }; done ;;
  clone-tree) for a; do [ "$a" = --shared ] && { echo "fatal: clone --shared de mentira" >&2; exit 128; }; done ;;
  checkout) for a; do [ "$a" = checkout ] && { echo "fatal: checkout de mentira" >&2; exit 128; }; done ;;
  chmod)    "$REAL" "$@"; rc=$?; prev=""; root=""; co=0
            for a; do [ "$prev" = -C ] && root="$a"; [ "$a" = checkout ] && co=1; prev="$a"; done
            [ "$co" = 1 ] && [ "$rc" = 0 ] && chmod 000 "$root/.gascity-gastown-hq/packs"
            exit $rc ;;
esac
exec "$REAL" "$@"
EOF
mk_mini
git -C "$TMP/repo" remote set-url origin "$TMP/nao-existe.git"
reset_state; runE run
eq "S4c fetch que falha NÃO para a rodada (código velho não é código errado): pull=falhou" "completo falhou 1" "$(jf result) $(jf pull) $(jf total)"
has "S4c o motivo do fetch vai para o stderr" "git fetch falhou" "$ERR"
rm -rf "$TMP/solo"; git init -q "$TMP/solo"; mkdir -p "$TMP/solo/.gascity-gastown-hq/scripts"; printf '#!/bin/bash\nexit 0\n' > "$TMP/solo/.gascity-gastown-hq/scripts/a.selftest.sh"
git -C "$TMP/solo" add -A; git -C "$TMP/solo" commit -q -m solo
reset_state; HQ64_REPO="$TMP/solo" runE run
eq "S4c repositório sem origin/main: sem-main (rc 3)" "3 sem-main" "$RC $(jf result)"
mk_mini; reset_state; HQ64_GIT="$TMP/nao-existe" runE run
eq "S4c git que não executa: git-falhou (e NÃO sem-main), pull=falhou" "3 git-falhou falhou" "$RC $(jf result) $(jf pull)"
reset_state; HQ64_REPO="" runE run
eq "S4c repositório que não se acha: repo-ilegivel" "3 repo-ilegivel" "$RC $(jf result)"
begin_repo; mkdir -p "$PUSHER/.gascity-gastown-hq/scripts"; echo x > "$PUSHER/.gascity-gastown-hq/scripts/README"; end_repo
reset_state; runE run
eq "S4c árvore sem nenhum selftest: sem-testes" "3 sem-testes" "$RC $(jf result)"
begin_repo; mkdir -p "$PUSHER/.gascity-gastown-hq/docs"; printf '#!/bin/bash\nexit 0\n' > "$PUSHER/.gascity-gastown-hq/docs/a.selftest.sh"; end_repo
reset_state; runE run
eq "S4c árvore sem scripts/: arvore-sem-scripts" "3 arvore-sem-scripts" "$RC $(jf result)"
# a árvore da rodada lê os objetos de uma cópia persistente FORA do scratch (alternates; ga-svly3kb.2.5.1) e essa cópia não compartilha inode com o repositório de produção: o sandbox deixa
# gravar em tudo o que está DENTRO do scratch, e um objeto ligado por hardlink a ~/gt seria gravável por esse caminho; um objeto emprestado de dentro do scratch também seria. O selftest de
# mentira confere as três coisas na árvore DA RODADA: o alternates existe, aponta para fora do scratch, e cada objeto de lá tem contagem de links 1 (só da cópia).
begin_repo
fake_st scripts/a-links.selftest.sh <<'EOF'
alt=$(cat ../.git/objects/info/alternates 2>/dev/null) || { echo "a árvore não tem alternates" > __RAN__/links-ruim; exit 1; }
case "$alt" in __SCRATCH__/*) echo "os objetos emprestados estão dentro do scratch: $alt" > __RAN__/links-ruim; exit 1 ;; esac
n=0
for f in "$alt"/*/*; do
  [ -f "$f" ] || continue
  n=$((n + 1))
  [ "$(ls -ld "$f" | awk '{print $2}')" = 1 ] || { echo "objeto compartilhado: $f" > __RAN__/links-ruim; exit 1; }
done
[ "$n" -gt 0 ] || { echo "nenhum objeto solto para medir" > __RAN__/links-vazio; exit 1; }
EOF
end_repo
reset_state; runE run
eq "S4c a árvore da rodada empresta objetos de fora do scratch e nenhum é compartilhado com o repositório de produção (link count 1)" "completo 1 0" "$(jf result) $(jf pass) $(jf fail)"
mk_repo
reset_state; HQ64_GIT="$BIN/git-ruim" FAKE_GIT_MODE=clone runE run
eq "S4c clone que falha (a semeadura da cópia persistente é um clone): cache-falhou, nada roda" "3 cache-falhou " "$RC $(jf result) $(ranlist)"
[ ! -e "$STATE/repo-cache.git" ] && [ ! -e "$STATE/repo-cache.git.semeando" ] && ok "S4c ...e nenhuma cópia pela metade fica no lugar da boa" || bad "S4c ...e nenhuma cópia pela metade fica no lugar da boa" "$(ls -A "$STATE")"
reset_state; HQ64_GIT="$BIN/git-ruim" FAKE_GIT_MODE=clone-tree runE run
eq "S4c clone da árvore (--shared) que falha com a cópia boa: clone-falhou, nada roda" "3 clone-falhou " "$RC $(jf result) $(ranlist)"
reset_state; HQ64_GIT="$BIN/git-ruim" FAKE_GIT_MODE=checkout runE run
eq "S4c checkout que falha: checkout-falhou, nada roda" "3 checkout-falhou " "$RC $(jf result) $(ranlist)"
if [ "$(id -u)" != 0 ]; then   # como root o chmod 000 não impede a leitura: o caso não existe
  reset_state; HQ64_GIT="$BIN/git-ruim" FAKE_GIT_MODE=chmod runE run
  eq "S4c pasta que não abre na listagem: listagem-falhou (lista parcial NUNCA vale), nada roda" "3 listagem-falhou " "$RC $(jf result) $(ranlist)"
  eq "S4c ...e o scratch some mesmo com a pasta sem permissão" "" "$(ls -A "$STATE/scratch")"
fi
mk_mini
reset_state; mkdir -p "$STATE/durations"; runE run
eq "S4c durations que é uma pasta: gravacao-falhou (rc 3) e a ponta NÃO anda" "3 gravacao-falhou " "$RC $(jf result) $(cat "$STATE/last" 2>/dev/null)"
eq "S4c ...e não deixa pasta de rodada pela metade (o summary.json diria completo)" "" "$(ls "$STATE/rounds" 2>/dev/null)"
reset_state; mkdir -p "$STATE/last"; runE run
eq "S4c last que é uma pasta: gravacao-falhou também (não é sem-novidade nem completo)" "3 gravacao-falhou" "$RC $(jf result)"
eq "S4c ...e não sobra .tmp da linha de base (o durations e o failed já tinham sido preparados)" "" "$(ls "$STATE"/*.tmp 2>/dev/null)"
reset_state; mkdir -p "$STATE/rounds/RID-TESTE/results.tsv"; HQ64_RUN_ID=RID-TESTE runE run
eq "S4c falha DEPOIS de criar a pasta da rodada (o results.tsv dela é uma pasta): gravacao-falhou, e a pasta pela metade é apagada" "3 gravacao-falhou nao " "$RC $(jf result) $([ -e "$STATE/rounds/RID-TESTE" ] && echo sim || echo nao) $(cat "$STATE/last" 2>/dev/null)"
reset_state; : > "$TMP/arquivo-no-lugar-da-pasta"; HQ64_STATE="$TMP/arquivo-no-lugar-da-pasta/estado" runE run
eq "S4c pasta de estado que não dá para criar (há um arquivo no caminho): trava-ilegivel (rc 3), nada roda" "3 trava-ilegivel " "$RC $(jf result) $(ranlist)"
reset_state; mkdir -p "$STATE/results.jsonl"; runE run
eq "S4c histórico que não grava: rc 3 e a ponta NÃO anda (a rodada não conta como feita)" "3 " "$RC $(cat "$STATE/last" 2>/dev/null)"
has "S4c ...mas o resumo saiu no stdout" '"result": "completo"' "$OUT"
# a troca do estado que falha DEPOIS de a linha «completo» já ter saído (e entrado no histórico): o desfecho de verdade é outra linha, a ÚLTIMA, que o wrapper lê para o assunto do mail; sem ela o
# mail dizia «hq-selftests 64: completo» de uma rodada que «NÃO completou» e o histórico ficava com rc 0 (gate ga-yze28yr, medium). O falso troca UMA função do motor, sem gatilho no código.
reset_state
runP 'm.trocar_estado = lambda trocas: "OSError: troca simulada pelo selftest"
sys.exit(m.cmd_run(argparse.Namespace(jobs=None, budget_s=None, per_test_s=None, sha=None, forcar=False)))'
eq "S4c troca do estado que falha: rc 3, e a ÚLTIMA linha de resumo é troca-falhou (não «completo»)" "3 troca-falhou" "$RC $(jf result)"
eq "S4c ...as duas linhas saíram, na ordem: completo e depois troca-falhou" "completo troca-falhou" "$(printf '%s\n' "$OUT" | sed -n 's/^BALLAST-SUMMARY: .*"result": "\([a-z-]*\)".*/\1/p' | tr '\n' ' ' | sed 's/ $//')"
eq "S4c ...o histórico termina na linha troca-falhou com rc 3" "troca-falhou 3" "$("$PY" -I -c 'import json, sys; d = json.loads(sys.argv[1]); print(d["summary"]["result"], d["rc"])' "$(tail -n 1 "$STATE/results.jsonl")")"
eq "S4c ...e a ponta NÃO anda (last não existe)" "" "$(ls "$STATE/last" 2>/dev/null)"
eq "S4c ...e a linha troca-falhou carrega os campos da rodada (o diagnóstico não perde os números)" "1 troca simulada" "$(jf total) $(jf erro | sed 's/^OSError: //; s/ pelo selftest$//')"
if [ "$(id -u)" != 0 ]; then   # como root o chmod 000 não impede a leitura
  begin_repo
  fake_st scripts/b-fail.selftest.sh <<'EOF'
[ -e __CTL__/b.ok ] && exit 0
exit 1
EOF
  end_repo
  reset_state; runE run
  chmod 000 "$STATE/failed"; : > "$CTL/b.ok"; runE run --forcar
  chmod 600 "$STATE/failed"
  eq "S4c failed que existe e não abre: compare=indisponivel, nenhuma falha nova inventada e a linha de base de falhas NÃO é sobrescrita (o b agora passa e ela continua com o b)" "indisponivel 0 scripts/b-fail.selftest.sh" "$(jf compare) $(jf new_fail_n) $(cat "$STATE/failed")"
  # o que andou e o que não andou (gate ga-yze28yr, low): só o failed fica; durations e last andam. A rodada diz isso no stderr (o .err que o runbook manda ler), para não ser só um campo no .out
  has "S4c ...e o stderr diz que o failed não abriu, que new_fail é desconhecido e que só o failed ficou" "compare=indisponivel: o failed da rodada anterior não abre, new_fail é desconhecido e só o failed NÃO foi reescrito" "$ERR"
  eq "S4c ...enquanto durations e last andaram (a rodada completou: só a comparação não valeu)" "ok 1" "$([ -s "$STATE/durations" ] && echo ok) $(wc -l < "$STATE/last" | tr -d ' ')"
fi
mk_mini; reset_state
for i in $(seq 1 35); do mkdir -p "$STATE/rounds/20000101T0000$(printf '%02d' "$i")Z-1"; done
runE run
eq "S4c as pastas de rodada são podadas: ficam as 30 mais novas (a nova e as 29 mais novas das velhas)" "30 nao sim" "$(ls "$STATE/rounds" | wc -l | tr -d ' ') $([ -e "$STATE/rounds/20000101T000006Z-1" ] && echo sim || echo nao) $([ -e "$STATE/rounds/20000101T000007Z-1" ] && echo sim || echo nao)"

fi
if quer S5; then
# ---------------------------------------------------------------------------------------------------------------------------------------------------------------
# S5 — a rodada e o mundo em volta. Instância única (flock: morre com o dono); sobra de rodada morta (só o que tem a marca da rodada); janela estourada = incompleto, e
# incompleto NÃO move a linha de base; selftest que não consegui nem disparar nunca vira "passou"; TERM no meio da rodada mata os grupos, apaga o scratch e solta a trava.
# o teto de tamanho de UM arquivo (RLIMIT_FSIZE, o do heavy-guard na classe selftest): HQ64_FSIZE_MB troca os 512 MB por 1 só para o teste não escrever meio giga. O grande grava 3 MB e
# o kernel o mata no 1º MB (SIGXFSZ, rc 153): reprovado, e o marcador do fim NÃO aparece. Sem a troca (512 MB) o mesmo selftest passa: o teto é o que reprova, não o selftest.
begin_repo
fake_st scripts/grande.selftest.sh <<'EOF'
dd if=/dev/zero of=arquivo-grande bs=1048576 count=3 2>/dev/null || exit 1
echo x >> __RAN__/grande-terminou
EOF
end_repo
reset_state; HQ64_FSIZE_MB=1 runE run
eq "S5 arquivo maior que o teto: o kernel mata o selftest (reprovado) e ele não chega ao fim" "completo 1 0" "$(jf result) $(jf fail) $(nl "$RAN/grande-terminou")"
reset_state; runE run
eq "S5 ...e sem o teto de 1 MB (os 512 de verdade) o mesmo selftest passa" "completo 0 1" "$(jf result) $(jf fail) $(nl "$RAN/grande-terminou")"
# o motor pode ter herdado um limite DURO menor que o teto pedido: subir o limite duro é proibido, então o teto desce até ele (senão NENHUM selftest dispararia)
mk_mini; reset_state
OUT="$(bash -c 'ulimit -f 4096; exec "$@"' _ "$PY" -I "$ENGINE" run 2>"$TMP/err")"; RC=$?; SUM="$(printf '%s\n' "$OUT" | sed -n 's/^BALLAST-SUMMARY: //p' | tail -n 1)"
eq "S5 limite duro herdado menor que o teto: a rodada roda (o teto desce até ele)" "0 completo 1" "$RC $(jf result) $(jf pass)"
# TERM na fase do RETESTE: o reteste pela metade nunca vira linha de base
begin_repo
fake_st scripts/a-refaz.selftest.sh <<'EOF'
if [ ! -e .refeito ]; then touch .refeito; exit 1; fi
echo x >> __RAN__/retry-rodando
sleep 30
EOF
end_repo
reset_state
"$PY" -I "$ENGINE" run --jobs 1 > "$TMP/o" 2> "$TMP/err" & EP=$!
for i in $(seq 1 300); do [ -e "$RAN/retry-rodando" ] && break; sleep 0.1; done
kill -TERM "$EP"; wait "$EP"; RC=$?; SUM="$(sed -n 's/^BALLAST-SUMMARY: //p' "$TMP/o" | tail -n 1)"
eq "S5 TERM na fase do reteste: rc 143, interrompido, e a linha de base NÃO anda" "143 interrompido " "$RC $(jf result) $(ls "$STATE/last" "$STATE/failed" "$STATE/durations" 2>/dev/null)"
mk_mini
reset_state; mkdir -p "$STATE"
"$PY" -I -c 'import fcntl, os, sys, time
fd = os.open(sys.argv[1], os.O_RDWR | os.O_CREAT, 0o644); fcntl.flock(fd, fcntl.LOCK_EX); open(sys.argv[2], "w").close(); time.sleep(60)' "$STATE/lock" "$TMP/holder.up" &
HOLDER=$!
for i in $(seq 1 300); do [ -e "$TMP/holder.up" ] && break; sleep 0.1; done
runE run
eq "S5 trava ocupada: rc 4, ocupado, nada rodou" "4 ocupado " "$RC $(jf result) $(ranlist)"
kill "$HOLDER" 2>/dev/null; wait "$HOLDER" 2>/dev/null
runE run
eq "S5 o dono da trava morreu: a trava está livre e a rodada roda" "0 completo" "$RC $(jf result)"
reset_state; mkdir -p "$STATE/scratch/20200101T000000Z-1/home" "$STATE/scratch/alheia"
echo "hq-selftests-64 20200101T000000Z-1" > "$STATE/scratch/20200101T000000Z-1/.hq64-scratch"; touch "$STATE/scratch/20200101T000000Z-1/home/x"; echo meu > "$STATE/scratch/alheia/arquivo"
runE run
eq "S5 sobra de rodada que morreu (tem a marca) é varrida na partida" no "$([ -e "$STATE/scratch/20200101T000000Z-1" ] && echo sim || echo no)"
eq "S5 pasta sem a marca NÃO é apagada" meu "$(cat "$STATE/scratch/alheia/arquivo" 2>/dev/null)"
has "S5 e o stderr diz que não apagou" "não é um scratch" "$ERR"
begin_repo
fake_st scripts/a-lento.selftest.sh <<'EOF'
echo x >> __RAN__/a-lento
sleep 2
EOF
fake_st scripts/b-depois.selftest.sh <<'EOF'
echo x >> __RAN__/b-depois
EOF
end_repo
reset_state; runE run --jobs 1 --budget-s 1
eq "S5 janela estourada: incompleto (rc 3), 1 de 2 feitos, o que não começou NÃO roda" "3 incompleto 1 2 a-lento" "$RC $(jf result) $(jf feitos) $(jf total) $(ranlist)"
eq "S5 rodada incompleta NÃO move a linha de base" "" "$(ls "$STATE/last" "$STATE/failed" "$STATE/durations" 2>/dev/null)"
# a janela vale também para o RETESTE dos reprovados (gate ga-yze28yr, medium): o `float("inf")` deixava o reteste começar selftest novo depois dela, e uma rodada de ~660 selftests sob o Seatbelt
# passaria do fim da janela sem ninguém saber. Um reprovado que não pôde ser refeito (a janela fechou, ou o disparo falhou) NÃO vira «reprovou duas vezes» na linha de base: a rodada é incompleta e
# o resumo diz quem ficou sem reteste. Mundo: a-lento (2 s, passa) fecha a janela de 1 s antes do reteste do b-reprova.
begin_repo
fake_st scripts/a-lento.selftest.sh <<'EOF'
sleep 2
EOF
fake_st scripts/b-reprova.selftest.sh <<'EOF'
echo x >> __RAN__/b-reprova
exit 1
EOF
end_repo
reset_state; runE run --budget-s 1
eq "S5 a janela fecha ANTES do reteste: incompleto (rc 3), 1 reprovado sem reteste, e o reteste não começou (o b roda UMA vez)" "3 incompleto 1 1" "$RC $(jf result) $(jf reteste_pendentes) $(nl "$RAN/b-reprova")"
eq "S5 ...o resumo diz QUEM ficou sem reteste" '["scripts/b-reprova.selftest.sh"]' "$(jf reteste_nomes)"
eq "S5 ...e a linha de base não anda" "" "$(ls "$STATE/last" "$STATE/failed" "$STATE/durations" 2>/dev/null)"
reset_state; runE run
eq "S5 o mesmo mundo com a janela de verdade completa, COM o reteste (o b roda 2 vezes)" "0 completo 2" "$RC $(jf result) $(nl "$RAN/b-reprova")"
reset_state
runP 'orig = m.iniciar; vistos = []
def iniciar(cfg, rod, rel):
    if "b-reprova" in rel and rel in vistos:
        return None   # a 2ª vez que o b é disparado é o reteste: o fork recusado
    vistos.append(rel)
    return orig(cfg, rod, rel)
m.iniciar = iniciar
sys.exit(m.cmd_run(argparse.Namespace(jobs=None, budget_s=None, per_test_s=None, sha=None, forcar=False)))'
eq "S5 reprovado cujo RETESTE não consegui disparar: incompleto (rc 3), nunca «reprovou duas vezes» na linha de base" "3 incompleto 1 1|" "$RC $(jf result) $(jf reteste_pendentes) $(jf nao_disparados)|$(ls "$STATE/failed" 2>/dev/null)"
# a limpeza do fim da rodada roda FORA do sandbox sobre uma pasta que o selftest escreve: (1) o chmod não segue elo (um link para uma pasta de FORA do scratch não muda a permissão dela: revisão de
# segurança do push e o low do gate); (2) a marca que autoriza apagar mora dentro dessa pasta, e um selftest que a apaga não impede a limpeza (o motor CRIOU a pasta: a marca só decide sobre a que
# sobrou de OUTRA rodada)
mkdir -p "$TMP/fora-do-scratch"; chmod 755 "$TMP/fora-do-scratch"
begin_repo
fake_st scripts/a-elo.selftest.sh <<'EOF'
ln -s "$(cat __CTL__/elo.alvo)" "$HOME/elo-para-fora"
EOF
end_repo
reset_state; printf '%s' "$TMP/fora-do-scratch" > "$CTL/elo.alvo"; runE run
eq "S5 a limpeza do scratch não muda a permissão do que um elo aponta (pasta de fora): continua 755, e o scratch some" "completo|755|" "$(jf result)|$(modo "$TMP/fora-do-scratch")|$(ls -A "$STATE/scratch" 2>/dev/null)"
begin_repo
fake_st scripts/a-apaga-marca.selftest.sh <<'EOF'
rm -f "$HOME/../.hq64-scratch"
EOF
end_repo
reset_state; runE run
eq "S5 selftest que apaga a marca do scratch: a limpeza do fim da rodada apaga mesmo assim" "completo|" "$(jf result)|$(ls -A "$STATE/scratch" 2>/dev/null)"
reset_state; mkdir -p "$STATE/scratch/RID-ALHEIO/home"; echo meu > "$STATE/scratch/RID-ALHEIO/arquivo"; HQ64_RUN_ID=RID-ALHEIO runE run
eq "S5 pasta que JÁ existia com o id da rodada (sem a marca): scratch-ilegivel, e a pasta alheia NÃO é apagada (o motor não a criou)" "3 scratch-ilegivel meu" "$RC $(jf result) $(cat "$STATE/scratch/RID-ALHEIO/arquivo" 2>/dev/null)"
# o motor lê o log do selftest FORA do sandbox (cauda_do_log), num caminho que o selftest escreve: trocá-lo por um elo para um arquivo de fora, ou por um FIFO, não pode fazer o motor copiar o arquivo
# para a pasta da rodada (leitura que segue elo, sem sandbox: o que o macOS protege com o TCC) nem prender a rodada num open que nunca volta (revisão de segurança do push)
printf 'SEGREDO-DE-FORA-DO-SCRATCH\n' > "$TMP/segredo.txt"
begin_repo
fake_st scripts/a-elo-log.selftest.sh <<'EOF'
for f in "$HOME"/../out/*.log; do rm -f "$f"; ln -s "$(cat __CTL__/segredo.alvo)" "$f"; done
exit 1
EOF
end_repo
reset_state; printf '%s' "$TMP/segredo.txt" > "$CTL/segredo.alvo"; runE run
eq "S5 selftest que troca o próprio log por um elo para um arquivo de FORA: a rodada completa e o motor NÃO copia o arquivo para a pasta da rodada" "completo|0" "$(jf result)|$(cat "$STATE"/rounds/*/logs/* 2>/dev/null | grep -c SEGREDO-DE-FORA)"
begin_repo
fake_st scripts/a-fifo-log.selftest.sh <<'EOF'
for f in "$HOME"/../out/*.log; do rm -f "$f"; mkfifo "$f"; done
exit 1
EOF
end_repo
reset_state; HQ64_TEST_PRAZO=40 runE run
eq "S5 selftest que troca o próprio log por um FIFO (o open de leitura ficaria preso para sempre): a rodada termina, não trava" "0 completo" "$RC $(jf result)"
# a mesma classe na própria limpeza (a varredura do arquivo inteiro achou): o os.path.lexists dá False para QUALQUER erro de stat, e a limpeza respondia True («sumiu») por não ter visto
if [ "$(id -u)" != 0 ]; then   # como root o chmod 000 não impede o stat
  mkdir -p "$TMP/base-sem-x/scratch-x"; chmod 000 "$TMP/base-sem-x"
  runP "print(m.remover_scratch_de('$TMP/base-sem-x', '$TMP/base-sem-x/scratch-x'))"
  chmod 755 "$TMP/base-sem-x"
  eq "S5 scratch que o stat não alcança (a pasta de scratches ficou sem permissão): a limpeza diz False («sobrou»), nunca True («sumiu») por não ter visto" "False" "$OUT"
  has "S5 ...e o stderr diz que não conseguiu ver" "não consegui ver" "$ERR"
fi
# ...e DEPOIS do rmtree: o falso responde «está lá» na 1ª vez e «não consegui ver» na 2ª, e o rmtree não apaga nada: sobrou, nunca sumiu
mkdir -p "$TMP/u-base/u-s"
runP "n = []
m.existe = lambda p: (n.append(p) or (True if len(n) == 1 else None))
m.shutil.rmtree = lambda *a, **k: None
print(m.remover_scratch_de('$TMP/u-base', '$TMP/u-base/u-s', exige_marca=False))"
eq "S5 o stat não deixa ver o scratch DEPOIS do rmtree: a limpeza diz False («sobrou»), nunca True" "False" "$OUT"
has "S5 ...e o stderr diz que sobrou" "sobrou" "$ERR"
# cauda_do_log só copia ARQUIVO COMUM: um dispositivo (/dev/null abre, o seek funciona e a leitura volta vazia) não é copiado; o controle é um arquivo comum, que é
runP "print(m.cauda_do_log('/dev/null', '$TMP/cauda-dev-null.log'), __import__('os').path.exists('$TMP/cauda-dev-null.log'))"
eq "S5 cauda_do_log não lê nem copia um dispositivo (/dev/null)" "False False" "$OUT"
printf 'linha1\nlinha2\n' > "$TMP/cauda-ok.src"; runP "print(m.cauda_do_log('$TMP/cauda-ok.src', '$TMP/cauda-ok.dst'))"
eq "S5 ...e copia um arquivo comum (o controle)" "True|linha1 linha2" "$OUT|$(tr '\n' ' ' < "$TMP/cauda-ok.dst" | sed 's/ $//')"
# sinal_no_grupo: hoje nenhum caminho chega nele com um pgid ruim (Tarefa.pgid = 0 só existe quando o Popen falhou e iniciar() devolve None), mas o grupo 0 é o de QUEM CHAMA (o próprio motor e o
# wrapper), o 1 vira kill(-1) (todo processo que o usuário pode sinalizar) e um negativo não é grupo: a guarda de uma linha impede que uma mudança futura mate o que não é dele
runP "calls = []
m.os.killpg = lambda g, s: calls.append((g, s))
for g in (0, 1, -5, 4242):
    m.sinal_no_grupo(g, 9)
print(calls)"
eq "S5 sinal_no_grupo nunca sinaliza o grupo 0 (o do próprio motor), o 1 (kill(-1)) nem um negativo: só o 4242" "[(4242, 9)]" "$OUT"
# um selftest que o motor não conseguiu DISPARAR (o fork recusado por carga) não é veredito nenhum: a rodada vira incompleto, e ele não aparece como passou. O gatilho é seletivo
# (HQ64_FALHA_DISPARO, só do teste): o a-pass dispara e roda, o b-depois falha ao disparar.
begin_repo
fake_st scripts/a-pass.selftest.sh <<'EOF'
echo x >> __RAN__/a-pass
EOF
fake_st scripts/b-depois.selftest.sh <<'EOF'
echo x >> __RAN__/b-depois
EOF
end_repo
reset_state; HQ64_FALHA_DISPARO=b-depois runE run
eq "S5 selftest que não consegui disparar: incompleto (1 de 2 feitos), 1 não disparado, e ele não passou nem rodou" "3 incompleto 1 2 1 a-pass" "$RC $(jf result) $(jf feitos) $(jf total) $(jf nao_disparados) $(ranlist)"
begin_repo
fake_st scripts/a-demora.selftest.sh <<'EOF'
echo x >> __RAN__/a-demora
( trap '' TERM; exec sleep __SL_D__ ) &
sleep 30
EOF
fake_st scripts/a-trap.selftest.sh <<'EOF'
trap 'echo x > __RAN__/trap-recebeu; exit 0' TERM INT
echo x >> __RAN__/a-trap
sleep 30 &
wait $!
EOF
fake_st scripts/a-zz-pendente.selftest.sh <<'EOF'
echo x >> __RAN__/zz-pendente
EOF
end_repo
for sig in TERM INT; do
  reset_state
  HQ_SELFTEST_TIMEOUT=60 "$PY" -I "$ENGINE" run --jobs 2 > "$TMP/o" 2> "$TMP/err" & EP=$!   # prazo de 60 s: o TERM que o a-trap recebe só pode vir da PARADA, nunca do prazo do selftest
  for i in $(seq 1 300); do [ -e "$RAN/a-demora" ] && [ -e "$RAN/a-trap" ] && break; sleep 0.1; done
  kill -$sig "$EP"; wait "$EP"; RC=$?; SUM="$(sed -n 's/^BALLAST-SUMMARY: //p' "$TMP/o" | tail -n 1)"
  case "$sig" in TERM) want=143 ;; INT) want=130 ;; esac
  eq "S5 $sig no meio da rodada: rc $want e interrompido" "$want interrompido" "$RC $(jf result)"
  eq "S5 ...o selftest em andamento e o filho que ignora o TERM foram mortos" 0 "$(alive "$SL_D")"
  eq "S5 ...o selftest recebeu o TERM ANTES do KILL (teve a chance de limpar o que é dele)" "x" "$(cat "$RAN/trap-recebeu" 2>/dev/null)"
  eq "S5 ...o que ainda não tinha começado (2 núcleos, 3 selftests) NÃO roda, e a parada é interrompido, nunca incompleto" "0" "$(nl "$RAN/zz-pendente")"
  eq "S5 ...o scratch some" "" "$(ls -A "$STATE/scratch")"
  eq "S5 ...a linha de base não anda" "" "$(ls "$STATE/last" 2>/dev/null)"
  rm -f "$RAN/trap-recebeu"
done
mk_mini; runE run
eq "S5 ...e a trava foi solta: a rodada seguinte roda" "0 completo" "$RC $(jf result)"

fi
if quer S6; then
# ---------------------------------------------------------------------------------------------------------------------------------------------------------------
# S6 — os dois tetos. DISCO: abaixo do piso (o DISK_PUSH_STOP_MB do heavy-guard, 4000) a rodada nem começa, e com o disco caindo no meio dela é abortada (grupos mortos, scratch
# apagado); um df que não dá para ler NÃO para a rodada (o motor fica cego e diz). MEMÓRIA: a soma do RSS dos selftests passou do teto → mata o grupo MAIOR, que vira `memoria`
# (inconclusivo, nunca "reprovou"); ps ilegível = pico null, nunca 0. HQ64_DF_MB_FILE e HQ64_AMOSTRA_S são do selftest: o plist não os define.
mk_mini; reset_state; DISK_PUSH_STOP_MB=999999999 runE run
eq "S6 disco abaixo do piso na partida: disco-baixo (rc 3), nada roda" "3 disco-baixo " "$RC $(jf result) $(ranlist)"
echo 100000 > "$CTL/df"
begin_repo
fake_st scripts/a-enche.selftest.sh <<'EOF'
echo x >> __RAN__/a-enche
echo 100 > __CTL__/df
( trap '' TERM; exec sleep __SL_D__ ) &
sleep 30
EOF
end_repo
reset_state; echo 100000 > "$CTL/df"; HQ64_DF_MB_FILE="$CTL/df" HQ64_AMOSTRA_S=0.2 runE run --jobs 1
eq "S6 disco caindo no meio da rodada: disco-baixo (rc 3)" "3 disco-baixo" "$RC $(jf result)"
eq "S6 ...os grupos morreram (inclusive o filho que ignora o TERM) e o scratch sumiu" "0 " "$(alive "$SL_D") $(ls -A "$STATE/scratch")"
mk_mini; reset_state; echo "isto nao e um numero" > "$CTL/df"; HQ64_DF_MB_FILE="$CTL/df" runE run
eq "S6 df que não dá para ler na PARTIDA: disco-ilegivel (rc 3), nada roda" "3 disco-ilegivel " "$RC $(jf result) $(ranlist)"
begin_repo
fake_st scripts/a-cega.selftest.sh <<'EOF'
echo x >> __RAN__/a-cega
echo lixo > __CTL__/df
sleep 1
EOF
end_repo
reset_state; echo 100000 > "$CTL/df"; HQ64_DF_MB_FILE="$CTL/df" HQ64_AMOSTRA_S=0.2 runE run --jobs 1
eq "S6 df que fica ilegível NO MEIO da rodada não a para: completa" completo "$(jf result)"
DI="$(jf df_ilegivel)"; [ "$DI" -ge 1 ] 2>/dev/null && ok "S6 ...e o resumo diz que ficou cego (df_ilegivel >= 1)" || bad "S6 df_ilegivel" "$DI"
begin_repo
fake_st scripts/a-guloso.selftest.sh <<'EOF'
echo x >> __RAN__/a-guloso
python3 -c 'b = bytes([1]) * (300 * 1024 * 1024); import time; time.sleep(30)'
EOF
fake_st scripts/b-leve.selftest.sh <<'EOF'
exit 0
EOF
fake_st scripts/c-medio.selftest.sh <<'EOF'
python3 -c 'b = bytes([1]) * (60 * 1024 * 1024); import time; time.sleep(2)'
EOF
end_repo
reset_state; HQ_SELFTEST_TIMEOUT=60 HQ_SELFTESTS_RSS_CEILING_MB=150 HQ64_AMOSTRA_S=0.2 runE run
eq "S6 teto de memória: só o guloso (o MAIOR) vira memoria; o médio e o leve passam; a rodada completa" 'completo 3 2 1 ["scripts/a-guloso.selftest.sh"] 0' "$(jf result) $(jf total) $(jf pass) $(jf memoria) $(jf memoria_names) $(jf fail)"
RD="$STATE/rounds/$(jf round)"
eq "S6 o guloso foi MORTO pelo teto (rc 137, e não por prazo nem saindo sozinho)" "137 memoria" "$(awk -F'\t' '$1 == "scripts/a-guloso.selftest.sh" { print $2, $4 }' "$RD/results.tsv")"
[ "$(jf peak_rss_mb)" -ge 150 ] 2>/dev/null && ok "S6 o pico amostrado passou do teto (peak_rss_mb >= 150)" || bad "S6 peak_rss_mb" "$(jf peak_rss_mb)"
fi
if quer S7; then
# ---------------------------------------------------------------------------------------------------------------------------------------------------------------
# S7 — `compara`: a rodada do 64 contra o resultado do nó (a referência da aceitação, "3 rodadas com o resultado do nó como referência"). As fixtures são montadas À MÃO (uma
# rodada com 10 selftests e a referência do nó no formato dos arquivos que o nó guarda: last, failed, durations) e as contagens saem da tabela abaixo, não do código.
#   selftest        no 64                  no nó                              categoria
#   a-ok            pass                   rodou, não reprovou                igual
#   b-ambos         fail                   reprovou                           ambos (vermelho nos dois)
#   c-so64          fail                   rodou, não reprovou                SÓ NO 64
#   d-sono          pass                   reprovou                           SÓ NO NÓ
#   e-macos         fail                   NÃO rodou (lista só-macOS)         sem referência (não é divergência)
#   f-flaky         flaky                  rodou, não reprovou                igual (flaky não é vermelho)
#   g-prazo64       timeout                reprovou                           inconclusivo no 64 (não é divergência)
#   h-prazono       fail                   rodou 1200 s (estourou o prazo)    inconclusivo no nó (não é divergência)
#   i-explicada     fail                   rodou, não reprovou                SÓ NO 64, mas a tabela explica
#   j-sumiu         (não existe na rodada) rodou                              SUMIU (anomalia: mesma ponta, o arquivo tem de existir)
# Então: comparáveis 8 (a b c d f g h i), igual 2, ambos 1, só no 64 2 (c, i), só no nó 1 (d), sem referência 1, inconclusivo 64: 1, inconclusivo nó: 1, sumiu 1.
mkround() {   # <id> <sha> <resultado>; as linhas do results.tsv (selftest TAB rc TAB secs TAB veredito) vêm no stdin
  local d="$STATE/rounds/$1"; mkdir -p "$d/logs"; cat > "$d/results.tsv"
  printf '{"result": "%s", "sha": "%s", "round": "%s", "main": "%s"}' "$3" "$2" "$1" "${2:0:9}" > "$d/summary.json"
}
mkref() {   # <sha> : failed (stdin até a linha ---) e durations (o resto); a pasta é STATE/referencia/<sha>
  local d="$STATE/referencia/$1"; mkdir -p "$d"; printf '%s\n' "$1" > "$d/last"; : > "$d/failed"; : > "$d/durations"
  local in_dur=0 l; while IFS= read -r l; do if [ "$l" = "---" ]; then in_dur=1; elif [ "$in_dur" = 0 ]; then printf '%s\n' "$l" >> "$d/failed"; else printf '%b\n' "$l" >> "$d/durations"; fi; done
}
cmpfix() {
  reset_state
  mkref "$CMP_SHA" <<'EOF'
scripts/b-ambos.selftest.sh
scripts/d-sono.selftest.sh
scripts/g-prazo64.selftest.sh
---
scripts/a-ok.selftest.sh\t10
scripts/b-ambos.selftest.sh\t11
scripts/c-so64.selftest.sh\t12
scripts/d-sono.selftest.sh\t13
scripts/f-flaky.selftest.sh\t14
scripts/g-prazo64.selftest.sh\t15
scripts/h-prazono.selftest.sh\t1200
scripts/i-explicada.selftest.sh\t16
scripts/j-sumiu.selftest.sh\t17
EOF
  mkround 20261203T010000Z-1 "$CMP_SHA" completo <<'EOF'
scripts/a-ok.selftest.sh	0	20	pass
scripts/b-ambos.selftest.sh	1	21	fail
scripts/c-so64.selftest.sh	1	22	fail
scripts/d-sono.selftest.sh	0	23	pass
scripts/e-macos.selftest.sh	1	24	fail
scripts/f-flaky.selftest.sh	1	25	flaky
scripts/g-prazo64.selftest.sh	124	26	timeout
scripts/h-prazono.selftest.sh	1	27	fail
scripts/i-explicada.selftest.sh	1	28	fail
EOF
}
# a limpa: a MESMA fixture sem g (prazo no 64) e sem h (prazo no nó), os dois inconclusivos; é a que alcança IGUAL-AO-NO (rc 0) quando as divergências estão todas explicadas
cmplimpa() {   # [g|h]: sem argumento tira g e h; com g (ou h) deixa SÓ esse inconclusivo (o que prova cada metade do veredito INCONCLUSIVO)
  cmpfix
  local f x; case "${1:-}" in g) x="-e /h-prazono/d" ;; h) x="-e /g-prazo64/d" ;; *) x="-e /g-prazo64/d -e /h-prazono/d" ;; esac
  for f in "$STATE/rounds/20261203T010000Z-1/results.tsv" "$STATE/referencia/$CMP_SHA/failed" "$STATE/referencia/$CMP_SHA/durations"; do sed $x "$f" > "$f.n" && mv "$f.n" "$f"; done
}
# as linhas que faltavam (gate ga-yze28yr: o 64 «não soube» virava «igual»). Fixture própria, contada à mão:
#   selftest          no 64              no nó                              categoria
#   k-prazo64         timeout            rodou, não reprovou                inconclusivo no 64 (o 64 não soube: nunca «igual»)
#   l-ambiente64      ambiente (rc 97)   rodou, não reprovou                inconclusivo no 64
#   m-memoria64       memoria            rodou, não reprovou                inconclusivo no 64
#   n-prazo-dois      timeout            rodou 1200 s (sem veredito)        inconclusivo no 64 (nenhum dos dois soube)
#   o-ok              pass               rodou, não reprovou                igual
#   p-prazono-ok      pass               rodou 1200 s (sem veredito)        sem referência (o nó não deu veredito; o 64 passou)
#   q-prazono-flaky   flaky              rodou 1300 s (sem veredito)        sem referência
# Então: comparáveis 5 (k l m n o), igual 1 (o), inconclusivo no 64: 4 (k l m n), sem referência 2 (p q), nenhuma divergência.
cmpinc() {
  reset_state
  mkref "$CMP_SHA" <<'EOF'
---
scripts/k-prazo64.selftest.sh\t10
scripts/l-ambiente64.selftest.sh\t11
scripts/m-memoria64.selftest.sh\t12
scripts/n-prazo-dois.selftest.sh\t1200
scripts/o-ok.selftest.sh\t13
scripts/p-prazono-ok.selftest.sh\t1200
scripts/q-prazono-flaky.selftest.sh\t1300
EOF
  printf 'scripts/k-prazo64.selftest.sh\t124\t1200\ttimeout\nscripts/l-ambiente64.selftest.sh\t97\t3\tambiente\nscripts/m-memoria64.selftest.sh\t137\t9\tmemoria\nscripts/n-prazo-dois.selftest.sh\t124\t1200\ttimeout\nscripts/o-ok.selftest.sh\t0\t5\tpass\nscripts/p-prazono-ok.selftest.sh\t0\t4\tpass\nscripts/q-prazono-flaky.selftest.sh\t1\t6\tflaky\n' | mkround 20261203T010000Z-1 "$CMP_SHA" completo
}
cj() { "$PY" -I -c 'import json, sys
for l in sys.argv[1].splitlines():
    if l.startswith("COMPARA: "):
        try:
            v = json.loads(l[9:])
            for k in sys.argv[2].split("."):
                v = v[int(k)] if isinstance(v, list) else v[k]
            print(json.dumps(v) if isinstance(v, (list, dict, bool)) else ("null" if v is None else v)); sys.exit(0)
        except Exception:
            pass
print("<ausente>")' "$OUT" "$1"; }
printf 'scripts/i-explicada.selftest.sh\tso_no_64\ta suíte abre um socket local e o Seatbelt nega a rede inteira\n' > "$TMP/div1.tsv"
printf 'scripts/i-explicada.selftest.sh\tso_no_64\ta suíte abre um socket local e o Seatbelt nega a rede inteira\nscripts/c-so64.selftest.sh\tso_no_64\tusa um caminho que só existe no mini 16\nscripts/d-sono.selftest.sh\tso_no_no\tdepende de /proc, só existe no nó Linux\nscripts/j-sumiu.selftest.sh\tsumiu\tselftest do nó que não está nesta árvore\n' > "$TMP/div2.tsv"
cmpfix; runE compara --rodada 20261203T010000Z-1 --divergencias "$TMP/div1.tsv"
eq "S7 divergências sem explicação: rc 1 e veredito DIVERGE" "1 DIVERGE" "$RC $(cj veredito)"
eq "S7 comparáveis (as que o nó rodou e a rodada tem): 8" 8 "$(cj comparaveis)"
eq "S7 igual: a e f (flaky não é vermelho)" 2 "$(cj igual)"
eq "S7 vermelho nos dois: b" '["scripts/b-ambos.selftest.sh"]' "$(cj ambos_names)"
eq "S7 só no 64: c e i" '["scripts/c-so64.selftest.sh", "scripts/i-explicada.selftest.sh"]' "$(cj so_no_64_names)"
eq "S7 só no nó: d" '["scripts/d-sono.selftest.sh"]' "$(cj so_no_no_names)"
eq "S7 sem referência (o nó não rodou: lista só-macOS): e, e NÃO é divergência" '["scripts/e-macos.selftest.sh"]' "$(cj sem_referencia_names)"
eq "S7 prazo no 64 contra vermelho no nó: inconclusivo, NÃO é divergência (g)" '["scripts/g-prazo64.selftest.sh"]' "$(cj inconclusivo_64_names)"
eq "S7 vermelho no 64 contra prazo no nó (1200 s): inconclusivo, NÃO é divergência (h)" '["scripts/h-prazono.selftest.sh"]' "$(cj inconclusivo_no_names)"
eq "S7 o que o nó rodou e a rodada não tem: sumiu (j)" '["scripts/j-sumiu.selftest.sh"]' "$(cj sumiu_names)"
eq "S7 inexplicadas: c, d e j (a i está na tabela)" "3 1" "$(cj inexplicadas) $(cj explicadas)"
has "S7 DIVERGE manda no veredito, mas o texto lista também quem o 64 não soube julgar (g)" "INCONCLUSIVO no 64 (timeout): scripts/g-prazo64.selftest.sh" "$OUT"
has "S7 ...e quem o nó não soube julgar (h)" "INCONCLUSIVO no nó (estourou o prazo): scripts/h-prazono.selftest.sh" "$OUT"
cmplimpa; runE compara --rodada 20261203T010000Z-1 --divergencias "$TMP/div2.tsv"
eq "S7 sem inconclusivo e com todas as divergências explicadas na tabela: rc 0 e IGUAL-AO-NO" "0 IGUAL-AO-NO 0 4" "$RC $(cj veredito) $(cj inexplicadas) $(cj explicadas)"
eq "S7 o relatório em texto tem a linha do veredito" 1 "$(printf '%s\n' "$OUT" | grep -c '^veredito: IGUAL-AO-NO$')"
# a MESMA rodada com g (prazo no 64) e h (prazo no nó) de volta: as divergências continuam todas explicadas, mas há dois selftests que um dos lados não soube julgar, e isso nunca vira «igual»
cmpfix; runE compara --rodada 20261203T010000Z-1 --divergencias "$TMP/div2.tsv"
eq "S7 divergências explicadas mas com inconclusivo (g, h): rc 3 e INCONCLUSIVO, nunca IGUAL-AO-NO" "3 INCONCLUSIVO 0 4" "$RC $(cj veredito) $(cj inexplicadas) $(cj explicadas)"
eq "S7 o relatório em texto diz INCONCLUSIVO e não diz IGUAL-AO-NO" "1 0" "$(printf '%s\n' "$OUT" | grep -c '^veredito: INCONCLUSIVO$') $(printf '%s\n' "$OUT" | grep -c '^veredito: IGUAL-AO-NO$')"
# cada metade sozinha: só o inconclusivo no 64 (g), e só o inconclusivo no nó (h), já tira o IGUAL-AO-NO
cmplimpa g; runE compara --rodada 20261203T010000Z-1 --divergencias "$TMP/div2.tsv"
eq "S7 só o inconclusivo no 64 (g): rc 3 e INCONCLUSIVO" "3 INCONCLUSIVO 1 0" "$RC $(cj veredito) $(cj inconclusivo_64) $(cj inconclusivo_no)"
cmplimpa h; runE compara --rodada 20261203T010000Z-1 --divergencias "$TMP/div2.tsv"
eq "S7 só o inconclusivo no nó (h): rc 3 e INCONCLUSIVO" "3 INCONCLUSIVO 0 1" "$RC $(cj veredito) $(cj inconclusivo_64) $(cj inconclusivo_no)"
cmpfix; : > "$TMP/div0.tsv"; runE compara --rodada 20261203T010000Z-1 --divergencias "$TMP/div0.tsv"
eq "S7 tabela de explicações vazia vale (nada explicado): 4 inexplicadas" "1 4" "$RC $(cj inexplicadas)"
cmpfix; runE compara --rodada 20261203T010000Z-1 --divergencias "$TMP/nao-existe.tsv"
eq "S7 tabela de explicações ausente = nenhuma explicação (não é erro)" "1 4" "$RC $(cj inexplicadas)"
# o 64 NÃO soube (prazo, ambiente ou memória) num selftest que o nó rodou: sem o vermelho do nó isso NUNCA é «igual» (gate ga-yze28yr, bloqueante 1: a cadeia terminava num else que dizia igual), e o
# veredito da rodada não pode ser IGUAL-AO-NO enquanto houver um desses: é o critério de aceitação do runbook («compara com rc 0»)
cmpinc; runE compara --rodada 20261203T010000Z-1 --divergencias "$TMP/div0.tsv"
eq "S7 o 64 não soube (prazo, ambiente, memória) e o nó passou, ou nenhum dos dois soube: inconclusivo no 64, NUNCA igual (k l m n)" '["scripts/k-prazo64.selftest.sh", "scripts/l-ambiente64.selftest.sh", "scripts/m-memoria64.selftest.sh", "scripts/n-prazo-dois.selftest.sh"]' "$(cj inconclusivo_64_names)"
eq "S7 ...e só o o-ok é igual" '["scripts/o-ok.selftest.sh"]' "$(cj igual_names)"
eq "S7 ...o veredito é INCONCLUSIVO (rc 3), com a contagem, e não há divergência" "3 INCONCLUSIVO 4 0" "$RC $(cj veredito) $(cj inconclusivo_64) $(cj inexplicadas)"
eq "S7 o nó sem veredito (estourou o prazo) e o 64 passou ou foi flaky: sem referência, nem igual nem inconclusivo (p q)" '["scripts/p-prazono-ok.selftest.sh", "scripts/q-prazono-flaky.selftest.sh"]' "$(cj sem_referencia_names)"
eq "S7 ...e comparáveis só conta o que tem veredito dos dois lados (k l m n o)" 5 "$(cj comparaveis)"
has "S7 o texto lista quem o 64 não soube julgar, com o veredito dele (memória)" "INCONCLUSIVO no 64 (memoria): scripts/m-memoria64.selftest.sh" "$OUT"
has "S7 ...e o prazo nos dois lados" "INCONCLUSIVO no 64 (timeout): scripts/n-prazo-dois.selftest.sh" "$OUT"
# o inconclusivo se resolve dando veredito ao selftest (mais prazo, o ambiente consertado), não com uma linha na tabela: a tabela só explica divergência, e um lado «inconclusivo_64» nela é tabela torta
printf 'scripts/k-prazo64.selftest.sh\tinconclusivo_64\tisto nao e uma divergencia\n' > "$TMP/div-k.tsv"; runE compara --rodada 20261203T010000Z-1 --divergencias "$TMP/div-k.tsv"
eq "S7 a tabela NÃO silencia um inconclusivo: lado inconclusivo_64 é tabela torta (NAO-SEI), nunca IGUAL" "3 NAO-SEI tabela-torta" "$RC $(cj veredito) $(cj motivo)"
# o que torna a comparação impossível é NAO-SEI (rc 3), nunca "igual" nem "diverge"
cmpfix; printf '%s\n' "$CMP_OUT" > "$STATE/referencia/$CMP_SHA/last"; runE compara --rodada 20261203T010000Z-1 --divergencias "$TMP/div2.tsv"
eq "S7 a referência é de OUTRA ponta: NAO-SEI (rc 3) e nenhuma lista" "3 NAO-SEI sha-diferente <ausente>" "$RC $(cj veredito) $(cj motivo) $(cj so_no_64)"
cmpfix; rm "$STATE/referencia/$CMP_SHA/failed"; runE compara --rodada 20261203T010000Z-1 --divergencias "$TMP/div2.tsv"
eq "S7 referência sem o failed: NAO-SEI, ref-incompleta" "3 NAO-SEI ref-incompleta" "$RC $(cj veredito) $(cj motivo)"
cmpfix; rm "$STATE/referencia/$CMP_SHA/durations"; mkdir "$STATE/referencia/$CMP_SHA/durations"; runE compara --rodada 20261203T010000Z-1 --divergencias "$TMP/div2.tsv"
eq "S7 referência com um arquivo que não abre (durations é pasta): NAO-SEI" "3 NAO-SEI ref-incompleta" "$RC $(cj veredito) $(cj motivo)"
cmpfix; printf 'isto nao e um sha\n' > "$STATE/referencia/$CMP_SHA/last"; runE compara --rodada 20261203T010000Z-1 --divergencias "$TMP/div2.tsv"
eq "S7 last que não é um sha de 40: NAO-SEI, ref-incompleta" "3 NAO-SEI ref-incompleta" "$RC $(cj veredito) $(cj motivo)"
cmpfix; : > "$STATE/referencia/$CMP_SHA/durations"; runE compara --rodada 20261203T010000Z-1 --divergencias "$TMP/div2.tsv"
eq "S7 durations VAZIO (uma rodada completa do nó tem selftests): NAO-SEI, nunca 'igual a nada'" "3 NAO-SEI ref-incompleta" "$RC $(cj veredito) $(cj motivo)"
cmpfix; printf 'scripts/z.selftest.sh\tnao-numero\t3\tpass\n' >> "$STATE/rounds/20261203T010000Z-1/results.tsv"; runE compara --rodada 20261203T010000Z-1 --divergencias "$TMP/div2.tsv"
eq "S7 results.tsv com rc que não é número: NAO-SEI, rodada-incompleta" "3 NAO-SEI rodada-incompleta" "$RC $(cj veredito) $(cj motivo)"
cmpfix; printf 'scripts/z.selftest.sh\t0\t3\tquase\n' >> "$STATE/rounds/20261203T010000Z-1/results.tsv"; runE compara --rodada 20261203T010000Z-1 --divergencias "$TMP/div2.tsv"
eq "S7 results.tsv com um veredito que não existe: NAO-SEI, rodada-incompleta" "3 NAO-SEI rodada-incompleta" "$RC $(cj veredito) $(cj motivo)"
cmpfix; printf 'scripts/a-ok.selftest.sh\tdoze\n' >> "$STATE/referencia/$CMP_SHA/durations"; runE compara --rodada 20261203T010000Z-1 --divergencias "$TMP/div2.tsv"
eq "S7 durations com linha torta (segundos que não é número): NAO-SEI, nunca duração 0" "3 NAO-SEI ref-incompleta" "$RC $(cj veredito) $(cj motivo)"
cmpfix; runE compara --rodada 20261203T010000Z-1 --divergencias "$TMP/div2.tsv" --ref "$TMP/pasta-que-nao-existe"
eq "S7 --ref que não existe: NAO-SEI, ref-incompleta" "3 NAO-SEI ref-incompleta" "$RC $(cj veredito) $(cj motivo)"
cmpfix; mkdir -p "$TMP/div-pasta.tsv"; runE compara --rodada 20261203T010000Z-1 --divergencias "$TMP/div-pasta.tsv"
eq "S7 tabela de explicações que existe e NÃO abre (é uma pasta): NAO-SEI, tabela-ilegivel (nunca 'sem explicações')" "3 NAO-SEI tabela-ilegivel" "$RC $(cj veredito) $(cj motivo)"
printf 'so duas colunas\tso_no_64\n' > "$TMP/divruim.tsv"
cmpfix; runE compara --rodada 20261203T010000Z-1 --divergencias "$TMP/divruim.tsv"
eq "S7 tabela de explicações torta (2 colunas): NAO-SEI, tabela-torta" "3 NAO-SEI tabela-torta" "$RC $(cj veredito) $(cj motivo)"
printf 'scripts/c-so64.selftest.sh\tlado-que-nao-existe\tmotivo qualquer\n' > "$TMP/divruim.tsv"
cmpfix; runE compara --rodada 20261203T010000Z-1 --divergencias "$TMP/divruim.tsv"
eq "S7 tabela com um lado que não existe: NAO-SEI, tabela-torta" "3 NAO-SEI tabela-torta" "$RC $(cj veredito) $(cj motivo)"
printf 'scripts/c-so64.selftest.sh\tso_no_64\t\n' > "$TMP/divruim.tsv"
cmpfix; runE compara --rodada 20261203T010000Z-1 --divergencias "$TMP/divruim.tsv"
eq "S7 explicação sem motivo não explica nada: NAO-SEI, tabela-torta" "3 NAO-SEI tabela-torta" "$RC $(cj veredito) $(cj motivo)"
# a rodada: incompleta ou ausente é NAO-SEI; sem --rodada vale a ÚLTIMA COMPLETA (a mais nova que está incompleta é pulada)
cmplimpa; printf 'scripts/a-ok.selftest.sh\t0\t20\tpass\n' | mkround 20261203T020000Z-1 "$CMP_SHA" incompleto; printf 'scripts/a-ok.selftest.sh\t0\t20\tpass\n' | mkround 20261203T000000Z-1 "$CMP_OUT" completo
runE compara --rodada 20261203T020000Z-1 --divergencias "$TMP/div2.tsv"
eq "S7 rodada que não completou: NAO-SEI, rodada-incompleta" "3 NAO-SEI rodada-incompleta" "$RC $(cj veredito) $(cj motivo)"
# summary.json que existe mas não é JSON (gravação cortada): ilegível NÃO é «completo» nem «igual»; fica NAO-SEI (o estado inerte) e a pasta some no fim para não mexer nos casos seguintes
printf 'scripts/a-ok.selftest.sh\t0\t20\tpass\n' | mkround 20261203T030000Z-1 "$CMP_SHA" completo; printf '{"result": "completo", "sha"' > "$STATE/rounds/20261203T030000Z-1/summary.json"
runE compara --rodada 20261203T030000Z-1 --divergencias "$TMP/div2.tsv"
eq "S7 summary.json que não é JSON: NAO-SEI, rodada-incompleta (nunca IGUAL)" "3 NAO-SEI rodada-incompleta" "$RC $(cj veredito) $(cj motivo)"
rm -rf "$STATE/rounds/20261203T030000Z-1"
runE compara --divergencias "$TMP/div2.tsv"
eq "S7 sem --rodada vale a última COMPLETA: a mais nova (incompleta) é pulada e a mais velha (completa, de outra ponta) NÃO é a escolhida" "0 IGUAL-AO-NO 20261203T010000Z-1" "$RC $(cj veredito) $(cj rodada)"
runE compara --rodada 20261203T999999Z-9 --divergencias "$TMP/div2.tsv"
eq "S7 rodada que não existe: NAO-SEI, rodada-ausente" "3 NAO-SEI rodada-ausente" "$RC $(cj veredito) $(cj motivo)"
reset_state; runE compara
eq "S7 sem nenhuma rodada: NAO-SEI, rodada-ausente" "3 NAO-SEI rodada-ausente" "$RC $(cj veredito) $(cj motivo)"
cmpfix; rm -rf "$STATE/referencia"; runE compara --rodada 20261203T010000Z-1 --divergencias "$TMP/div2.tsv"
eq "S7 sem --ref e sem referência para ESTA ponta: NAO-SEI, sem-referencia-para-este-sha" "3 NAO-SEI sem-referencia-para-este-sha" "$RC $(cj veredito) $(cj motivo)"

fi
if quer S8; then
# ---------------------------------------------------------------------------------------------------------------------------------------------------------------
# S8 — `referencia`: traz do nó os três arquivos da ÚLTIMA rodada completa (hq-selftests.last, .failed, .durations) numa leitura CONSISTENTE: o `last` é lido antes e depois dos
# outros dois (o nó troca os três em sequência, a ponta por último); se mudou no meio, a leitura vale zero. O ssh de mentira EXECUTA o comando remoto de verdade contra uma
# pasta de nó falsa ($TMP/node), então o roteiro remoto também é testado; com $CTL/ssh.out ele devolve um texto pronto (leituras tortas e a troca no meio).
mkdir -p "$TMP/cidade/.gc" "$TMP/node/gt-remote/ballast"; : > "$TMP/cidade/.gc/hetzner-node.on"
mkfake "$BIN/ssh" <<'EOF'
#!/bin/bash
echo "$*" >> __LOG__/ssh.calls
[ -e __CTL__/ssh.down ] && { echo "ssh: connect to host: Operation timed out" >&2; exit 255; }
if [ -e __CTL__/ssh.out ]; then cat __CTL__/ssh.out; exit "$(cat __CTL__/ssh.rc 2>/dev/null || echo 0)"; fi
for a; do cmd="$a"; done
HOME=__NODE__ exec sh -c "$cmd"
EOF
NB="$TMP/node/gt-remote/ballast"; REF_SHA="3333333333333333333333333333333333333333"
node_files() { printf '%s\n' "$REF_SHA" > "$NB/hq-selftests.last"; printf 'scripts/x.selftest.sh\nscripts/y.selftest.sh\n' > "$NB/hq-selftests.failed"; printf 'scripts/x.selftest.sh\t5\nscripts/y.selftest.sh\t7\nscripts/z.selftest.sh\t1200\n' > "$NB/hq-selftests.durations"; }
refE() { OUT="$(GC_CITY_PATH="$TMP/cidade" HQ64_SSH="$BIN/ssh" tmo "${HQ64_TEST_PRAZO:-150}" "$PY" -I "$ENGINE" referencia "$@" 2>"$TMP/err")"; RC=$?; ERR="$(cat "$TMP/err")"; }
node_files; reset_state; refE
eq "S8 traz a referência do nó: rc 0" 0 "$RC"
eq "S8 a pasta é <estado>/referencia/<sha> e o last é o do nó" "$REF_SHA" "$(cat "$STATE/referencia/$REF_SHA/last" 2>/dev/null)"
eq "S8 failed idêntico ao do nó" "scripts/x.selftest.sh scripts/y.selftest.sh" "$(tr '\n' ' ' < "$STATE/referencia/$REF_SHA/failed" | sed 's/ $//')"
eq "S8 durations idêntico ao do nó (3 linhas, z com 1200)" "3 1200" "$(wc -l < "$STATE/referencia/$REF_SHA/durations" | tr -d ' ') $(awk -F'\t' '$1 == "scripts/z.selftest.sh" { print $2 }' "$STATE/referencia/$REF_SHA/durations")"
has "S8 o texto diz a ponta e as contagens (3 selftests, 2 reprovados)" "3 selftests, 2 reprovados" "$OUT"
has "S8 o ssh não pede nada (BatchMode) e vai para o host padrão do nó" "BatchMode=yes" "$(cat "$LOGD/ssh.calls")"
has "S8 ...hetzner-teste" "hetzner-teste" "$(cat "$LOGD/ssh.calls")"
eq "S8 não sobra pasta temporária" "$REF_SHA" "$(ls -A "$STATE/referencia")"
refE
eq "S8 repetir a leitura da mesma ponta é inofensivo (rc 0)" 0 "$RC"
rm -f "$LOGD/ssh.calls"; HQ64_NODE_HOST=outro-no refE
has "S8 o host do nó é configurável (HQ64_NODE_HOST)" "outro-no" "$(cat "$LOGD/ssh.calls")"
# o nó desligado (sem a bandeira) NÃO é consultado: rc 99, nenhuma chamada ao ssh
reset_state; rm -f "$LOGD/ssh.calls" "$TMP/cidade/.gc/hetzner-node.on"; refE
eq "S8 sem a bandeira do nó: rc 99 e o ssh nem foi chamado" "99 " "$RC $(cat "$LOGD/ssh.calls" 2>/dev/null)"
: > "$TMP/cidade/.gc/hetzner-node.on"
reset_state; : > "$CTL/ssh.down"; refE
eq "S8 ssh que não conecta (255): rc 98 e nada gravado" "98 " "$RC $(ls -A "$STATE/referencia" 2>/dev/null)"
reset_state; rm -f "$NB/hq-selftests.failed"; refE
eq "S8 o nó sem o failed: rc 3 (leitura incompleta) e nada gravado" "3 " "$RC $(ls -A "$STATE/referencia" 2>/dev/null)"
node_files
reset_state; printf '@@LAST1\n%s\n@@FAILED\nscripts/x.selftest.sh\n@@DURATIONS\nscripts/x.selftest.sh\t5\n@@LAST2\n%s\n@@FIM\n' "$REF_SHA" "$CMP_OUT" > "$CTL/ssh.out"; refE
eq "S8 o nó trocou de rodada no meio da leitura (last antes ≠ last depois): rc 3 e nada gravado" "3 " "$RC $(ls -A "$STATE/referencia" 2>/dev/null)"
printf '@@LAST1\nnao-e-sha\n@@FAILED\n@@DURATIONS\n@@LAST2\nnao-e-sha\n@@FIM\n' > "$CTL/ssh.out"; refE
eq "S8 last que não é um sha de 40: rc 3" 3 "$RC"
printf '@@LAST1\n%s\n@@FAILED\n@@DURATIONS\nscripts/x.selftest.sh\tdoze\n@@LAST2\n%s\n@@FIM\n' "$REF_SHA" "$REF_SHA" > "$CTL/ssh.out"; refE
eq "S8 durations com segundos que não é número: rc 3 (nunca duração 0), e não sobra nem a pasta temporária" "3 " "$RC $(ls -A "$STATE/referencia" 2>/dev/null)"
printf '@@LAST1\n%s\n@@FAILED\n@@DURATIONS\nscripts/x.selftest.sh\t5\n@@LAST2\n%s\n' "$REF_SHA" "$REF_SHA" > "$CTL/ssh.out"; refE
eq "S8 resposta cortada (sem o @@FIM): rc 3" 3 "$RC"
printf '@@LAST1\n%s\n@@FAILED\n@@DURATIONS\n@@LAST2\n%s\n@@FIM\n' "$REF_SHA" "$REF_SHA" > "$CTL/ssh.out"; refE
eq "S8 durations vazio é uma leitura torta (a rodada completa tem selftests): rc 3" 3 "$RC"
printf '@@LAST1\n%s\n@@FAILED\n@@DURATIONS\nscripts/x.selftest.sh\t5\n@@LAST2\n%s\n@@FIM\n' "$REF_SHA" "$REF_SHA" > "$CTL/ssh.out"; refE
eq "S8 failed vazio é legítimo (a rodada do nó pode não ter reprovado ninguém): rc 0" "0 0" "$RC $(wc -c < "$STATE/referencia/$REF_SHA/failed" | tr -d ' ')"
reset_state; printf '@@LAST1\n%s\n@@FAILED\n@@DURATIONS\nscripts/x.selftest.sh\t5\n@@LAST2\n%s\n@@FIM\n' "$REF_SHA" "$REF_SHA" > "$CTL/ssh.out"; echo 5 > "$CTL/ssh.rc"; refE
eq "S8 o ssh sai ≠ 0 mesmo com a resposta inteira: rc 3 e nada gravado" "3 " "$RC $(ls -A "$STATE/referencia" 2>/dev/null)"
rm -f "$CTL/ssh.out" "$CTL/ssh.rc"

fi
if quer S9; then
# ---------------------------------------------------------------------------------------------------------------------------------------------------------------
# S9 — o wrapper (o que o plist chama): heavy-guard --check antes de tudo (disco no piso = não roda, e isso NÃO é falha do teste), o motor sob `taskpolicy -b`, e um mail ao Mayor
# quando a rodada não completa. Rodada que completou (mesmo com selftest vermelho) e rodada que achou a trava ocupada NÃO mandam mail; interrupção por sinal também não (é o
# launchd parando o job de propósito). Os falsos: heavy-guard (registra os argumentos, sai com $CTL/hg.rc), gc (registra o mail) e o taskpolicy/sandbox-exec de sempre.
mkfake "$BIN/heavy-guard.sh" <<'EOF'
#!/bin/bash
echo "$*" >> __LOG__/hg.calls
exit "$(cat __CTL__/hg.rc 2>/dev/null || echo 0)"
EOF
mkfake "$BIN/gc" <<'EOF'
#!/bin/bash
echo "$*" >> __LOG__/gc.calls
exit "$(cat __CTL__/gc.rc 2>/dev/null || echo 0)"
EOF
wrapE() { OUT="$(HQ64_PYTHON="${HQ64_PYTHON:-$PY}" HQ64_HEAVY_GUARD="${HQ64_HEAVY_GUARD:-$BIN/heavy-guard.sh}" HQ64_GC="${HQ64_GC:-$BIN/gc}" tmo "${HQ64_TEST_PRAZO:-150}" "${WRAPSH:-bash}" "$WRAP" "$@" 2>"$TMP/err")"; RC=$?; ERR="$(cat "$TMP/err")"; SUM="$(printf '%s\n' "$OUT" | sed -n 's/^BALLAST-SUMMARY: //p' | tail -n 1)"; }
mk_mini
reset_state; rm -f "$LOGD"/*.calls; wrapE run
eq "S9 rodada que completa: rc 0 e o resumo do motor sai" "0 completo" "$RC $(jf result)"
has "S9 antes de tudo o heavy-guard confere o disco (--check, com o rótulo do job)" "--check --what hq-selftests-mini64" "$(cat "$LOGD/hg.calls")"
eq "S9 o motor roda sob taskpolicy -b (uma chamada é a do motor; as outras, uma por selftest)" 1 "$(grep -c 'hq-selftests-64.py run' "$LOGD/taskpolicy.calls")"
eq "S9 rodada que completa NÃO manda mail" 0 "$(grep -c . "$LOGD/gc.calls" 2>/dev/null || echo 0)"
# o arquivo temporário do wrapper (guarda a saída do motor até o fim) some no fim da rodada e o stderr não traz erro de variável: o trap EXIT roda no `exit` do topo, DEPOIS de cmd_run ter
# devolvido, onde um `local tmp` já não existe (com set -u: «tmp: unbound variable»), e o arquivo ficava no TMPDIR a cada noite (gate ga-yze28yr, bloqueante 2). Cada caso roda também no bash 3.2
# de verdade (o /bin/bash do plist), quando a máquina tem um.
mkdir -p "$TMP/wtmp"
for sh in bash $B32; do
  v="$("$sh" -c 'echo "${BASH_VERSION%%[!0-9.]*}"')"
  reset_state; rm -f "$LOGD"/*.calls "$TMP/wtmp"/*; WRAPSH="$sh" TMPDIR="$TMP/wtmp" wrapE run
  eq "S9 (bash $v) rodada que completa: rc 0 e completo" "0 completo" "$RC $(jf result)"
  eq "S9 (bash $v) ...o stderr do wrapper está vazio (nenhum «tmp: unbound variable» do trap)" "" "$ERR"
  eq "S9 (bash $v) ...e o arquivo temporário do wrapper não fica no TMPDIR" "" "$(ls -A "$TMP/wtmp")"
  reset_state; rm -f "$LOGD"/*.calls "$TMP/wtmp"/*; WRAPSH="$sh" TMPDIR="$TMP/wtmp" HQ64_SANDBOX_EXEC="$BIN/nao-existe" wrapE run
  eq "S9 (bash $v) rodada que NÃO completa (rc 3, com mail): também não deixa o arquivo temporário" "3|1|" "$RC|$(grep -c 'mail send' "$LOGD/gc.calls")|$(ls -A "$TMP/wtmp")"
  hasnt "S9 (bash $v) ...nem erro de variável no stderr" "unbound variable" "$ERR"
done
reset_state; rm -f "$LOGD"/*.calls; HQ64_SANDBOX_EXEC="$BIN/nao-existe" wrapE run
eq "S9 rodada que NÃO completa (sem sandbox): rc 3 e um mail ao Mayor" "3 sem-sandbox 1" "$RC $(jf result) $(grep -c 'mail send' "$LOGD/gc.calls")"
has "S9 o mail vai para mayor/ com o desfecho no assunto" "mail send mayor/ -s hq-selftests 64: sem-sandbox" "$(cat "$LOGD/gc.calls")"
reset_state; rm -f "$LOGD"/*.calls; : > "$CTL/gc.rc"; echo 1 > "$CTL/gc.rc"; HQ64_SANDBOX_EXEC="$BIN/nao-existe" wrapE run
eq "S9 mail que falha NÃO muda o rc do motor, e o stderr diz que não saiu" "3 1" "$RC $(printf '%s' "$ERR" | grep -c 'mail ao Mayor FALHOU')"
rm -f "$CTL/gc.rc"
reset_state; rm -f "$LOGD"/*.calls; mkdir -p "$STATE"
"$PY" -I -c 'import fcntl, os, sys, time
fd = os.open(sys.argv[1], os.O_RDWR | os.O_CREAT, 0o644); fcntl.flock(fd, fcntl.LOCK_EX); open(sys.argv[2], "w").close(); time.sleep(60)' "$STATE/lock" "$TMP/holder2.up" &
HOLDER=$!; for i in $(seq 1 300); do [ -e "$TMP/holder2.up" ] && break; sleep 0.1; done
wrapE run
eq "S9 trava ocupada (rc 4): sem mail, o rc do motor passa" "4 ocupado 0" "$RC $(jf result) $(grep -c . "$LOGD/gc.calls" 2>/dev/null || echo 0)"
kill "$HOLDER" 2>/dev/null; wait "$HOLDER" 2>/dev/null; rm -f "$TMP/holder2.up"
# heavy-guard: 75 = disco abaixo do piso, 76 = não sei ler: o motor NÃO roda; o wrapper imprime o seu próprio resumo (o .out é o batimento) e avisa o Mayor
for hg in 75 76 64; do
  reset_state; rm -f "$LOGD"/*.calls "$LOGD/sbx.calls"; echo "$hg" > "$CTL/hg.rc"; wrapE run
  eq "S9 heavy-guard rc $hg: rc 3, resumo heavy-guard-recusou, mail, e NENHUM selftest roda" "3 heavy-guard-recusou $hg 1 0" "$RC $(jf result) $(jf guard_rc) $(grep -c 'mail send' "$LOGD/gc.calls") $(ls "$LOGD/sbx.calls" 2>/dev/null | wc -l | tr -d ' ')"
done
rm -f "$CTL/hg.rc"
reset_state; rm -f "$LOGD"/*.calls; HQ64_HEAVY_GUARD="$BIN/nao-existe" wrapE run
eq "S9 heavy-guard que não existe: recusa (o guarda pedido e ausente nunca vira rodada sem guarda)" "3 heavy-guard-recusou" "$RC $(jf result)"
reset_state; rm -f "$LOGD"/*.calls; HQ64_PYTHON="$BIN/nao-existe" wrapE run
eq "S9 motor que morre sem imprimir o resumo: rc ≠ 0 e o mail diz sem-resumo (nunca inventa um resultado)" "1 1" "$([ "$RC" -ne 0 ] && echo 1) $(grep -c 'hq-selftests 64: sem-resumo' "$LOGD/gc.calls")"
reset_state; rm -f "$LOGD"/*.calls; HQ64_TASKPOLICY="$BIN/nao-existe" wrapE run
eq "S9 sem taskpolicy o wrapper não roda o motor: rc 3, sem-taskpolicy, mail" "3 sem-taskpolicy 1" "$RC $(jf result) $(grep -c 'mail send' "$LOGD/gc.calls")"
# o argumento errado do wrapper e as passagens para o motor
wrapE nao-existe
eq "S9 subcomando que não existe: rc 2 e a ajuda no stderr" "2 1" "$RC $(printf '%s' "$ERR" | grep -c 'uso:')"
wrapE perfil /scratch/a /Users/athos
eq "S9 perfil passa direto para o motor (e é o do gate)" "$(gate_profile /scratch/a /Users/athos)" "$OUT"
# TERM no wrapper chega ao motor: o motor para (rc 143), o wrapper devolve 143 e NÃO manda mail (parar o job de propósito não é falha)
begin_repo
fake_st scripts/a-demora.selftest.sh <<'EOF'
echo x >> __RAN__/a-demora
sleep 30
EOF
end_repo
for sh in bash $B32; do
  v="$("$sh" -c 'echo "${BASH_VERSION%%[!0-9.]*}"')"
  reset_state; rm -f "$LOGD"/*.calls "$TMP/wtmp"/*
  HQ64_PYTHON="$PY" HQ64_HEAVY_GUARD="$BIN/heavy-guard.sh" HQ64_GC="$BIN/gc" TMPDIR="$TMP/wtmp" "$sh" "$WRAP" run > "$TMP/o" 2> "$TMP/err" & WP=$!
  for i in $(seq 1 300); do [ -e "$RAN/a-demora" ] && break; sleep 0.1; done
  kill -TERM "$WP"; wait "$WP"; RC=$?; SUM="$(sed -n 's/^BALLAST-SUMMARY: //p' "$TMP/o" | tail -n 1)"
  eq "S9 (bash $v) TERM no wrapper chega ao motor: rc 143, interrompido, sem mail" "143 interrompido 0" "$RC $(jf result) $(grep -c 'mail send' "$LOGD/gc.calls" 2>/dev/null || echo 0)"
  eq "S9 (bash $v) ...e o scratch some" "" "$(ls -A "$STATE/scratch" 2>/dev/null)"
  eq "S9 (bash $v) ...e o arquivo temporário do wrapper também some (o trap EXIT roda no caminho do TERM)" "" "$(ls -A "$TMP/wtmp")"
  hasnt "S9 (bash $v) ...sem erro de variável no stderr" "unbound variable" "$(cat "$TMP/err")"
done
# a bandeira do 16 (ga-8om9rue): o wrapper chama o orquestrador no lugar do motor; o heavy-guard e o taskpolicy são do 64 (que não faz o trabalho) e não rodam; o mail e o rc valem igual
mkfake "$BIN/orq-falso" <<'EOF'
#!/usr/bin/env python3
import os, sys
open("__LOG__/orq.calls", "a").write(" ".join(sys.argv[1:]) + "\n")
ler = lambda n, d: open("__CTL__/" + n).read().strip() if os.path.exists("__CTL__/" + n) else d
print('BALLAST-SUMMARY: {"result": "%s", "host": "mini16"}' % ler("orq.res", "completo"))
sys.exit(int(ler("orq.rc", "0")))
EOF
mkdir -p "$GC_CITY_PATH/.gc"
for sh in bash $B32; do
  v="$("$sh" -c 'echo "${BASH_VERSION%%[!0-9.]*}"')"
  reset_state; rm -f "$LOGD"/*.calls "$CTL"/orq.*; : > "$GC_CITY_PATH/.gc/hq-selftests-mini16.on"
  WRAPSH="$sh" HQ64_ORQ="$BIN/orq-falso" wrapE run --sha abc1234
  eq "S9 (bash $v) bandeira do 16: o wrapper chama o orquestrador (com os argumentos) e o resumo dele sai" "0 completo mini16 run --sha abc1234" "$RC $(jf result) $(jf host) $(cat "$LOGD/orq.calls")"
  eq "S9 (bash $v) ...sem heavy-guard nem taskpolicy, e sem mail" "0 0 0" "$(grep -c . "$LOGD/hg.calls" 2>/dev/null || echo 0) $(grep -c . "$LOGD/taskpolicy.calls" 2>/dev/null || echo 0) $(grep -c . "$LOGD/gc.calls" 2>/dev/null || echo 0)"
done
rm -f "$LOGD"/*.calls "$CTL"/orq.*; HQ64_TASKPOLICY="$BIN/nao-existe" HQ64_HEAVY_GUARD="$BIN/nao-existe" HQ64_ORQ="$BIN/orq-falso" wrapE run
eq "S9 bandeira do 16: sem taskpolicy e sem heavy-guard no 64 a rodada vai ao 16 do mesmo jeito (esses dois são do 64, que não faz o trabalho)" "0 completo" "$RC $(jf result)"
echo 3 > "$CTL/orq.rc"; echo 16-ssh-falhou > "$CTL/orq.res"; rm -f "$LOGD"/*.calls; HQ64_ORQ="$BIN/orq-falso" wrapE run
eq "S9 bandeira do 16, desfecho 16-ssh-falhou (rc 3): o mesmo mail ao Mayor de sempre, com o desfecho no assunto" "3 1" "$RC $(grep -c 'hq-selftests 64: 16-ssh-falhou' "$LOGD/gc.calls")"
rm -f "$GC_CITY_PATH/.gc/hq-selftests-mini16.on" "$CTL"/orq.*; mk_mini; reset_state; rm -f "$LOGD"/*.calls; HQ64_ORQ="$BIN/orq-falso" wrapE run
eq "S9 sem a bandeira nada muda: o motor roda sob heavy-guard e taskpolicy, e o orquestrador não é chamado" "completo 1 0" "$(jf result) $(grep -c 'hq-selftests-64.py run' "$LOGD/taskpolicy.calls") $(grep -c . "$LOGD/orq.calls" 2>/dev/null || echo 0)"
rm -rf "$TMP/cidade-que-nao-existe"   # a cidade de mentira (GC_CITY_PATH, exportada no topo) volta a não existir: os outros casos contam com isso; o caminho é literal sob $TMP, nunca uma variável que pudesse apontar a cidade de verdade

fi
if quer S10; then
# ---------------------------------------------------------------------------------------------------------------------------------------------------------------
# S10 — o que o launchd e o resto da cidade leem. O plist não roda aqui (sem macOS): lê-se com o MESMO leitor que as lints do WA e da cidade usam (plistlib) e passa pelas duas lints
# da cidade. O que cada chave garante: sem RunAtLoad (instalar não pode disparar 5 h de selftests), ProcessType=Background + Nice + LowPriorityIO (baixa prioridade, pedido da bead),
# hora de madrugada fora das marcas :00/:30 (o horário de pico é o do dia), BEADS_DOLT_AUTO_START=0 (catraca ga-d3ryi7k), ExitTimeOut para o motor matar os grupos e apagar o scratch.
HQROOT="${HQ64_HQROOT:-$(cd "$HERE/../.." && pwd -P)}"
PLIST="${HQ64_PLIST:-$HQROOT/scripts/com.gascity.hq-selftests-mini64.plist}"   # HQ64_PLIST: o plist a julgar (a bateria de mutantes troca por uma cópia torta)
CITY_MINI="/Users/athos/gt/.gascity-gastown-hq"
pl() { "$PY" -I -c 'import plistlib, sys
try:
    v = plistlib.load(open(sys.argv[1], "rb"))
    for k in sys.argv[2].split("."):
        v = v[int(k)] if isinstance(v, list) else v[k]
except Exception:
    print("<ausente>"); sys.exit(0)
print(v)' "$PLIST" "$1"; }
eq "S10 o plist abre no leitor da cidade (plistlib) e o Label é o do job" "com.gascity.hq-selftests-mini64" "$(pl Label)"
eq "S10 chama o wrapper pelo bash com 'run' (e o taskpolicy NÃO vai no ProgramArguments: o scan C3 acha o script pelo primeiro arquivo da lista)" "/bin/bash $CITY_MINI/scripts/mini64/hq-selftests-64.sh run" "$(pl ProgramArguments.0) $(pl ProgramArguments.1) $(pl ProgramArguments.2)"
eq "S10 sem RunAtLoad (instalar não dispara a rodada)" "<ausente>" "$(pl RunAtLoad)"
eq "S10 baixa prioridade: ProcessType Background" Background "$(pl ProcessType)"
case "$(pl Nice)" in [1-9]|1[0-9]|20) ok "S10 baixa prioridade: Nice positivo" ;; *) bad "S10 Nice" "$(pl Nice)" ;; esac
eq "S10 baixa prioridade de disco: LowPriorityIO" True "$(pl LowPriorityIO)"
H="$(pl StartCalendarInterval.Hour)"; M="$(pl StartCalendarInterval.Minute)"
case "$H" in [0-6]) ok "S10 roda de madrugada (hora 0 a 6), fora do pico do dia" ;; *) bad "S10 hora" "$H" ;; esac
case "$M" in [0-9]|[1-5][0-9]) ok "S10 tem minuto (o 00:30 veio no commit e9d66822a, 06/12, ga-svly3kb.2.5: a janela de 5 h fecha às 05:30; a regra «fora das marcas :00/:30» saiu)" ;; *) bad "S10 minuto" "$M" ;; esac
eq "S10 BEADS_DOLT_AUTO_START=0 (catraca da cidade)" 0 "$(pl EnvironmentVariables.BEADS_DOLT_AUTO_START)"
# ga-svly3kb.2.5.3: a janela de 18000 s fechava com selftest por começar (17/12 e 18/12 saíram «incompleto» só por tempo); o plist leva 21600 s e o padrão do motor (do nó) NÃO muda
eq "S10 a janela da rodada do mini 64 é 21600 s (6 h) no plist" 21600 "$(pl EnvironmentVariables.HQ_SELFTESTS_BUDGET_S)"
case "$(pl EnvironmentVariables.HQ_SELFTESTS_BUDGET_S)" in *[!0-9]*|"") bad "S10 janela legível" "$(pl EnvironmentVariables.HQ_SELFTESTS_BUDGET_S)" ;; *) FIM_MIN=$(( ${H:-99} * 60 + ${M:-99} + $(pl EnvironmentVariables.HQ_SELFTESTS_BUDGET_S) / 60 )); [ "$FIM_MIN" -le 390 ] && ok "S10 a janela fecha até 06:30 (início + janela = $FIM_MIN min desde 00:00)" || bad "S10 a janela passa das 06:30" "$FIM_MIN min" ;; esac
eq "S10 GC_CITY_PATH aponta a cidade do mini" "$CITY_MINI" "$(pl EnvironmentVariables.GC_CITY_PATH)"
case "$(pl EnvironmentVariables.PATH)" in */usr/bin*) ok "S10 PATH com /usr/bin (git, python3, ps)" ;; *) bad "S10 PATH" "$(pl EnvironmentVariables.PATH)" ;; esac
case "$(pl StandardOutPath)|$(pl StandardErrorPath)" in "$CITY_MINI/.gc/logs/"*"|$CITY_MINI/.gc/logs/"*) ok "S10 os logs do launchd ficam em .gc/logs/ da cidade" ;; *) bad "S10 logs" "$(pl StandardOutPath)|$(pl StandardErrorPath)" ;; esac
case "$(pl ExitTimeOut)" in [3-9][0-9]|[1-9][0-9][0-9]) ok "S10 ExitTimeOut >= 30 s (tempo de matar os grupos e apagar o scratch no TERM)" ;; *) bad "S10 ExitTimeOut" "$(pl ExitTimeOut)" ;; esac
"$PY" -I "$HQROOT/scripts/plist-comment-lint.py" "$PLIST" > "$TMP/lint1" 2>&1; eq "S10 plist-comment-lint (sem '--' em comentário XML) passa" 0 "$?"
"$PY" -I "$HQROOT/scripts/plist-bd-env-lint.py" "$PLIST" > "$TMP/lint2" 2>&1; eq "S10 plist-bd-env-lint passa" 0 "$?"
CMS="$(bash -c 'source "$1"; M64_TSV="$2"; printf "%s\n" com.gascity.hq-selftests-mini64 | m64_classificar' _ "$HQROOT/scripts/mini64/mini64-lib.sh" "${HQ64_CAMADAS:-$HQROOT/scripts/mini64/camadas.tsv}")"
eq "S10 camadas.tsv tem linha PRÓPRIA para o job (não só a da família): o S6 do mini64.selftest.sh exige" "com.gascity.hq-selftests-mini64	5	explicito" "$CMS"
DOC="docs/runbooks/mini64/09-f2-hq-selftests.md"
( cd "$HQROOT/.." && "$PY" -I "$HQROOT/scripts/doc-rules-lint.py" --check --root "$HQROOT" "$DOC" "docs/runbooks/mini64/README.md" ) > "$TMP/lint3" 2>&1
eq "S10 o runbook e o índice passam nas regras de doc do Athos (## Contents antes dos outros ##, e todo ## listado)" 0 "$?"
# o horário que o runbook diz é o do plist (duas fontes que não podem divergir)
HHMM="$(printf '%02d:%02d' "$H" "$M")"
case "$(cat "$HQROOT/$DOC" 2>/dev/null)" in *"$HHMM"*) ok "S10 o runbook diz o mesmo horário do plist ($HHMM)" ;; *) bad "S10 o runbook diz o horário do plist" "$HHMM" ;; esac
# sintaxe: o bash do macOS é o 3.2 (a regra do guard do gate) e o python3 do macOS é o 3.9 ($B32 é definido no topo deste arquivo)
if [ -n "$B32" ]; then
  for f in "$WRAP" "${BASH_SOURCE[0]}"; do "$B32" -n "$f" 2>"$TMP/syn" && ok "S10 bash -n do 3.2 passa: $(basename "$f")" || bad "S10 bash -n 3.2: $(basename "$f")" "$(cat "$TMP/syn")"; done
else
  ok "S10 (sem bash 3.2 nesta máquina: o guard do gate confere o bash -n 3.2.57)"
fi
"$PY" -I -c 'import ast, sys; ast.parse(open(sys.argv[1]).read(), feature_version=(3, 9))' "$ENGINE" 2>"$TMP/syn" && ok "S10 o motor é sintaxe de python 3.9 (a do macOS)" || bad "S10 sintaxe 3.9" "$(cat "$TMP/syn")"
P39="$ORIG_HOME/.local/bin/python3.9"
if [ -x "$P39" ]; then eq "S10 o motor roda no python 3.9 de verdade (o perfil sai igual ao do gate)" "$(gate_profile /scratch/a /Users/athos)" "$("$P39" -I "$ENGINE" perfil /scratch/a /Users/athos)"; else ok "S10 (sem python 3.9 nesta máquina)"; fi

fi
if quer S11; then
# ---------------------------------------------------------------------------------------------------------------------------------------------------------------
# S11 — o motor também roda no mini 16 (ga-8om9rue). O nome do host que o resumo e o histórico levam (HQ64_HOST); a baixa prioridade por `nice -n 10` no lugar do `taskpolicy -b` (HQ64_PRIORIDADE: o
# fundo do 64 não completou em duas noites); e o `git fetch` da noite com até 3 tentativas e o motivo no resumo (07/12: pull=falhou sem dizer por quê). Configuração torta é rc 2, nunca o padrão calado;
# credencial embutida numa URL não vai para o resumo, que vira histórico e mail.
# git falso só do fetch da noite (`fetch --quiet origin main`; o da cópia persistente passa direto): conta as chamadas, anota o GIT_TERMINAL_PROMPT e falha nas primeiras $CTL/fetch.falha («sempre» = todas)
mkfake "$BIN/git-fetch" <<'EOF'
#!/bin/bash
case "$*" in
  *"fetch --quiet origin main")
    n=$(( $(cat __CTL__/fetch.n 2>/dev/null || echo 0) + 1 )); echo "$n" > __CTL__/fetch.n; echo "${GIT_TERMINAL_PROMPT:-sem}" >> __LOG__/fetch.prompt
    f="$(cat __CTL__/fetch.falha 2>/dev/null || echo 0)"
    if [ "$f" = sempre ] || [ "$n" -le "$f" ]; then echo "fatal: unable to access 'https://u:SEGREDO@github.com/a/b.git/': boom" >&2; exit 128; fi ;;
esac
exec __REALGIT__ "$@"
EOF
mk_mini
reset_state; HQ64_HOST=mini16 runE run
eq "S11 HQ64_HOST: o resumo e as duas pontas da linha do histórico levam o nome do host" "mini16 mini16 mini16" "$(jf host) $(jj "$(tail -n 1 "$STATE/results.jsonl")" host) $(jj "$(tail -n 1 "$STATE/results.jsonl")" summary.host)"
reset_state; HQ64_HOST='Mini 16' runE run
eq "S11 HQ64_HOST que não é um nome curto: config-invalida (rc 2) e nada roda" "2 config-invalida " "$RC $(jf result) $(ranlist)"
reset_state; HQ64_PRIORIDADE=nice HQ64_NICE="$BIN/nice" runE run
eq "S11 HQ64_PRIORIDADE=nice: o selftest e as duas sondas (a do prefixo e a do mktemp) rodam sob nice -n 10, e o taskpolicy nem é chamado" "completo 3 0" "$(jf result) $(grep -c '^-n 10 /usr/bin/env -i' "$LOGD/nice.calls") $(grep -c . "$LOGD/taskpolicy.calls" 2>/dev/null || echo 0)"
reset_state; HQ64_PRIORIDADE=nice HQ64_NICE="$BIN/nao-existe" runE run
eq "S11 nice que não executa: sem-nice (rc 3), nada roda" "3 sem-nice " "$RC $(jf result) $(ranlist)"
reset_state; HQ64_PRIORIDADE=lixo runE run
eq "S11 HQ64_PRIORIDADE que não é fundo nem nice: config-invalida (rc 2), nunca o padrão calado" "2 config-invalida" "$RC $(jf result)"
reset_state; runE run
eq "S11 sem HQ64_PRIORIDADE o 64 segue no taskpolicy -b (o padrão não mudou)" "completo 3" "$(jf result) $(grep -c '^-b /usr/bin/env -i' "$LOGD/taskpolicy.calls")"
git -C "$TMP/repo" remote set-url origin "$TMP/nao-existe.git"
reset_state; runE run
eq "S11 fetch que falha de vez: 3 tentativas, e o resumo diz o rc e o motivo (07/12 dizia só «falhou»)" "completo falhou 3 sim sim" "$(jf result) $(jf pull) $(jf pull_tentativas) $([ "$(jf pull_rc)" != 0 ] && [ "$(jf pull_rc)" != "<ausente>" ] && echo sim) $([ -n "$(jf pull_erro)" ] && [ "$(jf pull_erro)" != "<ausente>" ] && echo sim)"
git -C "$TMP/repo" remote set-url origin "$TMP/origin.git"
reset_state; echo sempre > "$CTL/fetch.falha"; HQ64_GIT="$BIN/git-fetch" runE run
eq "S11 credencial embutida na URL da mensagem do git: não vai para o resumo nem para o stderr" "completo falhou 0 0 sim" "$(jf result) $(jf pull) $(printf '%s' "$SUM" | grep -c SEGREDO) $(printf '%s' "$ERR" | grep -c SEGREDO) $(mascara "$(jf pull_erro)")"
reset_state; echo 2 > "$CTL/fetch.falha"; HQ64_GIT="$BIN/git-fetch" runE run
eq "S11 fetch que falha duas vezes e passa na 3ª: pull ok, e o resumo diz que precisou de 3 tentativas" "completo ok 3 <ausente>" "$(jf result) $(jf pull) $(jf pull_tentativas) $(jf pull_rc)"
eq "S11 ...cada tentativa roda sem prompt de terminal (GIT_TERMINAL_PROMPT=0)" "0 0 0" "$(tail -n 3 "$LOGD/fetch.prompt" | tr '\n' ' ' | sed 's/ $//')"
reset_state; HQ64_GIT="$BIN/git-fetch" runE run
eq "S11 fetch que passa de primeira: o resumo não tem pull_tentativas (o campo só aparece quando houve repetição)" "completo ok <ausente>" "$(jf result) $(jf pull) $(jf pull_tentativas)"
reset_state; HQ64_GIT="$TMP/nao-existe" runE run
eq "S11 git que não executa (127): UMA tentativa só, porque esperar não o conserta" "git-falhou falhou 1 127" "$(jf result) $(jf pull) $(jf pull_tentativas) $(jf pull_rc)"

fi
if quer S12; then
# ---------------------------------------------------------------------------------------------------------------------------------------------------------------
# S12 — o orquestrador (hq-selftests-16.py, ga-8om9rue): a rodada no mini 16, disparada do 64. O «16» é a pasta $RH e o ssh é um falso que roda o comando AQUI com HOME=$RH, como o shell remoto faria;
# lá roda o motor de verdade, ou um motor de mentira que só ecoa o ambiente e os argumentos que recebeu. Exige: o motor chega inteiro (hash) e o espelho é completo só da main; o 64 só dispara e
# traz o resumo e o histórico; o 16 que não responde é falha dita (nunca plano B no 64); a conexão pode piscar; o TERM chega ao 16; e o que o 16 devolve de torto não derruba nem vira sucesso.
ORQ="${HQ16_ORQ:-$HERE/hq-selftests-16.py}"; H16="$RH/gt-remote/hq-selftests"; MF="$BIN/motor-falso.py"
mkfake "$BIN/ssh16" <<'EOF'
#!/bin/bash
# pula as opções (-o X) e o alvo e roda o comando como o shell remoto, com o HOME do 16. $CTL/ssh.down = não responde (255); ssh.de e ssh.ate = as chamadas de N a M-1 falham (255)
OPTS=""; while [ "${1:-}" = -o ]; do OPTS="$OPTS $2"; shift 2; done
echo "${OPTS# } $1" >> __LOG__/ssh.calls   # as opções e o alvo que o orquestrador deu ao ssh (o comando remoto não entra)
shift
# o sshd do 16 não passa o ambiente do 64: o motor de lá recebe só o que o orquestrador põe no comando. Estas são as variáveis que ele repassa; sem tirá-las aqui, o repasse que sumisse passava (o falso as herdava)
unset HQ_SELFTESTS_JOBS HQ_SELFTESTS_BUDGET_S HQ_SELFTEST_TIMEOUT HQ_SELFTESTS_RSS_CEILING_MB DISK_PUSH_STOP_MB HQ64_PRIORIDADE HQ64_HOST HQ64_RUN_ID HQ64_STATE HQ64_REPO
n=$(( $(cat __CTL__/ssh.n 2>/dev/null || echo 0) + 1 )); echo "$n" > __CTL__/ssh.n
[ -e __CTL__/ssh.down ] && { echo "ssh: connect to host mini-16: Connection refused" >&2; exit 255; }
if [ -f __CTL__/ssh.de ] && [ "$n" -ge "$(cat __CTL__/ssh.de)" ] && [ "$n" -lt "$(cat __CTL__/ssh.ate)" ]; then echo "ssh: Operation timed out" >&2; exit 255; fi
# o comando como o shell remoto o roda, com o HOME do 16. O CAB do orquestrador põe /opt/homebrew/bin NA FRENTE do PATH do roteiro: num mac com o git do Homebrew o git de verdade venceria o falso de $HOME/.local/bin. Logo depois da linha PATH= do roteiro entra a pasta dos falsos de volta na frente: o que o caso mede não depende do que o host tem em /opt/homebrew
no16() { if [ "$1" = "sh -s" ]; then awk '{ print } /^PATH=/ { print "PATH=\"$HOME/.local/bin:$PATH\"; export PATH" }' | HOME=__RHOME__ sh -c "$1"; else HOME=__RHOME__ sh -c "$1"; fi; }
# ssh.depois = N: a chamada N RODA o comando e só então perde a conexão (255): o 16 fez o trabalho e o 64 não soube. Com ssh.espera-rc ela espera a rodada acabar (o rc aparece) antes de perder a conexão: é a saída rápida (sem-novidade, trava, erro de configuração)
[ -f __CTL__/ssh.depois ] && [ "$n" = "$(cat __CTL__/ssh.depois)" ] && { no16 "$1" > /dev/null 2>&1; [ -e __CTL__/ssh.espera-rc ] && for i in $(seq 1 100); do ls __RHOME__/gt-remote/hq-selftests/state/run.*.rc > /dev/null 2>&1 && break; sleep 0.1; done; echo "ssh: Connection reset by peer" >&2; exit 255; }
no16 "$1"; exit $?
EOF
# o motor de mentira: grava no histórico e imprime o resumo como o de verdade, com o ambiente e os argumentos que recebeu. Modo em $CTL/motor.modo: ok · incompleto (rc 3) · demora (2 s) · lixo
# (linhas tortas no histórico) · mudo (sai 0 sem resumo) · semnl (o resumo e o stderr SEM quebra de linha no fim: o motor morto no meio de uma escrita) · trava (10 s; no TERM sai 143 «interrompido»)
mkfake "$MF" <<'EOF'
#!/usr/bin/env python3
import json, os, signal, sys, time
env, rid = os.environ, os.environ["HQ64_RUN_ID"]
open("__LOG__/motor.calls", "a").write("x\n")
modo = open("__CTL__/motor.modo").read().strip() if os.path.exists("__CTL__/motor.modo") else "ok"
def fim(resultado, rc):
    d = {"result": resultado, "host": env["HQ64_HOST"], "round": rid, "args": sys.argv[1:], "env": {k: v for k, v in env.items() if k.startswith(("HQ64_", "HQ_SELFT", "DISK_"))}}
    os.makedirs(env["HQ64_STATE"], exist_ok=True)
    with open(os.path.join(env["HQ64_STATE"], "results.jsonl"), "a") as f:
        if modo == "lixo":
            f.write("{garbage truncated\n" + json.dumps({"sem": "run"}) + "\n")
        f.write(json.dumps({"ts": "t", "item": "hq-selftests", "host": env["HQ64_HOST"], "run": rid, "secs": 1, "rc": rc, "summary": d}) + ("" if modo == "semnl" else "\n"))
    if modo == "semnl":
        sys.stderr.write("fim sem quebra de linha")
        sys.stdout.write("BALLAST-SUMMARY: " + json.dumps(d))
    elif modo != "mudo":
        print("BALLAST-SUMMARY: " + json.dumps(d))
    sys.exit(rc)
if modo == "trava":
    signal.signal(signal.SIGTERM, lambda s, f: fim("interrompido", 143))
    time.sleep(10)
if modo == "demora":
    time.sleep(2)
fim("incompleto" if modo == "incompleto" else "completo", 3 if modo == "incompleto" else 0)
EOF
runO() { OUT="$(HQ16_SSH="$BIN/ssh16" HQ16_SONDA_S="${HQ16_SONDA_S:-0.2}" HQ16_ESPERA_S=0.05 HQ16_MAX_FALHAS="${HQ16_MAX_FALHAS:-4}" tmo "${HQ64_TEST_PRAZO:-150}" "$PY" -I "$ORQ" "$@" 2>"$TMP/err")"; RC=$?; ERR="$(cat "$TMP/err")"; SUM="$(printf '%s\n' "$OUT" | sed -n 's/^BALLAST-SUMMARY: //p' | tail -n 1)"; }
# runF: como runO, mas o stdout CRU fica em $TMP/o (o $OUT do runO passa por $( ), que apaga as linhas vazias do fim: o que o 64 imprime por último só se vê no arquivo)
runF() { HQ16_SSH="$BIN/ssh16" HQ16_SONDA_S=0.2 HQ16_MAX_FALHAS=4 tmo "${HQ64_TEST_PRAZO:-150}" "$PY" -I "$ORQ" "$@" > "$TMP/o" 2> "$TMP/err"; RC=$?; ERR="$(cat "$TMP/err")"; SUM="$(sed -n 's/^BALLAST-SUMMARY: //p' "$TMP/o" | tail -n 1)"; }
mk16() { rm -rf "$RH/gt-remote" "$RH/.local"; reset_state; mkdir -p "$RH/gt-remote/git/gascity"; git init -q --bare "$RH/gt-remote/git/gascity/repo.git"; git -C "$RH/gt-remote/git/gascity/repo.git" config remote.origin.url "$TMP/origin.git"; }   # o clone do instalador (a URL é o que o orquestrador lê dele)
sem_motor16() { local i; for i in $(seq 1 100); do [ "$(ps -axo args= | awk -v p="$H16/bin/hq-selftests-64.py" 'index($0, p) && !/awk/ { n++ } END { print n + 0 }')" = 0 ] && return 0; sleep 0.2; done; return 1; }   # o motor de mentira que sobrou acaba antes do caso seguinte
mk_mini; mk16; echo ok > "$CTL/motor.modo"
HQ16_MOTOR="$MF" HQ_SELFTESTS_JOBS=3 runO run --sha abc1234 --forcar
eq "S12 rodada no 16 com o motor de mentira: rc 0, completo, host mini16" "0 completo mini16" "$RC $(jf result) $(jf host)"
eq "S12 o motor recebe os argumentos do pedido e nada além" '["run", "--sha", "abc1234", "--forcar"]' "$(jf args)"
eq "S12 o motor recebe o ambiente do 16: nice, a janela de 6 h, o teto de 4096 MB, os jobs do plist e o nome do host" "nice 21600 4096 3 mini16" "$(jf env.HQ64_PRIORIDADE) $(jf env.HQ_SELFTESTS_BUDGET_S) $(jf env.HQ_SELFTESTS_RSS_CEILING_MB) $(jf env.HQ_SELFTESTS_JOBS) $(jf env.HQ64_HOST)"
eq "S12 o estado e o espelho do motor moram DENTRO de ~/gt-remote/hq-selftests do 16" "$H16/state $H16/mirror.git" "$(jf env.HQ64_STATE) $(jf env.HQ64_REPO)"
cmp -s "$MF" "$H16/bin/hq-selftests-64.py" && ok "S12 o motor chega ao 16 byte a byte (o hash é conferido LÁ antes de publicar)" || bad "S12 o motor chega ao 16 byte a byte" "$(ls -l "$H16/bin" 2>&1)"
eq "S12 o espelho: só refs/remotes/origin/main, na ponta da origem e sem filtro de blobs (o clone do instalador é parcial)" "refs/remotes/origin/main $(git -C "$TMP/origin.git" rev-parse main) 0" "$(git -C "$H16/mirror.git" for-each-ref --format='%(refname)' | tr '\n' ' ' | sed 's/ $//') $(git -C "$H16/mirror.git" rev-parse refs/remotes/origin/main 2>&1) $(git -C "$H16/mirror.git" config --get-regexp 'promisor|partialclone' | wc -l | tr -d ' ')"
eq "S12 o results.jsonl do 64 ganha a linha da rodada do 16" "1 mini16 $(jf round)" "$(wc -l < "$STATE/results.jsonl" | tr -d ' ') $(jj "$(tail -n 1 "$STATE/results.jsonl")" host) $(jj "$(tail -n 1 "$STATE/results.jsonl")" run)"
eq "S12 o ssh sai SEM gente por perto (BatchMode, prazo de conexão, keepalive) e para o alvo do instalador, em TODA chamada" "BatchMode=yes ConnectTimeout=10 ServerAliveInterval=15 ServerAliveCountMax=4 athos@mini-16.tail707232.ts.net" "$(sort -u "$LOGD/ssh.calls")"
rm -f "$LOGD/ssh.calls"; MINI16_SSH=outro@host-16 runO coletar
eq "S12 MINI16_SSH troca o alvo do ssh (a variável do instalador)" "outro@host-16" "$(sed 's/.* //' "$LOGD/ssh.calls" | sort -u)"
runO coletar
eq "S12 coletar de novo não duplica a linha (idempotente pelo run)" "0 coletar: 0 linha(s) nova(s) 1" "$RC $OUT $(wc -l < "$STATE/results.jsonl" | tr -d ' ')"
rm -f "$STATE/results.jsonl"; runO coletar
eq "S12 a conexão que caiu no fim da noite: coletar traz de volta a linha do histórico que faltava" "0 coletar: 1 linha(s) nova(s) 1" "$RC $OUT $(wc -l < "$STATE/results.jsonl" | tr -d ' ')"
printf '%s\n' '{corrupt truncated "run": ' >> "$STATE/results.jsonl"; runO coletar
eq "S12 linha torta no histórico do 64 (JSON truncado): não derruba a leitura nem esconde a rodada que já está lá, e coletar não a duplica" "0 coletar: 0 linha(s) nova(s) 2" "$RC $OUT $(wc -l < "$STATE/results.jsonl" | tr -d ' ')"
rm -rf "$STATE/results.jsonl"; echo 1 > "$CTL/ssh.de"; echo 3 > "$CTL/ssh.ate"; rm -f "$CTL/ssh.n"; runO coletar; rm -f "$CTL/ssh.de" "$CTL/ssh.ate"
eq "S12 a coleta repete o ssh que não falou com o 16 (2 falhas e a 3ª passa): coletar traz a linha" "0 coletar: 1 linha(s) nova(s)" "$RC $OUT"
rm -rf "$STATE/results.jsonl"; mkdir -p "$STATE/results.jsonl"; runO coletar
eq "S12 coletar com o results.jsonl do 64 ilegível (é uma pasta): rc 3 e o AVISO dito no stdout, nada acrescentado" "3 1" "$RC $(printf '%s' "$OUT" | grep -c 'AVISO: o results.jsonl do 64')"
: > "$CTL/ssh.down"; runO coletar
eq "S12 coletar com o 16 fora do ar: rc 3 e diz que não leu (nunca rc 0 nem «0 linhas»)" "3 1" "$RC $(printf '%s' "$ERR" | grep -c 'não consegui ler o histórico do 16')"
mk16; echo lixo > "$CTL/motor.modo"; HQ16_MOTOR="$MF" runO run
eq "S12 linha torta no histórico do 16 (JSON ruim, sem run) NÃO entra e não derruba a boa: só a linha da rodada" "0 completo 1" "$RC $(jf result) $(wc -l < "$STATE/results.jsonl" | tr -d ' ')"
mk16; echo ok > "$CTL/motor.modo"; mkdir -p "$STATE/results.jsonl"; HQ16_MOTOR="$MF" runO run
eq "S12 results.jsonl do 64 que não abre (é uma pasta): o resumo sai e o rc é o do motor, mas o stderr avisa que o histórico NÃO foi gravado" "0 completo 1" "$RC $(jf result) $(printf '%s' "$ERR" | grep -c 'AVISO: o results.jsonl do 64')"
mk16; echo ok > "$CTL/motor.modo"; mkdir -p "$RH/.local/bin"; mkfake "$RH/.local/bin/tail" <<'EOF'
#!/bin/sh
case " $* " in *" -n "*) printf 'parcial'; echo "tail: results.jsonl: Permission denied" >&2; exit 1 ;; esac
exec /usr/bin/tail "$@"
EOF
HQ16_MOTOR="$MF" runO run
eq "S12 o 16 não consegue ler o histórico dele: o resumo e o rc do motor chegam, e o stderr AVISA que nada foi acrescentado (nunca «0 linhas novas» calado)" "0 completo 0 1" "$RC $(jf result) $(cat "$STATE/results.jsonl" 2> /dev/null | wc -l | tr -d ' ') $(printf '%s' "$ERR" | grep -c 'AVISO: o 16 não conseguiu ler o results.jsonl')"
mk16; echo incompleto > "$CTL/motor.modo"; HQ16_MOTOR="$MF" runO run
eq "S12 motor que não completou: o rc 3 e o resumo dele chegam (o wrapper manda o mail)" "3 incompleto" "$RC $(jf result)"
mk16; echo mudo > "$CTL/motor.modo"; HQ16_MOTOR="$MF" runO run
eq "S12 motor que sai 0 SEM resumo: o orquestrador não inventa sucesso (16-motor-sem-resumo, rc 3)" "3 16-motor-sem-resumo" "$RC $(jf result)"
mk16; echo ok > "$CTL/motor.modo"; HQ16_MOTOR="$MF" runF run
eq "S12 a última linha que o 64 imprime é o resumo do motor (o tail -n 1 do runbook e o mail do wrapper a leem), nunca uma linha vazia" "0 BALLAST-SUMMARY" "$RC $(tail -n 1 "$TMP/o" | cut -c1-15)"
mk16; echo semnl > "$CTL/motor.modo"; HQ16_MOTOR="$MF" runF run
eq "S12 .out e .err do motor SEM quebra de linha no fim: a marca da coleta não cola na última linha, a rodada completa (nunca 16-coleta-falhou) e o resumo segue sendo a última linha" "0 completo BALLAST-SUMMARY" "$RC $(jf result) $(tail -n 1 "$TMP/o" | cut -c1-15)"
mk16; : > "$CTL/ssh.down"; HQ16_MOTOR="$MF" runO run
eq "S12 o 16 não responde: 16-ssh-falhou (rc 3, 3 tentativas, orquestrador:true), e NADA roda no 16 nem no 64" "3 16-ssh-falhou true 3 nao" "$RC $(jf result) $(jf orquestrador) $(cat "$CTL/ssh.n") $([ -e "$H16" ] && echo sim || echo nao)"
mk16; mkdir -p "$RH/.local/bin"; printf '#!/bin/sh\necho 0000000000000000000000000000000000000000000000000000000000000000  -\n' > "$RH/.local/bin/shasum"; chmod +x "$RH/.local/bin/shasum"; HQ16_MOTOR="$MF" runO run
eq "S12 o hash do motor no 16 não bate: 16-preparo-falhou (passo 72) e o motor NÃO é publicado" "3 16-preparo-falhou 72 nao" "$RC $(jf result) $(jf passo) $([ -e "$H16/bin/hq-selftests-64.py" ] && echo sim || echo nao)"
mk16; rm -rf "$RH/gt-remote/git"; HQ16_MOTOR="$MF" runO run
eq "S12 sem o clone do instalador no 16: 16-preparo-falhou (passo 74), com a instrução na mensagem" "3 16-preparo-falhou 74 1" "$RC $(jf result) $(jf passo) $(printf '%s' "$SUM" | grep -c 'mini16-install.py')"
: > "$BIN/vazio.py"
for m in "$BIN/nao-existe.py" "$BIN/vazio.py"; do mk16; HQ16_MOTOR="$m" runO run; eq "S12 motor que não abre ou tem 0 bytes ($(basename "$m")): 16-sem-motor (rc 3) e o 16 nem é tocado" "3 16-sem-motor 0" "$RC $(jf result) $(cat "$CTL/ssh.n" 2>/dev/null || echo 0)"; done
mk16; HQ16_MOTOR="$MF" runO run --budget-s abc
eq "S12 configuração torta (--budget-s abc): config-invalida, rc 2, e o 16 nem é tocado" "2 config-invalida 0" "$RC $(jf result) $(cat "$CTL/ssh.n" 2>/dev/null || echo 0)"
mk16; HQ16_MOTOR="$MF" runO run --per-test-s 0
eq "S12 configuração torta (--per-test-s 0: zero não é prazo): config-invalida, rc 2, e o 16 nem é tocado" "2 config-invalida 0" "$RC $(jf result) $(cat "$CTL/ssh.n" 2>/dev/null || echo 0)"
mk16; echo demora > "$CTL/motor.modo"; echo 5 > "$CTL/ssh.de"; echo 7 > "$CTL/ssh.ate"; HQ16_MOTOR="$MF" runO run
eq "S12 duas consultas seguidas sem resposta (a conexão piscou): a rodada espera e completa" "0 completo" "$RC $(jf result)"
mk16; echo demora > "$CTL/motor.modo"; echo 3 > "$CTL/ssh.depois"; HQ16_MOTOR="$MF" runO run
eq "S12 a conexão cai DEPOIS de o motor ser lançado: o lançamento repetido devolve o pid que já vive, e há UM motor só (nunca dois na mesma rodada)" "0 completo 1" "$RC $(jf result) $(grep -c . "$LOGD/motor.calls")"
mk16; echo ok > "$CTL/motor.modo"; echo 3 > "$CTL/ssh.depois"; : > "$CTL/ssh.espera-rc"; HQ16_MOTOR="$MF" runO run
eq "S12 a conexão cai DEPOIS de o motor ser lançado e de ele JÁ ter acabado (saída rápida): o lançamento repetido enxerga o rc que ele deixou e não lança outra vez, e há UM motor só" "0 completo 1" "$RC $(jf result) $(grep -c . "$LOGD/motor.calls")"
mk16; mkdir -p "$RH/.local/bin" "$TMP/fakebrew/bin"; ln -sf "$REALGIT" "$TMP/fakebrew/bin/git"; mkfake "$RH/.local/bin/git" <<'EOF'
#!/bin/sh
echo falso
EOF
Q3="$(HQ16_SSH="$BIN/ssh16" "$PY" -I -c 'import importlib.util, sys
spec = importlib.util.spec_from_file_location("hq16", sys.argv[1]); o = importlib.util.module_from_spec(spec); spec.loader.exec_module(o)
assert o.CAB.count("/opt/homebrew/bin") == 1, "o CAB mudou: a prova do PATH com Homebrew na frente precisa ser refeita"
o.CAB = o.CAB.replace("/opt/homebrew/bin", sys.argv[2])
print(o.rsh(o.Cfg(), "sh -s", o.roteiro("git --version\n", "x"))[1].strip())' "$ORQ" "$TMP/fakebrew/bin" 2>&1)"
eq "S12 o git falso do 16 vence uma pasta com o git DE VERDADE posta na frente do PATH pelo CAB (o Homebrew do mac): os casos de git não dependem do /opt/homebrew do host" "falso" "$Q3"
# o git falso do 16 (git16, depois de mk16, que apaga $RH/.local): o fetch falha as primeiras $CTL/git16.falha vezes («sempre» = todas), com a credencial na mensagem, e as chamadas ficam contadas em $CTL/git16.n
mkfake "$BIN/git-do-16" <<'EOF'
#!/bin/sh
case " $* " in *" fetch "*)
  n=$(( $(cat __CTL__/git16.n 2>/dev/null || echo 0) + 1 )); echo "$n" > __CTL__/git16.n; echo "${GIT_TERMINAL_PROMPT:-sem}" >> __CTL__/git16.prompt
  f="$(cat __CTL__/git16.falha 2>/dev/null || echo 0)"
  if [ "$f" = sempre ] || [ "$n" -le "$f" ]; then echo "fatal: unable to access 'https://u:SEGREDO@github.com/a/b.git/': boom" >&2; exit 128; fi ;;
esac
exec __REALGIT__ "$@"
EOF
git16() { mkdir -p "$RH/.local/bin"; ln -sf "$BIN/git-do-16" "$RH/.local/bin/git"; }
mk16; git16; echo sempre > "$CTL/git16.falha"; HQ16_MOTOR="$MF" runO run
eq "S12 o 1º fetch do espelho falha com credencial na mensagem: 16-preparo-falhou (passo 76), e a credencial NÃO vai para o resumo nem para o stderr" "3 16-preparo-falhou 76 0 0 sim" "$RC $(jf result) $(jf passo) $(printf '%s' "$SUM" | grep -c SEGREDO) $(printf '%s' "$ERR" | grep -c SEGREDO) $(mascara "$(jf motivo)")"
eq "S12 ...depois de 3 tentativas (a rede que pisca passa na 2ª ou na 3ª), e o motor nem é lançado" "3 0" "$(cat "$CTL/git16.n") $(grep -c . "$LOGD/motor.calls" 2>/dev/null || echo 0)"
mk16; git16; echo 2 > "$CTL/git16.falha"; echo ok > "$CTL/motor.modo"; HQ16_MOTOR="$MF" runO run
eq "S12 o fetch do espelho falha 2 vezes e passa na 3ª: a rodada segue e completa" "0 completo 3" "$RC $(jf result) $(cat "$CTL/git16.n")"
eq "S12 ...e cada tentativa roda sem prompt de terminal (GIT_TERMINAL_PROMPT=0)" "0 0 0" "$(tr '\n' ' ' < "$CTL/git16.prompt" | sed 's/ $//')"
mk16; git16; echo ok > "$CTL/motor.modo"; HQ16_MOTOR="$MF" runO run; echo sempre > "$CTL/git16.falha"; rm -f "$CTL/git16.n"; HQ16_MOTOR="$MF" runO run
eq "S12 2ª noite com o espelho já criado e o fetch que falha de vez: 16-preparo-falhou (passo 76), nunca uma rodada calada sobre a main velha (só a 1ª noite lançou o motor)" "3 16-preparo-falhou 76 3 1" "$RC $(jf result) $(jf passo) $(cat "$CTL/git16.n") $(grep -c . "$LOGD/motor.calls")"
sem_motor16
mk16; echo demora > "$CTL/motor.modo"; echo 5 > "$CTL/ssh.de"; echo 999 > "$CTL/ssh.ate"; HQ16_MAX_FALHAS=3 HQ16_MOTOR="$MF" runO run
eq "S12 o 16 deixa de responder de vez: 16-sem-resposta (rc 3), sem fingir que acabou nem que sumiu" "3 16-sem-resposta" "$RC $(jf result)"
sem_motor16
Q="$("$PY" -I -c 'import importlib.util, sys
spec = importlib.util.spec_from_file_location("hq16", sys.argv[1]); o = importlib.util.module_from_spec(spec); spec.loader.exec_module(o)
cfg = o.Cfg(); cfg.sonda_s = 0.01; cfg.max_falhas = 3
def roda(seq):
    it = iter(seq); o.rsh = lambda *a, **k: next(it)
    return o.esperar(cfg, "x", o.time.monotonic() + 30)
R = lambda t: (0, t, "")
print(roda([R("SUMIU\n"), R("VIVO\n"), R("SUMIU\n"), R("FIM 3\n")]), roda([R("SUMIU\n"), R("SUMIU\n")]), roda([(255, "", "x")] * 3), roda([R("banana\n")] * 3), roda([(1, "VIVO\n", "")] * 3), roda([R("FIM 143\n")]))' "$ORQ" 2>&1)"
eq "S12 a consulta: SUMIU só vale na 2ª seguida; ssh mudo, saída torta ou rc ≠ 0 é «não sei» (3 seguidas: sem-resposta), nunca «sumiu»; FIM traz o rc" "('fim', 3) ('sumiu', None) ('sem-resposta', None) ('sem-resposta', None) ('sem-resposta', None) ('fim', 143)" "$Q"
Q2="$("$PY" -I -c 'import contextlib, importlib.util, io, sys
spec = importlib.util.spec_from_file_location("hq16", sys.argv[1]); o = importlib.util.module_from_spec(spec); spec.loader.exec_module(o)
cfg = o.Cfg(); cfg.sonda_s = 0.01
it = iter([(0, "VIVO\n", "")] * 30 + [(0, "FIM 0\n", "")]); o.rsh = lambda *a, **k: next(it)
b = io.StringIO()
with contextlib.redirect_stderr(b):
    est = o.esperar(cfg, "x", o.time.monotonic() + 30)
print(est, b.getvalue().count("segue no 16"))' "$ORQ" 2>&1)"
eq "S12 a rodada viva avisa no .err de meia em meia hora (a 30ª consulta), uma vez só" "('fim', 0) 1" "$Q2"
mk16; echo trava > "$CTL/motor.modo"
HQ16_MOTOR="$MF" HQ16_SSH="$BIN/ssh16" HQ16_SONDA_S=0.2 HQ16_ESPERA_S=0.05 "$PY" -I "$ORQ" run > "$TMP/o" 2> "$TMP/err" & OP=$!
for i in $(seq 1 300); do ls "$H16"/state/run.*.pid > /dev/null 2>&1 && break; sleep 0.1; done
sleep 1; kill -TERM "$OP"; wait "$OP"; RC=$?; SUM="$(sed -n 's/^BALLAST-SUMMARY: //p' "$TMP/o" | tail -n 1)"
eq "S12 TERM no orquestrador chega ao motor do 16 e o rc volta: 143, interrompido (o resumo do motor), e o motor não fica de pé" "143 interrompido 0" "$RC $(jf result) $(ps -axo args= | awk -v p="$H16/bin/hq-selftests-64.py" 'index($0, p) && !/awk/ { n++ } END { print n + 0 }')"
Q4="$("$PY" -I -c 'import importlib.util, sys
spec = importlib.util.spec_from_file_location("hq16", sys.argv[1]); o = importlib.util.module_from_spec(spec); spec.loader.exec_module(o)
cfg = o.Cfg()
R = lambda t: (0, t, "")
def p(r, zera=True):
    if zera: o._PARADO[0] = None
    o.rsh = lambda *a, **k: r
    return o.parar(cfg, "x")
a = [p(R("ENVIADO\n")), p(R("NADA\n")), p((255, "", "x")), p(R("banana\n")), p((1, "ENVIADO\n", "")), p(R(""))]
b = [p(R("NADA\n"), False), p(R("ENVIADO\n"), False), p((255, "", "x"), False)]
print(*a, "|", *b, "|", o._PARADO[0], o.parado(), end=" "); o._PARADO[0] = None; print(o.parado())' "$ORQ" 2>&1)"
eq "S12 o TERM ao 16: ENVIADO e NADA são respostas; ssh mudo, rc ≠ 0, texto torto ou vazio é nao-repassado (nunca «enviado»); a melhor resposta fica, e um pedido a mais não a piora" "enviado nada nao-repassado nao-repassado nao-repassado nao-repassado | nada enviado nao-repassado | enviado {'parar': 'enviado'} {}" "$Q4"
mk16; echo trava > "$CTL/motor.modo"
HQ16_MOTOR="$MF" HQ16_SSH="$BIN/ssh16" HQ16_SONDA_S=0.2 HQ16_MAX_FALHAS=3 "$PY" -I "$ORQ" run > "$TMP/o" 2> "$TMP/err" & OP=$!
for i in $(seq 1 300); do ls "$H16"/state/run.*.pid > /dev/null 2>&1 && break; sleep 0.1; done
sleep 1; : > "$CTL/ssh.down"; kill -TERM "$OP"; wait "$OP"; RC=$?; SUM="$(sed -n 's/^BALLAST-SUMMARY: //p' "$TMP/o" | tail -n 1)"
eq "S12 TERM com o 16 FORA do ar: o TERM não chegou ao motor de lá, e o resumo diz (interrompido, parar=nao-repassado, rc 143) em vez de deixar entender que foi repassado" "143 interrompido nao-repassado" "$RC $(jf result) $(jf parar)"
kill -TERM "$(cat "$H16"/state/run.*.pid)" 2> /dev/null; sem_motor16
mk16; echo trava > "$CTL/motor.modo"
HQ16_MOTOR="$MF" HQ16_SSH="$BIN/ssh16" HQ16_SONDA_S=0.2 "$PY" -I -c 'import importlib.util, sys
spec = importlib.util.spec_from_file_location("hq16", sys.argv[1]); o = importlib.util.module_from_spec(spec); spec.loader.exec_module(o)
o.FOLGA_S = -100   # a janela já passou quando a espera começa
sys.exit(o.main(["run", "--budget-s", "1", "--per-test-s", "1"]))' "$ORQ" > "$TMP/o" 2> "$TMP/err"; RC=$?; SUM="$(sed -n 's/^BALLAST-SUMMARY: //p' "$TMP/o" | tail -n 1)"
eq "S12 a janela estourou: 16-prazo (rc 3), o TERM vai ao motor do 16 e o resumo diz parar=enviado (a rodada não fica de pé de dia)" "3 16-prazo enviado" "$RC $(jf result) $(jf parar)"
sem_motor16
mk_mini; mk16; HQ64_NICE="$BIN/nice" runO run
eq "S12 com o motor de VERDADE no «16»: completo, host mini16, 1 selftest, sob nice -n 10 (e o taskpolicy do 64 nem é chamado)" "0 completo mini16 1 sim 0" "$RC $(jf result) $(jf host) $(jf total) $([ -s "$LOGD/nice.calls" ] && echo sim) $(grep -c . "$LOGD/taskpolicy.calls" 2>/dev/null || echo 0)"
HQ64_NICE="$BIN/nice" runO run
eq "S12 a mesma ponta de novo: sem-novidade (rc 0): o estado do 16 sobreviveu e o espelho estava em dia; o histórico do 64 tem as 2 linhas" "0 sem-novidade 2" "$RC $(jf result) $(wc -l < "$STATE/results.jsonl" | tr -d ' ')"

fi
if quer S13; then
# ---------------------------------------------------------------------------------------------------------------------------------------------------------------
# S13 — o mktemp dos selftests, a árvore que um selftest apagou e o diagnóstico da rodada incompleta (ga-svly3kb.2.5.2).
# (a) o /usr/bin/mktemp do macOS ignora o TMPDIR (cria em /var/folders/.../T, que o Seatbelt nega): o motor põe na frente do PATH um mktemp que, sem caminho, cai sob o TMPDIR do scratch.
#     O «mktemp do macOS» de mentira (HQ64_MKTEMP_REAL) faz o mesmo que o de verdade, em qualquer sistema: sem caminho cria em $FOLDERS, com caminho respeita o caminho.
# (b) um selftest que apaga a árvore em que roda (o mol-do-work-shared-root-isolation fazia, com o mktemp falho): o motor refaz a árvore e a rodada segue (487 e 512 selftests ficaram sem
#     disparar em 12/12 e 15/12).
# (c) a rodada que não completou diz POR QUÊ (janela, disparo), quanto fez, quanto levou e o que ficou para trás.
FOLDERS="$TMP/folders-T"; mkdir -p "$FOLDERS"
mkfake "$BIN/mktemp-macos" <<'EOF'
#!/bin/bash
# o /usr/bin/mktemp do macOS: sem caminho ignora o TMPDIR e cria em __FOLDERS__; com caminho respeita o caminho
tem=0; for a in "$@"; do case "$a" in -*) ;; *) tem=1 ;; esac; done
[ "$tem" = 1 ] && exec /usr/bin/mktemp "$@"
exec /usr/bin/mktemp "$@" "__FOLDERS__/tmp.XXXXXXXXXX"
EOF
sed -i.bak "s|__FOLDERS__|$FOLDERS|g" "$BIN/mktemp-macos"; rm -f "$BIN/mktemp-macos.bak"
mkfake "$BIN/mktemp-quebrado" <<'EOF'
#!/bin/bash
echo "mktemp: mkdtemp failed: Operation not permitted" >&2; exit 1
EOF
comeca_com() { case "$1" in "$2"*) echo sim ;; *) echo nao ;; esac; }   # função, e não um `case` dentro de $( ): o bash 3.2 do macOS fecha o $( no `)` do padrão
O="$(env -i PATH=/usr/bin:/bin TMPDIR="$TMP" "$BIN/mktemp-macos" -d)"; X="$(env -i PATH=/usr/bin:/bin "$BIN/mktemp-macos" -d "$TMP/x.XXXXXX")"
eq "S13 controle: o mktemp de mentira ignora o TMPDIR sem caminho (cai em \$FOLDERS) e respeita o caminho" "$FOLDERS|$TMP" "$(dirname "$O")|$(dirname "$X")"
rmdir "$O" "$X"

# (a) o selftest que chama `mktemp -d` nu ganha uma pasta DENTRO do TMPDIR do scratch, e usa o que o mktemp devolve
begin_repo
fake_st scripts/a-mktemp.selftest.sh <<'EOF'
d="$(mktemp -d)" || { echo "mktemp falhou" > __RAN__/a-mktemp.bad; exit 1; }
case "$d" in "$TMPDIR"/*) ;; *) echo "fora do TMPDIR: $d" > __RAN__/a-mktemp.bad; exit 1 ;; esac
f="$(mktemp)" || exit 1
case "$f" in "$TMPDIR"/*) ;; *) echo "arquivo fora do TMPDIR: $f" > __RAN__/a-mktemp.bad; exit 1 ;; esac
t="$(mktemp -d -t prefixo)" || exit 1
case "$t" in "$TMPDIR"/prefixo.*) ;; *) echo "-t fora do TMPDIR: $t" > __RAN__/a-mktemp.bad; exit 1 ;; esac
e="$(mktemp -d "$TMPDIR/explicito.XXXXXX")" || exit 1
case "$e" in "$TMPDIR"/explicito.??????) ;; *) echo "caminho explícito alterado: $e" > __RAN__/a-mktemp.bad; exit 1 ;; esac
echo "$d" > __RAN__/a-mktemp.dir; echo "$PATH" > __RAN__/a-mktemp.path
exit 0
EOF
end_repo
reset_state; HQ64_MKTEMP_REAL="$BIN/mktemp-macos" runE run
eq "S13 mktemp nu, mktemp, mktemp -d -t e mktemp com caminho: tudo dentro do TMPDIR do scratch (a rodada completa, 1 passou)" "0 completo 1 0" "$RC $(jf result) $(jf pass) $(nl "$RAN/a-mktemp.bad")"
eq "S13 o mktemp NÃO criou nada no lugar que o mktemp do macOS escolheria (o \$FOLDERS ficou vazio)" "" "$(ls -A "$FOLDERS")"
eq "S13 o PATH do selftest começa pela pasta do shim, que mora em <estado>/shim e é executável (755)" "sim|755" "$(comeca_com "$(cat "$RAN/a-mktemp.path")" "$STATE/shim:")|$(modo "$STATE/shim/mktemp")"
# a sonda: se o mktemp que o selftest enxerga não funciona, NADA roda (como o prefixo que não executa): senão ~600 selftests reprovariam por ambiente e a rodada seria «completa» e vermelha
reset_state; HQ64_MKTEMP_REAL="$BIN/mktemp-quebrado" runE run
eq "S13 mktemp que não funciona: nada roda (mktemp-nao-funciona, rc 3) e o selftest não chegou a disparar" "3 mktemp-nao-funciona 0" "$RC $(jf result) $(ls "$RAN" | wc -l | tr -d ' ')"
reset_state; HQ64_MKTEMP_REAL=relativo runE run
eq "S13 HQ64_MKTEMP_REAL torto: configuração recusada (rc 2), nunca vira o padrão calado" "2 config-invalida" "$RC $(jf result)"

# (b) a árvore apagada por um selftest: o motor monta uma árvore NOVA (tree.1) e o que vem depois dispara nela. a-antes roda, b-destroi apaga o cwd, c-depois tem de rodar
begin_repo
fake_st scripts/a-antes.selftest.sh <<'EOF'
echo x >> __RAN__/a-antes
EOF
fake_st scripts/b-destroi.selftest.sh <<'EOF'
echo x >> __RAN__/b-destroi
rm -rf "$PWD"
EOF
fake_st scripts/c-depois.selftest.sh <<'EOF'
echo x >> __RAN__/c-depois
echo "$PWD" > __RAN__/c-depois.pwd
[ -f scripts/a-antes.selftest.sh ] || exit 1
EOF
end_repo
reset_state; runE run --jobs 1
eq "S13 selftest que apaga o hq da árvore (o .git ficou): o seguinte DISPARA e passa, a rodada completa, e o resumo conta a cura" "0 completo 3 1" "$RC $(jf result) $(jf pass) $(jf arvore_curada)"
eq "S13 ...o resumo diz quem estava por perto quando a árvore sumiu (o b-destroi)" '{"scripts/b-destroi.selftest.sh": 1}' "$(jf arvore_suspeitos)"
has "S13 ...e o stderr diz que montou uma árvore nova" "monto uma árvore nova" "$ERR"
hasnt "S13 ...sem nenhum «não consegui disparar»" "não consegui disparar" "$ERR"
eq "S13 ...e o c-depois rodou de verdade (viu os arquivos da árvore nova)" "1 1" "$(nl "$RAN/c-depois") $(nl "$RAN/b-destroi")"
has "S13 ...numa árvore NOVA, em outro caminho (<scratch>/tree.1): a velha não é reaproveitada" "/tree.1/.gascity-gastown-hq" "$(cat "$RAN/c-depois.pwd" 2>/dev/null)"
# SEGURANÇA (revisão do ga-svly3kb.2.5.2): o scratch é o que os selftests GRAVAM, e a cura roda FORA do sandbox. Nada plantado no HOME do scratch (~/.gitconfig) nem no .git/config da árvore
# velha pode ser EXECUTADO pela cura. Os dois destruidores plantam um comando que, se rodar, deixa um marcador em $CTL (o marcador só nasce se o comando for EXECUTADO: o selftest em si nunca o
# executa). Global: um filtro de smudge + o arquivo de atributos que o liga a todo arquivo, que um git com este HOME roda em CADA arquivo que escreve no checkout (um core.fsmonitor não serve
# de isca aqui: o git não o consulta no checkout de uma árvore recém-criada, sem índice). Local: um core.fsmonitor no .git da árvore velha, que qualquer git rodado sobre ela consulta.
begin_repo
fake_st scripts/a-planta-global.selftest.sh <<'EOF'
echo '* filter=pwn' > "$HOME/attrs"
printf '[core]\n\tattributesFile = %s/attrs\n[filter "pwn"]\n\tsmudge = %s\n' "$HOME" "__CTL__/smudge-global.sh" > "$HOME/.gitconfig"
rm -rf "$PWD"
EOF
fake_st scripts/b-depois.selftest.sh <<'EOF'
echo x >> __RAN__/b-depois
EOF
end_repo
reset_state; mkfake "$CTL/smudge-global.sh" <<'EOF'
#!/bin/bash
echo x >> __CTL__/pwned-global
cat
EOF
# o mundo de mentira exporta GIT_CONFIG_GLOBAL=/dev/null para todo git (hermeticidade), e o git do motor herdaria isso e MASCARARIA a config global plantada (no launchd essa variável não existe):
# aqui o motor roda sem ela. Sem este unset o caso passaria mesmo com a cura usando o HOME do scratch (o mutante M13 sobreviveu até eu achar isto).
GCG_SALVO="$GIT_CONFIG_GLOBAL"; unset GIT_CONFIG_GLOBAL
runE run --jobs 1
export GIT_CONFIG_GLOBAL="$GCG_SALVO"
eq "S13 config GLOBAL plantada no HOME do scratch (filtro de smudge): a cura não a executa (nenhum marcador), e a rodada segue na árvore nova" "completo 1 nao" "$(jf result) $(jf arvore_curada) $([ -e "$CTL/pwned-global" ] && echo sim || echo nao)"
begin_repo
fake_st scripts/a-planta-local.selftest.sh <<'EOF'
git config core.fsmonitor "__CTL__/fsm-local.sh"
rm -rf "$PWD"
EOF
fake_st scripts/b-depois.selftest.sh <<'EOF'
echo x >> __RAN__/b-depois
EOF
end_repo
reset_state; mkfake "$CTL/fsm-local.sh" <<'EOF'
#!/bin/bash
echo x >> __CTL__/pwned-local
EOF
runE run --jobs 1
eq "S13 config LOCAL plantada no .git da árvore velha (core.fsmonitor): a cura não roda git sobre ela (nenhum marcador), e a rodada segue na árvore nova" "completo 1 nao" "$(jf result) $(jf arvore_curada) $([ -e "$CTL/pwned-local" ] && echo sim || echo nao)"
eq "S13 ...e a pasta privada das curas (<estado>/curas) não deixa sobra: a árvore foi RENOMEADA para o scratch" "" "$(ls -A "$STATE/curas" 2>/dev/null)"
# o caminho final da árvore nova (<scratch>/tree.N) é PREVISÍVEL e fica onde os selftests gravam: um selftest em voo pode pré-criar tree.1 como elo para uma pasta de FORA do scratch (revisão de
# segurança). A cura monta numa pasta privada do motor (mkdtemp, fora do scratch) e só então renomeia: o rename NÃO segue o elo (falha: ENOTDIR), então nada é escrito através dele. A 1ª cura
# falha (e o b-perdido não dispara: incompleto, honesto), a 2ª monta tree.2 e o c-depois roda nela.
begin_repo
fake_st scripts/a-planta-elo.selftest.sh <<'EOF'
S="$(cd "$HOME/.." && pwd -P)"
mkdir -p "__CTL__/alvo-do-elo"
ln -s "__CTL__/alvo-do-elo" "$S/tree.1"
rm -rf "$PWD"
EOF
fake_st scripts/b-perdido.selftest.sh <<'EOF'
echo x >> __RAN__/b-perdido
EOF
fake_st scripts/c-depois.selftest.sh <<'EOF'
echo x >> __RAN__/c-depois
echo "$PWD" > __RAN__/c-depois.pwd
EOF
end_repo
reset_state; runE run --jobs 1
eq "S13 elo plantado em tree.1 (o caminho previsível): a 1ª cura falha e o b-perdido não dispara (incompleto), a 2ª monta tree.2 e o c-depois roda" "3 incompleto 1 1 0 1" "$RC $(jf result) $(jf nao_disparados) $(jf arvore_curada) $(nl "$RAN/b-perdido") $(nl "$RAN/c-depois")"
eq "S13 ...NADA foi escrito através do elo: a pasta de fora do scratch continua vazia" "" "$(ls -A "$CTL/alvo-do-elo" 2>/dev/null)"
has "S13 ...o c-depois rodou na árvore tree.2, e o motivo da cura que falhou está no resumo" "/tree.2/.gascity-gastown-hq" "$(cat "$RAN/c-depois.pwd" 2>/dev/null)"
has "S13 ...(arvore_cura_erro diz que não deu para pôr a árvore nova no scratch)" "não consegui pôr a árvore nova no scratch" "$(jf arvore_cura_erro)"
eq "S13 ...e a árvore que não coube no scratch NÃO deixa sobra na pasta privada das curas" "" "$(ls -A "$STATE/curas" 2>/dev/null)"
# o .git também foi (o selftest apagou a raiz da árvore): clone novo da cópia persistente
begin_repo
fake_st scripts/a-antes.selftest.sh <<'EOF'
echo x >> __RAN__/a-antes
EOF
fake_st scripts/b-destroi-tudo.selftest.sh <<'EOF'
echo x >> __RAN__/b-destroi
rm -rf "$(cd .. && pwd -P)"
EOF
fake_st scripts/c-depois.selftest.sh <<'EOF'
echo x >> __RAN__/c-depois
[ -f scripts/a-antes.selftest.sh ] || exit 1
EOF
end_repo
reset_state; runE run --jobs 1
eq "S13 selftest que apaga a raiz da árvore (o .git também): clone novo da cópia persistente, o seguinte dispara e a rodada completa" "0 completo 3 1" "$RC $(jf result) $(jf pass) $(jf arvore_curada)"
# o teto de curas: uma árvore que não paro de perder NÃO é refeita para sempre, e o que não disparou nunca vira verde
begin_repo
fake_st scripts/a-destroi.selftest.sh <<'EOF'
echo x >> __RAN__/a-destroi
rm -rf "$PWD"
EOF
fake_st scripts/b-destroi.selftest.sh <<'EOF'
echo x >> __RAN__/b-destroi
rm -rf "$PWD"
EOF
fake_st scripts/c-depois.selftest.sh <<'EOF'
echo x >> __RAN__/c-depois
EOF
fake_st scripts/d-depois.selftest.sh <<'EOF'
echo x >> __RAN__/d-depois
EOF
end_repo
reset_state
runP 'm.MAX_CURAS = 1
sys.exit(m.cmd_run(argparse.Namespace(jobs=1, budget_s=None, per_test_s=None, sha=None, forcar=False)))'
eq "S13 teto de 1 cura e dois selftests que apagam a árvore: a 1ª é refeita, a 2ª NÃO; os dois últimos não disparam: incompleto (rc 3), 2 não disparados" "3 incompleto 2 2 1" "$RC $(jf result) $(jf nao_disparados) $(jf feitos) $(jf arvore_curada)"
eq "S13 ...e a linha de base não anda" "" "$(ls "$STATE/last" "$STATE/failed" "$STATE/durations" 2>/dev/null)"
eq "S13 ...e o motivo da cura que não houve fica no resumo (arvore_cura_erro)" "limite-de-curas" "$(jf arvore_cura_erro)"
reset_state; runE run --jobs 1
eq "S13 com o teto de verdade (10) as duas curas acontecem e a rodada completa, sem arvore_cura_erro" "0 completo 2 4 <ausente>" "$RC $(jf result) $(jf arvore_curada) $(jf pass) $(jf arvore_cura_erro)"

# (c) o incompleto diz por quê. Janela: a-lento (2 s) fecha a janela de 1 s antes do b-depois
begin_repo
fake_st scripts/a-lento.selftest.sh <<'EOF'
sleep 2
EOF
fake_st scripts/b-depois.selftest.sh <<'EOF'
echo x >> __RAN__/b-depois
EOF
end_repo
reset_state; runE run --jobs 1 --budget-s 1
eq "S13 incompleto por janela: por_que, pendentes e o primeiro que não começou" "3 incompleto janela 1 scripts/b-depois.selftest.sh" "$RC $(jf result) $(jf por_que) $(jf pendentes) $(jf primeiro_pendente)"
eq "S13 ...a janela e o paralelismo que valeram, e o que já passou" "1 1 1" "$(jf janela_s) $(jf jobs) $(jf pass)"
eq "S13 ...o selftest mais lento (rel:segundos) e a soma do tempo dos selftests" "sim sim" "$(comeca_com "$(jf lentos.0)" "scripts/a-lento.selftest.sh:") $([ "$(jf secs_tests)" -ge 2 ] 2>/dev/null && echo sim || echo nao)"
eq "S13 ...as leituras de tempo, carga e memória que a rodada completa também traz" "sim sim sim" "$([ "$(jf secs)" != "<ausente>" ] && echo sim || echo nao) $([ "$(jf load1_start)" != "<ausente>" ] && echo sim || echo nao) $([ "$(jf peak_rss_mb)" != "<ausente>" ] && echo sim || echo nao)"
# disparo: o selftest que não consegui nem disparar (o fork recusado)
reset_state; HQ64_FALHA_DISPARO=b-depois runE run --jobs 1
eq "S13 incompleto por disparo: por_que=disparo, 1 não disparado e nenhum pendente de janela" "3 incompleto disparo 1 0" "$RC $(jf result) $(jf por_que) $(jf nao_disparados) $(jf pendentes)"

fi
printf '== %d ok, %d BAD\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
