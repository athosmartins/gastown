#!/bin/bash
# node-remote-git.selftest.sh — hermético (origin = um bare local em file://, sem rede, sem GitHub). ga-svly3kb.2.2.1.
# Prova o CONTRATO que o provider (gc-session-ssh) espera do helper do host: wt-add cria <GR>/<rig>/wt/<nome> no branch worker/<nome> a partir de refs/remotes/origin/main,
# é idempotente, recusa nome/url/rig inválido, wt-rm recolhe, e o wtclean do provider (merge-base com refs/remotes/origin/main) enxerga o clone.
# EQUIVALENT a7a955030a: `TMO=$(command -v timeout || command -v gtimeout || true)` -> o 2º `||` virar `&&` (`(a || b) && true`): só muda o rc da substituição (0 -> 1 quando nenhum dos dois existe), e o TMO é uma atribuição: o script não tem `set -e` (só `set -u`) e ninguém lê o `$?` depois dela; o valor de TMO é o mesmo (medido nas 4 combinações de timeout/gtimeout, em bash 5.2 e no 3.2.57, com e sem `set -u`: 0 divergências de valor; o 1º `||` virado `&&`, de controle, muda o valor em 8 das 16 células). O id leva a linha: o ga-kh8d3mi pôs 5 linhas acima e o id antigo (5202279da7) voltou à lista como este
set -u
HERE=$(cd "$(dirname "$0")" && pwd); H="$HERE/node-remote-git.sh"
T=$(mktemp -d "${TMPDIR:-/tmp}/node-git-st.XXXXXX"); trap 'rm -rf "$T"' EXIT
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null HOME="$T/home"; mkdir -p "$HOME"
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@t NODE_GIT_ALLOW_FILE=1
export GT_REMOTE_GIT="$T/gt"
PASS=0 FAIL=0
ok() { PASS=$((PASS + 1)); echo "ok   $1"; }
no() { FAIL=$((FAIL + 1)); echo "FAIL $1 :: ${2:-}"; }
chk() { local what=$1; shift; if "$@" >/dev/null 2>&1; then ok "$what"; else no "$what" "$*"; fi; }
chkno() { local what=$1; shift; if "$@" >/dev/null 2>&1; then no "$what" "deveria falhar: $*"; else ok "$what"; fi; }
rc_of() { "$@" >/dev/null 2>&1; echo $?; }

# origin: um bare com main (1 arquivo) e um branch de revisão
O="$T/origin.git"; git init -q --bare -b main "$O"; W="$T/seed"; git init -q -b main "$W"; echo a > "$W/a.txt"; git -C "$W" add a.txt; git -C "$W" commit -qm um
git -C "$W" remote add o "file://$O"; git -C "$W" push -q o main; git -C "$W" checkout -q -b feature/x; echo b > "$W/b.txt"; git -C "$W" add b.txt; git -C "$W" commit -qm dois; git -C "$W" push -q o feature/x
URL="file://$O"

# 1) bootstrap e pull
out=$("$H" bootstrap rigx "$URL" 2>&1); [ $? -eq 0 ] && ok "bootstrap: rc 0" || no "bootstrap: rc 0" "$out"
chk "bootstrap: refs/remotes/origin/main existe" git -C "$GT_REMOTE_GIT/rigx/repo.git" rev-parse -q --verify refs/remotes/origin/main
chk "bootstrap: clone parcial (promisor) para não pesar no disco" test "$(git -C "$GT_REMOTE_GIT/rigx/repo.git" config remote.origin.promisor)" = true
chk "bootstrap repetido é idempotente" "$H" bootstrap rigx "$URL"
[ "$(rc_of "$H" bootstrap rigx "file://$T/outro.git")" = 2 ] && ok "bootstrap com OUTRA url: recusa rc 2 (não troca o origin)" || no "bootstrap com OUTRA url recusa"
[ "$(rc_of "$H" bootstrap rig-y "http://evil.example/x.git")" = 2 ] && ok "url fora do formato https://github.com/... : rc 2" || no "url inválida recusa"
[ "$(rc_of env NODE_GIT_ALLOW_FILE= "$H" bootstrap rigz "$URL")" = 2 ] && ok "file:// sem NODE_GIT_ALLOW_FILE=1: rc 2" || no "file:// só com a chave do selftest"
[ "$(rc_of "$H" bootstrap "Rig_Maiusculo" "$URL")" = 2 ] && ok "rig fora de ^[a-z][a-z0-9_-]{0,40}\$: rc 2" || no "rig inválido recusa"

# 2) wt-add
out=$("$H" wt-add rigx gate-reviewer-remote-mini16-1 2>&1); [ $? -eq 0 ] && ok "wt-add: rc 0" || no "wt-add: rc 0" "$out"
P="$GT_REMOTE_GIT/rigx/wt/gate-reviewer-remote-mini16-1"
chk "wt-add: caminho <GR>/<rig>/wt/<nome> com checkout COMPLETO (a.txt)" test -f "$P/a.txt"
chk "wt-add: branch worker/<nome>" test "$(git -C "$P" rev-parse --abbrev-ref HEAD)" = worker/gate-reviewer-remote-mini16-1
chk "wt-add: parte de origin/main" test "$(git -C "$P" rev-parse HEAD)" = "$(git -C "$GT_REMOTE_GIT/rigx/repo.git" rev-parse refs/remotes/origin/main)"
chk "wt-add: o branch de revisão do origin chega ao clone (refs/remotes/origin/feature/x)" git -C "$GT_REMOTE_GIT/rigx/repo.git" rev-parse -q --verify refs/remotes/origin/feature/x
chk "wt-add: grava worktrees.jsonl" test -s "$GT_REMOTE_GIT/worktrees.jsonl"
out=$("$H" wt-add rigx gate-reviewer-remote-mini16-1 2>&1); echo "$out" | grep -q "já existe" && ok "wt-add repetido: idempotente (\"já existe\")" || no "wt-add repetido" "$out"
[ "$(rc_of "$H" wt-add rigx gate-reviewer-remote-mini16-1)" = 0 ] && ok "wt-add repetido: rc 0 (idempotente de verdade: quem chama lê o rc, não só o texto)" || no "wt-add repetido: rc 0"
[ "$(rc_of "$H" wt-add rigx "Nome Ruim")" = 2 ] && ok "wt-add nome inválido: rc 2" || no "wt-add nome inválido"
out=$("$H" wt-add rigx ok-1 nao-existe 2>&1); rc=$?
[ "$rc" = 3 ] && echo "$out" | grep -q "não invento base" && ok "wt-add com base que o clone não tem: rc 3 e diz que não inventa base" || no "wt-add base ausente" "rc $rc $out"
chkno "wt-add com base ausente não deixa worktree" test -e "$GT_REMOTE_GIT/rigx/wt/ok-1"
[ "$(rc_of "$H" wt-add rigdesconhecido x)" = 2 ] && ok "wt-add de rig sem clone: rc 2" || no "wt-add rig desconhecido"
[ "$(rc_of "$H" wt-add rigx rev-x feature/x)" = 2 ] && ok "wt-add com base que tem '/': rc 2 (mesmo RE_BEAD do hetzner-remote-git.sh; o revisor lê o branch por origin/<ref>)" || no "base com barra"
chk "o revisor, de DENTRO do worktree, enxerga o branch em revisão (origin/feature/x tem b.txt)" git -C "$P" cat-file -e origin/feature/x:b.txt

# 3) o que o wtclean do provider lê: HEAD do worktree está em origin/main (nada a perder) e wt-rm recolhe
git -C "$GT_REMOTE_GIT/rigx/repo.git" merge-base --is-ancestor "$(git -C "$P" rev-parse HEAD)" refs/remotes/origin/main && ok "wtclean: HEAD limpo é ancestral de origin/main" || no "wtclean ancestral"
out=$("$H" wt-rm rigx gate-reviewer-remote-mini16-1 2>&1); [ $? -eq 0 ] && echo "$out" | grep -q "removido" && ok "wt-rm: recolhe e diz removido" || no "wt-rm" "$out"
chkno "wt-rm: a pasta some" test -e "$P"
[ "$(rc_of "$H" wt-rm rigx gate-reviewer-remote-mini16-1)" = 2 ] && ok "wt-rm de worktree que não existe: rc 2" || no "wt-rm inexistente"
# 3b) o branch worker/<nome> SOBREVIVE ao wt-rm: um wt-add do mesmo nome o reusa (sem -b) e devolve o checkout completo
out=$("$H" wt-add rigx gate-reviewer-remote-mini16-1 2>&1); rc=$?
[ "$rc" = 0 ] && [ -f "$P/a.txt" ] && [ "$(git -C "$P" rev-parse --abbrev-ref HEAD)" = worker/gate-reviewer-remote-mini16-1 ] && ok "wt-add de um nome cujo branch worker/<nome> já existe: reusa o branch, rc 0, checkout completo" || no "wt-add reusando o branch" "rc $rc $out"
"$H" wt-rm rigx gate-reviewer-remote-mini16-1 >/dev/null 2>&1
# 3c) wt-rm só afirma «removido» depois de CONFERIR: o remove que diz ok mas deixa a pasta, ou o prune que falha, são rc 3 «não removi» (o provider decide pelo rc)
REALGIT=$(command -v git); mkdir -p "$T/wtbin"
printf '%s\n' '#!/bin/sh' 'case " $* " in' ' *" worktree remove "*) [ -n "${STUB_NOOP_REMOVE:-}" ] && exit 0 ;;' ' *" worktree prune "*) [ -n "${STUB_FAIL_PRUNE:-}" ] && exit 1 ;;' 'esac' "exec $REALGIT \"\$@\"" > "$T/wtbin/git"; chmod +x "$T/wtbin/git"
"$H" wt-add rigx rm-stub-1 >/dev/null 2>&1
out=$(STUB_NOOP_REMOVE=1 PATH="$T/wtbin:$PATH" "$H" wt-rm rigx rm-stub-1 2>&1); rc=$?
[ "$rc" = 3 ] && echo "$out" | grep -q "não removi" && ! echo "$out" | grep -q "removido" && ok "wt-rm: o remove que diz ok mas deixa a pasta é rc 3 «não removi», nunca «removido»" || no "wt-rm com a pasta que ficou" "rc $rc $out"
"$H" wt-rm rigx rm-stub-1 >/dev/null 2>&1
"$H" wt-add rigx rm-stub-2 >/dev/null 2>&1
out=$(STUB_FAIL_PRUNE=1 PATH="$T/wtbin:$PATH" "$H" wt-rm rigx rm-stub-2 2>&1); rc=$?
[ "$rc" = 3 ] && echo "$out" | grep -q "não removi" && ! echo "$out" | grep -q "removido" && ok "wt-rm: prune que falha é rc 3 «não removi» (não afirma o que não conferiu)" || no "wt-rm com o prune que falha" "rc $rc $out"
"$H" wt-rm rigx rm-stub-2 >/dev/null 2>&1; "$REALGIT" -C "$GT_REMOTE_GIT/rigx/repo.git" worktree prune

# 4) worktree incompleto (checkout que não terminou) NÃO é aceito em silêncio
mkdir -p "$GT_REMOTE_GIT/rigx/wt/meio"; git -C "$GT_REMOTE_GIT/rigx/repo.git" worktree prune
[ "$(rc_of "$H" wt-add rigx meio)" = 3 ] && ok "wt-add sobre pasta sem checkout: rc 3 (manda rodar wt-rm)" || no "wt-add pasta incompleta"

# 5) pull que falha não derruba o wt-add se o clone já tem a base (usa o que há) e fica registrado
mv "$O" "$O.fora"; out=$("$H" wt-add rigx offline-1 2>&1); rc=$?
[ "$rc" -eq 0 ] && grep -q '"pull":"erro"' "$GT_REMOTE_GIT/worktrees.jsonl" && ok "origin fora do ar: wt-add usa o clone e REGISTRA pull=erro" || no "wt-add offline" "rc $rc $out"
chk "origin fora do ar: last-pull-error guardado" test -s "$GT_REMOTE_GIT/rigx/last-pull-error"
mv "$O.fora" "$O"; "$H" pull rigx >/dev/null 2>&1; chkno "pull de volta ao ar limpa last-pull-error" test -e "$GT_REMOTE_GIT/rigx/last-pull-error"
out=$("$H" status 2>&1); echo "$out" | grep -q "^rigx: origin=" && ok "status lista o rig" || no "status" "$out"
[ "$(rc_of "$H" frobnicate)" = 2 ] && ok "subcomando desconhecido: rc 2" || no "subcomando desconhecido"
# 5b) status só fala de «último pull com erro» quando há erro guardado (aqui o pull de volta ao ar já limpou o arquivo)
out=$("$H" status rigx 2>&1); echo "$out" | grep -q "último pull com erro" && no "status sem erro guardado não cita erro" "$out" || ok "status sem erro guardado não cita «último pull com erro»"
# 5c) com o prazo (timeout) E o gtimeout no PATH o pull usa o `timeout` UM só (um host com os dois não pode virar «comando com duas linhas»)
mkdir -p "$T/tmobin"; : > "$T/tmo.log"; : > "$T/gtmo.log"
printf '%s\n' '#!/bin/sh' "echo \"timeout \$*\" >> \"$T/tmo.log\"" 'shift' 'exec "$@"' > "$T/tmobin/timeout"; printf '%s\n' '#!/bin/sh' "echo \"gtimeout \$*\" >> \"$T/gtmo.log\"" 'shift' 'exec "$@"' > "$T/tmobin/gtimeout"; chmod +x "$T/tmobin/timeout" "$T/tmobin/gtimeout"
out=$(PATH="$T/tmobin:$PATH" "$H" pull rigx 2>&1); rc=$?
[ "$rc" = 0 ] && grep -q '^timeout 600 ' "$T/tmo.log" && [ ! -s "$T/gtmo.log" ] && ok "com timeout e gtimeout no PATH: o pull roda sob o timeout (600 s), uma vez, e o gtimeout não é usado" || no "pull com timeout e gtimeout" "rc $rc $out :: $(cat "$T/tmo.log" "$T/gtmo.log")"

# 6) dois pull do MESMO rig ao mesmo tempo (o despachante abre revisores juntos): cada tentativa tem o seu temporário. Com um só, o 2º mv falhava ("mv: …") e o motivo do erro se perdia
mkdir -p "$T/slowbin"; REALGIT=$(command -v git)
printf '%s\n' '#!/bin/sh' 'case " $* " in *" fetch "*) sleep 1; echo "fatal: lento e falho" >&2; exit 1;; esac' "exec $REALGIT \"\$@\"" > "$T/slowbin/git"; chmod +x "$T/slowbin/git"
( PATH="$T/slowbin:$PATH" "$H" pull rigx > "$T/c1" 2>&1 & PATH="$T/slowbin:$PATH" "$H" pull rigx > "$T/c2" 2>&1 & wait )
grep -q 'pull rigx: ERRO' "$T/c1" && grep -q 'pull rigx: ERRO' "$T/c2" && ! grep -q 'mv:' "$T/c1" "$T/c2" && ok "dois pull ao mesmo tempo: os dois dizem ERRO e nenhum perde o mv do outro" || no "pull concorrente" "$(cat "$T/c1" "$T/c2")"
chk "pull concorrente: last-pull-error guardado" test -s "$GT_REMOTE_GIT/rigx/last-pull-error"
out=$("$H" status rigx 2>&1); echo "$out" | grep -q "^  último pull com erro: fatal: lento e falho" && ok "status com erro guardado: cita «último pull com erro» e o motivo" || no "status com erro guardado" "$out"
[ -z "$(ls "$GT_REMOTE_GIT/rigx" | grep 'last-pull-error\.')" ] && ok "pull concorrente: nenhum temporário sobra" || no "temporário de pull sobrou" "$(ls "$GT_REMOTE_GIT/rigx")"
# sem como criar o temporário o pull diz ERRO (rc 1) e NÃO derruba o wt-add, que usa o clone e registra pull=erro (o pull falho nunca é fatal sozinho)
mkdir -p "$T/nomktemp"; printf '#!/bin/sh\nexit 1\n' > "$T/nomktemp/mktemp"; chmod +x "$T/nomktemp/mktemp"
out=$(PATH="$T/nomktemp:$PATH" "$H" pull rigx 2>&1); rc=$?; [ "$rc" = 1 ] && echo "$out" | grep -q "sem temporário" && ok "pull sem como criar o temporário: rc 1 e diz o motivo" || no "pull sem mktemp" "rc $rc $out"
PATH="$T/nomktemp:$PATH" "$H" wt-add rigx sem-mktemp >/dev/null 2>&1; rc=$?
[ "$rc" = 0 ] && [ -f "$GT_REMOTE_GIT/rigx/wt/sem-mktemp/a.txt" ] && grep -q '"bead":"sem-mktemp".*"pull":"erro"' "$GT_REMOTE_GIT/worktrees.jsonl" && ok "wt-add com o pull sem temporário: worktree criado e pull=erro registrado" || no "wt-add sem mktemp" "rc $rc"

echo "node-remote-git.selftest: $PASS ok, $FAIL falha(s)"
[ "$FAIL" -eq 0 ]
