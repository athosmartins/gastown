#!/bin/bash
# node-remote-git.sh — o lado HOST do worktree da sessão remota quando o host busca DIRETO do origin (GitHub), sem o espelho do Hetzner (ga-svly3kb.2.2.1, mini 16).
# Irmão do hetzner-remote-git.sh: MESMO contrato com o provider (scripts/gc-session-ssh, config `worktree_bin` + `worktree_git`): `wt-add <rig> <nome> [base]` cria
# <GT_REMOTE_GIT>/<rig>/wt/<nome> no branch worker/<nome>, `wt-rm <rig> <nome>` recolhe; o clone é <GT_REMOTE_GIT>/<rig>/repo.git com refs/remotes/origin/* (o wtclean do
# provider confere "está no origin/main?" nelas). Sem filtro esparso nem espelho: o mini 16 é máquina do Athos (os dados do repositório já moram nela); o Hetzner NÃO usa este.
# Instalado em ~/gt-remote/bin/ do host por scripts/mini16-install.py. Doc: docs/runbooks/gc-session-ssh.md, "O mini 16 como host".
#
# SUBCOMANDOS: bootstrap <rig> <url> | pull <rig> | wt-add <rig> <nome> [base] | wt-rm <rig> <nome> | status [rig]
# CÓDIGOS: 0 ok · 2 uso/nome inválido/clone desconhecido · 3 recusado por não poder conferir (fetch sem origin/<base>, checkout incompleto, remove falhou)
# A URL só pode ser https://github.com/<dono>/<repo>.git (a credencial é a do `git` do host, gh) OU git@github.com:<dono>/<repo>.git (ga-kh8d3mi: o MBP, fora da sessão gráfica, não lê o Keychain;
# lê por uma CHAVE DE DEPLOY SOMENTE LEITURA, em NODE_GIT_SSH_KEY + NODE_GIT_KNOWN_HOSTS, caminhos absolutos que EXISTEM; sem eles a URL ssh é recusada, nunca cai na chave/agente de quem chama).
# file:///… só com NODE_GIT_ALLOW_FILE=1, que é do selftest. NODE_GIT_PUSH_URL (opcional, https) vira remote.origin.pushurl: a chave só lê, quem empurra usa https. Nenhum segredo aqui: só o CAMINHO da chave.
set -u
unset GIT_SSH_COMMAND GIT_SSH   # a chave do clone (core.sshCommand) manda; o ambiente de quem chama não a troca por outra
GR=${GT_REMOTE_GIT:-$HOME/gt-remote/git}
RE_RIG='^[a-z][a-z0-9_-]{0,40}$'; RE_BEAD='^[a-z0-9][a-z0-9._-]{0,60}$'
RE_URL='^https://github\.com/[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+\.git$'
RE_URL_SSH='^git@github\.com:[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+\.git$'
RE_PATH='^/[A-Za-z0-9_./-]+$'   # o caminho vai CRU para o core.sshCommand (uma shell o lê): sem espaço, aspas nem cifrão
TMO=$(command -v timeout || command -v gtimeout || true)   # o host pode não ter coreutils: sem prazo é melhor que sem fetch (o provider já limita o start)
die() { local rc=$1; shift; echo "node-remote-git: $*" >&2; exit "$rc"; }
g() { git -C "$GR/$RIG/repo.git" "$@"; }
rig_of() { RIG=${1:-}; [[ "$RIG" =~ $RE_RIG ]] && [ -d "$GR/$RIG/repo.git" ] || die 2 "clone desconhecido: $RIG (rode bootstrap)"; }

cmd_pull() {   # busca o origin e grava o resultado; falha NÃO é fatal sozinha (o wt-add decide pelo que o clone tem), mas é dita
  rig_of "${1:-}"; local ef   # um temporário por tentativa (como o hetzner-remote-git.sh): dois pull do mesmo rig ao mesmo tempo não disputam o arquivo
  ef=$(mktemp "$GR/$RIG/last-pull-error.XXXXXX") || { echo "pull $RIG: ERRO sem temporário em $GR/$RIG" >&2; return 1; }
  if GIT_TERMINAL_PROMPT=0 LC_ALL=C ${TMO:+"$TMO" 600} git -C "$GR/$RIG/repo.git" fetch -q --prune origin 2> "$ef"; then
    rm -f "$GR/$RIG/last-pull-error" "$ef"; date +%s > "$GR/$RIG/last-pull-ok"; echo "pull $RIG: ok"; return 0
  fi
  mv -f "$ef" "$GR/$RIG/last-pull-error"; echo "pull $RIG: ERRO $(head -n 1 "$GR/$RIG/last-pull-error" | cut -c1-200)" >&2; return 1
}
cmd_bootstrap() {
  local rig=${1:-} url=${2:-}
  local ssh=0 key=${NODE_GIT_SSH_KEY:-} kh=${NODE_GIT_KNOWN_HOSTS:-} push=${NODE_GIT_PUSH_URL:-}
  [[ "$rig" =~ $RE_RIG ]] || die 2 "rig inválido: $rig"
  if [[ "$url" =~ $RE_URL_SSH ]]; then
    ssh=1
    { [[ "$key" =~ $RE_PATH ]] && [ -f "$key" ] && [[ "$kh" =~ $RE_PATH ]] && [ -f "$kh" ]; } || die 2 "url ssh exige NODE_GIT_SSH_KEY e NODE_GIT_KNOWN_HOSTS (caminhos absolutos de arquivos que existem, sem espaço): sem eles o ssh cairia na chave de quem chama"
  elif ! [[ "$url" =~ $RE_URL ]]; then
    { [ "${NODE_GIT_ALLOW_FILE:-}" = 1 ] && [[ "$url" =~ ^file:///[A-Za-z0-9_./-]+$ ]]; } || die 2 "url inválida (esperado https://github.com/<dono>/<repo>.git ou git@github.com:<dono>/<repo>.git): $url"
  fi
  [ -z "$push" ] || [[ "$push" =~ $RE_URL ]] || die 2 "NODE_GIT_PUSH_URL tem de ser https://github.com/<dono>/<repo>.git: $push"
  if [ ! -d "$GR/$rig/repo.git" ]; then
    mkdir -p "$GR/$rig" && git init -q --bare "$GR/$rig/repo.git" || die 3 "não criei $GR/$rig/repo.git"
    git -C "$GR/$rig/repo.git" remote add origin "$url" || die 3 "remote add falhou"
    git -C "$GR/$rig/repo.git" config remote.origin.fetch '+refs/heads/*:refs/remotes/origin/*'
    git -C "$GR/$rig/repo.git" config remote.origin.tagopt --no-tags
    git -C "$GR/$rig/repo.git" config gc.cruftPacks false; git -C "$GR/$rig/repo.git" config repack.writeBitmaps false
    # clone parcial: blobs só quando um checkout pede (o worktree), o resto do histórico não pesa no disco do host
    git -C "$GR/$rig/repo.git" config extensions.partialClone origin; git -C "$GR/$rig/repo.git" config remote.origin.promisor true
    git -C "$GR/$rig/repo.git" config remote.origin.partialclonefilter blob:none
    git -C "$GR/$rig/repo.git" config core.repositoryformatversion 1
  else
    [ "$(git -C "$GR/$rig/repo.git" config --get remote.origin.url)" = "$url" ] || die 2 "$rig já existe com OUTRA url ($(git -C "$GR/$rig/repo.git" config --get remote.origin.url)); não troco"
  fi
  # a chave e o pushurl são regravados a cada bootstrap (trocar a chave = repetir o bootstrap com a nova); o clone parcial e o fetch dos worktrees leem o MESMO config
  if [ "$ssh" = 1 ]; then
    git -C "$GR/$rig/repo.git" config core.sshCommand "ssh -i $key -o IdentitiesOnly=yes -o BatchMode=yes -o StrictHostKeyChecking=yes -o UserKnownHostsFile=$kh" || die 3 "não gravei core.sshCommand"
  fi
  if [ -n "$push" ]; then git -C "$GR/$rig/repo.git" config remote.origin.pushurl "$push" || die 3 "não gravei remote.origin.pushurl"; fi
  echo "bootstrap rig=$rig url=$url${push:+ pushurl=$push}"; cmd_pull "$rig"
}
cmd_wt_add() {
  rig_of "${1:-}"; local bead=${2:-} base=${3:-main} path pull=ok line
  [[ "$bead" =~ $RE_BEAD ]] || die 2 "nome inválido: $bead"; [[ "$base" =~ $RE_BEAD ]] || die 2 "base inválida: $base"
  path="$GR/$RIG/wt/$bead"
  if [ -e "$path" ]; then
    git -C "$path" ls-files 2>/dev/null | head -n 1 | grep -q . || die 3 "worktree incompleto em $path (o checkout anterior não terminou): rode wt-rm $RIG $bead e tente de novo"
    echo "wt-add: $path já existe"; return 0
  fi
  cmd_pull "$RIG" > /dev/null || pull=erro
  g rev-parse -q --verify "refs/remotes/origin/$base" > /dev/null || die 3 "o clone não tem origin/$base (pull=$pull): não invento base"
  mkdir -p "$GR/$RIG/wt"
  if g rev-parse -q --verify "refs/heads/worker/$bead" > /dev/null; then g worktree add -q "$path" "worker/$bead" || die 3 "worktree add falhou"
  else g worktree add -q -b "worker/$bead" "$path" "refs/remotes/origin/$base" || die 3 "worktree add falhou"; fi
  git -C "$path" ls-files 2>/dev/null | head -n 1 | grep -q . || die 3 "checkout de $path saiu vazio"
  line=$(printf '{"ts":"%s","rig":"%s","bead":"%s","branch":"worker/%s","base":"%s","main":"%s","pull":"%s"}' "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$RIG" "$bead" "$bead" "$base" "$(g rev-parse "refs/remotes/origin/$base")" "$pull")
  echo "$line" >> "$GR/worktrees.jsonl"; echo "$line"
}
cmd_wt_rm() {
  rig_of "${1:-}"; local bead=${2:-} path kb
  [[ "$bead" =~ $RE_BEAD ]] || die 2 "nome inválido: $bead"; path="$GR/$RIG/wt/$bead"; [ -d "$path" ] || die 2 "sem worktree $bead"
  kb=$(du -sk "$path" | cut -f1)
  g worktree remove --force "$path" && g worktree prune && [ ! -e "$path" ] && echo "wt-rm: $bead removido, liberou ${kb} KB" || die 3 "não removi $path"
}
cmd_status() {
  local rigs r
  rigs=${1:-$(ls "$GR" 2>/dev/null | while read -r r; do [ -d "$GR/$r/repo.git" ] && echo "$r"; done)}; [ -n "$rigs" ] || die 2 "nenhum clone"
  for r in $rigs; do
    rig_of "$r"
    echo "$RIG: origin=$(g config --get remote.origin.url) main=$(g rev-parse -q --verify refs/remotes/origin/main 2>/dev/null | cut -c1-12) último_pull_ok=$(cat "$GR/$RIG/last-pull-ok" 2>/dev/null || echo nunca) worktrees=$(ls "$GR/$RIG/wt" 2>/dev/null | wc -l | tr -d ' ')"
    [ ! -s "$GR/$RIG/last-pull-error" ] || echo "  último pull com erro: $(head -n 1 "$GR/$RIG/last-pull-error" | cut -c1-200)"
  done
}
case "${1:-}" in
  bootstrap) shift; cmd_bootstrap "$@" ;; pull) cmd_pull "${2:-}" ;; wt-add) cmd_wt_add "${2:-}" "${3:-}" "${4:-}" ;; wt-rm) cmd_wt_rm "${2:-}" "${3:-}" ;; status) cmd_status "${2:-}" ;;
  *) die 2 "uso: node-remote-git.sh bootstrap <rig> <url> | pull <rig> | wt-add <rig> <nome> [base] | wt-rm <rig> <nome> | status [rig]" ;;
esac
