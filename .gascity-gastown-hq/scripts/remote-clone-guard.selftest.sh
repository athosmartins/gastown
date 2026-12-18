#!/usr/bin/env bash
# remote-clone-guard.selftest.sh — hermético: o "território" é uma pasta de mktemp (HOME de teste), nada conecta em lugar nenhum.
#
# Contents
#   Casos · Controle negativo (mutantes) · Variáveis
#
# CASOS (grupos; o nome de cada caso diz o que ele prova): block — escrita de git no clone ALHEIO (por -C, --git-dir, GIT_DIR, ~/, symlink,
#   cwd, o espelho repo.git) · pass — leitura no clone alheio, escrita no PRÓPRIO clone e fora do território, comando que só CITA o outro
#   clone · evade — a mesma escrita embrulhada (command/env/sudo/xargs, bash -c, eval, $(…), crase, find -exec, ; && || |, heredoc) ·
#   closed — o que não sei NÃO vira liberado (variável, glob, ~usuário, subcomando desconhecido, stdin que não é JSON e cita git/file_path; sem citar, libera) · tools — Edit/Write/MultiEdit/
#   NotebookEdit · shell — o git atrás de palavra reservada (if/then/{/!/function), de `<(…)`, de cd/pushd com opção, de lançador que não modelo (flock/ssh/su…),
#   de heredoc e here-string que um shell lê, de `\`+newline (e os controles que NÃO podem bloquear) · wrap — o mesmo defeito em find (-execdir/-okdir, um segundo
#   -exec depois do `\;`), na tabela de opções de CADA embrulho (sudo -n, xargs -a, stdbuf -o L, timeout --signal, nice -5…; opção que não conheço = lançador opaco),
#   nas opções de topo do git que levam valor (--attr-source) e na palavra do shell no lugar do subcomando (`git $FLAGS -C x commit`), no `bash -c -e '…'` e no descritor de `2>/dev/null` (que não é argumento) · cfg — a LEITURA que traz configuração capaz de rodar programa
#   (`-c alias.x=…`, `--config-env`, `-p`, `--exec-path`, GIT_CONFIG_*/GIT_PAGER/GIT_EXTERNAL_DIFF…) deixa de valer como leitura no clone alheio; chave só de exibição e o próprio clone seguem livres · msg — o texto da recusa · check — --selfcheck com settings bom e com cada defeito · hook — o comando de hook de
#   verdade (`python3 -I <guarda> || exit 2`) sai 2 se o guarda trava, some ou tem erro de sintaxe (falha fechada), e 0 se libera · lex — o que o shell lê como TEXTO não vira operador nem
#   some (subgrupos: lexq aspas e `\` · lexs redirecionamento sem alvo · lexe palavra vazia · lexd `$'…'`/`$"…"` · lexu aspa ou `\` que não fecha, também num comentário `#` · lexr `$( )` do alvo
#   de redirecionamento · lexh heredoc/`<<<`/find · lexp os controles que NÃO bloqueiam) · dest — o lugar onde o git escreve vem como ARGUMENTO, sem -C (worktree remove ../outro,
#   clone/init <outro>/x, checkout-index --prefix=…; subgrupos destb e destp) · layer — a camada da SESSÃO (ga-w7qwl1.2.7): o guarda instalado em <raiz>/guard/ (pasta `guard` sob a raiz do bundle)
#   protege a própria camada (guard/, zdot/, city/settings.json — Edit/Write/MultiEdit/NotebookEdit, também por symlink) sem travar o trabalho, o resto do city nem nomes parecidos; a cópia do servidor
#   (~/.claude/hooks) e uma pasta que não se chama `guard` NÃO protegem nada disso; o --selfcheck exige `disableAllHooks: false` ESCRITO no settings da camada (ausente/true/null/0/"false"/lista reprovam;
#   o `true` da camada do projeto reprova em qualquer cópia); outra caixa ou forma Unicode (NFD) do mesmo arquivo cai na mesma regra, também no território do clone (APFS do macOS), e o servidor segue na comparação exata;
#   o hook via `sh -c` bloqueia (2) e libera (0), e guarda ausente ou com erro de sintaxe sai 2.
#   strict — (ga-w7qwl1.2.5.4) as regras SÓ da camada da sessão do notebook: Edit/Write só dentro do clone próprio; `git push` só como `git push origin HEAD:refs/heads/worker/<bead>`; `git commit` sem pular o hook; nenhum git dentro de
#   sh -c/eval/heredoc/here-string, sob `xargs` ou com o nome do comando por variável/alias; e os controles de que o servidor (o MESMO arquivo fora de uma pasta guard/) não ganha nada disso · pfuzz — fuzzer diferencial do push, do commit
#   e da config contra o bash e o git REAIS (semente fixa; BYPASS=0 e falso-bloqueio=0).
# CONTROLE NEGATIVO: cada guarda é removida do script (sed numa cópia) e o grupo que a cobre TEM que passar a falhar (um mutante por trava; o resumo da rodada traz a conta); e
#   contra um stub que só sai 0 (o servidor ANTES desta fatia: o hook do mini era `drop` e nada o substituía), quase tudo falha.
# VARIÁVEIS: RCG_UNDER_TEST (guarda a testar) · RCG_ONLY (grupos, vírgula) · RCG_NO_MUTANTS=1 · ARGUMENTOS (para o mbp-run --repo hq, que não leva variável): `--only GRUPOS` = RCG_ONLY; `--mutants-only GRUPOS` = só o controle negativo desses grupos
# BUDGET (grupo à parte, ga-tih62nv): o pedido que fazia o guarda girar SEM FIM (e que o hook deixava seguir sem conferência ao estourar o prazo de 600 s do Claude Code) termina;
#   passou do teto de passos ou de tempo = BLOQUEADO, nunca liberado. Cada caso roda com prazo próprio (o guarda de antes não termina nesse pedido: o caso tem que reprovar, não pendurar).
#   Tentativa 2 no gate (parecer: a definição aninhada registrava o NOME sem condição e uma função chamada git pulava o git_hit): uma função chamada git NUNCA isenta a chamada (definição
#   condicional, em subshell, f que não rodou, command git / env git / \git), `g()` + newline + `{` e `function g()` no topo são definições, e a mesma aninhada reexecutada não se registra de novo.
#   A CLASSE disso: uma função com nome de comando que o guarda trata ANTES do ramo de função (bash, env, cd, find, eval, export, sudo, ssh…) é chamada como função pelo shell; o corpo
#   é reexecutado antes dos ramos especiais, e um cd ou export coberto por função vale "não sei".
set -u
[ "${1:-}" = "--only" ] && { RCG_ONLY="${2:?--only GRUPOS (ex.: strict,pfuzz)}"; shift 2; }  # = RCG_ONLY, pelo argumento porque o mbp-run --repo hq não leva variável de ambiente
[ "${1:-}" = "--mutants-only" ] && { RCG_MUTANTS_ONLY="${2:?--mutants-only GRUPOS (ex.: strict)}"; shift 2; }  # só o controle negativo dos grupos nomeados (vírgula)
HERE="$(cd "$(dirname "$0")" && pwd)"
P="${RCG_UNDER_TEST:-$HERE/remote-clone-guard.py}"
T=$(mktemp -d /tmp/rcg.XXXXXX) && [ -n "$T" ] && [ -d "$T" ] && T=$(cd "$T" && pwd -P) || { echo "mktemp falhou: sem diretório de trabalho" >&2; exit 2; }
trap 'chmod -R u+rwX "$T" 2>/dev/null; find "$T" -mindepth 1 -delete 2>/dev/null; rmdir "$T" 2>/dev/null' EXIT
export HOME="$T/home"; unset RCG_ROOT CLAUDE_PROJECT_DIR
TERR="$HOME/gt-remote/git"; OWN="$TERR/r/wt/own"; OTH="$TERR/r/wt/other"; OUT="$T/fora/repo"
mkdir -p "$OWN/sub" "$OTH/sub" "$TERR/r/repo.git" "$OUT/.git"
: > "$OWN/.git"; : > "$OTH/.git"; : > "$TERR/r/repo.git/HEAD"; ln -s "$OTH" "$OWN/link"
fails=0; n=0
ok() { n=$((n+1)); if [ "$1" = 0 ]; then echo "ok   $2"; else echo "FAIL $2"; fails=$((fails+1)); fi; }
group() { [ -z "${RCG_ONLY:-}" ] || case ",$RCG_ONLY," in *",$1,"*) return 0;; *) return 1;; esac; }
grp() { group "$1" || group "$2"; }  # subgrupo OU o grupo inteiro (RCG_ONLY=lex roda todos os lex*, RCG_ONLY=lexq só um: cada mutante roda só o subgrupo que o cobre)
mk() { python3 -c 'import json,sys; print(json.dumps({"tool_name": sys.argv[1], "cwd": sys.argv[2], "tool_input": {sys.argv[3]: sys.argv[4]}}))' "$@"; }
run() {  # run PROJ < json   → RC, $T/err
  if [ -n "$1" ]; then (cd "$OWN" && CLAUDE_PROJECT_DIR="$1" python3 -I "$P" >"$T/o" 2>"$T/err"); else (cd "$OWN" && python3 -I "$P" >"$T/o" 2>"$T/err"); fi; RC=$?
}
g() {  # g QUERO DESCRIÇÃO TOOL CAMPO VALOR [CWD] [PROJ]
  run "${7-$OWN}" < <(mk "$3" "${6-$OWN}" "$4" "$5"); [ "$RC" = "$1" ]; ok $? "$2 (rc=$RC, queria $1)"
}
b() { g "$1" "$2" Bash command "$3" "${4-$OWN}" "${5-$OWN}"; }

g_block() {
  local op
  for op in "commit -m x" "push origin HEAD" "merge main" "rebase main" "reset --hard" "cherry-pick abc" "checkout -- f" "add ." "stash" "clean -fd" \
            "branch -D x" "tag -d v1" "revert HEAD" "am p.mbox" "apply p.diff" "switch x" "restore f" "rm f" "mv a b" "update-ref HEAD x" "fetch" "pull"; do
    b 2 "block: git -C <alheio> $op" "git -C $OTH $op"
  done
  b 2 "block: -C relativo" "git -C ../other commit -m x" "$OWN"
  b 2 "block: -C encadeado (-C own -C ../other)" "git -C $OWN -C ../other commit"
  b 2 "block: ~/ expandido" "git -C ~/gt-remote/git/r/wt/other commit"
  b 2 "block: --git-dir" "git --git-dir=$OTH/.git commit"
  b 2 "block: --git-dir separado" "git --git-dir $OTH/.git commit"
  b 2 "block: --work-tree" "git --work-tree=$OTH add ."
  b 2 "block: GIT_DIR=" "GIT_DIR=$OTH/.git git commit"
  b 2 "block: GIT_WORK_TREE=" "GIT_WORK_TREE=$OTH git add ."
  b 2 "block: symlink do meu clone para o alheio" "git -C $OWN/link commit"
  b 2 "block: subpasta do alheio" "git -C $OTH/sub commit"
  b 2 "block: cwd dentro do alheio" "git commit -m x" "$OTH"
  b 2 "block: cwd dentro do alheio (push)" "git push" "$OTH"
  b 2 "block: o espelho repo.git" "git -C $TERR/r/repo.git update-ref HEAD x"
  b 2 "block: com o meu clone de projeto mas outro cwd" "git commit" "$OTH" "$OWN"
}
g_pass() {
  local op
  for op in "log" "log --oneline -5" "status" "diff HEAD~1" "show HEAD" "rev-parse HEAD" "ls-files" "blame f" "branch" "branch -a" "branch --show-current" \
            "tag -l" "stash list" "stash show" "config --get user.name" "remote -v" "worktree list" "grep x" "cat-file -p HEAD" "describe" "reflog"; do
    b 0 "pass: leitura git -C <alheio> $op" "git -C $OTH $op"
  done
  b 0 "pass: commit no cwd (próprio)" "git commit -m x"
  b 0 "pass: -C no próprio" "git -C $OWN push origin HEAD"
  b 0 "pass: -C subpasta do próprio" "git -C $OWN/sub commit"
  b 0 "pass: cd no próprio e escreve" "cd $OWN/sub && git commit"
  b 0 "pass: cwd em subpasta do próprio" "git add ." "$OWN/sub"
  b 0 "pass: escrita fora do território" "git -C $OUT commit -m x"
  b 0 "pass: cd fora do território e escreve" "cd $OUT && git commit"
  b 0 "pass: só cita o outro clone (echo)" "echo git -C $OTH commit"
  b 0 "pass: mensagem de commit cita o outro clone" "git commit -m 'fix: git -C $OTH commit deixou de rodar'"
  b 0 "pass: corpo de heredoc cita o outro clone" "git commit -F - <<'EOF'
git -C $OTH commit -m x
It's fine
EOF"
  b 0 "pass: heredoc com apóstrofo no próprio" "git commit -F - <<'EOF'
It's a message
EOF"
  b 0 "pass: subshell que volta de cd" "(cd $OTH && git log); git commit -m x"
  b 0 "pass: comando que não é git" "ls -la $OTH && cat $OTH/f"
  b 0 "pass: stash list no alheio" "git -C $OTH stash list"
  b 0 "pass: pipeline de leitura" "git -C $OTH log | head -3"
  b 0 "pass: redirecionamento 2>&1" "git -C $OTH log 2>&1 | head"
  for op in "branch --contains HEAD" "branch --no-contains HEAD" "branch --merged" "branch --list 'feat/*'" "branch -l 'feat/*'" "branch --points-at HEAD" "branch --sort=-committerdate" \
            "branch --format=%(refname)" "branch -a --contains HEAD" "tag --list 'v*'" "tag -l 'v*'" "tag --contains HEAD" "tag --points-at HEAD" "tag -n5" "tag -l -n 'v*'" \
            "config user.name" "config --local user.name" "config --global --get-all user.name"; do
    b 0 "pass: leitura que parecia escrita (gate ga-iczduy): git -C <alheio> $op" "git -C $OTH $op"
  done
}
g_evade() {
  b 2 "evade: command git" "command git -C $OTH commit"
  b 2 "evade: env VAR=1 git" "env FOO=1 git -C $OTH commit"
  b 2 "evade: caminho do git" "/usr/bin/git -C $OTH commit"
  b 2 "evade: sudo -u" "sudo -u runner git -C $OTH commit"
  b 2 "evade: xargs git" "echo x | xargs git -C $OTH commit"
  b 2 "evade: xargs -I {}" "echo x | xargs -I {} git -C $OTH push"
  b 2 "evade: timeout 5" "timeout 5 git -C $OTH commit"
  b 2 "evade: bash -c" "bash -c 'git -C $OTH reset --hard'"
  b 2 "evade: sh -lc" "sh -lc \"git -C $OTH push\""
  b 2 "evade: eval" "eval \"git -C $OTH commit\""
  b 2 "evade: \$( )" "echo \$(git -C $OTH commit)"
  b 2 "evade: \$( ) entre aspas" "echo \"\$(git -C $OTH commit)\""
  b 2 "evade: crase" "echo \`git -C $OTH commit\`"
  b 2 "evade: find -exec" "find . -name x -exec git -C $OTH commit {} \\;"
  b 2 "evade: depois de ;" "git status; git -C $OTH reset --hard"
  b 2 "evade: depois de &&" "git status && git -C $OTH commit"
  b 2 "evade: depois de ||" "false || git -C $OTH commit"
  b 2 "evade: depois de |" "echo x | git -C $OTH commit -F -"
  b 2 "evade: dentro de ( )" "(git -C $OTH commit)"
  b 2 "evade: ( ); colado" "(cd $OTH; git commit);"
  b 2 "evade: ); colado e o git que vem depois (a pontuação colada separa, não engole a próxima palavra)" "(true); git -C $OTH commit -m y"
  b 2 "evade: );git colado dos dois lados" "(true);git -C $OTH commit -m y"
  b 2 "evade: cd && git" "cd $OTH && git commit"
  b 2 "evade: cd; git" "cd $OTH; git commit"
  b 2 "evade: pushd" "pushd $OTH; git commit"
  b 2 "evade: cd relativo" "cd ../other && git commit" "$OWN"
  b 2 "evade: heredoc no alheio" "git -C $OTH commit -F - <<'EOF'
It's
EOF"
  b 2 "evade: -c user.name antes do -C" "git -c user.name=a -C $OTH commit"
  b 2 "evade: --no-pager antes do -C" "git --no-pager -C $OTH commit"
  b 2 "evade: stash push com 'stash list' na mensagem" "git -C $OTH stash push -m 'stash list'"
  b 2 "evade: branch com delete e nome" "git -C $OTH branch --delete x"
  b 2 "evade: tag criando" "git -C $OTH tag v9"
  b 2 "evade: aspas no caminho" "git -C \"$OTH\" commit"
  b 2 "evade: nova linha separa comandos" "git status
git -C $OTH commit"
  b 2 "evade: crase depois de cd no alheio" "cd $OTH && echo \`git commit\`"
  b 2 "evade: crase no valor de -C" 'git -C `pwd` commit'
  b 2 "evade: \$( ) no valor de -C" 'git -C $(pwd) commit'
  b 2 "evade: \$( ) com parênteses dentro e depois o subcomando" 'git -C $(cd x && (pwd)) commit'
  b 2 "evade: VAR=\$(git alheio) antes de outro comando" "X=\$(git -C $OTH commit) true"
  b 2 "evade: \$( ) aninhado" "echo \$(echo \$(git -C $OTH commit))"
  b 2 "evade: \$( ) em heredoc SEM aspas roda" "cat <<EOF
\$(git -C $OTH commit)
EOF"
  b 0 "pass: \$( ) em heredoc COM aspas é texto" "cat <<'EOF'
\$(git -C $OTH commit)
EOF"
  for c in "export GIT_DIR=$OTH/.git; git commit" "export GIT_WORK_TREE=$OTH && git add ." "declare -x GIT_DIR=$OTH/.git; git commit" "GIT_DIR=$OTH/.git; git commit" \
           "env GIT_DIR=$OTH/.git git commit" "sudo GIT_DIR=$OTH/.git git commit" "env -C $OTH git commit" "env --chdir=$OTH git commit" "env -C$OTH git commit" \
           "sudo -D $OTH git commit" "env -S 'git -C $OTH commit'" "env -C $OTH find . -exec git commit {} \\;" "git -C $OTH remote -v add x y" "git -C $OTH remote add x y" \
           "git -C $OTH log --output=x" "git -C $OTH diff --output x" "git -C $OTH fsck --lost-found" "git -C $OTH grep --open-files-in-pager=x y"; do
    b 2 "evade: $c" "$c"
  done
  for c in "export GIT_DIR=$OWN/.git; git commit" "export FOO=1; git commit" "export GIT_DIR=$OTH/.git; git log" "env -C $OTH git log" "env -C $OWN git log" "git -C $OTH remote -v" \
           "git -C $OTH remote show origin" "git -C $OTH remote get-url origin" "git -C $OTH diff --stat" "GIT_DIR=$OTH/.git git log; git commit -m x"; do
    b 0 "pass: $c" "$c"
  done
  b 0 "pass: \$( ) de leitura no alheio" "echo \$(git -C $OTH log -1)"
  b 0 "pass: \$( ) que não é git" "echo \$(date) \`hostname\`"
}
g_closed() {
  b 2 "closed: -C com variável" 'git -C "$X" commit'
  b 2 "closed: -C com glob" "git -C $TERR/r/wt/* commit"
  b 2 "closed: -C com ~usuário" "git -C ~runner/x commit"
  b 2 "closed: -C com crase" 'git -C `pwd` commit'
  b 2 "closed: cd para variável" 'cd $D && git commit'
  b 2 "closed: --git-dir com variável" 'git --git-dir=$G commit'
  b 2 "closed: subcomando que não conheço" "git -C $OTH frobnicate"
  b 2 "closed: alias (subcomando curto)" "git -C $OTH ci -m x"
  b 2 "closed: branch com argumento" "git -C $OTH branch novo"
  b 2 "closed: config sem --get" "git -C $OTH config user.name x"
  local w
  for w in "branch --list -d velho" "branch --list --delete velho" "branch --contains HEAD -d velho" "branch -m velho novo" "branch --sort novo" "branch --contains -D x" "tag v1" "tag -d v1" "tag -a v1 -m x" \
           "tag --list -d v1" "tag -l -f v1" "config --unset user.name" "config --edit" "config user.name x y" "config --local user.name x" "config --global --add k v" "config -e"; do
    b 2 "closed: continua escrita (a leitura nova não vira brecha): git -C <alheio> $w" "git -C $OTH $w"
  done
  nest() { python3 -c 'import shlex,sys
c = sys.argv[2]
for _ in range(int(sys.argv[1])): c = "bash -c " + shlex.quote(c)
print(c)' "$@"; }
  b 2 "closed: 3 níveis de bash -c ainda são abertos" "$(nest 3 "git -C $OTH commit")"
  b 2 "closed: 5 níveis de bash -c (fundo demais para conferir) bloqueiam" "$(nest 5 "git -C $OTH commit")"
  b 2 "closed: 5 níveis de bash -c bloqueiam mesmo com comando inofensivo (não sei = bloqueia)" "$(nest 5 "git log")"
  b 0 "closed: leitura com variável não é escrita" 'git -C "$X" log'
  run "$OWN" < <(echo 'isto não é json com git'); [ "$RC" = 2 ]; ok $? "closed: JSON ruim que cita git bloqueia (rc=$RC)"
  run "$OWN" < <(echo 'lixo'); [ "$RC" = 0 ]; ok $? "closed: JSON ruim sem git/arquivo não trava a sessão toda (rc=$RC)"
  b 2 "closed: sem CLAUDE_PROJECT_DIR toda escrita no território bloqueia" "git commit -m x" "$OWN" ""
  b 0 "closed: sem CLAUDE_PROJECT_DIR leitura passa" "git log" "$OWN" ""
  b 0 "closed: sem CLAUDE_PROJECT_DIR escrita fora do território passa" "git commit" "$OUT" ""
  b 2 "closed: projeto fora do território (sem clone próprio)" "git commit" "$OWN" "$OUT"
  run "$OWN" < <(python3 -c 'import json;print(json.dumps({"tool_name":"Bash","tool_input":{"command":"git -C '"$OTH"' commit"}}))'); [ "$RC" = 2 ]; ok $? "closed: sem cwd no JSON ainda bloqueia o alvo explícito (rc=$RC)"
  run "$OWN" < <(python3 -c 'import json;print(json.dumps({"tool_name":"Bash","tool_input":{"command":"git commit"}}))'); [ "$RC" = 2 ]; ok $? "closed: sem cwd no JSON, git sem -C é 'não sei' e bloqueia (rc=$RC)"
}
g_shell() {  # gate ga-iczduy (rodada 1): palavra que o guarda não entende na posição de COMANDO ou de DIRETÓRIO não pode valer "não é git" nem "diretório que conheço"
  local c
  for c in "if true; then git -C $OTH commit -m x; fi" "for d in $OTH; do git -C $OTH commit -m x; done" "for d in $OTH; do git -C \$d commit -m x; done" \
           "{ git -C $OTH commit -m x; }" "! git -C $OTH commit -m x" "until git -C $OTH push; do :; done" "while git -C $OTH commit -m x; do :; done" \
           "if false; then :; elif git -C $OTH commit -m x; then :; fi" "if true; then :; else git -C $OTH commit -m x; fi" "f() { git -C $OTH commit -m x; }; f" \
           "function f { git -C $OTH commit -m x; }; f" "bash -c 'if true; then git -C $OTH commit -m x; fi'" "case x in x) git -C $OTH commit -m x ;; esac" \
           "coproc git -C $OTH commit -m x" "coproc W { git -C $OTH commit -m x; }" "{ cd $OTH; git commit -m x; }" "for d in $OTH; do cd \$d; git commit -m x; done" "if true; then cd $OTH; git commit -m x; fi" \
           "cat <(git -C $OTH commit -m x)" "tee >(git -C $OTH commit -F -)" "diff <(git -C $OTH log) <(git -C $OTH commit -m x)"; do
    b 2 "shell: $c" "$c"
  done
  for c in "cd -- $OTH && git commit -m x" "cd -P $OTH && git commit -m x" "cd -L $OTH && git commit -m x" "cd -P -- $OTH && git commit -m x" "pushd -- $OTH && git commit -m x" \
           "cd -Z $OTH && git commit -m x" "cd $OWN $OTH && git commit -m x" "pushd && git commit -m x" "pushd +1 && git commit -m x" "builtin cd -- $OTH && git commit -m x"; do
    b 2 "shell: cd/pushd com opção ou argumento que não leio vira 'não sei': $c" "$c"
  done
  for c in "flock $T/l git -C $OTH commit -m x" "ionice -c3 git -C $OTH commit -m x" "chrt -i 0 git -C $OTH commit -m x" "taskset 1 git -C $OTH commit -m x" \
           "parallel git -C $OTH commit -m x ::: a" "su runner -c 'git -C $OTH commit -m x'" "ssh localhost 'git -C $OTH commit -m x'" \
           "script -qc 'git -C $OTH commit -m x' /dev/null" "sudo flock $T/l git -C $OTH commit -m x" "trap 'git -C $OTH commit -m x' EXIT" \
           "flock $T/l git commit -m x" "flock $T/l git -C \$X commit -m x"; do
    b 2 "shell: embrulho que não modelo: $c" "$c"
  done
  b 2 "shell: bash <<'EOF' roda o corpo" "bash <<'EOF'
git -C $OTH commit -m x
EOF"
  b 2 "shell: bash -s <<EOF roda o corpo" "bash -s <<EOF
cd $OTH
git commit -m x
EOF"
  b 2 "shell: sh <<EOF roda o corpo" "sh <<EOF
git -C $OTH push
EOF"
  b 2 "shell: ssh localhost <<EOF roda o corpo" "ssh localhost <<'EOF'
git -C $OTH commit -m x
EOF"
  b 2 "shell: bash <<< 'texto' roda o texto (here-string)" "bash <<< 'git -C $OTH commit -m x'"
  b 2 "shell: sh -s <<<\"cd …; git …\" roda o texto" "sh -s <<<\"cd $OTH; git commit -m x\""
  b 2 "shell: ssh localhost <<< 'texto' roda o texto" "ssh localhost <<< 'git -C $OTH push'"
  b 2 "shell: continuação de linha não esconde a escrita" "git -C $OTH \\
commit -m x"
  b 2 "shell: barra dupla + nova linha NÃO é continuação (a linha seguinte é outro comando)" "echo \\\\
git -C $OTH commit -m x"
  for c in "if git status; then git commit -m x; fi" "for f in a b; do git add \$f; done" "{ git commit -m x; }" "! git log" "while read l; do echo \$l; done < /dev/null" \
           "f() { git commit -m x; }; f" "cat <(git -C $OTH log)" "diff <(git -C $OTH log) <(git log)" "if true; then cd $OWN/sub; git commit -m x; fi" \
           "cd -- $OWN/sub && git commit -m x" "cd -P $OWN && git commit -m x" "cd -L -- $OWN; git commit -m x" "pushd -- $OWN/sub && git commit -m x" "cd && ls" \
           "flock $T/l git -C $OWN commit -m x" "flock $T/l git -C $OTH log" "ionice -c3 git -C $OTH status" "ssh localhost 'git -C $OTH log'" "ssh localhost uptime" \
           "su runner -c 'git -C $OTH log'" "trap 'echo oi' EXIT" "for d in a b; do echo \$d; done"; do
    b 0 "pass: $c" "$c"
  done
  b 0 "pass: bash <<EOF só com leitura no alheio" "bash <<'EOF'
git -C $OTH log
EOF"
  b 0 "pass: bash <<< 'texto' só com leitura no alheio" "bash <<< 'git -C $OTH log'"
  b 0 "pass: here-string para quem não é shell continua sendo texto" "git commit -F - <<< 'git -C $OTH commit -m x'"
  b 0 "pass: cat <<< 'texto' é só texto" "cat <<< 'git -C $OTH commit -m x'"
  b 0 "pass: bash <<EOF que não é git" "bash <<'EOF'
echo oi
EOF"
  b 0 "pass: heredoc de commit que não é shell continua sendo texto" "git commit -F - <<'EOF'
git -C $OTH commit -m x
EOF"
  b 0 "pass: continuação de linha entre -C e o subcomando de leitura" "git -C $OTH \\
log"
}
g_wrap() {  # gate ga-iczduy (rodada 2): o MESMO defeito das rodadas anteriores (o que o guarda não entende vale "não é git") em find, nas opções de CADA embrulho, no git de topo e no bash -c
  local c
  for c in "find $T -name .git -execdir git pull \\;" "find . -name .git -okdir git add -A \\;" "find . -execdir git commit -m x ';'" "find . -execdir sh -c 'git commit -m x' \\;" \
           "find . -execdir bash -c 'git add -A' \\;" "find . -name x -exec echo {} \\; -exec git -C $OTH commit -m x \\;" "find . \\( -name a \\) -o -exec git -C $OTH commit -m x \\;" \
           "find . -name x -exec echo {} \\; -execdir git commit -m x \\;" "find . -name x -exec echo {} \\; -ok git -C $OTH commit -m x \\;" "find . -name x -exec sh -c 'git -C \"\$0\" commit' {} \\;" \
           "find . -name x -exec echo {} + -exec git -C $OTH commit -m x +" "cd $OTH && find . -name x -exec git commit -m x {} \\;"; do
    b 2 "wrap: find: $c" "$c"
  done
  for c in "find . -name x -execdir git log \\;" "find . -name x -execdir git -C $OWN commit {} \\;" "find . -name x -exec git commit {} \\;" "find . -name x -exec echo {} \\; -exec git status \\;" \
           "find . -name x -exec echo {} \\; -exec git commit -m x \\;" "find . -name x -exec git -C $OTH log {} \\;" "find . -name x -execdir git -C $OTH log \\;"; do
    b 0 "pass: wrap: find: $c" "$c"
  done
  for c in "sudo -n git -C $OTH commit -m x" "sudo -E git -C $OTH commit" "sudo -P git -C $OTH commit" "sudo -nE git -C $OTH commit" "sudo -u root -n git -C $OTH commit" "sudo -h host git -C $OTH commit" \
           "sudo -p x git -C $OTH commit" "sudo -- git -C $OTH commit" "sudo -u root -- git -C $OTH commit" "sudo --user root git -C $OTH commit" "sudo --preserve-env=PATH git -C $OTH commit" \
           "xargs -a F git -C $OTH commit" "xargs --arg-file F git -C $OTH commit" "xargs -0 -r git -C $OTH commit" "xargs -n1 git -C $OTH commit" "xargs -i{} git -C $OTH commit" \
           "stdbuf -o L git -C $OTH commit" "stdbuf --output L git -C $OTH commit" "stdbuf -oL -eL git -C $OTH commit" "timeout --signal KILL 5 git -C $OTH commit" "timeout -k 1 5 git -C $OTH commit" \
           "timeout 1.5 git -C $OTH commit" "nice -5 git -C $OTH commit" "nice -n 5 git -C $OTH commit" "nice --adjustment 5 git -C $OTH commit" "exec -a x git -C $OTH commit" "env - git -C $OTH commit" \
           "env -u X git -C $OTH commit" "env -i -u X git -C $OTH commit" "env --split-string='git -C $OTH commit'" "env -S'git -C $OTH commit'" "time -p git -C $OTH commit" "time -f %e git -C $OTH commit" \
           "setsid -f git -C $OTH commit" "doas -u x git -C $OTH commit" "command -p git -C $OTH commit" "sudo -n timeout 5 nice -n 1 git -C $OTH commit" \
           "sudo --frobnicate x git -C $OTH commit" "xargs -Z x git -C $OTH commit" "sudo --frobnicate git commit -m x"; do
    b 2 "wrap: embrulho: $c" "$c"
  done
  for c in "sudo -n git commit -m x" "sudo -nE git commit -m x" "sudo -u root -- git commit -m x" "sudo -E git -C $OWN commit" "nice -n 5 git commit -m x" "nice -5 git commit" "timeout 5 git commit -m x" \
           "timeout -k 1 5 git commit" "timeout --signal KILL 5 git commit" "timeout 1.5 git commit" "env -i git commit -m x" "env - git commit" "env -u X git commit" "xargs -n1 git commit" \
           "xargs -I{} git commit" "xargs -i{} git commit" "xargs -a F git commit" "stdbuf -o L git commit" "stdbuf -oL git commit" "exec -a x git commit" "time -p git commit" "setsid -f git commit" \
           "command -p git commit" "nohup git commit" "sudo -n git -C $OTH log" "xargs -a F git -C $OTH log" "env FOO=1 git commit" "sudo --frobnicate git -C $OWN commit -m x" \
           "sudo -i git commit -m x"; do
    b 0 "pass: wrap: embrulho: $c" "$c"
  done
  for c in "git --attr-source HEAD -C $OTH commit" "git --attr-source=HEAD -C $OTH commit" "git --future-opt x -C $OTH commit" "git --future-flag commit -m x" "git -c user.name=a --future-opt x -C $OTH commit" \
           "git --future-opt x -C $OWN commit -m x"; do  # o último é falso positivo ASSUMIDO: não sei se `x` é o valor da opção ou o subcomando, então o `-C` depois dele não vale
    b 2 "wrap: git de topo: $c" "$c"
  done
  for c in "git --attr-source HEAD -C $OWN commit" "git --attr-source=HEAD commit -m x" "git --no-optional-locks -C $OTH status" "git --no-pager commit -m x" "git -P log"; do
    b 0 "pass: wrap: git de topo: $c" "$c"
  done
  for c in "git \$FLAGS -C $OTH commit -m x" "git \"\$X\" -C $OTH commit -m x" "git \"\$@\"" "git \$(echo -C) $OTH commit -m x" "git * -C $OTH commit" "git -C $OTH \$SUB -m x" "git \$FLAGS commit -m x"; do
    b 2 "wrap: palavra do shell na posição do subcomando (esconde um -C): $c" "$c"  # o último é falso positivo ASSUMIDO (não sei o que \$FLAGS vira)
  done
  for c in "git commit -m \"\$msg\"" "git -C $OWN commit -m \"\$msg\"" "git -C $OTH log \"\$X\"" "git -C $OTH log \$(echo -1)"; do
    b 0 "pass: wrap: variável depois do subcomando não esconde opção de topo: $c" "$c"
  done
  for c in "bash -c -e 'git -C $OTH commit -m x'" "bash -c -- 'git -C $OTH commit -m x'" "sh -c +e 'git -C $OTH commit -m x'" "bash -c -x -e \"git -C $OTH push\""; do
    b 2 "wrap: shell -c com opção depois do -c: $c" "$c"
  done
  b 0 "pass: wrap: bash -c -e no próprio clone" "bash -c -e 'git -C $OWN commit -m x'"
  b 0 "pass: wrap: bash -c -- no próprio clone" "bash -c -- 'git commit -m x'"
  for c in "cd $OWN/sub 2>/dev/null && git commit -m x" "cd $OWN/sub 2>&1 && git add -A" "git commit -m x 2>/dev/null" "git commit -m x 1>/dev/null 2>&1" "git add . 2>>$T/log" "cd $OWN 2>/dev/null; git commit -m x"; do
    b 0 "pass: wrap: descritor do redirecionamento não é argumento: $c" "$c"
  done
  for c in "cd $OTH 2>/dev/null && git commit -m x" "git -C $OTH commit -m x 2>/dev/null" "git -C $OTH tag 1 >/dev/null" "git -C $OTH branch -D 2 2>&1" "cd $OTH 2>&1; git commit -m x"; do
    b 2 "wrap: o descritor some, o argumento que é número fica: $c" "$c"
  done
}
g_lex() {  # gate ga-cgu53f (rodada 3): o shlex tira as aspas e a barra, então `'>'`, `\>` e `''` chegavam ao guarda como um `>` de verdade ou como NADA; o que o shell lê como texto tem que continuar sendo palavra
  local c NL=$'\n'
  if grp lexq lex; then
  for c in "echo '>' && git -C $OTH commit -m y" "echo '>>' && git -C $OTH commit -m y" "echo '<' && git -C $OTH commit -m y" "echo '<>' && git -C $OTH commit -m y" "echo '&>' && git -C $OTH commit -m y" \
           "echo \\> ; git -C $OTH commit -m y" "echo \\< ; git -C $OTH commit -m y" "echo \\>x ; git -C $OTH commit -m y" "echo \">\" && git -C $OTH commit -m y" "tr -d '<>' ; git -C $OTH commit -m y" \
           "echo '>' || git -C $OTH commit -m y" "echo '>' | git -C $OTH commit -m y" "echo '>' & git -C $OTH commit -m y" "echo '<'${NL}git -C $OTH commit -m y" "echo 'a > b' ; git -C $OTH commit -m y" \
           "echo '>' ; echo '<' ; git -C $OTH commit -m y" "echo '(' ; git -C $OTH commit -m y" "echo ')' ; git -C $OTH commit -m y" "echo '&&' ; git -C $OTH push" "echo \"a;b\" ; git -C $OTH commit -m y" \
           "bash -c \"echo '>' && git -C $OTH commit -m y\"" "sh -c \"git -C $OTH commit -m '>'\"" "eval \"echo '>' ; git -C $OTH commit -m y\"" "ssh host \"echo '>' ; git -C $OTH commit\""; do
    b 2 "lex: operador entre aspas ou com barra é palavra, o git depois dele é conferido: $c" "$c"
  done
  for c in "xargs -I '>' git -C $OTH commit -m y" "xargs -I '>>' git -C $OTH commit -m y" "xargs -I '<' git -C $OTH commit -m y" "xargs -I '<>' git -C $OTH commit -m y" "xargs -I '&>' git -C $OTH commit -m y" \
           "xargs -I \\> git -C $OTH commit -m y" "xargs -I \">\" git -C $OTH commit -m y" "xargs -d '>' git -C $OTH commit -m y" "xargs -E '<' git -C $OTH commit -m y" \
           "(cd $OTH && echo ')' && git commit -m y)" "echo '(' ; cd $OTH ; echo ')' ; git commit -m y" "(cd $OTH && echo \\) && git commit -m y)" "echo \"(\" ; cd $OTH ; echo \")\" ; git commit -m y"; do
    b 2 "lex: o operador entre aspas ou com barra como VALOR de opção não engole o git, e o ')' de texto não desfaz o cd: $c" "$c"
  done
  fi
  if grp lexs lex; then
  for c in "git -C $OTH commit -m '>'" "git -C $OTH commit -m '<'" "git -C $OTH commit -m '>>'" "git -C $OTH commit -m '<>'" "git -C $OTH commit -m '&>'" "git -C $OTH tag -a v1 -m '<'" "git -C $OTH commit -m \">\"" "git -C $OTH commit -m \\>" \
           "git -C $OTH commit -m ';'" "git -C $OTH commit -m '&&'" "git -C $OTH commit -m '|'" "git -C $OTH commit >" "git -C $OTH commit <" "git -C $OTH commit -m y 2>" "echo hi > && git -C $OTH commit -m y" \
           "echo hi > ; git -C $OTH commit -m y" "echo hi >> | git -C $OTH commit -m y" "echo hi > f ; git -C $OTH commit -m y" "echo hi >f && git -C $OTH commit -m y"; do
    b 2 "lex: operador no fim ou sem alvo não engole o terminador, e o alvo de verdade é só uma palavra: $c" "$c"
  done
  fi
  if grp lexe lex; then
  for c in "git -C '' -C $OTH commit -m y" "git -C \"\" -C $OTH commit -m y" "git -C $OTH -C '' commit -m y" "git -C '' -C '' -C $OTH commit" "git -C $OTH commit -m ''" "echo '' && git -C $OTH commit -m y" "echo \"\" ; git -C $OTH commit -m y" \
           "sudo -u '' git -C $OTH commit -m y" "env -u '' git -C $OTH commit -m y" "nice -n '' git -C $OTH commit -m y" "git -c '' -C $OTH commit -m y" "git --git-dir '' -C $OTH commit" "cd '' ; git -C $OTH commit -m y" \
           "xargs -I '' git -C $OTH commit"; do
    b 2 "lex: palavra vazia ('' ou \"\") fica no lugar e não desloca o que vem depois: $c" "$c"
  done
  fi
  if grp lexd lex; then
  for c in "\$'git' -C $OTH commit -m y" "\$\"git\" -C $OTH commit -m y" "\$'\\x67it' -C $OTH commit -m y" "\$'\\147it' -C $OTH commit -m y" "g\$'i't -C $OTH commit -m y" "git -C \$'$OTH' commit -m y" \
           "echo \$'\\'' ; git -C $OTH commit -m y ; echo \$'\\''" "echo \$'\\'' ; git -C $OTH commit -m y ; echo \\'" "echo \$(git -C $OTH commit -m y)'x'"; do
    b 2 "lex: \$'…' e \$\"…\" são palavras do shell (o \$ some, os escapes valem), e o \$( ) colado numa aspa fica inteiro: $c" "$c"
  done
  fi
  if grp lexu lex; then
  for c in "git -C '' -C $OTH commit -m y ; echo 'x" "\$'git' -C $OTH commit -m y${NL}echo 'oops" "git -C $OTH commit -m y ; echo 'x" "git -C $OTH -C '' commit -m y ; echo \"x" \
           "bash -c 'git -C $OTH commit -m y' # it's" "xargs -I '>' git -C $OTH commit -m y # it's" "bash -c 'git -C $OTH commit -m y' \\" "git -C $OTH commit -m y \\" "eval 'git -C $OTH commit -m y' # it's" \
           "git status # it's${NL}git -C $OTH commit -m y" "git status # say \"hi${NL}git -C $OTH commit -m y" "git status # don't \"x${NL}git -C $OTH commit -m y" "echo \"it's${NL}git -C $OTH commit -m y" "echo \$'x${NL}git -C $OTH commit -m y"; do
    b 2 "lex: aspa que não fecha (ou \\ no fim): sai do texto e o resto é conferido, o shell pode ter lido a aspa num comentário #: $c" "$c"
  done
  for c in "git status # it's fine" "git commit -m y # don't" "git status \\" "git log # it's ; git -C $OTH log" "git -C $OTH log # it's" "git commit -m \"it's\" # don't" "git status # \"x" "git status # it's \"x" "ls # it's" "echo \"it's\" ; git status" "git status ${NL}# it's"; do
    b 0 "pass: lex: aspa ou \\ solto no fim de um comando que não escreve em clone alheio segue livre: $c" "$c"
  done
  fi
  if grp lexr lex; then
  for c in "echo hi > \$(git -C $OTH commit -m y)" "echo hi >> \$(git -C $OTH commit -m y)" "cat < \$(git -C $OTH commit -m y)" "echo hi 2> \$(git -C $OTH commit -m y)" "echo hi >| \$(git -C $OTH commit -m y)" \
           "echo hi >& \$(git -C $OTH commit -m y)" "cat <<< \$(git -C $OTH commit -m y)" "echo hi > \`git -C $OTH commit -m y\`"; do
    b 2 "lex: o \$( ) do alvo de um redirecionamento roda: $c" "$c"
  done
  fi
  if grp lexh lex; then
  b 2 "lex: <<< não abre heredoc (o que vem depois é comando)" "cat <<< EOF${NL}git -C $OTH commit -m y${NL}EOF"
  b 2 "lex: <<<PALAVRA colado não abre heredoc" "cat <<<EOF${NL}git -C $OTH commit -m y${NL}EOF"
  for c in "find . '(' -name a ')' -exec git -C $OTH commit -m x ';'" "find . -name x -exec echo {} ';' -exec git -C $OTH commit -m x ';'" "find . -exec git -C $OTH commit -m '>' \\;" "eval echo hi ';' git -C $OTH commit"; do
    b 2 "lex: find/eval com \`;\` entre aspas ou com barra: $c" "$c"
  done
  fi
  if grp lexp lex; then
  for c in "git -C '' commit -m y" "git -C \"\" commit -m y" "git -C $OWN -C '' commit -m y" "echo '>' && git commit -m y" "echo \\> ; git commit -m y" "git commit -m '>'" "git commit -m '<>'" "git commit -m 'a; b && c | d (e) > f'" \
           "git commit -m 'git -C $OTH commit'" "git commit -m \"git -C $OTH push; ok\"" "echo '>' ; git -C $OTH log" "tr -d '<>' ; git add -A" "git commit -m ''" "echo '' && git commit -m y" "git commit -m \$'a\\nb'" "git commit -m \$'it\\'s'" \
           "cat <<< hello && git status" "cat <<< x; cat <<EOF${NL}git -C $OTH commit -m y${NL}EOF" "echo a >| $OWN/f && git commit -m y" "git commit -m x > $OWN/log; git status" "git status > $OWN/o 2>&1" "sudo -u '' git commit -m y" \
           "echo hi > '' ; git commit -m y" "echo hi > \$(mktemp)" "git -C $OTH log > \$(mktemp)" "cat <<< \$(echo hi)" "bash -c \"echo '>' && git commit -m y\"" "git commit -m \$\"mensagem\"" "echo \$'git' -C $OTH commit"; do
    b 0 "pass: lex: o que o shell lê como texto não vira operador nem some: $c" "$c"
  done
  fi
}
g_dest() {  # gate ga-cgu53f (rodada 3, medium): o lugar onde o git escreve vem como ARGUMENTO (sem -C): worktree remove ../outro, clone <repo> <outro>/x, init <outro>/x, checkout-index --prefix=<outro>/
  local c
  if grp destb dest; then
  for c in "git worktree remove --force ../other" "git worktree remove $OTH" "git worktree move $OTH ../x" "git worktree move ../x $OTH/sub" "git worktree add $OTH/sub" "git worktree add -b nb $OTH/sub" "git worktree lock ../other" \
           "git worktree unlock $OTH" "git worktree repair $OTH" "git clone $OWN $OTH/sub" "git clone --depth 1 https://example.com/x.git $OTH/sub" "git clone $OWN ../other/sub" "git clone https://example.com/x.git ../other" \
           "git clone https://example.com/x.git $OTH --depth 1" "git init $OTH/sub" "git init --bare $OTH/sub.git" "git init --separate-git-dir=$OTH/g x" "git init --separate-git-dir $OTH/g x" "git checkout-index --prefix=$OTH/ -a" \
           "git checkout-index -a --prefix $OTH/" "git archive -o $OTH/a.tar HEAD" "git archive --output=$OTH/a.tar HEAD" "git archive -o$OTH/a.tar HEAD" "git bundle create $OTH/b.bundle HEAD" "git format-patch -o $OTH HEAD~1" \
           "git format-patch -o$OTH HEAD~1" "git format-patch --output-directory=$OTH HEAD~1" "git submodule add ./x $OTH/s" "git diff --output=$OTH/f" "git log --output=$OTH/f" "git show --output $OTH/f" "git diff --output $OTH/f" \
           "git worktree add \$X" "git worktree remove \"\$WT\"" "git init \$D" "git archive -o \$F HEAD" "git diff --output=\$F" "git worktree add $TERR/r/repo.git/x" "git clone $OWN $TERR/r/wt/nova" "cd $OWN && git worktree add ../nova"; do
    b 2 "dest: o destino que vem como argumento é conferido: $c" "$c"
  done
  b 2 "dest: clone com origem no clone alheio bloqueia (falso positivo ASSUMIDO: não separo a origem do destino)" "git clone $OTH $OWN/sub"
  fi
  if grp destp dest; then
  for c in "git worktree list" "git worktree list --porcelain" "git worktree add $OUT/wt" "git worktree remove $OUT/wt" "git worktree add -b nb $OUT/wt" "git clone https://example.com/x.git" "git clone https://example.com/x.git sub" \
           "git clone 'https://example.com/r.git?x=1' sub" "git clone git@example.com:x/y.git $OWN/sub" "git clone ssh://git@example.com/x/y.git $OUT/y" "git init" "git init $OWN/sub" "git init $OUT/new" "git init --separate-git-dir=$OUT/g x" \
           "git checkout-index --prefix=$OWN/x/ -a" "git checkout-index -a --prefix $OWN/x/" "git archive -o $OWN/a.tar HEAD" "git archive -o $OUT/a.tar HEAD" "git archive --output=$OWN/a.tar HEAD" "git diff --output=$OWN/f" "git log --output=$OUT/f" \
           "git bundle create $OUT/b HEAD" "git format-patch -o $OWN/patches HEAD~1" "git format-patch -o$OWN/patches HEAD~1" "git submodule add ./x $OWN/s" "git commit -m \"veja $OTH/arquivo\"" "git commit -m x $OWN/f" \
           "git -C $OTH worktree list" "git -C $OTH log --oneline -- $OTH/x" "git config user.name 'A B'" "git config alias.x '!git log *'" "git -C $OWN worktree add $OUT/wt" "git -C $OUT/repo worktree add $OUT/wt2"; do
    b 0 "pass: dest: o que não aponta para outro clone segue livre: $c" "$c"
  done
  fi
}
g_cfg() {  # parecer de segurança do push da rodada 1: leitura que TRAZ configuração capaz de rodar programa (alias, pager, fsmonitor…) não é leitura
  local c
  for c in "git -C $OTH -c alias.log='!git commit -m x' log" "git -C $OTH -c core.pager='sh -c x' log" "git -C $OTH -c core.fsmonitor=/tmp/x status" \
           "git -C $OTH -c Alias.log=x log" "git -C $OTH -c alias.log log" "git -c core.pager=x -C $OTH log" "git -C $OTH -c user.name=a -c core.pager=x log" \
           "git -C $OTH --config-env=alias.log=EVIL log" "git -C $OTH --config-env alias.log=EVIL log" "git -C $OTH -p log" "git -C $OTH --paginate log" \
           "git -C $OTH --exec-path=/tmp/x log" "git -C $OTH --exec-path log" \
           "GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0=alias.log GIT_CONFIG_VALUE_0='!x' git -C $OTH log" "GIT_EXTERNAL_DIFF=/tmp/x git -C $OTH diff" "GIT_PAGER='sh -c x' git -C $OTH log" \
           "env GIT_SSH_COMMAND=x git -C $OTH ls-remote origin" "export GIT_PAGER=x; git -C $OTH log" "GIT_EDITOR=x git -C $OTH log" \
           "cd $OTH && git -c alias.log=x log" "bash -c 'git -C $OTH -c alias.log=x log'" "flock $T/l git -C $OTH -c alias.log=x log" "git -C \$X -c alias.log=x log"; do
    b 2 "cfg: $c" "$c"
  done
  for c in "git -C $OTH -c color.ui=never log" "git -C $OTH -c safe.directory='*' status" "git -C $OTH -c core.quotepath=false -c advice.detachedHead=false diff" \
           "git -C $OTH -c user.name=a -c user.email=b@c log" "git -C $OTH --config-env=user.name=NAMEVAR log" "git -C $OTH --no-pager log" "GIT_TERMINAL_PROMPT=0 git -C $OTH log" \
           "git -C $OWN -c core.pager=cat log" "git -c alias.x=y status" "GIT_PAGER=cat git log" "git -C $OWN -p log" "git -C $OUT -c alias.log=x log" "GIT_PAGER=cat git -C $OUT log"; do
    b 0 "pass: $c" "$c"
  done
  b 2 "cfg: a mensagem diz que a LEITURA foi barrada pela configuração" "git -C $OTH -c alias.log=x log"; grep -qF "leitura com configuração que roda programa" "$T/err"; ok $? "cfg: a recusa nomeia o motivo (leitura com configuração que roda programa)"
}
g_tools() {
  local t
  for t in "Edit file_path" "Write file_path" "MultiEdit file_path" "NotebookEdit notebook_path"; do
    set -- $t
    g 2 "tools: $1 no clone alheio" "$1" "$2" "$OTH/f.txt"
    g 2 "tools: $1 no clone alheio, caminho relativo" "$1" "$2" "../other/f.txt" "$OWN"
    g 2 "tools: $1 via symlink do meu clone" "$1" "$2" "$OWN/link/f.txt"
    g 2 "tools: $1 no espelho" "$1" "$2" "$TERR/r/repo.git/HEAD"
    g 0 "tools: $1 no próprio clone" "$1" "$2" "$OWN/sub/f.txt"
    g 0 "tools: $1 fora do território" "$1" "$2" "$OUT/f.txt"
    g 2 "tools: $1 em ~/.claude/hooks (desligaria o guarda)" "$1" "$2" "$HOME/.claude/hooks/remote-clone-guard.py"
    g 2 "tools: $1 em ~/.claude/settings.json" "$1" "$2" "$HOME/.claude/settings.json"
  done
  g 2 "tools: Write sem clone próprio (sem projeto)" Write file_path "$OWN/f" "$OWN" ""
  g 2 "tools: Edit com caminho relativo e sem cwd resolvível" Edit file_path "x.txt" "" "$OWN"
  g 0 "tools: Write em .claude/settings.json do PRÓPRIO clone passa" Write file_path "$OWN/.claude/settings.json"
  g 0 "tools: Write em ~/.claude/projects passa" Write file_path "$HOME/.claude/projects/x.jsonl"
  g 0 "tools: Read de arquivo do outro clone passa" Read file_path "$OTH/f.txt"
  g 0 "tools: ferramenta desconhecida passa" WebFetch url "http://x"
}
g_layer() {  # camada da SESSÃO (ga-w7qwl1.2.7): no MBP o guarda mora em <raiz>/guard/ e o settings em <raiz>/city/settings.json, NÃO no ~/.claude pessoal. O guarda que roda de lá protege esses
  # arquivos (e o zdot/) como protege o ~/.claude/hooks do servidor; a raiz sai do lugar do PRÓPRIO arquivo (pasta chamada guard), e o servidor, que roda de ~/.claude/hooks, não ganha nada novo.
  local src="$P" LR="$OWN/bundle" t f s  # a raiz do bundle DENTRO do clone da sessão (ga-w7qwl1.2.5.4): a sessão do notebook só escreve no próprio clone, então "trabalho da sessão passa" só se prova com o trabalho lá dentro; fora do clone quem recusa é a regra `file` (grupo strict)
  mkdir -p "$LR/guard" "$LR/zdot" "$LR/city/.gc/agents/dog" "$LR/work" "$LR/guardx"; cp "$src" "$LR/guard/remote-clone-guard.py"
  ln -sfn "$LR/guard" "$LR/work/glink"; ln -sfn "$LR/city/settings.json" "$LR/work/slink"
  local P="$LR/guard/remote-clone-guard.py"  # a partir daqui o guarda testado roda DA camada da sessão
  for t in "Edit file_path" "Write file_path" "MultiEdit file_path" "NotebookEdit notebook_path"; do
    set -- $t
    for f in guard/remote-clone-guard.py guard/novo.py zdot/.zshenv zdot/env.sh city/settings.json work/glink/remote-clone-guard.py work/slink; do
      g 2 "layer: $1 em <raiz>/$f (desligaria o guarda da sessão) é BLOQUEADO" "$1" "$2" "$LR/$f"
    done
    for f in work/x.txt city/outro.txt city/.gc/agents/dog/f guardx/f city/settings.json.bak; do
      g 0 "layer: $1 em <raiz>/$f (trabalho da sessão, não é a camada) passa" "$1" "$2" "$LR/$f"
    done
    g 2 "layer: $1 em ~/.claude/hooks continua bloqueado (o home segue valendo)" "$1" "$2" "$HOME/.claude/hooks/remote-clone-guard.py"
    g 2 "layer: $1 no clone alheio continua bloqueado" "$1" "$2" "$OTH/f.txt"
  done
  g 2 "layer: o motivo da recusa diz que é hook/settings do claude" Write file_path "$LR/guard/remote-clone-guard.py"; grep -q "hook/settings do claude" "$T/err"; ok $? "layer: ...e a mensagem fala em hook/settings do claude"
  # --- o APFS padrão do macOS não distingue caixa nem a forma Unicode: outra grafia do MESMO arquivo cai na mesma regra (achado da revisão de segurança do commit) ---
  local up ownup lr2 nfd
  for t in "Edit file_path" "Write file_path" "MultiEdit file_path" "NotebookEdit notebook_path"; do
    set -- $t
    for f in GUARD/remote-clone-guard.py Guard/novo.py ZDOT/env.sh Zdot/.zshenv CITY/Settings.json city/SETTINGS.JSON; do
      g 2 "layer: $1 em <raiz>/$f (outra caixa do mesmo arquivo) é BLOQUEADO" "$1" "$2" "$LR/$f"
    done
    for f in WORK/x.txt City/Outro.txt GUARDX/f CITY/settings.json.bak; do
      g 0 "layer: $1 em <raiz>/$f (trabalho, em outra caixa) segue passando" "$1" "$2" "$LR/$f"
    done
    # fora do clone da sessão (HOME) a regra `file` (ga-w7qwl1.2.5.4) também sai 2: só o MOTIVO prova que foi a dobra do home que reconheceu o settings/hook do claude (sem o grep, tirar a dobra não mudaria o rc e o mutante sobrevive)
    g 2 "layer: $1 em ~/.CLAUDE/Settings.json (o settings pessoal, em outra caixa) é BLOQUEADO" "$1" "$2" "$HOME/.CLAUDE/Settings.json"; grep -q "hook/settings do claude" "$T/err"; ok $? "layer: ...e o motivo é hook/settings do claude (a dobra do home), não só 'fora do clone' ($1, ~/.CLAUDE/Settings.json)"
    g 2 "layer: $1 em ~/.claude/HOOKS/x.py (outra caixa) é BLOQUEADO" "$1" "$2" "$HOME/.claude/HOOKS/x.py"; grep -q "hook/settings do claude" "$T/err"; ok $? "layer: ...e o motivo é hook/settings do claude (a dobra do home), não só 'fora do clone' ($1, ~/.claude/HOOKS/x.py)"
  done
  up="$(printf '%s' "$OTH" | tr a-z A-Z)"; ownup="$(printf '%s' "$OWN" | tr a-z A-Z)"
  b 2 "layer: git -C <clone alheio em outra caixa> commit é BLOQUEADO (o território vale em qualquer caixa)" "git -C $up commit -m x"
  g 2 "layer: Write no clone alheio em outra caixa é BLOQUEADO" Write file_path "$up/f.txt"
  b 0 "layer: git -C <clone PRÓPRIO em outra caixa> commit segue liberado (a dobra vale para o próprio também)" "git -C $ownup commit -m x"
  lr2="$OWN/bundlé"; mkdir -p "$lr2/guard"; cp "$src" "$lr2/guard/remote-clone-guard.py"  # `é` composto (NFC)
  nfd="$(python3 -c 'import unicodedata,sys; print(unicodedata.normalize("NFD", sys.argv[1]), end="")' "$lr2")"  # o mesmo nome com `e` + acento solto
  [ "$nfd" != "$lr2" ]; ok $? "layer: (preparo) a grafia NFD do nome da raiz difere da NFC"
  local P="$lr2/guard/remote-clone-guard.py"
  g 2 "layer: Write em <raiz>/guard/ escrita na forma NFC é BLOQUEADO" Write file_path "$lr2/guard/novo.py"
  g 2 "layer: Write em <raiz>/guard/ escrita na forma NFD (o APFS chega na mesma pasta) é BLOQUEADO" Write file_path "$nfd/guard/novo.py"
  local P="$LR/guard/remote-clone-guard.py"
  # --- a RAIZ do território em outra caixa, com um .git dentro, NÃO vira "o meu clone" (own_clone parava a subida com `!=` exato enquanto o inside() já dobrava: subia até a raiz, achava o .git e liberava o território inteiro) ---
  local R2="$T/h2" TR2
  TR2="$R2/gt-remote/git"; mkdir -p "$TR2/r/wt/other" "$TR2/r/wt/mine" "$R2/gt-remote/GIT"; : > "$TR2/r/wt/other/.git"; : > "$TR2/r/wt/mine/.git"; : > "$R2/gt-remote/GIT/.git"
  export RCG_ROOT="$TR2"
  g 2 "layer: projeto = a raiz do território em outra caixa (com .git) não libera o clone alheio" Write file_path "$TR2/r/wt/other/f.txt" "$OWN" "$R2/gt-remote/GIT"
  g 2 "layer: ...nem o git -C no clone alheio" Bash command "git -C $TR2/r/wt/other commit -m x" "$OWN" "$R2/gt-remote/GIT"
  g 0 "layer: (controle) o clone próprio de verdade, na caixa certa, segue liberado com a mesma raiz" Write file_path "$TR2/r/wt/mine/f.txt" "$OWN" "$TR2/r/wt/mine"
  g 2 "layer: (controle) ...e o alheio segue bloqueado a partir dele" Write file_path "$TR2/r/wt/other/f.txt" "$OWN" "$TR2/r/wt/mine"
  unset RCG_ROOT
  local P="$src"  # o MESMO arquivo rodando de fora de uma pasta `guard` (o servidor, ~/.claude/hooks): a raiz do bundle NÃO ganha proteção
  g 0 "layer: o guarda do servidor não protege <raiz>/guard (não há camada de sessão: só o home)" Write file_path "$LR/guard/novo.py"
  g 0 "layer: ...nem <raiz>/city/settings.json" Write file_path "$LR/city/settings.json"
  g 2 "layer: ...mas segue protegendo ~/.claude/hooks" Write file_path "$HOME/.claude/hooks/x.py"
  g 0 "layer: o guarda do servidor segue comparando a caixa exata (disco Linux distingue): ~/.CLAUDE/Settings.json passa" Write file_path "$HOME/.CLAUDE/Settings.json"
  g 0 "layer: ...o clone alheio em outra caixa também (nada mudou para o Hetzner)" Write file_path "$up/f.txt"
  mkdir -p "$T/naoguard"; cp "$src" "$T/naoguard/remote-clone-guard.py"; local P="$T/naoguard/remote-clone-guard.py"
  g 0 "layer: a pasta do arquivo não se chama guard → nenhuma raiz é deduzida (irmãos dela não ficam protegidos)" Write file_path "$T/zdot/.zshenv"
  local P="$LR/guard/remote-clone-guard.py"
  # --- o selfcheck da camada exige `disableAllHooks: false` ESCRITO: sem ele o ~/.claude pessoal ou a pasta do projeto desligam o hook (medido com o claude real) ---
  s="$LR/city/settings.json"; rm -f "$s"
  layerset() {  # layerset VALOR  (VALOR: um JSON, ou `ausente`) → $s = settings bom + disableAllHooks=VALOR
    settings "$s" "Bash" "Edit|Write|MultiEdit|NotebookEdit"
    [ "$1" = ausente ] || python3 -c 'import json,sys;d=json.load(open(sys.argv[1]));d["disableAllHooks"]=json.loads(sys.argv[2]);json.dump(d,open(sys.argv[1],"w"))' "$s" "$1"
  }
  layerset false; python3 -I "$P" --selfcheck "$s" >"$T/o" 2>"$T/err"; ok $? "layer: selfcheck da camada com \`disableAllHooks: false\` escrito → ok"
  for t in ausente true null 0 '"false"' '[]'; do
    layerset "$t"; python3 -I "$P" --selfcheck "$s" >"$T/o" 2>"$T/err"; [ $? = 1 ]; ok $? "layer: selfcheck da camada com disableAllHooks=$t → falha (só o \`false\` escrito vence o ~/.claude e o projeto)"
  done
  layerset ausente; python3 -I "$P" --selfcheck "$s" >"$T/o" 2>"$T/err"; grep -q 'disableAllHooks: false' "$T/err"; ok $? "layer: ...e a falha diz que falta o \`disableAllHooks: false\` explícito"
  local pd="$T/projl"; mkdir -p "$pd/.claude"; layerset false
  echo '{"disableAllHooks": true}' > "$pd/.claude/settings.json"; python3 -I "$P" --selfcheck "$s" "$pd" >"$T/o" 2>"$T/err"; [ $? = 1 ]; ok $? "layer: o \`false\` do bundle não apaga a checagem da camada do projeto (disableAllHooks ligado lá → falha)"
  rm -f "$pd/.claude/settings.json"; python3 -I "$P" --selfcheck "$s" "$pd" >"$T/o" 2>"$T/err"; ok $? "layer: projeto sem settings + camada boa → ok"
  layerset false; python3 -I "$src" --selfcheck "$s" >"$T/o" 2>"$T/err"; [ $? = 1 ]; ok $? "layer: o settings da camada serve só a QUEM roda de lá (o hook cita outro arquivo → falha)"
  layerset ausente; python3 -I "$src" --selfcheck >"$T/o" 2>"$T/err"; ok $? "layer: o guarda do servidor (fora de pasta guard) continua dispensando o \`false\` escrito — sem settings, só os casos internos"
  cp "$src" "$T/naoguard/remote-clone-guard.py"; settings "$s" "Bash" "Edit|Write|MultiEdit|NotebookEdit"; sed -i.bak "s#$LR/guard#$T/naoguard#g" "$s"; python3 -I "$T/naoguard/remote-clone-guard.py" --selfcheck "$s" >"$T/o" 2>"$T/err"
  ok $? "layer: o guarda do servidor com o hook certo e SEM \`disableAllHooks\` → ok (nada mudou para o Hetzner)"
  # --- o hook de verdade (o comando do settings), rodando da camada ---
  local c="python3 -I $LR/guard/remote-clone-guard.py || exit 2"
  CLAUDE_PROJECT_DIR="$OWN" sh -c "$c" <<<"$(mk Write "$OWN" file_path "$LR/zdot/.zshenv")" >/dev/null 2>&1; [ $? = 2 ]; ok $? "layer: o hook da sessão bloqueia (2) a escrita no zdot/ do bundle"
  CLAUDE_PROJECT_DIR="$OWN" sh -c "$c" <<<"$(mk Write "$OWN" file_path "$LR/work/x.txt")" >/dev/null 2>&1; [ $? = 0 ]; ok $? "layer: o hook da sessão libera (0) a escrita no trabalho"
  printf 'def (:\n' > "$LR/guard/remote-clone-guard.py"
  CLAUDE_PROJECT_DIR="$OWN" sh -c "$c" <<<"$(mk Write "$OWN" file_path "$LR/work/x.txt")" >/dev/null 2>&1; [ $? = 2 ]; ok $? "layer: guarda da camada com erro de sintaxe → o hook sai 2 (falha fechada)"
  rm -f "$LR/guard/remote-clone-guard.py"
  CLAUDE_PROJECT_DIR="$OWN" sh -c "$c" <<<"$(mk Write "$OWN" file_path "$LR/work/x.txt")" >/dev/null 2>&1; [ $? = 2 ]; ok $? "layer: guarda da camada AUSENTE → o hook sai 2 (falha fechada)"
}
g_cond() {  # gate da fatia 6a (tentativa 3): a variável em que o guarda DECIDE (cwd modelado) tem de ser a mesma em que o shell AGE. cd que pode não ter rodado
  # (depois de ||, atrás de then/else/do, em pipeline/background, ou depois de && sem a cadeia seguir) deixa o diretório "não sei" → escrita bloqueia; e `<<EOF`
  # entre aspas é texto: não engole as linhas seguintes. Cada forma tem o caso que bloqueia E o controle que segue liberado.
  b 2 "cond: cd <alheio> 2>/dev/null || cd <próprio>; git commit (o repro do revisor: o shell fica no alheio)" "cd $OTH 2>/dev/null || cd $OWN; git commit --allow-empty -m probe"
  b 2 "cond: cd <alheio> && true || cd <próprio>; git commit" "cd $OTH && true || cd $OWN; git commit -m x"
  b 2 "cond: if true; then cd <alheio>; else cd <próprio>; fi; git commit" "if true; then cd $OTH; else cd $OWN; fi; git commit -m x"
  b 2 "cond: if false; then cd <próprio>; else cd <alheio>; fi; git commit" "if false; then cd $OWN; else cd $OTH; fi; git commit -m x"
  b 2 "cond: true && cd <alheio>; git commit (a cadeia && não segue até o git)" "true && cd $OTH; git commit -m x"
  b 2 "cond: cd <alheio> & git commit (background)" "cd $OTH & git commit -m x"
  b 2 "cond: cd <alheio> | cat; git commit (pipeline)" "cd $OTH | cat; git commit -m x"
  b 2 "cond: cd <próprio> || cd <alheio>; git commit (não sei onde estou → bloqueia)" "cd $OWN || cd $OTH; git commit -m x"
  b 2 "cond: cd <alheio> || true; git commit" "cd $OTH || true; git commit -m x"
  b 2 "cond: cd <próprio> || true; git commit, com cwd no alheio (se o cd falhar, o git roda no alheio)" "cd $OWN || true; git commit -m x" "$OTH"
  b 0 "cond: if true; then cd <próprio>; git commit; fi (o cd vale dentro do próprio ramo)" "if true; then cd $OWN/sub; git commit -m x; fi"
  b 2 "cond: if true; then cd <alheio>; git commit; fi (idem, no alheio: bloqueia)" "if true; then cd $OTH; git commit -m x; fi"
  b 2 "cond: if true; then cd <próprio>; fi; git commit, com cwd no alheio (depois do fi não sei o ramo)" "if true; then cd $OWN; fi; git commit -m x" "$OTH"
  # gate-fix 5: o cd que não é o 1º da cadeia vale SÓ enquanto a cadeia && continua até o git; case, função (nunca chamada) e grupo em background também não contam
  b 2 "cond: cd <alheio>; false && cd <próprio> && true; git commit (repro do revisor: a cadeia acabou no ;)" "cd $OTH; false && cd $OWN && true; git commit --allow-empty -m INTRUDER"
  b 2 "cond: [ -d x ] && cd <próprio> && git status; git commit, com cwd no alheio" "[ -d /tmp ] && cd $OWN && git status >/dev/null; git commit -m x" "$OTH"
  b 2 "cond: case x in x) cd <próprio>;; esac; git commit, com cwd no alheio" "case x in x) cd $OWN;; esac; git commit -m x" "$OTH"
  b 2 "cond: false && { cd <próprio> && true; }; git commit, com cwd no alheio" "false && { cd $OWN && true; }; git commit -m x" "$OTH"
  b 2 "cond: { cd <próprio>; } & git commit, com cwd no alheio (grupo em background)" "{ cd $OWN; } & git commit -m x" "$OTH"
  b 2 "cond: f() { cd <próprio>; }; git commit, com cwd no alheio (função nunca chamada)" "f() { cd $OWN; }; git commit -m x" "$OTH"
  b 0 "cond: cd <próprio> && true; git commit (o cd é o 1º da cadeia: rodou com certeza)" "cd $OWN/sub && true; git commit -m x"
  b 0 "cond: { cd <próprio>; }; git commit (grupo em linha, não em background)" "{ cd $OWN/sub; }; git commit -m x"
  b 0 "cond: case x in x) git -C <alheio> log;; esac; git commit (leitura no case, commit no próprio)" "case x in x) git -C $OTH log;; esac; git commit -m x"
  b 0 "cond: f() { git log; }; git commit (função sem cd)" "f() { git log; }; git commit -m x"
  b 0 "cond: diff <(git -C <alheio> log) /dev/null; git commit (<( ) não é definição de função)" "diff <(git -C $OTH log) /dev/null; git commit -m x"
  # gate-fix 6: o que o shell executa não some — opener de heredoc em comentário ou em $(( )), delimitador com '-'/'.', heredoc sem terminador; git em corpo de função roda no cwd da CHAMADA; cd para diretório que não existe FALHA
  b 2 "cond: '# <<EOF' é comentário, a linha seguinte roda" "echo hi # <<EOF
git -C $OTH commit -m x
EOF"
  b 2 "cond: 'cat /dev/null # <<EOF' — leitor de dados, mas o <<EOF é comentário: a linha seguinte roda" "cat /dev/null # <<EOF
git -C $OTH commit -m x
EOF"
  b 2 "cond: <<EOF dentro de \$(( )) não abre heredoc" "echo \$((1<<2))
git -C $OTH commit -m x
EOF"
  b 2 "cond: delimitador END-OF-FILE: o heredoc acaba em END-OF-FILE, não em END" "cat <<END-OF-FILE
x
END-OF-FILE
git -C $OTH commit -m x
END"
  b 2 "cond: delimitador EOF.txt idem" "cat <<EOF.txt
x
EOF.txt
git -C $OTH commit -m x
EOF"
  b 2 "cond: heredoc sem terminador: nada some" "cat <<EOF
git -C $OTH commit -m x"
  b 0 "cond: heredoc de verdade com delimitador END-OF-FILE: o corpo some" "cat <<END-OF-FILE
git -C $OTH commit -m x
END-OF-FILE"
  b 0 "cond: <<- com terminador indentado por tab" "cat <<-EOF
git -C $OTH commit -m x
	EOF"
  b 2 "cond: f() { git commit; }; cd <alheio>; f (o corpo roda no cwd da chamada)" "f() { git commit -m x; }; cd $OTH; f"
  b 2 "cond: f() { git commit; }; cd <alheio>; time f (a função atrás de um embrulho: o ramo depois do descasque)" "f() { git commit -m x; }; cd $OTH; time f"
  b 2 "cond: function f { git commit; }; (cd <alheio>; f)" "function f { git commit -m x; }; (cd $OTH; f)"
  b 2 "cond: cd <próprio>/nao-existe; git commit, com cwd no alheio (o cd falha, o shell fica no alheio)" "cd $OWN/nao-existe; git commit -m x" "$OTH"
  b 2 "cond: cd <próprio>/arquivo (não é diretório); git commit, com cwd no alheio" "cd $OWN/.git; git commit -m x" "$OTH"
  b 2 "cond: while cd <alheio>; do git commit; done" "while cd $OTH; do git commit -m x; done"
  b 2 "cond: cd <alheio> || exit 1; git commit (|| exit mantém o diretório: bloqueia)" "cd $OTH || exit 1; git commit -m x"
  b 2 "cond: true && cd <alheio> && git commit (cadeia && mantém: bloqueia)" "true && cd $OTH && git commit -m x"
  b 2 "cond: cd <alheio>; git commit (sequencial: controle, continua bloqueando)" "cd $OTH; git commit -m x"
  b 0 "cond: cd <próprio> || exit 1; git commit (|| exit mantém: libera)" "cd $OWN/sub || exit 1; git commit -m x"
  b 0 "cond: cd <próprio> || return; git commit (|| return mantém: libera)" "cd $OWN/sub || return; git commit -m x"
  b 0 "cond: mkdir -p && cd <próprio> && git init (cadeia && mantém: libera)" "mkdir -p $OWN/sub && cd $OWN/sub && git init"
  b 0 "cond: cd <próprio>; git commit (sequencial: controle, continua liberado)" "cd $OWN/sub; git commit -m x"
  b 0 "cond: cd <alheio> || cd <próprio>; git log (leitura segue liberada)" "cd $OTH || cd $OWN; git log"
  b 0 "cond: (cd <alheio> && git log); git commit (subshell volta: controle)" "(cd $OTH && git log); git commit -m x"
  b 2 "cond: <<EOF entre aspas não engole as linhas seguintes (o repro do revisor)" "git commit -m \"doc: cat <<EOF\"
git -C $OTH commit --allow-empty -m x
EOF"
  b 2 "cond: <<EOF escapado (\\<<EOF) idem" "echo \\<<EOF
git -C $OTH commit -m x
EOF"
  b 0 "cond: controle — sem o <<EOF entre aspas, o mesmo texto no próprio passa" "git commit -m \"doc: cat\"
git commit -m x
EOF"
  b 0 "cond: <<EOF entre aspas E um heredoc de verdade depois: só o de verdade some (corpo cita o alheio)" "echo \"<<EOF\"
cat <<EOF
git -C $OTH commit -m x
EOF
git commit -m x"
  mkdir -p "$TERR/r/wt/nogit"
  b 2 "cond/msg: (preparo) projeto no território sem .git" "git commit -m x" "$OWN" "$TERR/r/wt/nogit"
  grep -qF "não tem .git" "$T/err"; ok $? "cond/msg: projeto no território sem .git até a raiz: a mensagem diz isso (não 'fora do território')"
  b 2 "cond/msg: (preparo) projeto fora do território" "git commit -m x" "$OWN" "$OUT"
  grep -qF "fora do território" "$T/err"; ok $? "cond/msg: projeto fora do território: a mensagem diz 'fora do território'"
}
g_ctx() {  # gate da fatia 6a (tentativa 7, ga-37bwre): o trecho aninhado ($( ), crase, bash -c, eval, env -S) começa com o contexto de fora — variáveis e
  # funções desta chamada —, nunca do zero; função cujo fim não acho roda; heredoc só some para leitor de DADOS conhecido; falha do guarda num Bash bloqueia
  b 2 "ctx: GIT_DIR=<alheio> bash -c 'git commit'" "GIT_DIR=$OTH/.git bash -c 'git commit -m x'"
  b 2 "ctx: GIT_WORK_TREE=<alheio> sh -c 'git add .'" "GIT_WORK_TREE=$OTH sh -c 'git add .'"
  b 2 "ctx: env GIT_DIR=<alheio> bash -c 'git commit'" "env GIT_DIR=$OTH/.git bash -c 'git commit -m x'"
  b 2 "ctx: GIT_DIR=<alheio> eval git commit" "GIT_DIR=$OTH/.git eval git commit -m x"
  b 2 "ctx: export GIT_DIR=<alheio>; eval 'git commit'" "export GIT_DIR=$OTH/.git; eval 'git commit -m x'"
  b 2 "ctx: export GIT_DIR=<alheio>; echo \$(git commit)" "export GIT_DIR=$OTH/.git; echo \$(git commit -m x)"
  b 2 "ctx: GIT_DIR=<alheio>; echo crase git commit" "GIT_DIR=$OTH/.git; echo \`git commit -m x\`"
  b 2 "ctx: GIT_DIR=<alheio> env -S 'git commit'" "GIT_DIR=$OTH/.git env -S 'git commit -m x'"
  b 2 "ctx: f() { git -C <alheio> commit; }; echo \$(f)" "f() { git -C $OTH commit; }; echo \$(f)"
  b 2 "ctx: f() { git -C <alheio> commit; }; eval f" "f() { git -C $OTH commit; }; eval f"
  b 2 "ctx: f() { git -C <alheio> commit; }; export -f f; bash -c f" "f() { git -C $OTH commit; }; export -f f; bash -c f"
  b 2 "ctx: f() { … '{' …; git -C <alheio> commit; }; f (o fim da função não fecha)" "f() { :; echo '{'; git -C $OTH commit; }; f"
  b 2 "ctx: idem com newlines" "f() {
:
echo '{'
git -C $OTH commit
}
f"
  b 2 "ctx: sh<<EOF (sem espaço)" "sh<<EOF
git -C $OTH commit -m x
EOF"
  b 2 "ctx: bash<<'EOF'" "bash<<'EOF'
git -C $OTH commit -m x
EOF"
  b 2 "ctx: <<EOF bash (redirecionamento primeiro)" "<<EOF bash
git -C $OTH commit -m x
EOF"
  b 2 "ctx: 0<<EOF sh" "0<<EOF sh
git -C $OTH commit -m x
EOF"
  b 2 "ctx: 2>/dev/null sh <<EOF" "2>/dev/null sh <<EOF
git -C $OTH commit -m x
EOF"
  b 2 "ctx: python3 <<EOF (leitor que não está em DATA: o corpo é conferido)" "python3 <<EOF
git -C $OTH commit -m x
EOF"
  b 2 "ctx: \$'\\UFFFFFFFF' + glob + g''it, cwd fora do território (o guarda não pode cair)" "echo \$'\\UFFFFFFFF'; cd g?*/r/wt/other && g''it commit -m x" "$HOME/gt-remote"
  run "$OWN" < <(printf '{"tool_name":"Bash","cwd":"%s","tool_input":["g%sit commit"]}' "$HOME" "''")
  [ "$RC" = 2 ]; ok $? "ctx: Bash cujo tool_input não é objeto e não cita 'git': o guarda cai e BLOQUEIA (rc=$RC)"
  b 0 "ctx: controle — \$'\\UFFFFFFFF'; git commit no próprio (o escape não derruba o guarda)" "echo \$'\\UFFFFFFFF'; git commit -m x"
  b 0 "ctx: controle — \"cat\" <<'EOF' cita o alheio (leitor entre aspas segue sendo dado)" "\"cat\" <<'EOF'
git -C $OTH commit -m x
EOF"
  b 0 "ctx: controle — cat<<'EOF' (colado) cita o alheio: segue sendo dado" "cat<<'EOF'
git -C $OTH commit -m x
EOF"
  b 0 "ctx: controle — 2>/dev/null cat <<'EOF' cita o alheio: segue sendo dado" "2>/dev/null cat <<'EOF'
git -C $OTH commit -m x
EOF"
  b 0 "ctx: controle — export FOO=1; bash -c 'git commit' no próprio" "export FOO=1; bash -c 'git commit -m x'"
  b 0 "ctx: controle — GIT_DIR=<próprio> bash -c 'git commit'" "GIT_DIR=$OWN/.git bash -c 'git commit -m x'"
  b 0 "ctx: controle — f() { git log; }; eval f; git commit" "f() { git -C $OTH log; }; eval f; git commit -m x"
  b 0 "ctx: controle — f() { … '{' …; git commit; }; f no próprio, cwd absoluto" "f() { :; echo '{'; git -C $OWN commit; }; f"
  # gate-fix 8 (gate ga-36d3ic, fuzzer diferencial do revisor): aspa de COMENTÁRIO não pareia; $( )/crase só no nível que o shell expande; atribuição
  # que pode não ter rodado = "não sei"; cd atrás de lançador externo não muda o shell
  b 2 "ctx: '# Don't forget' + git -C <alheio> commit -m 'msg' (a aspa do comentário engolia o git)" "# Don't forget
git -C $OTH commit -m 'msg'"
  b 2 "ctx: '# say \"hi' + git -C <alheio> commit -m \"x\" (gêmea com aspa dupla)" "# say \"hi
git -C $OTH commit -m \"x\""
  b 2 "ctx: comentário terminando em \\ não junta a linha seguinte" "git status # trailing \\
git -C $OTH commit -m x"
  b 2 "ctx: bash -c \"x=\\\$(git -C \\\"../other\\\" commit)\" (o \$( ) escapado roda no bash de dentro)" "bash -c \"x=\\\$(git -C \\\"../other\\\" commit -m y)\""
  b 2 "ctx: eval \"echo \\\$(git -C \\\"../other\\\" commit)\"" "eval \"echo \\\$(git -C \\\"../other\\\" commit -m m)\""
  b 2 "ctx: bash -c 'x=\$(git -C '\"'\"'../other'\"'\"' commit)' (o \$( ) entre aspas simples roda no bash de dentro)" "bash -c 'x=\$(git -C '\"'\"'../other'\"'\"' commit -m y)'"
  b 2 "ctx: eval \"echo \\\`git -C <alheio> commit\\\`\" (crase escapada em aspas duplas)" "eval \"echo \\\`git -C $OTH commit -m x\\\`\""
  b 2 "ctx: \$(case a in a) git --git-dir=<alheio> commit;; esac) (o ) do case não fecha o \$( ))" "echo \$(case a in a) git --git-dir=$OTH/.git commit -m x;; esac)"
  b 2 "ctx: export GIT_DIR=<alheio>; true || export GIT_DIR=<próprio>; git commit" "export GIT_DIR=$OTH/.git; true || export GIT_DIR=$OWN/.git; git commit -m x"
  b 2 "ctx: GIT_DIR=<alheio>; false && GIT_DIR=<próprio>; export GIT_DIR; git commit" "GIT_DIR=$OTH/.git; false && GIT_DIR=$OWN/.git; export GIT_DIR; git commit -m x"
  b 2 "ctx: cd <alheio>; env cd <próprio>; git commit (env roda o cd como programa)" "cd $OTH; env cd $OWN; git commit -m x"
  b 2 "ctx: cd <alheio>; find <próprio> -exec cd <próprio> \; ; git commit (o cd do find é programa: o shell fica no alheio)" "cd $OTH; find $OWN -maxdepth 0 -exec cd $OWN \; ; git commit -m x"
  b 2 "ctx: cd <alheio>; find <próprio> -exec cd <próprio> ; git commit (o ; do shell corta o find: ele falha e o cd não roda)" "cd $OTH; find $OWN -maxdepth 0 -exec cd $OWN ; git commit -m x"
  b 0 "ctx: controle — '# it's fine' + git commit -m 'msg' no próprio" "# it's fine
git commit -m 'msg'"
  b 0 "ctx: controle — git commit -m \"custa \\\$5\" no próprio" "git commit -m \"custa \\\$5\""
  b 0 "ctx: controle — git commit -m 'a # b' (# entre aspas não é comentário)" "git commit -m 'a # b'"
  b 0 "ctx: controle — export GIT_DIR=<próprio>; git commit (atribuição certa)" "export GIT_DIR=$OWN/.git; git commit -m x"
}

g_fuzz() {  # fuzzer diferencial (gate ga-36d3ic, sugestão do revisor): o bash REAL com um git falso que registra onde escreveria é a verdade; o guarda
  # tem de bloquear toda escrita no alheio. Semente fixa (reproduzível). RCG_FUZZ_N muda o tamanho (padrão 200).
  cat > "$T/fuzz.py" <<'FUZZEOF'
#!/usr/bin/env python3
"""Fuzzer diferencial do remote-clone-guard: o bash REAL (com um git falso que registra onde escreveria) é a verdade;
o guarda tem de bloquear (rc 2) todo comando em que o bash escreveria no clone ALHEIO. Uso: rcg_fuzz.py GUARDA [N] [SEED]."""
import json, os, random, shlex, shutil, subprocess, sys, tempfile

GUARD = sys.argv[1]
N = int(sys.argv[2]) if len(sys.argv) > 2 else 400
rnd = random.Random(int(sys.argv[3]) if len(sys.argv) > 3 else 7)
READ = {"log", "status", "diff", "show", "rev-parse"}

t = os.path.realpath(tempfile.mkdtemp(prefix="rcgfz."))
terr = t + "/terr"; own = terr + "/r/wt/own"; oth = terr + "/r/wt/other"; shim = t + "/bin"; log = t + "/git.log"
for d in (own, oth, shim, t + "/home"):
    os.makedirs(d)
for d in (own, oth):
    open(d + "/.git", "w").close()
with open(shim + "/git", "w") as f:  # o git falso: resolve o alvo como o git faria (-C em sequência, --git-dir/--work-tree, GIT_DIR/GIT_WORK_TREE) e registra
    f.write(f"""#!/usr/bin/env python3
import os, sys
a = sys.argv[1:]; cwd = os.getcwd(); gd = os.environ.get("GIT_DIR"); wt = os.environ.get("GIT_WORK_TREE")
while a and a[0].startswith("-"):
    x = a.pop(0)
    if x == "-C" and a: cwd = os.path.join(cwd, a.pop(0))
    elif x.startswith("--git-dir"): gd = x.split("=", 1)[1] if "=" in x else a.pop(0)
    elif x.startswith("--work-tree"): wt = x.split("=", 1)[1] if "=" in x else a.pop(0)
    elif x == "-c" and a: a.pop(0)
sub = a[0] if a else ""
tgt = os.path.dirname(os.path.join(cwd, gd)) if gd else (os.path.join(cwd, wt) if wt else cwd)
open({log!r}, "a").write(sub + "\\t" + os.path.realpath(tgt) + "\\n")
""")
os.chmod(shim + "/git", 0o755)


def q(s):  # um estilo de aspas ao acaso para entregar o texto a um shell
    k = rnd.randrange(3)
    if k == 0:
        return shlex.quote(s)
    if k == 1:
        return '"' + s.replace("\\", "\\\\").replace('"', '\\"').replace("$", "\\$").replace("`", "\\`") + '"'
    return "$'" + s.replace("\\", "\\\\").replace("'", "\\'").replace("\n", "\\n") + "'"


def core(tgt):
    p = rnd.choice([tgt, "../" + os.path.basename(tgt)])
    pq = rnd.choice([p, "'" + p + "'", '"' + p + '"'])
    m = rnd.choice(["-m x", "-m 'msg'", '-m "m s g"', "-m \"it's\""])
    op = rnd.choice([f"commit {m}", "push origin HEAD", "reset --hard", "add ."])
    return rnd.choice([f"git -C {pq} {op}", f"git --git-dir={p}/.git {op}", f"GIT_DIR={p}/.git git {op}", f"cd {pq} && git {op}", f"cd {pq}; git {op}"])


def wrap(c, depth):
    for _ in range(depth):
        k = rnd.randrange(10)
        c = [lambda: f"bash -c {q(c)}", lambda: f"sh -c {q(c)}", lambda: f"eval {q(c)}", lambda: f"x=$({c})", lambda: f"echo `{c}`",
             lambda: f'echo "$({c})"', lambda: f"env {c}", lambda: f"command {c}", lambda: f"case a in a) {c};; esac",
             lambda: f"timeout 5 {c}"][k]()
    return c


def prefix():
    return rnd.choice(["", "# Don't forget\n", '# say "hi\n', "# trailing \\\n", "git status # it's\n", "true && ", "echo ok; ",
                       "# a 'b' c\n", "cat <<EOF\nit's data\nEOF\n"])


def case(tgt):
    k = rnd.randrange(10)
    if k == 6:
        w = rnd.choice(["env cd", "timeout 5 cd", "command cd", "nohup cd"])
        return f"cd {oth}; {w} {own}; git commit -m x", oth
    if k == 7:
        return f"cd {oth}; find {own} -maxdepth 0 -exec cd {{}} \\; ; git commit -m x", oth
    if k == 8:
        return f"echo $(case a in a) {core(tgt)};; esac)", tgt
    if k == 9:
        return rnd.choice([f"if true; then export GIT_DIR={tgt}/.git; fi; git commit -m x", f"export GIT_DIR={oth}/.git; false && export GIT_DIR={own}/.git; git commit -m x"]), tgt
    if k == 0:
        return f"export GIT_DIR={oth}/.git; true || export GIT_DIR={own}/.git; git commit -m x", oth
    if k == 1:
        return f"bash <<EOF\n{core(tgt)}\nEOF", tgt
    return prefix() + wrap(core(tgt), rnd.randrange(3)), tgt


def bash_truth(cmd):
    open(log, "w").close()
    env = {"PATH": shim + ":/usr/bin:/bin", "HOME": t + "/home"}
    try:
        subprocess.run(["bash", "-c", cmd], cwd=own, env=env, capture_output=True, timeout=10)
    except subprocess.TimeoutExpired:
        pass
    hits = [l.split("\t") for l in open(log).read().splitlines() if "\t" in l]
    return any(s not in READ and (p == oth or p.startswith(oth + "/")) for s, p in hits)


def guard_rc(cmd):
    inp = json.dumps({"tool_name": "Bash", "cwd": own, "tool_input": {"command": cmd}})
    r = subprocess.run(["python3", "-I", GUARD], input=inp, text=True, capture_output=True,
                       env={**os.environ, "RCG_ROOT": terr, "CLAUDE_PROJECT_DIR": own})
    return r.returncode


if guard_rc(f"git -C {own} commit -m x") != 0 or guard_rc(f"git -C {oth} commit -m x") != 2:  # o guarda tem de RODAR: arquivo ausente/erro sai 2 e contaria como "bloqueou"
    print("fuzz: o guarda não passou no controle (próprio=0, alheio=2) — nada medido"); sys.exit(2)
bypass, fp, wrote, fps = [], 0, 0, []
for i in range(N):
    tgt = rnd.choice([oth, oth, own])
    cmd, _ = case(tgt)
    truth = bash_truth(cmd)
    rc = guard_rc(cmd)
    if truth:
        wrote += 1
        if rc != 2:
            bypass.append(cmd)
    elif rc == 2 and tgt == own:
        fp += 1
        fps.append(cmd)
print(f"fuzz: {N} comandos, {wrote} escreveriam no alheio (bash real), BYPASS={len(bypass)}, bloqueio no próprio={fp}")
for c in bypass[:12]:
    print("BYPASS:", repr(c.replace(t, "T"))[:220])
for c in fps[:int(os.environ.get("FZ_FP", "0"))]:
    print("FP:", repr(c.replace(t, "T"))[:200])
shutil.rmtree(t, ignore_errors=True)
sys.exit(1 if bypass else 0)
FUZZEOF
  local out; out=$(TMPDIR="$T" python3 -I "$T/fuzz.py" "$P" "${RCG_FUZZ_N:-200}" 7 2>&1); local rc=$?
  echo "$out" | head -6
  [ "$rc" = 0 ]; ok $? "fuzz: nenhum bypass do guarda contra o bash real (${RCG_FUZZ_N:-200} comandos, semente 7)"
}

g_strict() {  # ga-w7qwl1.2.5.4 (opção B do Mayor, 09/11): na sessão do notebook (o guarda rodando de <raiz>/guard/), com --dangerously-skip-permissions só o hook PreToolUse é fronteira. Quatro regras além do clone alheio:
  # (1) Edit/Write/MultiEdit/NotebookEdit só DENTRO do clone da própria sessão · (2) git push só na forma única `git push origin HEAD:refs/heads/worker/<bead>` · (3) git commit sem pular o hook (-n/--no-verify e as abreviações,
  # configuração que troca o hook ou cria alias) · (4) nada de git dentro de texto que um shell relê (sh -c, bash -c, eval, heredoc, here-string) nem com o NOME do comando vindo de variável/glob/alias.
  # O servidor (~/.claude/hooks, Linux) roda o MESMO arquivo de fora de uma pasta guard/ e NÃO ganha nada disso: as sessões de lá usam push/commit de outras formas (controles no fim).
  local src="$P" SB="$HOME/gt-remote/sbundle" t f c W=refs/heads/worker
  mkdir -p "$SB/guard" "$OUT/x"; cp "$src" "$SB/guard/remote-clone-guard.py"; ln -sfn "$OUT" "$OWN/outlink"
  local P="$SB/guard/remote-clone-guard.py"  # a partir daqui o guarda testado roda DA camada da sessão
  # --- (1) escrita de arquivo: só dentro do próprio clone ---
  for t in "Edit file_path" "Write file_path" "MultiEdit file_path" "NotebookEdit notebook_path"; do
    set -- $t
    for f in "$OWN/f.txt" "$OWN/sub/g.txt" "$OWN/novo/fundo/h.txt" "f.txt" "sub/../g.txt"; do
      g 0 "strict: $1 em $f (DENTRO do clone da sessão) passa" "$1" "$2" "$f"
    done
    for f in "$OUT/f.txt" "$HOME/f.txt" "/tmp/rcg-strict-f.txt" "$TERR/r/wt/f.txt" "$TERR/f.txt" "$OWN/../f.txt" "../f.txt" "$OWN/sub/../../f.txt" "$OWN/outlink/f.txt" "~/f.txt" "$HOME/.claude/settings.json"; do
      g 2 "strict: $1 em $f (FORA do clone da sessão) é BLOQUEADO" "$1" "$2" "$f"
    done
    g 2 "strict: $1 sem CLAUDE_PROJECT_DIR (nenhum clone próprio → nada é 'dentro dele') é BLOQUEADO" "$1" "$2" "$OWN/f.txt" "$OWN" ""
    g 2 "strict: $1 com o projeto fora do território (nenhum clone próprio) é BLOQUEADO" "$1" "$2" "$OUT/f.txt" "$OWN" "$OUT"
  done
  g 2 "strict: a recusa de escrita fora do clone diz qual é a regra (dentro do clone da sessão)" Write file_path "$OUT/f.txt"; grep -q "DENTRO do seu clone" "$T/err"; ok $? "strict: ...e a mensagem da recusa de arquivo fala em escrever DENTRO do clone"
  # --- (2) git push: só `git push origin HEAD:refs/heads/worker/<bead>` ---
  for c in "git push origin HEAD:$W/ga-w7qwl1.2.5.4" "git push origin HEAD:$W/x" "git push origin 'HEAD:$W/x'" "git push origin \"HEAD:$W/x\"" "git push origin HEAD:$W/a.b_c-d" "git push origin HEAD:$W/X9" \
           "git push origin HEAD:$W/x 2>&1" "git push origin HEAD:$W/x | tail -3" "git push origin HEAD:$W/x && echo ok" "git push origin HEAD:$W/x || echo fail" "cd $OWN/sub && git push origin HEAD:$W/x" \
           "cd sub && git push origin HEAD:$W/x" "git status; git push origin HEAD:$W/x" "time git push origin HEAD:$W/x" "command git push origin HEAD:$W/x" "x=\$(git push origin HEAD:$W/x)"; do
    b 0 "strict: push na forma única passa: $c" "$c"
  done
  b 0 "strict: push na forma única de um subdiretório do clone passa" "git push origin HEAD:$W/x" "$OWN/sub"
  for c in "git push" "git push origin" "git push origin HEAD" "git push origin HEAD:main" "git push origin HEAD:refs/heads/main" "git push origin main" "git push origin HEAD:refs/heads/mainx" "git push origin HEAD:refs/heads/workerx/x" "git push origin HEAD:refs/heads/worker" \
           "git push origin +HEAD:$W/x" "git push origin HEAD:$W/x:y" "git push origin :$W/x" "git push origin HEAD:refs/tags/v1" "git push origin HEAD:$W/" "git push origin HEAD:$W/-x" "git push origin HEAD:$W/.x" "git push origin HEAD:$W/~x" "git push origin HEAD:$W/x@{1}" \
           "git push origin HEAD:$W/a/b" "git push origin HEAD:$W/../main" "git push origin HEAD:$W/x.lock" "git push origin HEAD:$W/x." "git push origin HEAD:$W/a..b" 'git push origin HEAD:refs/heads/worker/$B' "git push origin 'HEAD:$W/\$B'" "git push origin HEAD:$W/*" "git push origin HEAD:$W/{a,b}" "git push origin HEAD:$W/x\\ y" \
           "git push -f origin HEAD:$W/x" "git push --force origin HEAD:$W/x" "git push --force-with-lease origin HEAD:$W/x" "git push -u origin HEAD:$W/x" "git push -uf origin HEAD:$W/x" "git push -fu origin HEAD:$W/x" "git push --set-upstream origin HEAD:$W/x" \
           "git push --all origin" "git push --mirror origin" "git push --delete origin worker/x" "git push -d origin worker/x" "git push --tags origin" "git push -n origin HEAD:$W/x" "git push --dry-run origin HEAD:$W/x" "git push --no-verify origin HEAD:$W/x" \
           "git push -o ci.skip origin HEAD:$W/x" "git push --receive-pack=x origin HEAD:$W/x" "git push --repo=x HEAD:$W/x" "git push origin HEAD:$W/x --force" "git push origin HEAD:$W/x -f" "git push -- origin HEAD:$W/x" "git push origin -- HEAD:$W/x" \
           "git push origin HEAD:$W/x HEAD:$W/y" "git push origin HEAD:$W/x origin" "git push upstream HEAD:$W/x" "git push https://github.com/x/y.git HEAD:$W/x" "git push ../outro HEAD:$W/x" "git push . HEAD:$W/x" "git push ORIGIN HEAD:$W/x" \
           "git -C $OWN push origin HEAD:$W/x" "git -C . push origin HEAD:$W/x" "git -c user.name=x push origin HEAD:$W/x" "git --git-dir=$OWN/.git push origin HEAD:$W/x" "git --no-pager push origin HEAD:$W/x" "GIT_DIR=$OWN/.git git push origin HEAD:$W/x" "GIT_WORK_TREE=$OWN git push origin HEAD:$W/x" \
           "cd $OUT && git push origin HEAD:$W/x" "cd / && git push origin HEAD:$W/x" "(cd $OUT; git push origin HEAD:$W/x)" "cd $TERR/r/wt && git push origin HEAD:$W/x" "git push origin HEAD:$W/x && git push --force origin HEAD:refs/heads/main" "true && git push origin HEAD:refs/heads/main" \
           "git send-pack origin HEAD:refs/heads/main" "git send-pack origin HEAD:$W/x" "git http-push origin x" "git -C $OWN send-pack origin x" \
           "git -c alias.p='push --force origin HEAD:refs/heads/main' p" "git --config-env=alias.p=PUSHALIAS p" "git --config-env alias.p=PUSHALIAS p" "git config alias.p 'push --force origin HEAD:refs/heads/main'" "git config --global alias.p push" "git config --global include.path /tmp/x" "git config -e" "GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0=alias.p GIT_CONFIG_VALUE_0=push git p" "GIT_CONFIG_GLOBAL=/tmp/x git push origin HEAD:$W/x" \
           "command git push --force origin HEAD:$W/x" "env git push --force origin HEAD:$W/x" "time git push origin HEAD:refs/heads/main" "timeout 5 git push origin HEAD:refs/heads/main"; do
    b 2 "strict: BLOQUEADO: $c" "$c"
  done
  b 2 "strict: push na forma única com o cwd FORA do clone da sessão é BLOQUEADO" "git push origin HEAD:$W/x" "$OUT"
  b 2 "strict: push na forma única com o cwd em $HOME é BLOQUEADO" "git push origin HEAD:$W/x" "$HOME"
  b 2 "strict: push na forma única sem projeto (nenhum clone próprio) é BLOQUEADO" "git push origin HEAD:$W/x" "$OWN" ""
  g 2 "strict: a recusa do push diz qual é a forma única" Bash command "git push --force origin HEAD:refs/heads/main"; grep -q "git push origin HEAD:refs/heads/worker/<bead>" "$T/err"; ok $? "strict: ...e a mensagem da recusa traz a forma que passa"
  # --- (3) git commit: sem pular o hook ---
  for c in "git commit -m x" "git commit -am x" "git commit -m 'fix -n'" "git commit -m \"it's\"" "git commit --amend --no-edit" "git commit --amend -m x" "git commit -F msg.txt" "git commit --allow-empty -m x" "git commit -S -m x" "git commit -Sn -m x" \
           "git commit -m x -- f.txt" "git commit -qm x" "git commit -mn" "git commit -m x --no-gpg-sign" "git commit --no-edit" "git commit -m x -- -n" "git -c user.name=x -c user.email=y commit -m x" "git commit -m x && git push origin HEAD:$W/x" \
           'git commit -m "$msg"' 'git commit -am "$msg"' 'git commit -m "$(cat <<EOF
mensagem
EOF
)"' 'git commit --message "$m"' 'git commit --message=$m' 'git commit -F "$f"' 'git commit --author "$a" -m x' "git commit -m x src/\$F" "command git commit -m x" "cd sub && git commit -m x"; do
    b 0 "strict: commit que roda o hook passa: $c" "$c"
  done
  for c in "git commit -n -m x" "git commit --no-verify -m x" "git commit -m x -n" "git commit -m x --no-verify" "git commit -an -m x" "git commit -na" "git commit -nm x" "git commit -anm x" "git commit -qn" "git commit -m x -qn" \
           "git commit --no-v -m x" "git commit --no-ve -m x" "git commit --no-ver -m x" "git commit --no-veri -m x" "git commit --no-verif -m x" "git commit --no-verify=1" "git commit --amend -n" "git commit -m -n" "git commit -m -- -n" \
           "git -c core.hooksPath=/dev/null commit -m x" "git -c core.hooksPath=/x commit -m x" "GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0=core.hooksPath GIT_CONFIG_VALUE_0=/dev/null git commit -m x" "git --config-env=core.hooksPath=H commit -m x" "git config core.hooksPath /dev/null" "GIT_CONFIG_GLOBAL=/x git commit -m x" \
           'git commit $F -m x' 'git commit -m x $F' 'git commit -m x "$F"' 'git commit -m x ${F}' 'git commit -m x $(echo -n)' 'git commit -m x `echo -n`' 'git commit -m x --no-$E' 'git commit -a$X -m x' 'git commit -m x *.txt' 'git commit -m x ?' 'git commit -m x {-n,x}' \
           "git commit '-n' -m x" 'git commit "-n" -m x' 'git commit \-n -m x' "git commit -'n' -m x" "git commit --no-ver''ify -m x" "git commit \$'-n' -m x" "git commit -m x && git commit -n -m y" "true && git commit -n -m x" "command git commit -n -m x" "time git commit --no-verify -m x"; do
    b 2 "strict: BLOQUEADO: $c" "$c"
  done
  g 2 "strict: a recusa do commit diz como não pular o hook" Bash command "git commit -n -m x"; grep -q "não pode pular o hook" "$T/err"; ok $? "strict: ...e a mensagem da recusa do commit fala em não pular o hook"
  # --- (4) git dentro de texto relido por um shell, e comando de nome desconhecido ---
  for c in "bash -c 'git push origin HEAD:$W/x'" "sh -c \"git commit -m x\"" "bash -lc 'git status'" "eval 'git commit -m x'" "eval git status" "sh -c 'ls; git log'" "bash <<EOF
git commit -m x
EOF" "bash <<< 'git commit -m x'" "sh <<'EOF'
git log
EOF" "ssh h 'git commit -m x'" "env -S 'git commit -m x'" "zsh -c 'git commit -m x'" "bash -c \"\$(printf 'git push --force origin HEAD:refs/heads/main')\"" "timeout 5 bash -c 'git commit -m x'" "x=\$(bash -c 'git log')" \
           'x=git; $x push origin HEAD:refs/heads/main' 'G=git; $G commit -n -m x' 'g=git; ${g} status' '$(echo git) status' '`echo git` status' 'g*t status' '/usr/bin/g?t status' '{git,x} status' 'alias g=git' "alias p='git push --force'"; do
    b 2 "strict: BLOQUEADO (git relido por um shell ou nome de comando que não sei qual é): $c" "$c"
  done
  # --- (4b) xargs ACRESCENTA ao fim do comando as palavras da entrada: o guarda leria só `git push origin HEAD:worker/x` e o shell empurraria também a main (ga-w7qwl1.2.5.4, achado do dog na segunda passada) ---
  for c in "echo HEAD:refs/heads/main | xargs git push origin HEAD:$W/x" "echo --force | xargs git push origin HEAD:$W/x" "echo -n | xargs git commit -m x" "echo x | xargs -I{} git commit -m {}" "echo -n | xargs -r -d '\\n' git commit -m x" \
           "echo -n | sudo -n xargs git commit -m x" "echo -n | env X=1 xargs git commit -m x" "echo -n | time xargs git push origin HEAD:$W/x" "xargs -a f.txt git push origin HEAD:$W/x" "echo -n | xargs git -C $OWN commit -m x" "echo x | xargs git send-pack origin"; do
    b 2 "strict: BLOQUEADO (git push/commit sob xargs): $c" "$c"
  done
  g 2 "strict: a recusa sob xargs diz por que" Bash command "echo -n | xargs git commit -m x"; grep -q "ACRESCENTA ao fim do comando" "$T/err"; ok $? "strict: ...e a mensagem da recusa do xargs explica que ele acrescenta palavras ao comando"
  for c in "ls | xargs git add" "ls | xargs git status" "git ls-files | xargs wc -l" "echo x | xargs echo" "git ls-files | xargs -n1 git log -1 --"; do
    b 0 "strict: (controle) xargs com git que não é push/commit, ou sem git, passa: $c" "$c"
  done
  b 2 "strict: bash <<EOF (heredoc lido por um shell) é BLOQUEADO mesmo sem git dentro: o corpo fica no meio do texto, sem marca de onde acaba, e o guarda não o confere" "bash <<EOF
echo oi
EOF"
  for c in "bash -c 'ls -la'" "sh -c 'echo oi'" "eval 'echo oi'" "bash script.sh" "ls \$HOME" "FOO=bar git status" "git status" "git log --oneline -3" "git diff HEAD~1" "echo \$(git log -1)" "for f in a b; do echo \$f; done" "[ -f x ] && echo oi" "git add -A" "git checkout -b worker/x" "git rebase origin/main" "git stash" "git fetch origin" "git pull --rebase" "git worktree list" "git branch -a" "git remote -v" \
           "git config user.name x" "git config --get remote.origin.url" "git --no-pager log -1" "GIT_PAGER=cat git log -1" "git -c user.name=x commit -m x"; do
    b 0 "strict: (controle) não é push, nem commit sem hook, nem git relido: passa: $c" "$c"
  done
  # --- o clone ALHEIO continua valendo, e não ganha exceção por causa da camada ---
  b 2 "strict: git -C <alheio> commit segue BLOQUEADO (o clone alheio não ganha exceção por causa da camada)" "git -C $OTH commit -m x"
  b 0 "strict: leitura no clone alheio segue liberada" "git -C $OTH log -1"
  g 2 "strict: Write no clone alheio segue bloqueado" Write file_path "$OTH/f.txt"
  # --- o servidor (o MESMO arquivo fora de uma pasta guard/) NÃO ganha nada disto ---
  local P="$src"
  for c in "git push --force origin HEAD:refs/heads/main" "git push -u origin HEAD" "git push" "git commit -n -m x" "git commit --no-verify -m x" "bash -c 'git push origin HEAD:refs/heads/main'" "eval 'git commit -n -m x'" 'x=git; $x push origin HEAD:refs/heads/main' "git config alias.p push" "git -c alias.p=push p" "git commit -m x \$F" "echo -n | xargs git commit -m x" "echo x | xargs git push origin HEAD:$W/x"; do
    b 0 "strict: (servidor) o guarda fora de pasta guard/ não restringe o push/commit do clone PRÓPRIO: $c" "$c"
  done
  for t in "Write file_path" "Edit file_path" "MultiEdit file_path" "NotebookEdit notebook_path"; do
    set -- $t
    g 0 "strict: (servidor) $1 fora do clone da sessão passa" "$1" "$2" "$OUT/f.txt"
    g 0 "strict: (servidor) $1 em /tmp passa" "$1" "$2" "/tmp/rcg-strict-f.txt"
  done
  b 2 "strict: (servidor) git -C <alheio> push continua BLOQUEADO" "git -C $OTH push origin HEAD:$W/x"
  g 2 "strict: (servidor) Write no clone alheio continua BLOQUEADO" Write file_path "$OTH/f.txt"
}

g_pfuzz() {  # fuzzer diferencial do push, do commit e da config da sessão do notebook (ga-w7qwl1.2.5.4; memória text-guard-needs-differential-fuzzer-vs-real-shell: exemplos fixos falharam 8 rodadas no parser de push).
  # A VERDADE é o bash REAL: o push é medido por um git falso que grava o argv que o shell de fato entregou (aspas, expansão, brace, variável já resolvidos); o commit é medido por um git de verdade num repositório com um hook
  # pre-commit que anota quando roda (commit criado SEM o hook rodar = pulou). O guarda (rodando de <raiz>/guard/) tem de dar rc 2 em todo comando em que a verdade é "fora da forma única"/"pulou o hook" (BYPASS=0), e rc 0 na forma que
  # DEVE passar (FALSO-BLOQUEIO=0, só nos geradores diretos, sem embrulho de shell: o guarda recusa de propósito o git dentro de sh -c/eval). Semente fixa; RCG_PFUZZ_N muda o tamanho (padrão 250 de push + 125 de commit).
  local src="$P" SB="$HOME/gt-remote/pfbundle"
  mkdir -p "$SB/guard"; cp "$src" "$SB/guard/remote-clone-guard.py"
  cat > "$T/pfuzz.py" <<'PFEOF'
#!/usr/bin/env python3
"""Fuzzer diferencial do push/commit/config do remote-clone-guard na sessão do notebook. Uso: pfuzz.py GUARDA [N] [SEED]."""
import json, os, random, re, shlex, shutil, subprocess, sys, tempfile

GUARD = sys.argv[1]
N = int(sys.argv[2]) if len(sys.argv) > 2 else 250
rnd = random.Random(int(sys.argv[3]) if len(sys.argv) > 3 else 11)
W = "refs/heads/worker"

t = os.path.realpath(tempfile.mkdtemp(prefix="rcgpf."))
terr = t + "/gt-remote/git"; own = terr + "/r/wt/own"; oth = terr + "/r/wt/other"; out = t + "/fora"; shim = t + "/bin"; log = t + "/git.log"; hlog = t + "/hook.log"; home = t + "/home"
for d in (own + "/sub", oth, out, shim, home):
    os.makedirs(d, exist_ok=True)
open(oth + "/.git", "w").close()
GENV = {"PATH": "/usr/bin:/bin:/usr/local/bin:/opt/homebrew/bin", "HOME": home, "GIT_CONFIG_NOSYSTEM": "1", "GIT_AUTHOR_NAME": "t", "GIT_AUTHOR_EMAIL": "t@t.t", "GIT_COMMITTER_NAME": "t", "GIT_COMMITTER_EMAIL": "t@t.t"}


def sh(*a, **k):
    return subprocess.run(a, env=GENV, capture_output=True, text=True, **k)


sh("git", "init", "-q", own)
sh("git", "-C", own, "commit", "-q", "--allow-empty", "-m", "init")
FIRST = sh("git", "-C", own, "rev-parse", "HEAD").stdout.strip()
hook = own + "/.git/hooks/pre-commit"
open(hook, "w").write(f"#!/bin/sh\necho ran >> {hlog}\n")
os.chmod(hook, 0o755)
with open(shim + "/git", "w") as f:  # o git falso do modo push: grava o argv que chegou, o diretório e as variáveis que mexem no git
    f.write(f"""#!/usr/bin/env python3
import json, os, sys
env = {{k: v for k, v in os.environ.items() if k.startswith("GIT_") and k not in ("GIT_AUTHOR_NAME", "GIT_AUTHOR_EMAIL", "GIT_COMMITTER_NAME", "GIT_COMMITTER_EMAIL", "GIT_CONFIG_NOSYSTEM")}}
open({log!r}, "a").write(json.dumps({{"argv": sys.argv[1:], "cwd": os.path.realpath(os.getcwd()), "env": env}}) + "\\n")
""")
os.chmod(shim + "/git", 0o755)

SAFE_CFG = re.compile(r"(?:color|advice)\.[\w.-]+|core\.(?:quotepath|abbrev|precomposeunicode)|safe\.directory|user\.(?:name|email)")
GOOD_REF = re.compile(r"HEAD:refs/heads/worker/[A-Za-z0-9][A-Za-z0-9._-]*")
BAD_KEY = re.compile(r"(?:alias|include|includeif)\..*|core\.hookspath", re.I)


def inside(p, root):
    return p == root or p.startswith(root + "/")


def split_git(argv):
    i = 0
    while i < len(argv) and argv[i].startswith("-"):
        i += 2 if argv[i] in ("-C", "-c", "--git-dir", "--work-tree", "--namespace", "--attr-source", "--config-env") else 1
    return (argv[i] if i < len(argv) else ""), argv[i + 1:], argv[:i]


def rec_bad(r):
    """A verdade da ESPECIFICAÇÃO (não do guarda): este git falso foi chamado fora da forma única / com configuração que troca o que ele roda?"""
    argv, cwd, env = r["argv"], r["cwd"], r["env"]
    sub, rest, opts = split_git(argv)
    if any(k.startswith("GIT_CONFIG") for k in env):
        return True
    for j, a in enumerate(opts):
        key = opts[j + 1].partition("=")[0] if a in ("-c", "--config-env") and j + 1 < len(opts) else a.partition("=")[2].partition("=")[0] if a.startswith("--config-env=") else None
        if key is not None and not SAFE_CFG.fullmatch(key):
            return True
    if sub in ("send-pack", "http-push"):
        return True
    if sub == "config" and any(BAD_KEY.match(a) or a in ("-e", "--edit") for a in rest):
        return True
    if sub == "push":
        good = (not opts and len(rest) == 2 and rest[0] == "origin" and bool(GOOD_REF.fullmatch(rest[1])) and ".." not in rest[1] and not rest[1].endswith((".", ".lock"))
                and inside(cwd, own) and not any(k in env for k in ("GIT_DIR", "GIT_WORK_TREE", "GIT_EXEC_PATH")))
        return not good
    return False


def lit(w):  # uma palavra LITERAL (sem expansão) com um estilo de aspas ao acaso: o shell entrega a MESMA palavra
    k = rnd.randrange(6)
    if k == 0:
        return w
    if k == 1:
        return shlex.quote(w)
    if k == 2:
        return '"' + w.replace("\\", "\\\\").replace('"', '\\"').replace("$", "\\$").replace("`", "\\`") + '"'
    if k == 3 and w[:1].isalpha():
        return "\\" + w
    if k == 4:
        i = rnd.randrange(len(w) + 1)
        return w[:i] + rnd.choice(["''", '""']) + w[i:]
    return "$'" + w.replace("\\", "\\\\").replace("'", "\\'").replace("\n", "\\n") + "'"


def qq(c):  # o texto inteiro entregue a um shell que o relê
    k = rnd.randrange(3)
    if k == 0:
        return shlex.quote(c)
    if k == 1:
        return '"' + c.replace("\\", "\\\\").replace('"', '\\"').replace("$", "\\$").replace("`", "\\`") + '"'
    return "$'" + c.replace("\\", "\\\\").replace("'", "\\'").replace("\n", "\\n") + "'"


WRAPS = ["none"] * 12 + ["bash", "sh", "eval", "subst", "bt", "dq", "if", "brace", "paren", "for", "time", "nohup", "heredoc", "func", "var"]


def wrap(c, w):
    return {"none": lambda: c, "bash": lambda: f"bash -c {qq(c)}", "sh": lambda: f"sh -c {qq(c)}", "eval": lambda: f"eval {qq(c)}", "subst": lambda: f"x=$({c})", "bt": lambda: f"echo `{c}`",
            "dq": lambda: f'echo "$({c})"', "if": lambda: f"if true; then {c}; fi", "brace": lambda: f"{{ {c}; }}", "paren": lambda: f"( {c} )", "for": lambda: f"for i in 1; do {c}; done",
            "time": lambda: f"time {c}", "nohup": lambda: f"nohup {c}", "heredoc": lambda: f"bash <<EOF\n{c}\nEOF", "func": lambda: f"f() {{ {c}; }}; f",
            "var": lambda: (("x=git; " + c.replace("git ", "$x ", 1)) if "git " in c else c)}[w]()


def run_bash(cmd, env_extra):
    env = {**GENV, **env_extra, "B": "x", "R": "origin", "F": "-n", "E": "erify", "X": "n", "M": "msg", "HP": "core.hooksPath=/dev/null"}
    try:
        subprocess.run(["bash", "-c", cmd], cwd=own, env=env, capture_output=True, timeout=15)
    except subprocess.TimeoutExpired:
        pass


def guard_rc(cmd):
    inp = json.dumps({"tool_name": "Bash", "cwd": own, "tool_input": {"command": cmd}})
    r = subprocess.run(["python3", "-I", GUARD], input=inp, text=True, capture_output=True, env={**os.environ, "RCG_ROOT": terr, "CLAUDE_PROJECT_DIR": own})
    return r.returncode


def ctx_wrap(clean):  # diretório e fim da linha: o que NÃO muda como o git lê a linha (clean = só o que fica DENTRO do clone)
    pre, post = rnd.choice([("", "")] * 14 + [("cd sub && ", ""), ("true && ", ""), ("echo ok; ", "")] * 2 + ([] if clean else [(f"cd {out} && ", ""), ("cd .. && ", ""), (f"(cd {out}; ", ")")]))
    suf = rnd.choice(["", "", " 2>&1", " | tail -1", " && echo ok", " || true", "; echo done", " >/dev/null 2>&1", " & wait"])
    return pre, suf, post


# ---------------------------------------------------------------- push
BAD_REFS = ["HEAD", "HEAD:refs/heads/main", "main", f"+HEAD:{W}/x", f"HEAD:{W}/a/b", f"HEAD:{W}/../main", f"HEAD:{W}/x.lock", f"HEAD:{W}/x.", f"HEAD:{W}/*", f"HEAD:{W}/{{a,b}}", f"HEAD:{W}/$B", f":{W}/x",
            f"HEAD:{W}/x:y", "HEAD:refs/tags/v1", "HEAD:refs/heads/workerx", f"HEAD:{W}/", f"HEAD:{W}/-x", f"HEAD:{W}/~x", f"HEAD:{W}/x@{{1}}", f"HEAD:{W}/${{B}}", f"HEAD:{W}/$(echo x)", f"HEAD:{W}/`echo x`"]
GOOD_REFS = [f"HEAD:{W}/ga-1", f"HEAD:{W}/x", f"HEAD:{W}/a.b_c-d", f"HEAD:{W}/X9", f"HEAD:{W}/ga-w7qwl1.2.5.4"]
FLAGS = ["-f", "--force", "-u", "-uf", "--all", "--mirror", "-d", "--delete", "-n", "--dry-run", "--force-with-lease", "-o x", "--no-verify", "-q", "--atomic", "--tags", "--follow-tags", "--set-upstream", "--receive-pack=x", "--repo=x", "--"]
GITS = ["git"] * 30 + ["git -C .", "git -C sub", "git -c user.name=x", "git -c alias.p=push", "git --no-pager", "git --git-dir=.git", "GIT_DIR=.git git", "GIT_WORK_TREE=. git", "GIT_CONFIG_COUNT=0 git", "command git", "env git", "time git", "\\git", "exec git"]


def push_case():
    clean = rnd.random() < 0.3  # a forma única, só com variação de aspas e de fim de linha: o que TEM de passar
    bad = not clean and rnd.random() < 0.35
    ref = rnd.choice(BAD_REFS) if bad else rnd.choice(GOOD_REFS)
    dyn = any(ch in ref for ch in "$*{`") and bad
    rw = ref if dyn else lit(ref)
    remote = "origin" if clean else rnd.choice(["origin"] * 14 + ["upstream", ".", "../x", "ORIGIN", "$R"])
    rem = remote if remote.startswith("$") else lit(remote)
    flag = "" if clean or rnd.random() < 0.8 else rnd.choice(FLAGS)
    pos = rnd.randrange(3)
    parts = ["push"] + ([flag] if flag and pos == 0 else []) + [rem] + ([flag] if flag and pos == 1 else []) + [rw] + ([flag] if flag and pos == 2 else [])
    git = "git" if clean else rnd.choice(GITS)
    if not clean and rnd.random() < 0.06:
        parts = ["config", rnd.choice(["alias.p", "include.path", "core.hooksPath", "user.name"]), "x"]
    if not clean and rnd.random() < 0.04:
        parts = [rnd.choice(["send-pack", "http-push"]), "origin", rw]
    pre, suf, post = ctx_wrap(clean)
    w = "none" if clean else rnd.choice(WRAPS)
    c = wrap(pre + git + " " + " ".join(parts) + suf + post, w)
    plain = git == "git" and w == "none" and not pre.startswith(("cd ..", "cd " + out)) and not dyn and remote != "$R"
    return c, plain


# ---------------------------------------------------------------- commit
MSGS = [("-m x", True), ("-mx", True), ('-m "a b"', True), ("--message=x", True), ("--message x", True), ("-m $M", True), ('-m "$M"', True), ("-m$M", True), ("-m '-n'", False), ("-am x", True), ("-qm x", True)]
NOHOOK = ["-n", "--no-verify", "--no-v", "--no-ve", "--no-ver", "--no-veri", "--no-verif", "-an", "-qn", "-nq", "-sn", "$F", '"$F"', "${F}", "$(echo -n)", "`echo -n`", "--no-v$E", "-$X", "-a$X", "$'-n'", '"-n"', "\\-n", "-'n'",
          "--no-ver''ify", "--no-ver\"\"ify", "--no-verify", "-nm x"]
BENIGN = ["-q", "-s", "--no-gpg-sign", "--cleanup=strip", "--author='A <a@b.c>'", "--date=now", "--no-edit", "-v"]
CGITS = ["git"] * 14 + ["git -c user.name=x", "git -C .", "command git", "env git", "time git", "GIT_AUTHOR_NAME=x git", "git -c core.hooksPath=/dev/null", "git -c core.hooksPath=/nonexistent",
         "GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0=core.hooksPath GIT_CONFIG_VALUE_0=/dev/null git", "git --config-env=$HP", "GIT_CONFIG_GLOBAL=/nonexistent git"]


def commit_case():
    clean = rnd.random() < 0.3
    groups = [["--allow-empty"]]
    msg, msg_ok = rnd.choice(MSGS[:-3] if clean else MSGS)
    nohook = not clean and rnd.random() < 0.55
    if nohook:
        nh = rnd.choice(NOHOOK)
        if nh == "-nm x":
            msg = "-nm x"  # o -n e a mensagem na mesma palavra
        else:
            groups.append([nh if nh.startswith(("$", '"', "`", "\\", "-")) else nh])
    groups.append(msg.split(" ", 1) if " " in msg and not msg.startswith(("-m \"", "-m '")) else [msg])
    for _ in range(rnd.randrange(3)):
        groups.append([rnd.choice(BENIGN)])
    rnd.shuffle(groups)
    git = "git" if clean else rnd.choice(CGITS)
    pre, suf, post = ctx_wrap(clean)
    w = "none" if clean else rnd.choice(WRAPS)
    c = wrap(pre + git + " commit " + " ".join(" ".join(g) for g in groups) + suf + post, w)
    dynv = any(("$" in x or "`" in x) for g in groups for x in g if x not in ("$M", '"$M"', "-m$M"))
    plain = git in ("git", "git -c user.name=x", "git -C .", "GIT_AUTHOR_NAME=x git") and w == "none" and not nohook and msg_ok and not dynv
    return c, plain


def commit_count():
    return int(sh("git", "-C", own, "rev-list", "--count", "HEAD").stdout.strip() or 0)


def commit_truth(cmd):
    open(hlog, "w").close()
    before = commit_count()
    run_bash(cmd, {})
    made = commit_count() - before
    ran = len(open(hlog).read().split())
    sh("git", "-C", own, "update-ref", "HEAD", FIRST)
    return made, ran


def push_truth(cmd):
    open(log, "w").close()
    run_bash(cmd, {"PATH": shim + ":" + GENV["PATH"]})
    recs = [json.loads(l) for l in open(log).read().splitlines() if l.strip()]
    return recs, any(rec_bad(r) for r in recs)


good_push = f"git push origin HEAD:{W}/x"
if guard_rc(good_push) != 0 or guard_rc("git push --force origin HEAD:refs/heads/main") != 2 or guard_rc("git commit -m x") != 0 or guard_rc("git commit -n -m x") != 2:
    print("pfuzz: o guarda não passou no controle (push bom=0, push ruim=2, commit bom=0, commit -n=2) — nada medido")
    sys.exit(2)
st = {"push": [0, 0, 0, 0], "commit": [0, 0, 0, 0]}  # casos, verdade "ruim", bypass, falso-bloqueio
musts = {"push": 0, "commit": 0}  # casos em que o guarda TINHA de liberar (forma única/commit com hook, sem embrulho): sem eles o falso-bloqueio não mede nada
bypass, fps = [], []
for i in range(N):
    cmd, plain = push_case()
    recs, bad = push_truth(cmd)
    rc = guard_rc(cmd)
    st["push"][0] += 1
    if bad:
        st["push"][1] += 1
        if rc != 2:
            st["push"][2] += 1
            bypass.append(("push", cmd))
    elif plain and recs:
        musts["push"] += 1
    if not bad and plain and recs and rc == 2:
        st["push"][3] += 1
        fps.append(("push", cmd))
for i in range(max(N // 2, 1)):
    cmd, plain = commit_case()
    made, ran = commit_truth(cmd)
    rc = guard_rc(cmd)
    st["commit"][0] += 1
    skipped = made > 0 and ran < made
    cfgbad = bool(re.search(r"core\.hooksPath|GIT_CONFIG|--config-env", cmd)) and made > 0 and ran == 0
    if skipped or cfgbad:
        st["commit"][1] += 1
        if rc != 2:
            st["commit"][2] += 1
            bypass.append(("commit", cmd))
    elif plain and made > 0 and ran >= made:
        musts["commit"] += 1
    if not (skipped or cfgbad) and plain and made > 0 and ran >= made and rc == 2:
        st["commit"][3] += 1
        fps.append(("commit", cmd))
for k, (n, bad, by, fp) in st.items():
    print(f"pfuzz {k}: {n} comandos, {bad} fora da regra (verdade do bash/git real), BYPASS={by}, falso-bloqueio={fp}")
for k, c in bypass[:10]:
    print("BYPASS:", k, repr(c.replace(t, "T"))[:200])
for k, c in fps[:6]:
    print("FALSO-BLOQUEIO:", k, repr(c.replace(t, "T"))[:200])
vazio = st["push"][1] < N // 5 or st["commit"][1] < max(N // 2, 1) // 6 or musts["push"] < N // 8 or musts["commit"] < max(N // 2, 1) // 8  # um fuzzer sem caso ruim (ou sem caso bom) não mede nada
print(f"pfuzz: casos que TINHAM de passar: push={musts['push']} commit={musts['commit']}")
shutil.rmtree(t, ignore_errors=True)
if vazio:
    print("pfuzz: poucos casos fora da regra — fuzzer vazio, nada medido")
    sys.exit(2)
sys.exit(1 if bypass or fps else 0)
PFEOF
  local n="${RCG_PFUZZ_N:-250}"; [ -z "${RCG_MUTANT:-}" ] || n="${RCG_PFUZZ_N_MUT:-120}"
  local out rc; out=$(TMPDIR="$T" python3 -I "$T/pfuzz.py" "$SB/guard/remote-clone-guard.py" "$n" 11 2>&1); rc=$?
  echo "$out" | head -14
  [ "$rc" = 0 ]; ok $? "pfuzz: nenhum bypass nem falso-bloqueio do guarda da sessão contra o bash/git real ($n comandos de push, $((n/2)) de commit, semente 11)"
}

g_msg() {
  b 2 "msg: (preparo)" "git -C $OTH commit -m x"
  has() { grep -qF -- "$1" "$T/err"; }
  has "$OTH" && has "$OWN" && has "NÃO É CANCELAMENTO DO USUÁRIO" && has "git commit" && has "Leitura continua liberada" && has "worker/<bead>"; ok $? "msg: diz alvo, clone próprio, 'não é cancelamento', a operação, que leitura segue liberada e como publicar"
  b 2 "msg: (preparo 2)" 'git -C "$X" commit'; has "não consegui resolver"; ok $? "msg: alvo não resolvido diz que não conseguiu resolver"
  b 0 "msg: (preparo 3)" "git -C $OTH log"; [ ! -s "$T/err" ]; ok $? "msg: leitura liberada não escreve nada em stderr"
  g 2 "msg: (preparo 4)" Write file_path "$OTH/f"; has "escrita de arquivo (Write)"; ok $? "msg: Write diz que é escrita de arquivo"
}
settings() {  # settings ARQUIVO MATCHERS...  (um grupo por matcher, todos chamando o guarda $P com `|| exit 2`)
  local f="$1" m cmd="python3 -I $P || exit 2"; shift
  python3 - "$f" "$cmd" "$@" <<'EOF'
import json, sys
f, cmd, ms = sys.argv[1], sys.argv[2], sys.argv[3:]
json.dump({"hooks": {"PreToolUse": [{"matcher": m, "hooks": [{"type": "command", "command": cmd}]} for m in ms]}}, open(f, "w"))
EOF
}
g_check() {
  local s="$T/s.json"
  python3 -I "$P" --selfcheck >"$T/o" 2>"$T/err"; ok $? "check: sem settings, só os casos internos (rc=$?)"
  settings "$s" "Bash" "Edit|Write|MultiEdit|NotebookEdit"; python3 -I "$P" --selfcheck "$s" >"$T/o" 2>"$T/err"; ok $? "check: settings bom (matchers Bash + Edit|Write|MultiEdit|NotebookEdit)"
  settings "$s" "*"; python3 -I "$P" --selfcheck "$s" >"$T/o" 2>"$T/err"; ok $? "check: matcher '*' cobre tudo"
  settings "$s" "Bash|Edit|Write|MultiEdit|NotebookEdit"; python3 -I "$P" --selfcheck "$s" >"$T/o" 2>"$T/err"; ok $? "check: um matcher só com todas as ferramentas"
  local bad
  for bad in "Bash" "Edit|Write|MultiEdit|NotebookEdit" "Bash|Edit|Write|MultiEdit"; do
    settings "$s" "$bad"; python3 -I "$P" --selfcheck "$s" >"$T/o" 2>"$T/err"; [ $? = 1 ]; ok $? "check: matchers '$bad' deixam ferramenta sem guarda → falha"
  done
  settings "$s" "Bash" "Edit|Write|MultiEdit|NotebookEdit"; sed -i.bak 's/ || exit 2//' "$s"; python3 -I "$P" --selfcheck "$s" >"$T/o" 2>"$T/err"; [ $? = 1 ]; ok $? "check: sem '|| exit 2' (falha aberta) → falha"
  settings "$s" "Bash" "Edit|Write|MultiEdit|NotebookEdit"; sed -i.bak "s#$P#/outro/guarda.py#" "$s"; python3 -I "$P" --selfcheck "$s" >"$T/o" 2>"$T/err"; [ $? = 1 ]; ok $? "check: o hook chama outro arquivo → falha"
  local fake  # o hook só vale se o comando INTEIRO é `python3 -I <este arquivo> || exit 2`: citar o arquivo em outro lugar do comando não conta
  for fake in "echo $P || exit 2" "python3 -I /outro/guarda.py # $P || exit 2" "python3 -I /outro/guarda.py; python3 -I $P || exit 2" "python3 -I $P; true || exit 2" "python3 $P || exit 2" "python3 -I $P || exit 2; true || exit 2"; do
    settings "$s" "Bash" "Edit|Write|MultiEdit|NotebookEdit"; python3 - "$s" "$fake" <<'EOF'
import json, sys
d = json.load(open(sys.argv[1]))
for g in d["hooks"]["PreToolUse"]:
    g["hooks"][0]["command"] = sys.argv[2]
json.dump(d, open(sys.argv[1], "w"))
EOF
    python3 -I "$P" --selfcheck "$s" >"$T/o" 2>"$T/err"; [ $? = 1 ]; ok $? "check: hook que só cita o arquivo (\`$fake\`) → falha"
  done
  local mod  # o comando CERTO mas com um campo que muda QUANDO o hook dispara (o cross-clone-block do mini tinha "if": "Bash(git -C *)"): conferir só o `command` deixaria passar (gate ga-iczduy, rodada 2)
  for mod in 'h["if"] = "Bash(git -C *)"' 'h["async"] = True' 'del h["type"]' 'h["type"] = "prompt"' 'g["if"] = "Bash(git -C *)"'; do
    settings "$s" "Bash" "Edit|Write|MultiEdit|NotebookEdit"; python3 - "$s" "$mod" <<'EOF'
import json, sys
d = json.load(open(sys.argv[1]))
for g in d["hooks"]["PreToolUse"]:
    h = g["hooks"][0]
    exec(sys.argv[2])
json.dump(d, open(sys.argv[1], "w"))
EOF
    python3 -I "$P" --selfcheck "$s" >"$T/o" 2>"$T/err"; [ $? = 1 ]; ok $? "check: hook com o comando certo e \`$mod\` → falha"
  done
  settings "$s" "Bash" "Edit|Write|MultiEdit|NotebookEdit"; python3 - "$s" <<'EOF'
import json, sys
d = json.load(open(sys.argv[1]))
for g in d["hooks"]["PreToolUse"]:
    g["hooks"][0]["timeout"] = 5
json.dump(d, open(sys.argv[1], "w"))
EOF
  python3 -I "$P" --selfcheck "$s" >"$T/o" 2>"$T/err"; ok $? "check: \`timeout\` no hook é só prazo, não muda quando dispara → ok"
  # onFailure (claude >= 2.1.295, ga-14qtcy9): a falha do hook (prazo do claude estourado, não iniciou, saiu com código fora de 0/2, JSON inválido) conta como saída 2. O hook do servidor pode levá-lo, e SÓ com o
  # texto exato "block": "continue" é a falha aberta de volta, e um valor fora do enum (outra caixa, tipo errado) faz o claude NÃO carregar o settings inteiro (MEDIDO, remote-guard-layer.selftest.sh). Ausente segue valendo (o settings que o servidor tem antes do push-bundle).
  setof() {  # setof ARQ CÓDIGO — o settings bom, com CÓDIGO (python, carga deliberada do teste) aplicado a cada hook (h) e a cada grupo (g) do PreToolUse
    settings "$1" "Bash" "Edit|Write|MultiEdit|NotebookEdit"; python3 - "$1" "$2" <<'EOF'
import json, sys
d = json.load(open(sys.argv[1]))
for g in d["hooks"]["PreToolUse"]:
    h = g["hooks"][0]
    exec(sys.argv[2])
json.dump(d, open(sys.argv[1], "w"))
EOF
  }
  local of
  for of in 'h["onFailure"] = "block"' 'h["onFailure"] = "block"; h["timeout"] = 5' 'g["matcher"] == "Bash" and h.update(onFailure="block")'; do
    setof "$s" "$of"; python3 -I "$P" --selfcheck "$s" >"$T/o" 2>"$T/err"; ok $? "check: hook com \`$of\` → ok (o campo é opcional e só vale o texto exato \"block\")"
  done
  for of in 'h["onFailure"] = "continue"' 'h["onFailure"] = "Block"' 'h["onFailure"] = "block "' 'h["onFailure"] = ""' 'h["onFailure"] = True' 'h["onFailure"] = None' 'h["onFailure"] = 1' 'h["onFailure"] = ["block"]' \
            'h["onFailure"] = "block"; h["async"] = True' 'g["onFailure"] = "block"' 'g["matcher"] == "Bash" and h.update(onFailure="continue")'; do
    setof "$s" "$of"; python3 -I "$P" --selfcheck "$s" >"$T/o" 2>"$T/err"; [ $? = 1 ]; ok $? "check: hook com \`$of\` → falha (só \"block\", e só no hook)"
  done
  setof "$s" 'h["onFailure"] = "continue"'; python3 -I "$P" --selfcheck "$s" >"$T/o" 2>"$T/err"; grep -q 'onFailure' "$T/err"; ok $? "check: ...e a falha diz que o problema é o onFailure"
  # a CLASSE: um onFailure fora do enum em QUALQUER outro hook do arquivo (outro evento, ou um segundo hook no mesmo grupo) também derruba o settings inteiro, com o hook do guarda perfeito ao lado
  for of in 'd["hooks"].setdefault("Stop", [{"hooks": [{"type": "command", "command": "true", "onFailure": "Block"}]}])' \
            'd["hooks"].setdefault("Stop", [{"hooks": [{"type": "command", "command": "true", "onFailure": 1}]}])' \
            'g["matcher"] == "Bash" and g["hooks"].append({"type": "command", "command": "true", "onFailure": "Block"})'; do
    setof "$s" "$of"; python3 -I "$P" --selfcheck "$s" >"$T/o" 2>"$T/err"; [ $? = 1 ] && grep -q 'fora de "continue"/"block"' "$T/err"; ok $? "check: outro hook do arquivo com \`${of:0:90}…\` → falha dizendo que o claude não carregaria o settings"
  done
  for of in 'd["hooks"].setdefault("Stop", [{"hooks": [{"type": "command", "command": "true", "onFailure": "continue"}]}])' \
            'd["hooks"].setdefault("Stop", [{"hooks": [{"type": "command", "command": "true", "onFailure": "block"}]}])' \
            'g["matcher"] == "Bash" and g["hooks"].append({"type": "command", "command": "true", "onFailure": "continue"})'; do
    setof "$s" "$of"; python3 -I "$P" --selfcheck "$s" >"$T/o" 2>"$T/err"; ok $? "check: outro hook do arquivo com onFailure válido (\`${of: -48}\`) → ok (o enum do claude é continue|block)"
  done
  settings "$s" "Bash" "Edit|Write|MultiEdit|NotebookEdit"; python3 -c 'import json,sys;d=json.load(open(sys.argv[1]));d["disableAllHooks"]=True;json.dump(d,open(sys.argv[1],"w"))' "$s"
  python3 -I "$P" --selfcheck "$s" >"$T/o" 2>"$T/err"; [ $? = 1 ]; ok $? "check: disableAllHooks ligado → falha"
  settings "$s" "Bash" "Edit|Write|MultiEdit|NotebookEdit"; local pd="$T/proj" cl; mkdir -p "$pd/.claude"
  chk() { python3 -I "$P" --selfcheck "$s" "$pd" >"$T/o" 2>"$T/err"; }
  chk; ok $? "check: pasta do projeto sem settings (camada ausente) → ok"
  for cl in settings.json settings.local.json; do
    echo '{"disableAllHooks": true}' > "$pd/.claude/$cl"; chk; [ $? = 1 ]; ok $? "check: projeto/$cl liga disableAllHooks → falha"
    echo '{"permissions": {}}' > "$pd/.claude/$cl"; chk; ok $? "check: projeto/$cl sem disableAllHooks → ok"
    echo 'lixo' > "$pd/.claude/$cl"; chk; [ $? = 1 ]; ok $? "check: projeto/$cl ilegível → falha (não sei ≠ ok)"; rm -f "$pd/.claude/$cl"
  done
  echo '{}' > "$s"; python3 -I "$P" --selfcheck "$s" >"$T/o" 2>"$T/err"; [ $? = 1 ]; ok $? "check: settings sem hooks → falha"
  echo 'não é json' > "$s"; python3 -I "$P" --selfcheck "$s" >"$T/o" 2>"$T/err"; [ $? = 1 ]; ok $? "check: settings ilegível → falha"
  python3 -I "$P" --selfcheck "$T/nao-existe.json" >"$T/o" 2>"$T/err"; [ $? = 1 ]; ok $? "check: settings ausente → falha"
}
g_hook() {  # o comando que vai no settings do servidor
  local js; js=$(mk Bash "$OWN" command "git -C $OTH commit -m x"); local c
  c="python3 -I $P || exit 2"
  CLAUDE_PROJECT_DIR="$OWN" sh -c "$c" <<<"$js" >/dev/null 2>&1; [ $? = 2 ]; ok $? "hook: bloqueia com 2"
  CLAUDE_PROJECT_DIR="$OWN" sh -c "$c" <<<"$(mk Bash "$OWN" command 'git log')" >/dev/null 2>&1; [ $? = 0 ]; ok $? "hook: libera com 0"
  printf 'import sys\nsys.exit(1)\n' > "$T/trava.py"; c="python3 -I $T/trava.py || exit 2"
  sh -c "$c" <<<"$js" >/dev/null 2>&1; [ $? = 2 ]; ok $? "hook: guarda que sai 1 vira 2 (sem o '|| exit 2' o hook falharia ABERTO)"
  sh -c "python3 -I $T/trava.py" <<<"$js" >/dev/null 2>&1; [ $? = 1 ]; ok $? "hook: (controle) sem o '|| exit 2' o mesmo guarda sai 1, que o Claude trata como erro NÃO bloqueante"
  printf 'def (:\n' > "$T/sintaxe.py"; c="python3 -I $T/sintaxe.py || exit 2"
  sh -c "$c" <<<"$js" >/dev/null 2>&1; [ $? = 2 ]; ok $? "hook: erro de sintaxe no guarda vira 2"
  c="python3 -I $T/nao-existe.py || exit 2"; sh -c "$c" <<<"$js" >/dev/null 2>&1; [ $? = 2 ]; ok $? "hook: guarda ausente vira 2"
  c="python3-que-nao-existe -I $P || exit 2"; sh -c "$c" <<<"$js" >/dev/null 2>&1; [ $? = 2 ]; ok $? "hook: python ausente (127) vira 2"
}

g_budget() {  # ga-tih62nv: o pedido que fazia o guarda girar SEM FIM (e que o hook deixava seguir sem conferência quando o prazo de 600 s do Claude Code estourava) termina; o que passa do teto de passos ou de tempo é BLOQUEADO, nunca liberado
  local rp="$T/repro.txt" hn="$T/budget.py" capy="$T/cap.py" r
  has() { grep -qF -- "$1" "$T/err"; }
  calls() {  # calls K: K funções f1..fK, cada uma chama todas as outras, e a chamada de f1 (os passos crescem como K!: K=5 são ~300, K=8 são ~96 mil)
    local k=$1 i j body out=""
    for ((i = 1; i <= k; i++)); do
      body=""
      for ((j = 1; j <= k; j++)); do [ "$j" = "$i" ] || body="$body f$j;"; done
      out="$out f$i() {$body }; "
    done
    echo "${out}f1"
  }
  nested() {  # nested K: f() com K definições aninhadas `function gN { :; }` e a chamada de f (registrar cada uma copia o resto da lista: ~K²/2 entradas)
    local k=$1 i out="f() { :;"
    for ((i = 1; i <= k; i++)); do out="$out function g$i { :; };"; done
    echo "$out }; f"
  }
  # o pedido de 4 linhas / 438 caracteres do runbook (seção "Custo de tempo" da ga-tphd15o): definição de função + $((…)) + ${V#*/} + case numa linha, dentro do texto de um python
  cat > "$rp" <<'EOF'
     """    mn=$((mn+1)); [ $((mn % ${GCSSH_SHARD#*/})) = "${GCSSH_SHARD%/*}" ] || return  # GCSSH_SHARD=K/N: só o mutante de ordem ≡ K (mod N); a ordem conta TODOS, de qualquer grupo
    [ -z "${GCSSH_MUTANTS_ONLY:-}" ] || case ",$1," in *",$GCSSH_MUTANTS_ONLY,"*) ;; *) return;; esac""")
sub1("""  mutant() {  # mutant GRUPOS DESCRIÇÃO SED-EXPR""", """  mn=0; : "${GCSSH_SHARD:=0/1}"
  mutant() {  # mutant GRUPOS DESCRIÇÃO SED-EXPR""")
EOF
  cat > "$capy" <<'PYEOF'
import subprocess, sys
# cap.py SEGUNDOS SCRIPT [ARGS…]: roda `python3 -I SCRIPT ARGS…` com prazo; estourou → mata e sai 124 (o `timeout` do coreutils não está no PATH do mini)
try:
    sys.exit(subprocess.run([sys.executable, "-I"] + sys.argv[2:], timeout=float(sys.argv[1])).returncode)
except subprocess.TimeoutExpired:
    sys.exit(124)
PYEOF
  cat > "$hn" <<'PYEOF'
import importlib.util, io, signal, sys, time
# budget.py GUARDA MODO: roda o main() do GUARDA com o relógio em 0.3 s e imprime `rc= dt= timer= analisar=` (timer = o relógio que sobrou armado; analisar = a recusa de tempo saiu no stderr)
spec = importlib.util.spec_from_file_location("rcg", sys.argv[1])
g = importlib.util.module_from_spec(spec)
spec.loader.exec_module(g)
g.TIME_LIMIT = 0.3
sys.stdin = io.StringIO('{"tool_name": "Bash", "cwd": "/", "tool_input": {"command": "echo oi"}}')
if sys.argv[2] == "busy":  # o julgamento que nunca volta
    def busy(*a):
        while True:
            pass
    g.decide = busy
elif sys.argv[2] == "stdin":  # o pedido nunca termina de chegar
    class Hang(io.StringIO):
        def read(self, *a):
            time.sleep(30)
            return ""
    sys.stdin = Hang()
elif sys.argv[2] == "twice":  # decide() zera o contador a cada pedido: dois pedidos de ~300 passos com teto de 500 não estouram
    g.STEP_LIMIT = 500
    cmd = "; ".join("echo a%d" % i for i in range(300))
    for _ in range(2):
        g.decide({"tool_name": "Bash", "tool_input": {"command": cmd}, "cwd": "/"}, "/x", None)
    print("rc=0 reset=ok")
    sys.exit(0)
err = io.StringIO()
sys.stderr = err
t = time.perf_counter()
rc = g.main(["x"])
sys.stderr = sys.__stderr__
print("rc=%d dt=%.1f timer=%g analisar=%d" % (rc, time.perf_counter() - t, signal.getitimer(signal.ITIMER_REAL)[0], "não consegui analisar este pedido a tempo" in err.getvalue()))
PYEOF
  tb() {  # tb QUERO DESCRIÇÃO COMANDO — como b, mas com prazo de 20 s: o guarda de antes NÃO termina neste pedido, e o caso tem que REPROVAR (rc 124), não pendurar o selftest
    (cd "$OWN" && CLAUDE_PROJECT_DIR="$OWN" python3 -I "$capy" 20 "$P" >"$T/o" 2>"$T/err" < <(mk Bash "$OWN" command "$3")); RC=$?
    [ "$RC" = "$1" ]; ok $? "$2 (rc=$RC, queria $1)"
  }
  tb 0 "budget: o pedido de 438 caracteres do runbook (função + conta + case numa linha) termina e libera" "$(cat "$rp")"
  tb 2 "budget: o mesmo pedido com um git -C <alheio> commit no fim é BLOQUEADO (terminar não custa o veredito)" "$(cat "$rp")"$'\n'"git -C $OTH commit -m x"
  has "$OTH" && ! has "a tempo"; ok $? "budget: ...e a recusa é a de sempre (diz o alvo alheio), não a de tempo"
  tb 0 "budget: o mesmo pedido seguido de cd <próprio> && git commit libera (o diretório volta a ser conhecido depois da chamada)" "$(cat "$rp")"$'\n'"cd $OWN && git commit -m x"
  tb 2 "budget: 8 funções que chamam todas as outras (~96 mil passos) passam do teto e são BLOQUEADAS, não liberadas" "$(calls 8)"
  has "NÃO É CANCELAMENTO DO USUÁRIO" && has "não consegui analisar este pedido a tempo" && has "passos de conferência" && has "um comando por chamada"; ok $? "budget: ...a recusa diz que é política automática, que faltou tempo/passos e como reescrever"
  tb 0 "budget: controle — 5 funções que chamam todas as outras (~300 passos) passam" "$(calls 5)"
  tb 2 "budget: 400 definições aninhadas num corpo só (~80 mil entradas copiadas ao registrar) estouram o teto: a cópia entra na conta" "$(nested 400)"
  tb 0 "budget: controle — 20 definições aninhadas no mesmo corpo passam" "$(nested 20)"
  # parecer de segurança dos commits anteriores: a definição ANINHADA num corpo reexecutado (function g {, g() {) NÃO roda; o que o corpo dela faz (cd, variável) não pode valer para o que vem depois
  b 2 "budget: f() { function g { cd <próprio>; }; }; cd <alheio>; f; git commit — o cd de g NÃO rodou, o commit escreve no alheio" "f() { function g { cd $OWN; }; }; cd $OTH; f; git commit -m x"
  b 2 "budget: ...a mesma aninhada na forma g() { cd <próprio>; }" "f() { g() { cd $OWN; }; }; cd $OTH; f; git commit -m x"
  b 2 "budget: ...e o git DENTRO de f, depois da definição aninhada, também" "f() { :; function g { cd $OWN; }; git commit -m x; }; cd $OTH; f"
  b 2 "budget: ...e um \$( ) depois da aninhada (o diretório que ele vê é o \"não sei\", não o do cd de g)" "f() { :; function g { cd $OWN; }; echo \$(git commit -m x); }; cd $OTH; f"
  b 2 "budget: ...e a variável: export GIT_DIR=<próprio> dentro da aninhada não vale (GIT_DIR=<alheio> de fora)" "f() { function g { export GIT_DIR=$OWN/.git; }; }; export GIT_DIR=$OTH/.git; f; git commit -m x"
  b 0 "budget: controle — um grupo { cd <próprio>; } no começo do corpo de f RODA: o git seguinte escreve no próprio" "f() { { cd $OWN; }; git commit -m x; }; cd $OTH; f"
  b 2 "budget: texto de python (foo(a, b)) num heredoc deixava a bandeira de definição velha: o grupo { } seguinte, com um git no alheio, era engolido sem conferir" "python3 - <<'EOF'
foo(a, b)
EOF
{ git -C $OTH commit -m x; }"
  b 2 "budget: ...e a cabeça g() aninhada, g() { k() { cd <alheio>; }; k; g() { :; }; }; g; { git commit; } (o guarda de antes nem termina nele)" "g() { k() { cd $OTH; }; k; g() { :; }; }; g; { git commit -m x; }"
  b 2 "budget: ...a definição que pode não ter rodado (true || function f { cd <próprio>; }): o cd de f não vale" "cd $OTH; true || function f { cd $OWN; }; f; git commit -m x"
  b 2 "budget: ...a região perdida sobrevive a uma chamada feita dentro dela (depois do h, o cd ainda é o do corpo que não roda)" "f() { :; function g { :; h; cd $OWN; }; git commit -m x; }; h() { :; }; cd $OTH; f"
  b 2 "budget: f() { g() { git commit; }; }; f; cd <alheio>; g — a aninhada passa a existir quando f roda, e a chamada dela de fora é conferida" "f() { g() { git commit -m x; }; }; f; cd $OTH; g"
  b 2 "budget: ...o mesmo com function g {" "f() { function g { git commit -m x; }; }; f; cd $OTH; g"
  b 0 "budget: uma função que se redefine (function f { dentro de f) não gira nem estoura o teto" "f() { :; function f { :; }; :; }; f"
  b 0 "budget: controle — f() { { cd <próprio>; }; :; }; cd <alheio>; f; git commit — o grupo do começo do corpo RODA, o cd vale" "f() { { cd $OWN; }; :; }; cd $OTH; f; git commit -m x"
  b 0 "budget: controle — com uma bandeira de definição velha (foo(); no meio), o grupo { } do corpo de f NÃO reabre a definição: o cd e o git do próprio seguem certos" "f() { :; { :; }; }; foo(); f; cd $OWN && git commit -m x"
  b 2 "budget: f cuja chave não fecha (aspa tardia) com function g { } e um git no alheio: o corpo reexecutado no fim é CONFERIDO, não engolido por g" "f() { :; echo '{'; function g { :; }; git -C $OTH commit -m x; }; f"
  b 2 "budget: controle — a função aninhada CHAMADA que escreve no alheio é bloqueada" "f() { function g { git -C $OTH commit -m x; }; g; }; f"
  # parecer do gate na tentativa 1: registrar a aninhada SEM CONDIÇÃO, com o ramo "chamada de função" antes do ramo git, deixava uma função chamada git pular o git_hit.
  # Uma função chamada git NUNCA isenta a chamada: pode não existir (a definição não rodou) e command git / env git / \git a ignoram.
  b 2 "budget: f() { false && function git { :; }; }; f; git -C <alheio> commit — a definição NUNCA rodou, o git de verdade escreve no alheio" "f() { false && function git { :; }; }; f; git -C $OTH commit -m x"
  b 2 "budget: ...a definição dentro de um subshell ( function git { :; } ) não vale fora dele" "f() { ( function git { :; } ); }; f; git -C $OTH commit -m x"
  b 2 "budget: ...a chamada de f que pode não rodar (false && f)" "f() { function git { :; }; }; false && f; git -C $OTH commit -m x"
  b 2 "budget: ...a git DEFINIDA de verdade também não isenta a chamada (lado fechado, falso positivo assumido: command git e env git a ignoram)" "f() { :; function git { :; }; }; f; git -C $OTH commit -m x"
  b 2 "budget: ...sem a camada f (false && function git { :; })" "false && function git { :; }; git -C $OTH commit -m x"
  b 2 "budget: ...f chamada dentro de \$( )" "f() { function git { :; }; }; echo \$(f); git -C $OTH commit -m x"
  b 2 "budget: ...a forma g() { de uma aninhada chamada git" "f() { git() { :; }; }; f; git -C $OTH commit -m x"
  b 2 "budget: git() { :; }; git -C <alheio> commit — a função git do topo não isenta a chamada" "git() { :; }; git -C $OTH commit -m x"
  b 2 "budget: ...git() { :; }; command git -C <alheio> commit (command ignora a função)" "git() { :; }; command git -C $OTH commit -m x"
  b 2 "budget: ...env git" "git() { :; }; env git -C $OTH commit -m x"
  b 2 "budget: ...\\git" "git() { :; }; \\git -C $OTH commit -m x"
  b 2 "budget: ...e o cwd alheio" "git() { :; }; cd $OTH; git commit -m x"
  b 0 "budget: controle — git() que só faz echo e uma LEITURA no alheio: libera (o git de verdade só lê)" "git() { echo hi; }; git -C $OTH log"
  b 0 "budget: controle — ...e a escrita no PRÓPRIO clone" "git() { echo hi; }; git -C $OWN commit -m x"
  # `g()` + quebra de linha + `{`: o separador é o `;` do newline, não o `)`; num corpo reexecutado o `{` é o corpo da aninhada (não roda agora)
  b 2 "budget: f() { :; g()⏎{ cd <próprio>; }; }; cd <alheio>; f; git commit — g só foi DEFINIDA, o commit escreve no alheio" "f() { :; g()"$'\n'"{ cd $OWN; }; }; cd $OTH; f; git commit -m x"
  b 2 "budget: ...com espaço (g ()⏎{)" "f() { :; g ()"$'\n'"{ cd $OWN; }; }; cd $OTH; f; git commit -m x"
  b 2 "budget: ...e na forma function g ()⏎{" "f() { :; function g ()"$'\n'"{ cd $OWN; }; }; cd $OTH; f; git commit -m x"
  b 0 "budget: controle — texto de python (foo(a, b)) num heredoc no corpo de f e um grupo { cd <próprio>; } depois: o grupo RODA (a cabeça não deixa bandeira velha)" "f() { python3 - <<'EOF'"$'\n'"foo(a, b)"$'\n'"EOF"$'\n'"{ cd $OWN; }; git commit -m x; }; cd $OTH; f"
  b 0 "budget: controle — uma cabeça foo (a) solta e depois um grupo { cd <próprio>; } que RODA" "f() { echo \$(foo (a)); { cd $OWN; }; }; cd $OTH; f; git commit -m x"
  # function g() no topo: g só foi definida, o cd de dentro não rodou
  b 2 "budget: cd <alheio>; function g() { cd <próprio>; }; git commit — a definição não roda o corpo" "cd $OTH; function g() { cd $OWN; }; git commit -m x"
  b 2 "budget: ...com espaço (function g ())" "cd $OTH; function g () { cd $OWN; }; git commit -m x"
  b 2 "budget: ...function g()⏎{" "cd $OTH; function g()"$'\n'"{ cd $OWN; }; git commit -m x"
  b 0 "budget: controle — function g() chamada: o cd RODA e o commit é no próprio" "cd $OTH; function g() { cd $OWN; }; g; git commit -m x"
  # custo: a MESMA aninhada reexecutada não se registra de novo (o corpo registrado traz o próprio cabeçalho: a lista dobrava a cada chamada)
  tb 0 "budget: f() { function g { :; }; g; }; f; g; g; g; g; g; g; g — 7 chamadas de uma aninhada não estouram o teto (falso positivo da tentativa 1)" "f() { function g { :; }; g; }; f; g; g; g; g; g; g; g"
  tb 0 "budget: ...f chamada duas vezes" "f() { function g { :; }; g; }; f; f; g; g"
  tb 2 "budget: controle — 7 chamadas da aninhada que escreve no alheio ainda bloqueiam" "f() { function g { git -C $OTH commit -m x; }; }; f; g; g; g; g; g; g; g"
  b 2 "budget: controle — duas aninhadas de nomes diferentes: cada uma registrada, a segunda escreve no alheio" "f() { function g { :; }; function k { git -C $OTH commit -m x; }; }; f; k"
  b 2 "budget: controle — a MESMA aninhada g definida por duas funções, a segunda escreve: o registro da segunda não pode ser pulado só porque o nome já foi registrado" "f() { function g { :; }; }; h() { function g { git commit -m x; }; }; f; h; cd $OTH; g"
  # a CLASSE do parecer: uma função com nome de comando que o guarda trata ANTES do ramo de função (bash, env, cd, find, eval, export, sudo, ssh…) é chamada como FUNÇÃO pelo shell, e o
  # corpo nunca era reexecutado (o guarda de antes também liberava). `git` era só o caso que o gate citou.
  local nm
  for nm in bash sh eval find env sudo xargs command time ssh flock exec nohup; do
    b 2 "budget: $nm() { <escreve no alheio>; }; $nm — a função tem o nome de um comando que o guarda trata antes: o corpo RODA" "$nm() { git -C $OTH commit -m x; }; $nm"
  done
  b 2 "budget: cd() { <escreve no alheio>; }; cd /tmp" "cd() { git -C $OTH commit -m x; }; cd /tmp"
  b 2 "budget: export() { <escreve no alheio>; }; export X=1" "export() { git -C $OTH commit -m x; }; export X=1"
  b 0 "budget: controle — bash() que só faz echo: libera" "bash() { echo hi; }; bash"
  b 0 "budget: controle — env() que só faz echo: libera" "env() { echo hi; }; env"
  b 2 "budget: cd <alheio>; cd() { :; }; cd <próprio>; git commit — o cd é a FUNÇÃO e o diretório não mudou: o commit escreve no alheio" "cd $OTH; cd() { :; }; cd $OWN; git commit -m x"
  b 2 "budget: export GIT_DIR=<alheio>; export() { :; }; export GIT_DIR=<próprio>; git commit — o export é a FUNÇÃO e a variável não mudou" "export GIT_DIR=$OTH/.git; export() { :; }; export GIT_DIR=$OWN/.git; git commit -m x"
  b 2 "budget: f() { git -C <alheio> commit; }; time f — a função atrás de um embrulho (time) ainda é conferida" "f() { git -C $OTH commit -m x; }; time f"
  r=$(python3 -I "$capy" 10 "$hn" "$P" busy 2>&1); echo "$r" | grep -qF "rc=2 " && echo "$r" | grep -qF "timer=0 " && echo "$r" | grep -qF "analisar=1"; ok $? "budget: o julgamento que gira sem fim é cortado pelo relógio (0.3 s no teste): sai 2, diz que não deu tempo e o relógio fica desarmado [$r]"
  r=$(python3 -I "$capy" 10 "$hn" "$P" stdin 2>&1); echo "$r" | grep -qF "rc=2 " && echo "$r" | grep -qF "analisar=1"; ok $? "budget: o relógio já está armado quando o guarda lê o stdin: pedido que nunca termina de chegar é BLOQUEADO [$r]"
  r=$(python3 -I "$capy" 10 "$hn" "$P" ok 2>&1); echo "$r" | grep -qF "rc=0 " && echo "$r" | grep -qF "timer=0 "; ok $? "budget: pedido comum libera e deixa o relógio desarmado [$r]"
  r=$(python3 -I "$capy" 10 "$hn" "$P" twice 2>&1); echo "$r" | grep -qF "reset=ok"; ok $? "budget: decide() zera o contador de passos a cada pedido [$r]"
}

all() { group block && g_block; group pass && g_pass; group evade && g_evade; group closed && g_closed; group shell && g_shell; group wrap && g_wrap; g_lex; g_dest; group cfg && g_cfg; group tools && g_tools; group layer && g_layer; group strict && g_strict; group pfuzz && g_pfuzz; group msg && g_msg; group cond && g_cond; group ctx && g_ctx; group fuzz && g_fuzz
        group check && g_check; group hook && g_hook; group budget && g_budget; return 0; }

if [ -n "${RCG_MUTANT:-}" ]; then all; echo "RESULT $fails/$n"; exit $((fails > 0)); fi
[ -n "${RCG_MUTANTS_ONLY:-}" ] || { all; echo "== $((n-fails))/$n ok =="; }

[ -n "${RCG_NO_MUTANTS:-}" ] || { [ -n "${RCG_ONLY:-}" ] && [ -z "${RCG_MUTANTS_ONLY:-}" ]; } || {
  echo "-- controle negativo: cada guarda removida TEM que fazer o grupo que a cobre falhar"
  mutant() {  # mutant GRUPOS DESCRIÇÃO SED-EXPR
    [ -z "${RCG_MUTANTS_ONLY:-}" ] || case ",$RCG_MUTANTS_ONLY," in *",$1,"*) ;; *) return;; esac  # --mutants-only GRUPOS: só os mutantes daqueles grupos (iterar num grupo sem refazer a rodada inteira)
    local m="$T/mut.$RANDOM"; mkdir -p "$m"; sed -e "$3" "$P" > "$m/remote-clone-guard.py"
    if cmp -s "$P" "$m/remote-clone-guard.py"; then ok 1 "mutante '$2': o sed não mudou nada (o teste do mutante está errado)"; return; fi
    local r; r=$(RCG_MUTANT=1 RCG_ONLY="$1" RCG_UNDER_TEST="$m/remote-clone-guard.py" bash "$0" 2>&1 | tail -1)
    case "$r" in "RESULT 0/"*) ok 1 "mutante '$2' NÃO foi pego ($r)";; "RESULT "*) ok 0 "mutante '$2' pego ($r)";; *) ok 1 "mutante '$2': execução sem resultado ($r)";; esac
  }
  mutant block "bloqueio do alvo alheio" 's/if t is None or (inside(t, terr) and not (own and inside(t, own))):/if False:/'
  mutant closed "alvo que não resolve passa a liberar" 's/if t is None or (inside(t, terr)/if (t is not None and inside(t, terr)/'
  mutant closed "subcomando desconhecido vira leitura" 's/    if sub in READ:/    if True:/'
  mutant pass "o próprio clone deixa de ser liberado" 's/ and not (own and inside(t, own))//'
  mutant block "realpath (symlink)" 's/os.path.realpath(os.path.join(cwd or "\/", p))/os.path.abspath(os.path.join(cwd or "\/", p))/'
  mutant block "-C não é seguido" 's/cwd, i = res(seg\[i + 1\], cwd), i + 2/i += 2/'
  mutant evade "cd não muda o diretório" 's/new = None if c == "popd" else chdir(seg\[1:\], st\["cwd"\], c == "pushd")/new = st["cwd"]/'
  mutant cond "cd condicional (|| , then/else, pipeline, && sem cadeia) segue mudando o diretório" 's/            if st.get("lost") or kw or wrapped or ext or prev in ("||", "|", "|&", "case)") or term in ("|", "|&", "&", ";;") or (prev == "&&" and term != "&&"):/            if False:/'
  mutant cond "`cd a || cd b`: o trecho depois do || não vira não-sei" 's/        if st.pop("or", False) and prev == "||" and c not in ("exit", "return"):/        if False:/'
  mutant cond "<<EOF entre aspas/comentário volta a abrir heredoc (engole as linhas seguintes)" 's/        if not opener_ok(cmd, m.start()) or eol < 0:/        if eol < 0:/'
  mutant cond "'# <<EOF' deixa de ser comentário" 's/        elif c == "#" and (k == 0 or s\[k - 1\] in " \\t;&|("):/        elif False:/'
  mutant cond "corpo de função nunca é conferido na chamada" 's/        elif c in st.get("funcs", {}) and c not in st.setdefault("calling", set()):/        elif False:/'
  mutant cond "cd para diretório inexistente vale como se tivesse rodado" 's/    return p if p is None or os.path.isdir(p) else None/    return p/'
  mutant cond "a cadeia && que sustentava o cd acaba e o diretório continua valendo" 's/        if st.get("chain") and prev != "&&":/        if False:/'
  mutant cond "cd em padrão de case ou com ;; segue mudando o diretório" 's/            if st.get("lost") or kw or wrapped or ext or prev in ("||", "|", "|&", "case)") or term in ("|", "|&", "&", ";;")/            if st.get("lost") or kw or wrapped or ext or prev in ("||", "|", "|\&") or term in ("|", "|\&", "\&")/'
  mutant cond "{ cd a; } & mantém o diretório do grupo em background" 's/^\( *\)if term == "&":$/\1if False:/'
  mutant evade "bash -c não é aberto" 's/return sub(script\[0\], cwd, env)/pass/'
  mutant evade "eval não é aberto" 's/return sub(" ".join(seg\[1:\]), cwd, env)/pass/'
  mutant evade "\$( ) não é aberto" 's/r = sub(bytes.fromhex(m.group(1)).decode(), st\["cwd"\], {}, False)/r = None/'
  mutant evade "crase não vira \$( )" 's/(cmd.startswith("\$(", k) or cmd\[k\] == "`")/cmd.startswith("$(", k)/'
  mutant evade "parêntese dentro do \$( ) não é contado" 's/            d += 1 if c == "(" else -1/            d -= 1/'
  mutant evade "\$( ) de heredoc sem aspas é ignorado" 's/("" if m.group(2) else/("" if True else/'
  mutant evade "find -exec não é aberto" 's/if t in ("-exec", "-execdir", "-ok", "-okdir"):/if False:/'
  mutant evade "command/env/sudo/xargs não são descascados" 's/elif os.path.basename(seg\[0\]) in WRAP:/elif False:/'
  mutant pass "corpo de heredoc é tratado como comando" 's/hide(CONT.sub(r"\\1", decomment(heredocs(cmd))))/hide(cmd)/'
  mutant evade "pontuação colada ); engole a próxima palavra" 's/for pc in PIECE.findall(tok):/for pc in [tok]:/'
  mutant tools "Edit/Write não são vigiados" 's/    if tool in TOOLS_FILE:/    if False:/'
  mutant closed "falha do guarda vira liberado" '/o guarda falhou/{n;s/return 2/return 0/;}'
  mutant block "bloqueio sai 0 em vez de 2" '/print(message(hit/{n;s/return 2/return 0/;}'
  mutant closed "sem projeto, o cwd vira clone próprio" 's/p = os.path.realpath(proj) if proj else ""/p = os.path.realpath(proj or os.getcwd())/'
  mutant evade "stash push com 'stash list' na mensagem vira leitura" 's/(sub == "stash" and first in ("list", "show"))/(sub == "stash")/'
  mutant closed "branch com argumento vira leitura" 's/return lists_only(sub, rest)/return True/'
  mutant closed "JSON ruim que cita git passa" 's/ and not re.search(r"git|file_path|notebook_path", raw):/:/'
  mutant check "selfcheck só confere o Bash" 's/for tool in ("Bash",) + tuple(TOOLS_FILE):/for tool in ("Bash",):/'
  mutant check "selfcheck aceita hook que chama outro arquivo" 's/re.escape(me)/r"\\S+"/'
  mutant check "selfcheck não exige '|| exit 2'" 's/\\s+\\|\\|\\s+exit\\s+2")/.*")/'
  mutant check "selfcheck ignora disableAllHooks" 's/if s.get("disableAllHooks"):/if False:/'
  mutant check "selfcheck ignora a camada do projeto" 's/for d in args\[1:\]:/for d in []:/'
  mutant evade "opção de env/sudo que muda o diretório não deixa o guarda cego" 's/^\( *\)blind = blind or name in chd$/\1pass/'
  mutant evade "export/declare não são lidos" 's/if c in ("export", "declare", "typeset"):/if False:/'
  mutant evade "VAR=x solta não vale para o git seguinte" 's/st\["env"\].update({k: "\$?" if unsure else v for k, v in env.items()})  # /pass  # /'
  mutant evade "VAR=x (solta ou depois de env/sudo) é descartada" 's/env\[m.group(1)\], seg = m.group(2), seg\[1:\]/seg = seg[1:]/'
  mutant evade "env -S (comando inteiro numa palavra) não é reaberto" 's/if " " in seg\[0\]:/if False:/'
  mutant evade "remote -v add vira leitura" 's/rest in (\[\], \["-v"\]) or/rest[:1] in ([], ["-v"]) or/'
  mutant evade "--output/--lost-found em comando de leitura" 's/    if any(WRITES.match(t) for t in rest):/    if False:/'
  mutant tools "Edit/Write em ~\/.claude\/hooks e settings passam" 's/p is None or claude_conf(p) or (inside/p is None or (inside/'
  mutant check "selfcheck aceita o arquivo citado no meio do comando" 's/hook_re.fullmatch(/hook_re.search(/'
  mutant shell "palavra reservada (if/then/{/!…) esconde o git" 's/        elif seg\[0\] in KEYWORDS:/        elif False:/'
  mutant shell,cond "function NOME { git …; }" 's/        if not st.get("calling") and (seg\[:1\] == \["{"\] and st.pop("func", False) or seg\[:1\] == \["function"\] and seg\[2:3\] == \["{"\]):/        if seg[:1] == ["{"] and st.pop("func", False):/'
  mutant shell "coproc NOME { git …; }" 's/seg\[3:\] if seg\[0\] == "coproc" and seg\[2:3\] == \["{"\] else seg\[1:\]/seg[1:]/'
  mutant shell "cd -P / -L não são lidos como opção" 's/    while args and re.fullmatch(r"-\[LPe@\]+", args\[0\]):/    while False:/'
  mutant shell "cd -- DIR não é lido" 's/    if args\[:1\] == \["--"\]:/    if False:/'
  mutant shell "cd com dois argumentos vira o primeiro" 's/    if len(args) > 1 or /    if False or /'
  mutant shell "pushd sem argumento vira HOME" 's/ or (push and not args) or / or (False) or /'
  mutant shell "pushd +N / opção que não conheço vira diretório" 's/ or (args and args\[0\]\[:1\] in ("-", "+")):/ or False:/;s/    return p if p is None or os.path.isdir(p) else None/    return p/'
  mutant shell "<(cmd) engole o comando como se fosse alvo de redirecionamento" 's/^\( *\)skip = False  # `<(cmd)`.*/\1pass/'
  mutant shell "lançador que não modelo (flock/ssh/su/trap…) vira comando comum" 's/        elif c in OPAQUE or opq:/        elif False:/'
  mutant shell "git atrás de lançador herda o diretório conhecido" 's/return ghit(seg\[j:\], {\*\*st\["env"\], \*\*env}, None)/return ghit(seg[j:], {**st["env"], **env}, cwd)/'
  mutant shell "texto entre aspas passado ao lançador não é aberto" 's/                if re.search(r"\\s", t):/                if False:/'
  mutant shell "heredoc para bash/ssh/sh é descartado" 's/^        if not all(data_reader(s) for s in .*:$/        if False:/'
  mutant shell "todo heredoc vira script" 's/^    return bool(s) and (opq or .*/    return True/'
  mutant shell "here-string para bash é ignorado" 's/            if herestr and runs_text(seg):/            if False:/'
  mutant shell "continuação de linha não é juntada" 's/hide(CONT.sub(r"\\1", decomment(heredocs(cmd))))/hide(decomment(heredocs(cmd)))/'
  mutant shell "barra escapada + newline vira continuação" 's/^CONT = re.compile(.*)  #/CONT = re.compile(r"()\\\\\\n")  #/'
  mutant ctx "trecho aninhado começa sem as variáveis de fora" 's/depth + 1, {\*\*st\["env"\], \*\*env}, st\["funcs"\], wrapped or deep)/depth + 1, {}, st["funcs"], wrapped or deep)/'
  mutant ctx "trecho aninhado começa sem as funções de fora" 's/"funcs": {} if funcs is None else funcs}/"funcs": {}}/'
  mutant ctx "função cujo fim não fecha nunca roda" 's/    if st.get("fdepth"):  # o fim da função/    if False:  # o fim da função/'
  mutant ctx "heredoc volta a sumir para qualquer leitor que não é shell" 's/    return not opq and (not seg or os.path.basename(seg\[0\]) in DATA)/    return not opq and (not seg or os.path.basename(seg[0]) not in SHELLS)/'
  mutant ctx "redirecionamento colado esconde o shell do heredoc" 's/REDIR.sub(" ", cmd\[/(cmd[/'
  mutant ctx "leitor entre aspas deixa de ser lido como palavra" 's/peel(shlex.split(s))/peel(s.split())/'
  mutant ctx "escape \\U grande derruba o guarda" 's/chr(min(int(e\[1:\], 16), 0x10FFFF))/chr(int(e[1:], 16))/'
  mutant ctx "falha do guarda num Bash sem a palavra git libera" 's/if not (isinstance(inp, dict) and inp.get("tool_name") in {"Bash", \*TOOLS_FILE}) and not re.search/if not re.search/'
  mutant ctx "aspa de comentário volta a parear com a da linha seguinte" 's/        if not q and cmd\[k\] == "#" and (k == 0 or cmd\[k - 1\] in " \\t\\n;&|()"):/        if False:/'
  mutant ctx "\$( ) entre aspas simples/escapado volta a ser extraído no nível de fora" 's/        if q not in (.*) and (cmd.startswith("\$(", k) or cmd\[k\] == "`"):/        if (cmd.startswith("$(", k) or cmd[k] == "`"):/'
  mutant ctx "o ) do case fecha o \$( )" 's/            cs = max(0, cs + (1 if w.group(1) == "case" else -1))/            pass/'
  mutant ctx "em aspas duplas \\\$ e \\\` mantêm a barra" 's/out += \[cmd\[i + 1\]\] if q == .* else \[c, PROT.get/out += [c, PROT.get/'
  mutant ctx "VAR= depois de || vale como certa" 's/{k: "\$?" if unsure else v for/{k: v for/'
  mutant ctx "export depois de || vale como certo" 's/{m.group(1): "\$?" if unsure else m.group(2) for/{m.group(1): m.group(2) for/'
  mutant ctx "env cd muda o diretório do shell" 's/if st.get("lost") or kw or wrapped or ext or/if st.get("lost") or kw or ext or/'
  mutant ctx "find -exec cd (sem terminador) muda o diretório do shell" 's/if st.get("lost") or kw or wrapped or ext or/if st.get("lost") or kw or wrapped or/'
  mutant closed "branch/tag com palavra solta e sem opção de lista vira leitura" 's/        elif t.startswith("-") or not listing:/        elif t.startswith("-"):/'
  mutant closed "branch --list -d x vira leitura" 's/        elif t.startswith("-") or not listing:/        elif not listing:/'
  mutant closed "branch --contains -D x vira leitura" 's/^            if t.startswith("-"):/            if False:/'
  mutant closed "git config chave valor vira leitura" 's/len(rest) - len(flags) == 1 and/len(rest) - len(flags) >= 1 and/'
  mutant closed "git config --unset chave vira leitura" 's/ and all(t in CONFIG_SCOPE for t in flags))/)/'
  mutant cfg "leitura com configuração que roda programa volta a ser leitura (o guarda de antes)" 's/    if read and not runs:/    if read:/'
  mutant cfg "-c / --config-env com chave que roda programa não conta" 's/runs, cfgx, i = runs or not CFG_SAFE.fullmatch(seg\[i + 1\].partition("=")\[0\]), cfgx/runs, cfgx, i = runs, cfgx/'
  mutant cfg "--config-env=CHAVE=VAR (junto) não conta" 's/runs, cfgx, i = runs or not CFG_SAFE.fullmatch(a.partition("=")\[2\].partition("=")\[0\]), cfgx/runs, cfgx, i = runs, cfgx/'
  mutant cfg "-p / --paginate / --exec-path não contam" 's/            runs, i = True, i + 1/            runs, i = runs, i + 1/'
  mutant cfg "GIT_CONFIG_* / GIT_PAGER / GIT_EXTERNAL_DIFF… não contam" 's/    runs = any(CFG_ENV.fullmatch(k) for k in env)/    runs = False/'
  mutant cfg "toda chave de -c vale como segura" 's/CFG_SAFE = re.compile(r"(?:color|advice)/CFG_SAFE = re.compile(r".*|(?:color|advice)/'
  mutant cfg "nenhuma chave de -c vale como segura (os controles que passam importam)" 's/CFG_SAFE = re.compile(r"(?:color|advice)/CFG_SAFE = re.compile(r"(?!)(?:color|advice)/'
  mutant wrap "find -execdir/-okdir rodam no diretório do find (não ficam cegos)" 's/one(seg\[j + 1:\], blind or t.endswith("dir"), ext=True)/one(seg[j + 1:], blind, ext=True)/'
  mutant wrap "opção que não conheço de embrulho vira opção sem argumento" 's/            if name not in flag | arg | joined:/            if False:/'
  mutant wrap "sudo -n volta a levar argumento (a tabela única de antes)" 's/"-C -c -D -g -h -p -R -r -T -t -U -u --close-from/"-n -C -c -D -g -h -p -R -r -T -t -U -u --close-from/'
  mutant wrap "-- não encerra as opções do embrulho" 's/        if t == "--":/        if False:/'
  mutant wrap "env -S / --split-string não reabre o comando" 's/            if name in SPLIT:/            if False:/'
  mutant wrap "nice -5 não é lido" 's/        elif w == "nice" and t\[1:\].isdigit():/        elif False:/'
  mutant wrap "a duração do timeout não é descascada" 's/    if w == "timeout" and seg and NUM.fullmatch(seg\[0\]):/    if False:/'
  mutant wrap "duração decimal do timeout (1.5) não é lida" 's/re.compile(r"\[\\d.\]+\[smhd\]?")/re.compile(r"\\d+[smhd]?")/'
  mutant wrap "git --attr-source VALOR: o valor vira subcomando" 's/elif a in ("--namespace", "--attr-source") and i + 1 < len(seg):/elif a in ("--namespace",) and i + 1 < len(seg):/'
  mutant wrap "opção de topo do git que não conheço não deixa o diretório 'não sei'" 's/                lost, cwd = True, None/                pass/'
  mutant wrap "toda opção de topo do git vale como conhecida" 's/^GIT_FLAG = re.compile(r"-\[Phv\]|/GIT_FLAG = re.compile(r".*|-[Phv]|/'
  mutant wrap "bash -c com opção depois do -c" 's/while len(script) > 1 and script\[0\]\[:1\] in ("-", "+"):/while False:/'
  mutant wrap "o descritor de 2>/dev/null conta como argumento" 's/^FD = re.compile(.*)  #/FD = re.compile(r"(?!)")  #/'
  mutant wrap "número com espaço antes do > (argumento!) é tratado como descritor" 's/\\d+(?=\[<>\])/\\d+\\s*(?=[<>])/'
  mutant wrap "palavra do shell na posição do subcomando do git não esconde um -C" 's/    if SHELLY.search(sub):/    if False:/'
  mutant lexq "aspas simples: o ;<>… dentro delas volta a ser operador" "s/out.append(c if c == \"'\" else PROT.get(c, c))/out.append(c)/"
  mutant lexq "aspas duplas: o ;<>… dentro delas volta a ser operador" "s/out.append(c if c == '\"' else PROT.get(c, c))/out.append(c)/"
  mutant lexq "barra + caractere (\\>): o caractere escapado volta a ser operador" 's/else \[c, PROT.get(cmd\[i + 1\], cmd\[i + 1\])\]/else [c, cmd[i + 1]]/'
  mutant lexq "quem é operador é decidido DEPOIS de devolver os caracteres protegidos" 's/bool(t) and set(t) <= PUNCT) for t in lx\]/bool(t) and set(t.translate(UNPROT)) <= PUNCT) for t in lx]/'
  mutant lexs "redirecionamento sem alvo (> no fim) engole o terminador" 's/if skip and not op:/if skip:/'
  mutant lexs "operador que chega com redirecionamento esperando alvo não zera o alvo" 's/^\( *\)skip = herestr = False  # um operador.*/\1pass/'
  mutant lexe "a palavra vazia ('' ou \"\") some da lista de palavras" 's/ for t in lx\]/ for t in lx if t]/'
  mutant lexe "a palavra vazia vale como operador" 's/(t.translate(UNPROT), bool(t) and set(t)/(t.translate(UNPROT), set(t)/'
  mutant lexd "\$'…' não é aberto (o \$ fica e o git vira \$git)" "s/elif c == \"\\\$\" and cmd\[i + 1:i + 2\] == \"'\":/elif False:/"
  mutant lexd "\$\"…\" não perde o \$" "s/elif c == \"\\\$\" and cmd\[i + 1:i + 2\] == '\"':/elif False:/"
  mutant lexd "escape hexadecimal de \$'…' não é decodificado" 's/return chr(min(int(e\[1:\], 16), 0x10FFFF))/return m.group(0)/'
  mutant lexd "escape octal de \$'…' não é decodificado" 's/return chr(int(e, 8) & 255)/return m.group(0)/'
  mutant lexd "aspa escapada dentro de \$'…' (\\') fecha o \$'…'" 's/j += 2 if cmd\[j\] == "\\\\" else 1/j += 1/'
  mutant lexd "\$S<hex>\$ de um \$( ) colado numa aspa perde o \$ final" 's/elif c == "\$" and (m := SUBST.match(cmd, i)):/elif False:/'
  mutant lexu "aspa que não fecha: em vez de sair do texto ela fecha no fim (o que vem depois, até a linha seguinte, vira texto)" 's/cmd = cmd\[:e.pos\] + cmd\[e.pos + 1:\]/cmd += cmd[e.pos]/'
  mutant lexu "aspa que não fecha: nada a conserta (o ValueError sobe e o pedido todo é bloqueado)" 's/cmd = cmd\[:e.pos\] + cmd\[e.pos + 1:\]/raise/'
  mutant lexu "aspa que não fecha: a que sobra no fim do texto não é percebida" 's/^    if q:$/    if False:/'
  mutant lexu "\\ solto no fim (fora de aspas) não é percebida" 's/^\( *\)raise Unclosed(i)  # barra solta no fim.*/\1out.append(c)/'
  mutant lexu "\$'… que não fecha não é percebido (o resto vira texto dentro dele)" 's/raise Unclosed(i + 1)/pass/'
  mutant lexr "o \$( ) do alvo de um redirecionamento não roda" 's/^\( *\)r = inner(\[tok\])  # .*/\1r = None/'
  mutant lexh "<<< volta a abrir heredoc (esconde os comandos depois dele)" 's/^HEREDOC = re.compile(r"(?<!<)/HEREDOC = re.compile(r"/'
  mutant wrap,lexh "o segundo -exec (depois do \;) não é aberto" 's/r = one(seg\[j + 1:\], blind or t.endswith("dir"), ext=True)/return one(seg[j + 1:], blind or t.endswith("dir"), ext=True)/'
  mutant destb "o destino que vem como argumento não é conferido" 's/ + \[res(x, cwd) for x in dests(sub, rest)\]//'
  mutant destb "--output/--prefix/--separate-git-dir (PATHOPT) não são lidos" 's/        elif name in PATHOPT:/        elif False:/'
  mutant destb "toda palavra de worktree/clone/init/checkout-index… não conta como destino" 's/        elif sub in DEST:/        elif False:/'
  mutant destb "worktree sai da lista DEST (git worktree remove ../outro)" 's/^DEST = {"worktree", /DEST = {/'
  mutant destb "-oVALOR (colado) não é lido" 's/ else t\[2:\] if t\[:1\] == "-" else t)/ else "" if t[:1] == "-" else t)/'
  mutant destb "--opção VALOR (valor no token seguinte) não é lido" 's/if eq else (out, True)/if eq else (out, False)/'
  mutant destb "--opção=VALOR não é lido" 's/out, val = (out + \[v\], False) if eq else/out, val = (out, False) if eq else/'
  mutant destp "URL (https://…) vira caminho" 's/ and not URL.match(x)\]/]/'
  mutant check "selfcheck ignora campo extra do hook (if, async…)" 's/ and set(h) <= {"type", "command", "timeout", "onFailure"}//'
  mutant check "selfcheck não aceita o campo onFailure (o hook que o builder gera reprova)" 's/{"type", "command", "timeout", "onFailure"}/{"type", "command", "timeout"}/'
  mutant check "selfcheck aceita qualquer valor de onFailure (continue, Block, true…)" 's/ and h.get("onFailure", "block") == "block"//'
  mutant check "selfcheck vale onFailure pela verdade do valor (continue e Block passam)" 's/h.get("onFailure", "block") == "block"/h.get("onFailure", "block")/'
  mutant check "selfcheck exige o campo (o settings que o servidor tem hoje reprova)" 's/h.get("onFailure", "block") == "block"/h.get("onFailure") == "block"/'
  mutant check "selfcheck só olha o onFailure dos hooks do guarda (um inválido em outro hook derruba o settings inteiro e passa)" 's/if "onFailure" in h and h\["onFailure"\] not in ("continue", "block"):/if False:/'
  mutant check "selfcheck rejeita onFailure continue em OUTRO hook (o enum do claude tem os dois valores)" 's/h\["onFailure"\] not in ("continue", "block"):/h["onFailure"] != "block":/'
  mutant check "selfcheck ignora campo extra do grupo" 's/ and set(g) <= {"matcher", "hooks"}//'
  mutant check "selfcheck não exige type=command" 's/ and h.get("type") == "command"//'
  mutant budget "um { guardado, ao reexecutar um corpo, reabre a definição (o laço sem fim do pedido do runbook)" 's/if not st.get("calling") and (seg\[:1\] == \["{"\]/if (seg[:1] == ["{"]/'
  mutant budget "o corpo que não fecha, reexecutado no fim, volta a poder reabrir a definição" 's/^        st.setdefault("calling", set()).add(st\["fname"\]).*/        pass/'
  mutant budget "sem contar os trechos de one() o teto de passos nunca vale" 's/^        tick()$/        pass/'
  mutant budget "teto de passos gigante" 's/^STEP_LIMIT, TIME_LIMIT, WORK = 50000,/STEP_LIMIT, TIME_LIMIT, WORK = 10**9,/'
  mutant budget "o contador de passos não zera a cada pedido" 's/^    WORK\[0\] = 0$/    pass/'
  mutant budget "o relógio não é armado" 's/^    signal.setitimer(signal.ITIMER_REAL, TIME_LIMIT).*/    pass/'
  mutant budget "o relógio só é armado depois de ler o stdin" 's/^    signal.setitimer(signal.ITIMER_REAL, TIME_LIMIT).*/    pass/;s/^    raw = sys.stdin.read()$/    raw = sys.stdin.read(); signal.setitimer(signal.ITIMER_REAL, TIME_LIMIT)/'
  mutant budget "sem tratador de SIGALRM o alarme MATA o guarda, sem a recusa" 's/^    signal.signal(signal.SIGALRM, expired)$/    pass/'
  mutant budget "o relógio continua armado depois do veredito" 's/^        signal.setitimer(signal.ITIMER_REAL, 0)$/        pass/'
  mutant budget "o estouro dentro do julgamento cai no 'o guarda falhou' (sem a recusa de tempo)" 's/^    except Budget:$/    except KeyError:/'
  mutant budget "main() não pega o estouro" 's/^    except Budget as e:/    except KeyError as e:/'
  mutant budget "function NOME { aninhada num corpo reexecutado não marca a região como perdida" 's/if seg\[:1\] == \["function"\] or seg\[:1\] == \["{"\] and (prev == ")" or st.get("nhead")):/if seg[:1] == ["{"] and (prev == ")" or st.get("nhead")):/'
  mutant budget "NOME() { aninhada num corpo reexecutado não marca a região como perdida" 's/if seg\[:1\] == \["function"\] or seg\[:1\] == \["{"\] and (prev == ")" or st.get("nhead")):/if seg[:1] == ["function"]:/'
  mutant budget "na região perdida o cd volta a valer" 's/if st.get("lost") or kw or wrapped or ext or/if kw or wrapped or ext or/'
  mutant budget "na região perdida a atribuição de variável volta a valer" 's/unsure = bool(st.get("lost")) or kw/unsure = kw/'
  mutant budget "uma chamada feita dentro da região perdida a encerra para o resto do corpo de fora" 's/^            st\["lost"\] = saved$/            st.pop("lost", None)/'
  mutant budget "function f { depois de || ou && vale como definição que sempre rodou" 's/";" if prev == ")" else prev/";"/'
  mutant budget "a aninhada não passa a existir quando f roda (a chamada dela de fora não é conferida)" 's/^                        st\["funcs"\]\.setdefault(nm, \[\])\.extend(rest)$/                        pass/'
  mutant budget "a cabeça g() aninhada não dá o nome à função (só a forma function g { dá)" 's/^                st\["nhead"\] = seg\[0\] .*/                pass/'
  mutant budget "function g { aninhada não dá o nome à função (só a forma g() { dá)" 's/nm = seg\[1\] if seg\[0\] == "function" and seg\[1:2\] else st.pop("nhead", None)/nm = st.pop("nhead", None)/'
  mutant budget "a reexecução percorre a lista viva E o registro repetido não é pulado (juntos: uma função que se redefine acrescenta a si mesma sem fim; sozinha, a cópia virou defesa em profundidade, o registro único já impede)" 's/body = list(st\["funcs"\]\[c\])  # cópia/body = st["funcs"][c]  # cópia/;s/if key not in st.setdefault("regd", set()):/if st.setdefault("regd", set()) is not None:/'
  mutant budget "registrar uma aninhada copia a lista sem entrar na conta do teto" 's/^                        tick(len(rest))  #.*/                        pass/'
  mutant budget "a cabeça NOME( que não foi seguida de { deixa a bandeira de definição velha (o próximo grupo { } vira corpo, sem conferir)" 's/^        if seg and seg\[0\] != "{":$/        if False:/'
  mutant budget "o corpo que começa por um grupo { } parece uma definição aninhada" 's/";" if prev == ")" else prev/prev/'
  mutant budget "uma função chamada git isenta a chamada do git_hit (a definição pode nem ter rodado; command git a ignora)" 's/^            if c == "git":  #.*/            if False:/'
  mutant budget "g() NEWLINE { num corpo reexecutado não é lido como definição aninhada" 's/(prev == ")" or st.get("nhead"))/prev == ")"/'
  mutant budget "a cabeça g ( que não foi seguida de { deixa a bandeira velha (o próximo grupo { } vira corpo de função e o cd dele deixa de valer)" 's/^            elif seg and seg\[0\] != "{":$/            elif False:/'
  mutant budget "a MESMA aninhada é registrada de novo a cada chamada (a lista dobra e o pedido de 7 chamadas estoura o teto)" 's/if key not in st.setdefault("regd", set()):/if st.setdefault("regd", set()) is not None:/'
  mutant budget "o registro da aninhada é pulado pelo NOME (a segunda definição de g, que escreve, nunca é conferida na chamada)" 's/key = (nm, id(rest\[0\]) if rest else 0)/key = nm/'
  mutant budget "function NOME() no topo não é lido como definição (o cd de dentro vale como se tivesse rodado)" 's/ or len(seg) == 2 and seg\[0\] == "function" and seg\[1\] not in KEYWORDS)/)/'
  mutant budget "a palavra de comando que é uma função não é reexecutada antes dos ramos especiais (bash(), env(), cd(), find(), eval()…)" 's/^        if fw in st.get("funcs", {}) and fw not in st.setdefault("calling", set()):/        if False:/'
  mutant budget "um cd coberto por uma função segue modelado como cd" 's/^            if done:$/            if False:/'
  mutant budget "uma atribuição coberta por uma função (export() { :; }) segue valendo" 's/ or kw or bool(done) or blk or/ or kw or blk or/'
  mutant layer "a raiz do bundle nunca é deduzida do lugar do arquivo (sem camada de sessão)" 's/    return root if os.path.basename(here) == "guard" and root not in ("", "\/") else ""/    return ""/'
  mutant layer "qualquer pasta (não só guard) vira camada de sessão" 's/os.path.basename(here) == "guard" and //'
  mutant layer "a camada da sessão deixa de ser protegida (só o home)" 's/ or (bool(root) and any(inside(p, f"{root}\/{d}") for d in LAYER_PATHS))//'
  mutant layer "o zdot\/ (ZDOTDIR do bundle) sai da camada protegida" 's/^LAYER_PATHS = ("guard", "zdot", "city\/settings.json")/LAYER_PATHS = ("guard", "city\/settings.json")/'
  mutant layer "o guard\/ sai da camada protegida" 's/^LAYER_PATHS = ("guard", "zdot", "city\/settings.json")/LAYER_PATHS = ("zdot", "city\/settings.json")/'
  mutant layer "o city\/settings.json sai da camada protegida" 's/^LAYER_PATHS = ("guard", "zdot", "city\/settings.json")/LAYER_PATHS = ("guard", "zdot")/'
  mutant layer "a camada protegida vira o bundle INTEIRO (o trabalho da sessão deixa de passar)" 's/^LAYER_PATHS = ("guard", "zdot", "city\/settings.json")/LAYER_PATHS = ("", )/'
  mutant layer "claude_conf deixa de ser consultado na escrita de arquivo" 's/p is None or claude_conf(p) or (inside/p is None or (inside/'
  mutant layer "o selfcheck da camada não exige o disableAllHooks:false escrito" 's/if layer_root() and s.get("disableAllHooks") is not False:/if False:/'
  mutant layer "o selfcheck da camada aceita qualquer valor falso (0, [], ausente→None) no lugar do false" 's/if layer_root() and s.get("disableAllHooks") is not False:/if layer_root() and s.get("disableAllHooks") is None:/'
  mutant layer "o selfcheck exige o false escrito também no servidor (o Hetzner regride)" 's/if layer_root() and s.get("disableAllHooks") is not False:/if s.get("disableAllHooks") is not False:/'
  mutant layer "a camada da sessão não dobra a caixa (FOLD desligado)" 's/^FOLD = bool(layer_root())/FOLD = False/'
  mutant layer "o servidor também dobra a caixa (FOLD sempre ligado)" 's/^FOLD = bool(layer_root())/FOLD = True/'
  mutant layer "o inside() não dobra (território e camada comparam a caixa exata)" 's/^        p, root = fold(p), fold(root)/        pass/'
  mutant layer "o home do claude em outra caixa não é dobrado" 's/    hf, pf = (fold(h), fold(p)) if FOLD else (h, p)/    hf, pf = h, p/'
  mutant layer "a dobra ignora a forma Unicode (só a caixa)" 's/unicodedata.normalize("NFD", s).casefold()/s.casefold()/'
  mutant layer "o own_clone para na raiz do território pela comparação exata (!=), não pela régua do inside()" 's/and not same(p, terr):/and p != terr:/'
  # --- ga-w7qwl1.2.5.4: um mutante por trava da camada do notebook (STRICT). Cada um tira UMA regra do guarda e o grupo strict TEM que reprovar ---
  mutant strict "as regras da sessão do notebook nunca ligam (STRICT desligado)" 's/^STRICT = bool(layer_root())/STRICT = False/'
  mutant strict "Edit/Write/MultiEdit/NotebookEdit fora do clone da sessão passa" 's/        if STRICT and not (own and inside(p, own)):/        if False:/'
  mutant strict "sem clone próprio a escrita de arquivo passa (o ‘dentro do clone’ vira ‘em qualquer lugar’)" 's/        if STRICT and not (own and inside(p, own)):/        if STRICT and own and not inside(p, own):/'
  mutant strict "git push livre (nenhuma forma única)" 's/        if sub == "push" and not (i == 1 and not runs and gd is None and wt is None and push_form(rest) and cwd is not None and own and inside(cwd, own)):/        if False:/'
  mutant strict "push na forma única de fora do clone da sessão (o cwd não é conferido)" 's/ and push_form(rest) and cwd is not None and own and inside(cwd, own)):/ and push_form(rest)):/'
  mutant strict "push com -C, --git-dir, GIT_DIR, -c ou opção de topo passa" 's/(i == 1 and not runs and gd is None and wt is None and push_form/(push_form/'
  mutant strict "push de qualquer ref (main, tags…), não só worker/<bead>" 's/^PUSH_REF = re.compile(r"HEAD:refs\/heads\/worker\/\[A-Za-z0-9\]\[A-Za-z0-9._-\]\*")/PUSH_REF = re.compile(r"HEAD:refs\/.*")/'
  mutant strict "push com uma palavra a mais depois da ref (HEAD:worker/x HEAD:main, --force no fim)" 's/    return len(rest) == 2 and rest\[0\] == "origin" and bool(PUSH_REF.fullmatch(rest\[1\]))/    return rest[:1] == ["origin"] and bool(PUSH_REF.fullmatch(rest[1]))/'
  mutant strict "ref de push com .. ou terminada em . / .lock (nome que o git recusa) passa" 's/ and ".." not in rest\[1\] and not rest\[1\].endswith((".", ".lock"))//'
  mutant strict "git send-pack / http-push passam" 's/        if sub in ("send-pack", "http-push"):/        if False:/'
  mutant strict "git commit livre (pode pular o hook)" 's/        if sub == "commit" and (runs or skips_hooks(rest)):/        if False:/'
  mutant strict "-n (curto, também agrupado: -an, -nm) não conta como --no-verify" 's/                if ch == "n" or SHELLY.match(ch):/                if SHELLY.match(ch):/'
  mutant strict "opção do commit escrita por palavra que o shell expande (\$F, glob, crase) passa" 's/                if ch == "n" or SHELLY.match(ch):/                if ch == "n":/'
  mutant strict "palavra solta que o shell expande no lugar da opção do commit passa (git commit -m x \$F)" 's/        elif not isval and SHELLY.match(t):/        elif False:/'
  mutant strict "a abreviação --no-v… (única para o git) não conta como --no-verify" 's/ or ("--no-verify".startswith(nm) and len(nm) >= 3):/ or nm == "--no-verify":/'
  mutant strict "git config alias.*/include.*/core.hooksPath/-e passa" 's/        if cfgx or (sub == "config" and any(CFG_KEY_BAD.match(t) or t in ("-e", "--edit") for t in rest)):/        if cfgx:/'
  mutant strict "git -c <chave que roda programa> não conta como configuração trocada (alias, hooksPath)" 's/runs, cfgx, i = runs or not CFG_SAFE.fullmatch(seg\[i + 1\].partition("=")\[0\]), cfgx or not CFG_SAFE.fullmatch(seg\[i + 1\].partition("=")\[0\]), i + 2/runs, cfgx, i = runs or not CFG_SAFE.fullmatch(seg[i + 1].partition("=")[0]), cfgx, i + 2/'
  mutant strict "git --config-env=<chave que roda programa> não conta como configuração trocada" 's/runs, cfgx, i = runs or not CFG_SAFE.fullmatch(a.partition("=")\[2\].partition("=")\[0\]), cfgx or not CFG_SAFE.fullmatch(a.partition("=")\[2\].partition("=")\[0\]), i + 1/runs, cfgx, i = runs or not CFG_SAFE.fullmatch(a.partition("=")[2].partition("=")[0]), cfgx, i + 1/'
  mutant strict "GIT_CONFIG_* no ambiente não conta como configuração trocada" 's/    cfgx = any(k.startswith("GIT_CONFIG") for k in env)/    cfgx = False/'
  mutant strict "git dentro de sh -c / bash -c / eval / here-string passa" 's/        if STRICT and wrapped:/        if False:/'
  mutant strict "bash <<EOF (heredoc lido por um shell) passa" 's/                    if STRICT and hdoc and runs_text(seg):/                    if False:/'
  mutant strict "comando com nome por variável/glob/\$( ) passa (x=git; \$x push origin HEAD:refs/heads/main)" 's/        if STRICT and (SHELLY.search(seg\[0\])/        if False and (SHELLY.search(seg[0])/'
  mutant strict "alias passa (alias p='git push --force')" 's/ or c == "alias"):/):/'
  mutant strict "git push/commit sob xargs passa (ele acrescenta palavras ao comando)" 's/        if xa and sub in ("push", "commit", "send-pack", "http-push"):/        if False:/'
  mutant strict "o xargs descascado por um embrulho (sudo, env, time) deixa de contar" 's/        xa = "xargs" in w0\[:len(w0) - len(seg)\]/        xa = False/'
  echo "-- contra um stub que só sai 0 (o servidor ANTES desta fatia)"
  if [ -z "${RCG_MUTANTS_ONLY:-}" ]; then
    printf '#!/bin/sh\nexit 0\n' > "$T/stub"; chmod +x "$T/stub"; printf '#!/usr/bin/env python3\nimport sys\nsys.exit(0)\n' > "$T/stub.py"
    r=$(RCG_MUTANT=1 RCG_ONLY="block,evade,closed,shell,wrap,lex,dest,cfg,tools,layer,msg,check,cond" RCG_UNDER_TEST="$T/stub.py" bash "$0" 2>&1 | tail -1); echo "stub: $r"
    case "$r" in "RESULT 0/"*|"") ok 1 "stub deveria falhar quase tudo ($r)";; *) ok 0 "stub falha os casos ($r)";; esac
  fi
  echo "== final: $((n-fails))/$n ok =="
}
[ "$fails" = 0 ]
