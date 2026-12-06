#!/bin/bash
# node-remote-git-ssh.selftest.sh — ga-kh8d3mi (MBP, camada 2): o helper do host recebe o código por uma CHAVE DE DEPLOY SOMENTE LEITURA (ssh), sem Keychain, e empurra por https.
# Hermético: o `ssh` do PATH é um script que anota os argumentos e serve o bare local (nada de rede nem de GitHub).
# DEFEITO: `bootstrap` só aceitava https://github.com/...; o git do MBP, fora da sessão gráfica, não autentica por https (osxkeychain -25308), então o clone nunca nascia.
# PROVA: a URL git@github.com:<dono>/<repo>.git é aceita SÓ com chave+known_hosts dados (sem eles recusa: nunca cai na chave/agente de quem chama), o clone guarda
# core.sshCommand com -i <chave> IdentitiesOnly BatchMode StrictHostKeyChecking=yes UserKnownHostsFile=<pinado>, o fetch/wt-add passam por ela (GIT_SSH_COMMAND do ambiente NÃO a substitui),
# e remote.origin.pushurl fica https (a chave de deploy é só leitura: o GitHub recusaria o push por ssh).
set -u
HERE=$(cd "$(dirname "$0")" && pwd); H="$HERE/node-remote-git.sh"
T=$(mktemp -d "${TMPDIR:-/tmp}/node-git-ssh-st.XXXXXX"); trap 'rm -rf "$T"' EXIT
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null HOME="$T/home"; mkdir -p "$HOME"
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@t GT_REMOTE_GIT="$T/gt"
unset NODE_GIT_ALLOW_FILE NODE_GIT_SSH_KEY NODE_GIT_KNOWN_HOSTS NODE_GIT_PUSH_URL GIT_SSH_COMMAND GIT_SSH
PASS=0 FAIL=0
ok() { PASS=$((PASS + 1)); echo "ok   $1"; }
no() { FAIL=$((FAIL + 1)); echo "FAIL $1 :: ${2:-}"; }
rc_of() { "$@" >/dev/null 2>&1; echo $?; }
cfg() { git -C "$GT_REMOTE_GIT/$1/repo.git" config --get "$2"; }

O="$T/origin.git"; git init -q --bare -b main "$O"; W="$T/seed"; git init -q -b main "$W"; echo a > "$W/a.txt"; git -C "$W" add a.txt; git -C "$W" commit -qm um
git -C "$W" remote add o "file://$O"; git -C "$W" push -q o main
mkdir -p "$T/bin" "$T/secrets"; printf '%s\n' '#!/bin/sh' 'echo "$*" >> "$SSH_LOG"' 'exec git upload-pack "$ORIGIN"' > "$T/bin/ssh"; chmod +x "$T/bin/ssh"
export SSH_LOG="$T/ssh.log" ORIGIN="$O"; : > "$SSH_LOG"; PATH="$T/bin:$PATH"
KEY="$T/secrets/deploy"; KH="$T/secrets/known_hosts"; echo fake > "$KEY"; echo "github.com ssh-ed25519 AAAAfake" > "$KH"; echo fake > "$T/secrets/com espaco"
SURL=git@github.com:athosmartins/whatsapp-automation.git; PUSH=https://github.com/athosmartins/whatsapp-automation.git
boot() { env NODE_GIT_SSH_KEY="${KEY_:-$KEY}" NODE_GIT_KNOWN_HOSTS="${KH_:-$KH}" "$@"; }

echo "== o caso do defeito: URL ssh do GitHub + chave + known_hosts"
out=$(boot "$H" bootstrap wa "$SURL" 2>&1); rc=$?
[ "$rc" = 0 ] && ok "bootstrap com a URL ssh: rc 0" || { no "bootstrap com a URL ssh: rc 0" "rc $rc $out"; echo "node-remote-git-ssh.selftest: abortado, sem o clone ssh nada mais se prova"; exit 1; }
git -C "$GT_REMOTE_GIT/wa/repo.git" rev-parse -q --verify refs/remotes/origin/main >/dev/null && ok "o clone tem origin/main (o fetch passou pelo ssh)" || no "origin/main ausente"
sc=$(cfg wa core.sshCommand)
for want in "-i $KEY" "IdentitiesOnly=yes" "BatchMode=yes" "StrictHostKeyChecking=yes" "UserKnownHostsFile=$KH"; do
  case "$sc" in *"$want"*) ok "core.sshCommand tem «$want»" ;; *) no "core.sshCommand sem «$want»" "$sc" ;; esac
done
grep -q -- "-i $KEY .*git@github.com" "$SSH_LOG" && ok "o fetch de verdade usou a chave (o ssh falso viu -i <chave> e git@github.com)" || no "o ssh falso não viu a chave" "$(cat "$SSH_LOG")"
[ "$(cfg wa remote.origin.url)" = "$SURL" ] && ok "remote.origin.url é a URL ssh" || no "remote.origin.url"
cfg wa remote.origin.pushurl >/dev/null 2>&1 && no "sem NODE_GIT_PUSH_URL não há pushurl" "$(cfg wa remote.origin.pushurl)" || ok "sem NODE_GIT_PUSH_URL não há pushurl (nada inventado)"

echo "== recusas: URL ssh sem chave, chave ruim, host ou forma fora do combinado"
[ "$(rc_of "$H" bootstrap w1 "$SURL")" = 2 ] && [ ! -e "$GT_REMOTE_GIT/w1" ] && ok "URL ssh sem NODE_GIT_SSH_KEY/KNOWN_HOSTS: rc 2 e nenhum clone (nunca cai na chave ou no agente de quem chama)" || no "ssh sem chave"
[ "$(rc_of env NODE_GIT_SSH_KEY="$KEY" "$H" bootstrap w2 "$SURL")" = 2 ] && [ ! -e "$GT_REMOTE_GIT/w2" ] && ok "só a chave, sem known_hosts: rc 2 (StrictHostKeyChecking precisa do arquivo pinado)" || no "ssh sem known_hosts"
[ "$(KEY_="$T/secrets/nao-existe" rc_of boot "$H" bootstrap w3 "$SURL")" = 2 ] && [ ! -e "$GT_REMOTE_GIT/w3" ] && ok "chave que não existe: rc 2 e nenhum clone" || no "chave inexistente"
[ "$(KEY_="$T/secrets/com espaco" rc_of boot "$H" bootstrap w4 "$SURL")" = 2 ] && [ ! -e "$GT_REMOTE_GIT/w4" ] && ok "caminho com espaço (iria cru para a shell do core.sshCommand): rc 2" || no "caminho com espaço"
[ "$(KEY_="rel/chave" rc_of boot "$H" bootstrap w5 "$SURL")" = 2 ] && ok "caminho relativo: rc 2" || no "caminho relativo"
for bad in git@evil.example:athosmartins/x.git ssh://git@github.com/athosmartins/x.git git@github.com:athosmartins/x git@github.com:a/b/c.git; do
  [ "$(rc_of boot "$H" bootstrap w6 "$bad")" = 2 ] && [ ! -e "$GT_REMOTE_GIT/w6" ] && ok "URL «$bad»: rc 2" || no "URL fora do combinado: $bad"
done

echo "== pushurl https (a chave é só leitura; quem empurra usa https)"
out=$(NODE_GIT_PUSH_URL="$PUSH" boot "$H" bootstrap wp "$SURL" 2>&1); rc=$?
[ "$rc" = 0 ] && [ "$(cfg wp remote.origin.pushurl)" = "$PUSH" ] && [ "$(cfg wp remote.origin.url)" = "$SURL" ] && ok "NODE_GIT_PUSH_URL vira remote.origin.pushurl e a url de leitura segue ssh" || no "pushurl" "rc $rc $out"
[ "$(git -C "$GT_REMOTE_GIT/wp/repo.git" remote get-url --push origin)" = "$PUSH" ] && ok "git remote get-url --push origin devolve o https" || no "get-url --push"
for badp in "$SURL" http://github.com/a/b.git https://evil.example/a/b.git "file:///x"; do
  [ "$(NODE_GIT_PUSH_URL="$badp" rc_of boot "$H" bootstrap wq "$SURL")" = 2 ] && [ ! -e "$GT_REMOTE_GIT/wq" ] && ok "pushurl «$badp»: rc 2 e nenhum clone" || no "pushurl ruim: $badp"
done

echo "== repetir e trocar a chave; pull e wt-add passam pela chave; GIT_SSH_COMMAND do ambiente não a substitui"
[ "$(rc_of boot "$H" bootstrap wa "$SURL")" = 0 ] && ok "bootstrap repetido com a mesma URL: rc 0" || no "bootstrap repetido"
[ "$(rc_of boot "$H" bootstrap wa git@github.com:athosmartins/outro.git)" = 2 ] && ok "bootstrap com OUTRA url: rc 2 (não troca o origin)" || no "outra url"
echo fake2 > "$T/secrets/deploy2"; KEY_="$T/secrets/deploy2" boot "$H" bootstrap wa "$SURL" >/dev/null 2>&1
case "$(cfg wa core.sshCommand)" in *"-i $T/secrets/deploy2 "*) ok "bootstrap repetido com outra chave: core.sshCommand passa a ela (rotação)" ;; *) no "rotação da chave" "$(cfg wa core.sshCommand)" ;; esac
KEY_="$KEY" boot "$H" bootstrap wa "$SURL" >/dev/null 2>&1
printf '%s\n' '#!/bin/sh' 'echo decoy >> "$T/decoy.log"' 'exit 1' > "$T/decoy"; chmod +x "$T/decoy"; export T
: > "$SSH_LOG"; out=$(GIT_SSH_COMMAND="$T/decoy" "$H" wt-add wa wt-1 2>&1); rc=$?
[ "$rc" = 0 ] && [ -f "$GT_REMOTE_GIT/wa/wt/wt-1/a.txt" ] && grep -q -- "-i $KEY " "$SSH_LOG" && [ ! -e "$T/decoy.log" ] && ok "wt-add: o fetch passa pela chave do clone e o GIT_SSH_COMMAND do ambiente não é usado" || no "wt-add com GIT_SSH_COMMAND no ambiente" "rc $rc $out :: $(cat "$SSH_LOG") :: $(cat "$T/decoy.log" 2>/dev/null)"
: > "$SSH_LOG"; out=$("$H" pull wa 2>&1); [ $? = 0 ] && grep -q -- "-i $KEY " "$SSH_LOG" && ok "pull: passa pela chave" || no "pull sem a chave" "$out"

echo "== o modo vem da URL: file:// com a chave exportada não ganha core.sshCommand"
out=$(NODE_GIT_ALLOW_FILE=1 boot "$H" bootstrap wf "file://$O" 2>&1); rc=$?
[ "$rc" = 0 ] && ! cfg wf core.sshCommand >/dev/null 2>&1 && ok "url file://: sem core.sshCommand mesmo com NODE_GIT_SSH_KEY no ambiente" || no "file:// ganhou sshCommand" "rc $rc"

echo "node-remote-git-ssh.selftest: $PASS ok, $FAIL falha(s)"
[ "$FAIL" -eq 0 ]
