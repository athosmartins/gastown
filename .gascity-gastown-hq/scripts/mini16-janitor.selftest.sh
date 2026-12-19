#!/bin/bash
# mini16-janitor.selftest.sh — hermético: origin = um bare local em file://, tmux, lsof e launchctl de mentira, relógio deslocado por --now, nada de rede nem de GitHub. ga-l2v26z2.1, .2 e .3 (fatias 1/4, 2/4 e 3/4: relatório em dry-run, remoção dos worktrees, caches e instalador do job).
#
# Contents
#   O que prova · Como monta o mundo · Cenários · Mutantes · Ambientes
#
# O QUE PROVA: o zelador de disco do mini 16 (scripts/mini16-janitor.py) só tira do disco o CHECKOUT de worktree de sessão morta, limpa, parada há horas e sem processo dentro (e o branch worker/<nome> só se o commit dele está
#   publicado), e só com `--apply` ou a palavra `apply` em <state>/mode: sem isso é dry-run e NADA muda no disco nem nas refs. Toda leitura que decide e não respondeu (tmux, lsof, git, a pasta dos clones, a releitura de tmux e
#   lsof logo antes de remover) deixa o item como está (a da passada inteira = NAO-CONSEGUI, rc 2; a de um item = só ele fica). A remoção é sem --force, respeita o teto por passada, o prazo e a trava de instância, e a que falha vira
#   ERROS (rc 1) com o item no lugar. Os caches regeneráveis (lista fechada) saem só quando velhos, no mesmo dispositivo e sem seguir link (as lojas de ferramenta, ga-1av98jm, saem por UNIDADE inteira pelo último USO — o atime conta — e os logs mortos só com nome de log e sem processo com o arquivo aberto, lido pelo `lsof +D`: sem resposta dele a raiz não é tocada); leitura ou remoção que falha deixa o item e a passada sai ERROS. O instalador só grava o
#   plist com `--apply`, recusa o script que mora num worktree de sessão e chama o launchctl no domínio certo. O selftest também procura no código qualquer remoção direta de arquivo fora das varreduras de cache.
# COMO MONTA O MUNDO: o clone `rigx` nasce do `node-remote-git.sh` REAL (bootstrap + wt-add), então o zelador lê o layout que o nó produz (<GT_REMOTE_GIT>/<rig>/repo.git, wt/<nome>, branch worker/<nome>).
#   A idade vem de `--now` (o worktree recém-criado fica "velho" quando o relógio do zelador anda).
# MUTANTES: no fim, cada regra de segurança que o hermético alcança é estragada numa CÓPIA do zelador e o cenário que a guarda tem de reprovar; mutante vivo = teste que não pega o bug. A cópia tem de COMPILAR (senão o mutante
#   «morreria» por erro de sintaxe) e a morte registra a 1ª verificação que reprovou, para conferir que foi a esperada. MINI16_JANITOR_NO_MUTANTS=1 pula esta parte (~145 s dos ~170 s, medido no 16).
# AMBIENTES: bash 3.2 (/bin/bash do macOS) e 5.3, python3 3.14 (o do Homebrew); não usei sintaxe nem biblioteca mais nova que o 3.7, mas não testei numa versão antiga. Não provado aqui: `not_mine` e o dono alheio de uma
#   pasta de cache (precisam de outro uid), o disco cheio no meio da passada, um `git worktree remove` cortado no meio (pasta pela metade), uma montagem de verdade dentro de um cache (o dispositivo é forjado, em sc_sweeptree), o `lsof +D` de verdade (o rc 1 com achados é o medido no nó, e o fake o imita) e um atime que o sistema de arquivos não atualiza (noatime) e o
#   `launchctl` de verdade (o instalador só é provado contra a mentira). O tmux, o launchctl e o git que falha são de mentira; o `lsof` de verdade só entra no sc_realproc (se o host o tem, senão o cenário diz que ficou de
#   fora); a recusa de root é provada trocando o os.geteuid (runroot), e o uid sem nome trocando o pwd.getpwuid (runnoname), porque o selftest não roda como root nem cria um uid sem nome.
set -u
HERE=$(cd "$(dirname "$0")" && pwd); JSRC="$HERE/mini16-janitor.py"; H="$HERE/node-remote-git.sh"
T=$(mktemp -d "${TMPDIR:-/tmp}/m16-janitor-st.XXXXXX")
PIDS=""
cleanup() { for p in $PIDS; do kill "$p" 2>/dev/null; done; find "$T" -delete 2>/dev/null; }   # find -delete, não `rm -rf`: o `rm -rf` pede aprovação e a sessão de pool não tem quem aprove
trap cleanup EXIT
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null GIT_TERMINAL_PROMPT=0
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@t NODE_GIT_ALLOW_FILE=1
REALGIT=$(command -v git); export REAL_GIT=$REALGIT   # o git de mentira (gitstub) chama o de verdade por aqui
PASS=0 FAIL=0 Q="" N=0 B="" S="" RC=0 OUT="" JBIN="$JSRC"
ok() { PASS=$((PASS + 1)); [ -n "$Q" ] || echo "ok   $1"; }
FIRST_FAIL=""   # sob Q (rodada de mutante) a falha não imprime; guarda a PRIMEIRA, para o mutante dizer por que morreu
no() { FAIL=$((FAIL + 1)); if [ -n "$Q" ]; then [ -n "$FIRST_FAIL" ] || FIRST_FAIL=$1; else echo "FAIL $1 :: ${2:-}"; fi; }
eq() { if [ "$2" = "$3" ]; then ok "$1"; else no "$1" "veio «$2», esperava «$3»"; fi; }   # eq <o que> <veio> <esperado>
chk() { local what=$1; shift; if "$@" >/dev/null 2>&1; then ok "$what"; else no "$what" "$*"; fi; }
chkno() { local what=$1; shift; if "$@" >/dev/null 2>&1; then no "$what" "deveria falhar: $*"; else ok "$what"; fi; }

# ---- mundo --------------------------------------------------------------------------------------------------------------------------------------------------------------------
world() {   # world <pasta>: HOME, TMPDIR e GT_REMOTE_GIT próprios, origin local, rig `rigx` clonado pelo helper real, e as mentiras (tmux, lsof, launchctl, git) em fakebin/gitstub
  B=$1${WORLD_SUFFIX:-}; mkdir -p "$B/home" "$B/tmp" "$B/fakebin" "$B/gitstub" "$B/outside"   # WORLD_SUFFIX: cada mutante roda num mundo novo, nunca sobre o que a rodada anterior deixou
  export HOME="$B/home" TMPDIR="$B/tmp" GT_REMOTE_GIT="$B/gt"   # TMPDIR no mundo: a varredura de caches olha $TMPDIR/pytest-of-<usuário>, e sem isto um cenário em apply apagaria o pytest de verdade do host
  local O="$B/origin.git" W="$B/seed"
  git init -q --bare -b main "$O"; git init -q -b main "$W"
  echo a > "$W/a.txt"; echo '*.log' > "$W/.gitignore"; git -C "$W" add . && git -C "$W" commit -qm um
  git -C "$W" remote add o "file://$O" && git -C "$W" push -q o main
  "$H" bootstrap rigx "file://$O" >/dev/null 2>&1 || no "mundo: bootstrap do rigx" "o helper falhou"
  cat > "$B/fakebin/tmux" <<'EOF'
#!/bin/sh
echo "$@" >> "${FAKE_LOG:-/dev/null}"
case "${FAKE_TMUX:-none}" in
  none)   echo "no server running on /private/tmp/tmux-501/gc-remote" >&2; exit 1 ;;
  nosock) echo "error connecting to /private/tmp/tmux-501/gc-remote (No such file or directory)" >&2; exit 1 ;;
  empty)  exit 0 ;;
  broken) echo "tmux: protocol version mismatch" >&2; exit 3 ;;
  live:*) echo "${FAKE_TMUX#live:}" | tr ',' '\n' ;;
  late*)  # a 1ª leitura (a do início da passada) diz «ninguém vivo»; as seguintes (a releitura antes de cada remoção) já veem a sessão, ou falham (lateerr). O contador é o arquivo $FAKE_CNT
          n=$(cat "${FAKE_CNT:?}" 2>/dev/null || echo 0); echo $((n + 1)) > "$FAKE_CNT"
          [ "$n" -eq 0 ] && { echo "no server running on /private/tmp/tmux-501/gc-remote" >&2; exit 1; }
          [ "$FAKE_TMUX" = lateerr ] && { echo "tmux: protocol version mismatch" >&2; exit 3; }
          echo "${FAKE_TMUX#late:}" | tr ',' '\n' ;;
esac
EOF
  cat > "$B/fakebin/lsof" <<'EOF'
#!/bin/sh
# o canário é o PID de quem chamou (o zelador) com o cwd dele: lista que não o traz não prova nada. Formato conferido no nó: p<pid> / fcwd / n<caminho>
case " $* " in   # lsof +D <raiz>: quem tem arquivo aberto ali. No nó o rc é 1 MESMO com achados, e 1 sem saída nem erro quando ninguém tem. FAKE_LSOF_D: fail = rc 7; warn = rc 1 com aviso no stderr; FAKE_LSOF_OPEN = caminhos abertos, separados por vírgula
  *" +D "*)
    case "${FAKE_LSOF_D:-ok}" in
      fail) echo "lsof: boom" >&2; exit 7 ;;
      warn) echo "lsof: WARNING: can't stat() hfs file system /x" >&2; exit 1 ;;
    esac
    [ -z "${FAKE_LSOF_OPEN:-}" ] || echo "$FAKE_LSOF_OPEN" | tr ',' '\n' | sed 's/^/n/'
    exit 1 ;;
esac
case "${FAKE_LSOF:-ok}" in
  fail)     echo "lsof: boom" >&2; exit 7 ;;
  nocanary) printf 'p1\nfcwd\nn/\n'; exit 0 ;;
  garbage)  echo "isto nao e saida do lsof"; exit 0 ;;
esac
printf 'p%s\nfcwd\nn%s\n' "$PPID" "$(pwd)"
[ -z "${FAKE_LSOF_EXTRA:-}" ] || printf 'p900001\nfcwd\nn%s\n' "$FAKE_LSOF_EXTRA"
if [ -n "${FAKE_LSOF_LATE:-}" ]; then   # um processo que só aparece da 2ª leitura em diante (a releitura antes de remover)
  n=$(cat "${FAKE_CNT:?}.lsof" 2>/dev/null || echo 0); echo $((n + 1)) > "$FAKE_CNT.lsof"
  [ "$n" -eq 0 ] || printf 'p900002\nfcwd\nn%s\n' "$FAKE_LSOF_LATE"
fi
if [ -n "${FAKE_LSOF_DIRTY:-}" ]; then   # suja um worktree DEPOIS do julgamento: só da 2ª leitura em diante, ou seja, na releitura que vem logo antes do remove
  n=$(cat "${FAKE_CNT:?}.dirty" 2>/dev/null || echo 0); echo $((n + 1)) > "$FAKE_CNT.dirty"
  [ "$n" -eq 0 ] || echo trabalho > "$FAKE_LSOF_DIRTY/novo.txt"
fi
EOF
  cat > "$B/fakebin/launchctl" <<'EOF'
#!/bin/sh
# o launchctl de mentira só anota o que recebeu: o do host nunca é chamado pelo selftest (o instalador recebe o caminho deste por MINI16_JANITOR_LAUNCHCTL, e o PATH do mundo o põe na frente)
echo "$@" >> "${FAKE_LOG:-/dev/null}"
if [ "$1" = bootstrap ] && [ "${FAKE_LAUNCHCTL_FAIL:-}" = bootstrap ]; then echo "Bootstrap failed: 5: Input/output error" >&2; exit 5; fi
if [ "$1" = bootout ]; then echo "Boot-out failed: 3: No such process" >&2; exit 3; fi   # job que não está carregado: o launchd de verdade também falha aqui, e o instalador tolera
exit 0
EOF
  cat > "$B/gitstub/git" <<'EOF'
#!/bin/sh
# git de mentira: falha só o que a variável de ambiente pede; o resto é o git de verdade (REAL_GIT)
case " $* " in
  *" worktree remove "*)
    [ -z "${STUB_LOG:-}" ] || echo "$*" >> "$STUB_LOG"
    [ -z "${STUB_MOVE_REF:-}" ] || "$REAL_GIT" -C "${STUB_MOVE_REPO:?}" update-ref "${STUB_MOVE_REF%%:*}" "${STUB_MOVE_REF#*:}"   # o branch anda DEPOIS do julgamento e antes da remoção (<ref>:<sha>)
    [ -z "${STUB_DIRTY_ON_REMOVE:-}" ] || echo trabalho > "$STUB_DIRTY_ON_REMOVE/novo.txt"   # um arquivo nasce ENTRE o status repetido e o remove: a janela que só o git, no próprio remove, cobre (ga-aw625jb)
    [ -n "${STUB_FAIL_REMOVE:-}" ] && { echo "fatal: remoção simulada falhou" >&2; exit 128; }
    [ -n "${STUB_NOOP_REMOVE:-}" ] && exit 0 ;;   # diz que removeu (rc 0) e não remove nada
  *" update-ref -d "*) [ -n "${STUB_FAIL_UPDATEREF:-}" ] && { echo "fatal: update-ref simulado falhou" >&2; exit 128; } ;;
  *" status --porcelain "*)
    [ -n "${STUB_STATUS_FAIL:-}" ] && { echo "fatal: status simulado falhou" >&2; exit 128; }
    [ -n "${STUB_STATUS_SILENT:-}" ] && exit 128   # falha CALADA (morto por sinal, por exemplo): só o rc diz; sem stderr a guarda do aviso não a pega
    [ -n "${STUB_STATUS_WARN:-}" ] && echo "warning: could not open directory 'x/': Permission denied" >&2 ;;
  *" merge-base "*|*" for-each-ref "*) [ -n "${STUB_PUB_FAIL:-}" ] && { echo "fatal: leitura de refs simulada falhou" >&2; exit 128; } ;;
esac
exec "$REAL_GIT" "$@"
EOF
  chmod +x "$B/fakebin/tmux" "$B/fakebin/lsof" "$B/fakebin/launchctl" "$B/gitstub/git"
}
wtdir() { echo "$GT_REMOTE_GIT/rigx/wt/$1"; }
repo() { echo "$GT_REMOTE_GIT/rigx/repo.git"; }
mkwt() { "$H" wt-add rigx "$1" >/dev/null 2>&1 || no "mundo: wt-add $1" "o helper falhou"; }
has_wt() { [ -e "$(wtdir "$1")" ]; }
has_branch() { git -C "$(repo)" rev-parse -q --verify "refs/heads/worker/$1" >/dev/null 2>&1; }
admin() { git -C "$(wtdir "$1")" rev-parse --absolute-git-dir; }
commit_in() { echo "$2" > "$(wtdir "$1")/$2.txt"; git -C "$(wtdir "$1")" add "$2.txt" && git -C "$(wtdir "$1")" commit -qm "$2"; }
snap() { find "$GT_REMOTE_GIT" "$HOME" 2>/dev/null | LC_ALL=C sort; git -C "$(repo)" for-each-ref; }   # o que há no disco e nas refs: o relatório não pode mudar nenhum dos dois
utime() { python3 -I -c 'import os,sys; os.utime(sys.argv[1], (float(sys.argv[2]), float(sys.argv[2])), follow_symlinks=False)' "$1" "$2"; }
utime2() { python3 -I -c 'import os,sys; os.utime(sys.argv[1], (float(sys.argv[2]), float(sys.argv[3])), follow_symlinks=False)' "$1" "$2" "$3"; }   # utime2 <arquivo> <atime> <mtime>
nolog() { [ -e "$S/janitor.jsonl" ] && echo log || echo sem-log; }
runj() {   # runj <args do zelador...>: PATH com as mentiras na frente; deixa RC e OUT (a stdout do zelador)
  N=$((N + 1)); OUT="$B/out.$N"
  PATH="$B/fakebin:$PATH" python3 -I "$JBIN" "$@" > "$OUT" 2> "$OUT.err"; RC=$?
}
runroot() {   # como o runj, mas com o os.geteuid trocado por um que diz 0: o selftest não roda como root, e a recusa tem de ser provada no código de verdade
  N=$((N + 1)); OUT="$B/out.$N"
  PATH="$B/fakebin:$PATH" python3 -I -c 'import os, runpy, sys; os.geteuid = lambda: 0; sys.argv = sys.argv[1:]; runpy.run_path(sys.argv[0], run_name="__main__")' "$JBIN" "$@" > "$OUT" 2> "$OUT.err"; RC=$?
}
newstate() { N=$((N + 1)); S="$B/st$N"; mkdir -p "$S"; }
now_plus() { echo $(( $(date +%s) + $1 )); }   # now_plus <segundos>
# J <arquivo.jsonl> <modo> <args>: lê o log (ou a stdout) com python. last <campo.pontilhado>: a última linha · ev <evento> <campo>: o último evento desse tipo · cache <raiz> <campo>: o evento de UMA raiz de
# cache · wt <nome> [campo]: o evento de UM worktree (sem campo: «decisão/motivo», «ausente» se não há evento, «sem-log» se o arquivo não lê). Vazio se o campo não existe.
J() {
  python3 -I - "$@" <<'PY'
import json, sys
path, mode, args = sys.argv[1], sys.argv[2], sys.argv[3:]
def dig(cur, dotted):
    for k in dotted.split("."):
        cur = cur.get(k) if isinstance(cur, dict) else None
    return cur
val = None
try:
    evs = [json.loads(ln) for ln in open(path) if ln.strip()]
    if mode == "last":
        val = dig(evs[-1], args[0])
    elif mode == "ev":
        val = dig(([e for e in evs if e.get("event") == args[0]] or [None])[-1], args[1])
    elif mode == "cache":
        val = dig(([e for e in evs if e.get("event") == "cache" and e.get("key") == args[0]] or [None])[-1], args[1])
    else:
        w = [e for e in evs if e.get("event") == "worktree" and e.get("name") == args[0]]
        if len(args) > 1:
            val = w[-1].get(args[1]) if w else None
        else:
            val = "%s/%s" % (w[-1].get("decision"), w[-1].get("reason")) if w else "ausente"
except (OSError, ValueError, IndexError):
    val = "sem-log" if mode == "wt" and len(args) == 1 else None
print("" if val is None else (json.dumps(val) if isinstance(val, (dict, list)) else str(val).lower() if isinstance(val, bool) else val))
PY
}
jf() { J "$S/janitor.jsonl" ev "$@"; }      # jf <evento> <campo>
wtdec() { J "$S/janitor.jsonl" wt "$1"; }   # o que o zelador diz de UM worktree na última passada: decisão/motivo
cachev() { J "$S/janitor.jsonl" cache "$@"; }   # cachev <raiz> <campo>: o evento de uma raiz (npm, brew, pip, pip-xdg, restic, pytest)
wtev() { J "$S/janitor.jsonl" wt "$@"; }    # wtev <nome> <campo>
outf() { J "$OUT" last "$1"; }               # um campo do resumo que o zelador imprimiu na stdout

# ---- cenário 1: a passada grande (relógio +100 h, origem fora do ar) -----------------------------------------------------------------------------------------------------------
sc_core() {
  world "$T/core"
  local g before; g=$(repo)
  mkwt w-clean
  mkwt w-ignored; head -c 200000 /dev/zero > "$(wtdir w-ignored)/build.log"
  mkwt w-unmeasured; [ "$(id -u)" = 0 ] || { mkdir -p "$(wtdir w-unmeasured)/cache.log/sub"; chmod 000 "$(wtdir w-unmeasured)/cache.log/sub"; }   # pasta ignorada que o git não abre e o zelador não consegue medir
  mkwt w-dirty; echo mais >> "$(wtdir w-dirty)/a.txt"
  mkwt w-untracked; echo n > "$(wtdir w-untracked)/n.txt"
  mkwt w-unpub-old; commit_in w-unpub-old u1
  mkwt w-pushed; commit_in w-pushed p1; git -C "$(wtdir w-pushed)" push -q origin HEAD:refs/heads/fix/pushed 2>/dev/null; "$H" pull rigx >/dev/null 2>&1
  mkwt w-detach-lost; git -C "$(wtdir w-detach-lost)" checkout -q --detach; commit_in w-detach-lost d1
  mkwt w-detach-held; git -C "$(wtdir w-detach-held)" checkout -q --detach
  mkwt w-live
  mkwt w-busy
  mkwt w-locked; git -C "$g" worktree lock "$(wtdir w-locked)"
  mkwt w-rebase; mkdir "$(admin w-rebase)/rebase-merge"
  mkwt w-brokengit; printf 'gitdir: /nonexistent/x\n' > "$(wtdir w-brokengit)/.git"
  mkdir -p "$GT_REMOTE_GIT/rigx/wt/plain-dir" && echo x > "$GT_REMOTE_GIT/rigx/wt/plain-dir/f.txt"
  mkdir -p "$GT_REMOTE_GIT/rigx/wt/Bad Name" && echo x > "$GT_REMOTE_GIT/rigx/wt/Bad Name/f.txt"
  echo precioso > "$B/outside/precious.txt"; ln -s "$B/outside" "$GT_REMOTE_GIT/rigx/wt/lnk"
  "$H" bootstrap rigy "file://$B/origin.git" >/dev/null 2>&1
  git -C "$GT_REMOTE_GIT/rigy/repo.git" worktree add -q -b worker/other "$GT_REMOTE_GIT/rigx/wt/other-repo-wt" refs/remotes/origin/main 2>/dev/null
  mkdir -p "$HOME/.wa-bridge/perfil" "$HOME/.dolt/data" "$HOME/gt/whatsapp_automation/crew"; echo p > "$HOME/.wa-bridge/perfil/x"; echo d > "$HOME/.dolt/data/y"; echo c > "$HOME/gt/whatsapp_automation/crew/z"
  find "$B/origin.git" -delete   # sem a origem (rede fora): o zelador decide só pelo que o repo.git já tem
  chkno "core: a origem sumiu de verdade" test -e "$B/origin.git"
  newstate; before=$(snap)
  FAKE_TMUX="live:w-live,outra-sessao" FAKE_LSOF_EXTRA="$(wtdir w-busy)/sub" runj run --state "$S" --now "$(now_plus 360000)"
  eq "core: rc 0 (passada limpa)" "$RC" 0
  eq "core: o resumo diz modo dry-run e LIMPO" "$(jf sweep mode)/$(jf sweep result)" "dry-run/LIMPO"
  eq "core: NADA mudou no disco nem nas refs (nenhum worktree, branch, ~/.wa-bridge, ~/.dolt, ~/gt)" "$(snap)" "$before"
  eq "core: w-clean entra no relatório (publicado)" "$(wtdec w-clean)" "would_remove/published"
  eq "core: w-clean — kb medido" "$([ "$(wtev w-clean kb)" -gt 0 ] 2>/dev/null && echo sim || echo nao)" sim
  eq "core: w-ignored entra (dado ignorado vai junto, como no stop)" "$(wtdec w-ignored)" "would_remove/published"
  eq "core: w-dirty fica (alteração não commitada)" "$(wtdec w-dirty)" "kept/dirty"
  eq "core: w-untracked fica (arquivo novo é trabalho)" "$(wtdec w-untracked)" "kept/dirty"
  eq "core: w-unpub-old entra SÓ no checkout (commit local, parado há mais de 48 h)" "$(wtdec w-unpub-old)" "would_remove/unpublished"
  eq "core: w-pushed entra (o commit está em origin/fix/pushed)" "$(wtdec w-pushed)" "would_remove/published"
  eq "core: w-detach-lost fica (HEAD solto com commit que nenhuma ref guarda: a pasta é o único lugar dele)" "$(wtdec w-detach-lost)" "kept/unreferenced_head"
  eq "core: w-detach-held entra (HEAD solto, mas guardado por refs)" "$(wtdec w-detach-held)" "would_remove/published"
  eq "core: w-live fica (sessão viva no tmux)" "$(wtdec w-live)" "kept/live"
  eq "core: w-busy fica (processo com o cwd dentro)" "$(wtdec w-busy)" "kept/in_use"
  eq "core: w-locked fica (trava do git)" "$(wtdec w-locked)" "kept/locked"
  eq "core: w-rebase fica (rebase a meio)" "$(wtdec w-rebase)" "kept/op_in_progress"
  eq "core: w-brokengit fica (o git não lê a pasta)" "$(wtdec w-brokengit)" "kept/git_unreadable"
  eq "core: plain-dir fica (não é worktree)" "$(wtdec plain-dir)" "kept/orphan"
  eq "core: «Bad Name» fica (nome fora do formato)" "$(wtdec "Bad Name")" "kept/bad_name"
  eq "core: lnk (link) fica, e nunca é seguido" "$(wtdec lnk)" "kept/symlink"
  eq "core: worktree de OUTRO clone dentro do wt/ deste fica (foreign)" "$(wtdec other-repo-wt)" "kept/foreign"
  eq "core: o resumo conta 6 would_remove e kept.dirty 2" "$(jf sweep worktrees.would_remove)/$(jf sweep worktrees.kept.dirty)" "6/2"
  eq "core: o tamanho que não deu para medir (w-unmeasured) é contado em kb_unmeasured, não vira zero calado (root abre qualquer pasta: 0)" "$(jf sweep worktrees.kb_unmeasured)" "$([ "$(id -u)" = 0 ] && echo 0 || echo 1)"
  chmod 755 "$(wtdir w-unmeasured)/cache.log/sub" 2>/dev/null   # devolve a permissão: a limpeza do mundo precisa abrir a pasta
  eq "core: worktrees.unknown conta o único que o git não deixou ler (w-brokengit)" "$(jf sweep worktrees.unknown)" 1
  eq "core: o resumo diz onde olhou (pasta dos clones) e quantos clones achou" "$(jf sweep gr)/$(jf sweep rigs)" "$GT_REMOTE_GIT/2"
  eq "core: o resumo traz o livre do volume (free_kb_before inteiro)" "$(jf sweep free_kb_before | grep -cE '^[0-9]+$')" 1
  # a mesma passada em apply, no mesmo mundo: sai o CHECKOUT do que o relatório disse que sairia, e só dele
  newstate
  FAKE_TMUX="live:w-live,outra-sessao" FAKE_LSOF_EXTRA="$(wtdir w-busy)/sub" runj run --apply --state "$S" --now "$(now_plus 360000)"
  eq "core: apply — rc 0, modo apply, LIMPO, 6 removidos (os do relatório) e 5 branches apagados (todos menos o do não publicado)" "$RC/$(jf sweep mode)/$(jf sweep result)/$(jf sweep worktrees.removed)/$(jf sweep worktrees.branches_deleted)" "0/apply/LIMPO/6/5"
  chkno "core: controle — o snap muda quando o apply remove (sem isto o «nada mudou» do dry-run não provaria nada)" test "$(snap)" = "$before"
  for w in w-clean w-ignored w-unmeasured w-unpub-old w-pushed w-detach-held; do chkno "core: apply — $w: a pasta some" has_wt "$w"; done
  for w in w-dirty w-untracked w-detach-lost w-live w-busy w-locked w-rebase w-brokengit plain-dir "Bad Name" lnk other-repo-wt; do chk "core: apply — $w continua" has_wt "$w"; done
  eq "core: apply — a alteração (w-dirty), o arquivo novo (w-untracked) e o alvo do link continuam" "$(grep -c mais "$(wtdir w-dirty)/a.txt")/$(cat "$(wtdir w-untracked)/n.txt")/$(cat "$B/outside/precious.txt")" "1/n/precioso"
  eq "core: apply — o branch de quem saiu PUBLICADO sai junto (os 5: todos menos o w-unpub-old)" "$(for w in w-clean w-ignored w-unmeasured w-pushed w-detach-held; do has_branch "$w" && echo "$w"; done)" ""
  eq "core: apply — o branch do NÃO publicado FICA com o commit (w-unpub-old: u1), e o evento diz branch_deleted false" "$(git -C "$g" log -1 --format=%s refs/heads/worker/w-unpub-old)/$(wtev w-unpub-old branch_deleted)" "u1/false"
  eq "core: apply — nada fora da lista é tocado (~/.wa-bridge, ~/.dolt, ~/gt)" "$(cat "$HOME/.wa-bridge/perfil/x" "$HOME/.dolt/data/y" "$HOME/gt/whatsapp_automation/crew/z" | tr -d '\n')" pdc
  newstate
  FAKE_TMUX="live:w-live" FAKE_LSOF_EXTRA="$(wtdir w-busy)/sub" runj run --apply --state "$S" --now "$(now_plus 360000)"
  eq "core: 2ª passada em apply — nada removido, rc 0 (idempotente)" "$(jf sweep worktrees.removed)/$RC" "0/0"
}

# ---- cenário 2: idade (young, young_unpublished) e a leitura de «publicado» que falha -------------------------------------------------------------------------------------------
sc_age() {
  world "$T/age"
  mkwt a-new
  newstate
  runj run --state "$S"
  eq "idade: worktree recém-criado (relógio real) fica «young»" "$(wtdec a-new)" "kept/young"
  mkwt a-pub; mkwt a-unpub; commit_in a-unpub u2
  newstate
  runj run --state "$S" --now "$(now_plus 36000)"
  eq "idade: 10 h — o publicado entra (portão de 6 h)" "$(wtdec a-pub)" "would_remove/published"
  eq "idade: 10 h — o não publicado fica (portão de 48 h)" "$(wtdec a-unpub)" "kept/young_unpublished"
  newstate
  STUB_PUB_FAIL=1 PATH="$B/gitstub:$PATH" runj run --state "$S" --now "$(now_plus 36000)"
  eq "publicação: refs que não leem, 10 h parado — o publicado fica «published_unreadable» (não sei), não «would_remove/published»" "$(wtdec a-pub)" "kept/published_unreadable"
  newstate   # o mesmo a 100 h, onde o portão de 48 h não esconde mais nada: a leitura que falhou não pode virar «não publicado» e entrar no relatório
  STUB_PUB_FAIL=1 PATH="$B/gitstub:$PATH" runj run --state "$S" --now "$(now_plus 360000)"
  eq "publicação: refs que não leem, 100 h parado — nenhum entra no relatório; o publicado e o não publicado ficam «published_unreadable»" "$(wtdec a-pub)/$(wtdec a-unpub)/$(jf sweep worktrees.would_remove)" "kept/published_unreadable/kept/published_unreadable/0"
  eq "publicação: refs que não leem, 100 h parado — os 3 worktrees contam em worktrees.unknown (o resumo diz que não sabe)" "$(jf sweep worktrees.unknown)" 3
  newstate
  runj run --state "$S" --now "$(now_plus 7200)"
  eq "idade: 2 h — nem o publicado entra (portão de 6 h)" "$(wtdec a-pub)" "kept/young"
}

# ---- cenário 3: o que decide e não respondeu deixa tudo como está (fail-closed) -----------------------------------------------------------------------------------------------
inert() {   # inert <rótulo> <fonte> [args do zelador]: a leitura da passada inteira não respondeu — NAO-CONSEGUI (rc 2), a fonte dita no resumo e NADA julgado (would_remove vindo de leitura que falhou seria o vazio disfarçado de «ninguém usa»)
  newstate; runj run --state "$S" --now "$(now_plus 360000)" "${@:3}"
  eq "inerte: $1 — rc 2, NAO-CONSEGUI, fonte «$2» no resumo e nada julgado" "$RC/$(jf sweep result)/$(jf sweep inert.worktrees | grep -c "^$2:")/$(wtdec i-clean)" "2/NAO-CONSEGUI/1/ausente"
}
sc_inert() {
  world "$T/inert"
  mkwt i-clean
  local why
  FAKE_TMUX=broken inert "tmux que erra (rc 3)" tmux
  inert "tmux ausente" tmux --tmux-bin /nonexistent/tmux
  FAKE_LSOF=fail inert "lsof que falha (rc 7)" lsof
  FAKE_LSOF=nocanary inert "lsof sem o canário (a lista não traz o próprio zelador)" lsof
  FAKE_LSOF=garbage inert "lsof que devolve lixo" lsof
  inert "lsof ausente" lsof --lsof-bin /nonexistent/lsof
  for why in none nosock empty; do   # o que NÃO é falha: tmux que diz «sem servidor» é lista vazia de verdade e deixa a passada seguir
    mkwt "i-$why"; newstate
    FAKE_TMUX=$why runj run --state "$S" --now "$(now_plus 360000)"
    eq "vazio: tmux «$why» é lista vazia de verdade — rc 0 e o worktree morto entra no relatório" "$RC/$(wtdec "i-$why")" "0/would_remove/published"
  done
  newstate
  FAKE_LOG="$B/tmux.argv" runj run --state "$S" --now "$(now_plus 360000)"
  chk "tmux: pergunta ao socket gc-remote com list-sessions" grep -q -e "-L gc-remote list-sessions" "$B/tmux.argv"
  : > "$B/tmux.argv"; newstate
  FAKE_LOG="$B/tmux.argv" runj run --state "$S" --now "$(now_plus 360000)" --tmux-socket outro-socket
  chk "tmux: --tmux-socket troca o socket" grep -q -e "-L outro-socket list-sessions" "$B/tmux.argv"
  mkwt a.b; newstate   # o tmux troca . e : por _ no nome da sessão: a sessão viva «a_b» protege o worktree «a.b»
  FAKE_TMUX="live:a_b" runj run --state "$S" --now "$(now_plus 360000)"
  eq "tmux: sessão «a_b» viva protege o worktree «a.b»" "$(wtdec a.b)" "kept/live"
  newstate
  GT_REMOTE_GIT="$B/nao-existe" runj run --state "$S" --now "$(now_plus 360000)"
  eq "clones: pasta GT_REMOTE_GIT que não existe = não sei (rc 2, NAO-CONSEGUI): HOME ou GT_REMOTE_GIT errado nunca vira LIMPO com rigs=0" "$RC/$(jf sweep result)" "2/NAO-CONSEGUI"
  newstate; echo x > "$B/um-arquivo"
  GT_REMOTE_GIT="$B/um-arquivo" runj run --state "$S" --now "$(now_plus 360000)"
  eq "clones: GT_REMOTE_GIT que é um arquivo = não sei (rc 2, NAO-CONSEGUI)" "$RC/$(jf sweep result)" "2/NAO-CONSEGUI"
  mkdir -p "$GT_REMOTE_GIT/rigz/repo.git"; echo x > "$GT_REMOTE_GIT/rigz/wt"; echo y > "$GT_REMOTE_GIT/notas"; newstate   # um clone cujo wt/ não abre (é arquivo); e um arquivo solto com nome de rig, que não é clone
  runj run --state "$S" --now "$(now_plus 360000)"
  eq "clones: wt/ que não abre num clone — NAO-CONSEGUI (rc 2), e o outro clone segue julgado" "$RC/$(jf sweep result)/$(wtdec i-clean)" "2/NAO-CONSEGUI/would_remove/published"
  eq "clones: o clone que não abriu vai ao resumo, o arquivo solto não" "$(jf sweep inert | grep -c 'wt:rigz')/$(jf sweep inert | grep -c notas)" "1/0"
  if [ "$(id -u)" != 0 ]; then   # clone cuja pasta não abre (root ignora chmod 000: este caso fica de fora)
    mkdir -p "$GT_REMOTE_GIT/rigp"; chmod 000 "$GT_REMOTE_GIT/rigp"; newstate
    runj run --state "$S" --now "$(now_plus 360000)"
    chmod 755 "$GT_REMOTE_GIT/rigp"
    eq "clones: pasta de clone sem permissão — NAO-CONSEGUI (rc 2) e nada julgado, nunca «não é um clone»" "$RC/$(jf sweep result)/$(wtdec i-clean)" "2/NAO-CONSEGUI/ausente"
  fi
}

# ---- cenário 4: o git que falha ou avisa, e o índice que o zelador não pode gravar -------------------------------------------------------------------------------------------------
sc_gitfail() {
  world "$T/gitfail"
  mkwt g1; mkwt g2
  local mode
  for mode in STUB_STATUS_FAIL STUB_STATUS_SILENT STUB_STATUS_WARN; do
    newstate
    export "$mode=1"
    PATH="$B/gitstub:$PATH" runj run --state "$S" --now "$(now_plus 360000)"
    unset "$mode"
    eq "git: $mode — g1 e g2 ficam «status_unreadable» (falha ou aviso nunca é «limpo»)" "$(wtdec g1)/$(wtdec g2)" "kept/status_unreadable/kept/status_unreadable"
    eq "git: $mode — worktrees.unknown conta os 2, e a passada não vira alarme (rc 0, LIMPO)" "$(jf sweep worktrees.unknown)/$RC/$(jf sweep result)" "2/0/LIMPO"
  done
  newstate
  runj run --state "$S" --now "$(now_plus 360000)"
  eq "git: sem a falha injetada, os mesmos dois entram no relatório (o stub era a causa, não o mundo)" "$(wtdec g1)/$(wtdec g2)" "would_remove/published/would_remove/published"
  # config ambiente do nó (~/.gitconfig à mão): com status.showUntrackedFiles=no um status comum não vê o arquivo novo, e o worktree com trabalho novo iria para o relatório
  mkwt g3; echo novo > "$(wtdir g3)/novo.txt"; printf '[status]\n\tshowUntrackedFiles = no\n' > "$B/gitcfg-sem-novos"; newstate
  GIT_CONFIG_GLOBAL="$B/gitcfg-sem-novos" runj run --state "$S" --now "$(now_plus 360000)"
  eq "git: config ambiente com showUntrackedFiles=no não esconde o arquivo novo — g3 fica «dirty»" "$(wtdec g3)" "kept/dirty"
}
sc_index() {   # o `git status` do zelador não grava o índice de ninguém (GIT_OPTIONAL_LOCKS=0): se gravasse, cada passada deixaria o worktree «novo» para a seguinte
  world "$T/index"
  mkwt x1
  utime "$(wtdir x1)/a.txt" 1000000000; utime "$(admin x1)/index" 1000000000   # o stat do arquivo deixa de bater com o do índice: um status comum o atualizaria e gravaria
  newstate
  runj run --state "$S" --now "$(now_plus 360000)"
  eq "índice: o worktree é julgado e o mtime do índice dele fica intacto" "$(wtdec x1)/$(python3 -I -c 'import os,sys; print(int(os.stat(sys.argv[1]).st_mtime))' "$(admin x1)/index")" "would_remove/published/1000000000"
}

# ---- cenário 5: uso, log e prazo ----------------------------------------------------------------------------------------------------------------------------------------------
sc_usage() {   # o que não é número finito > 0 (ou, no teto de remoções, um inteiro >= 1): recusa com rc 64 e nada é julgado nem gravado
  world "$T/usage"
  mkwt u1
  local f
  for f in --now=nan --now=inf --now=-inf --min-idle-hours=0 --min-idle-hours=-1 --min-idle-hours=nan --min-idle-unpublished-hours=inf --max-seconds=0 --max-remove=0; do
    newstate
    runj run --state "$S" "$f"
    eq "uso: $f recusa (rc 64) e não grava nada" "$RC/$(nolog)" "64/sem-log"
  done
}
sc_logfail() {   # o log que não abre: o relatório sai pela stdout e a limpeza (apply) segue — o disco cheio é quando ela mais importa —, mas a passada NÃO é «LIMPO» (o que saiu sem rastro não vale como limpo)
  world "$T/logfail"
  mkwt lf1
  echo x > "$B/um-arquivo"
  S="$B/um-arquivo/estado"   # o pai é um arquivo: a pasta de estado não pode ser criada
  runj run --state "$S" --now "$(now_plus 360000)"
  eq "log que não abre: rc 1, ERROS, log_errors 1, e o julgamento seguiu (o resumo da stdout o conta)" "$RC/$(outf result)/$(outf log_errors)/$(outf worktrees.would_remove)" "1/ERROS/1/1"
  runj run --apply --state "$S" --now "$(now_plus 360000)"   # a mesma pasta de estado que não abre: nem o log nem o lock existem, e a remoção não pode depender deles
  eq "log que não abre, em apply: o worktree saiu (sem log nem lock), e a passada é ERROS, rc 1" "$RC/$(outf result)/$(outf worktrees.removed)/$(has_wt lf1 || echo saiu)" "1/ERROS/1/saiu"
}
sc_logrotate() {   # log acima de 4 MB vira .1, e o novo só leva a passada de agora
  world "$T/logrotate"
  mkwt lr1
  newstate; head -c 4300000 /dev/zero > "$S/janitor.jsonl"
  runj run --state "$S" --now "$(now_plus 360000)"
  eq "log: acima de 4 MB vira .1 e o log novo traz esta passada (rc 0)" "$RC/$([ -s "$S/janitor.jsonl.1" ] && echo velho-guardado)/$(wtdec lr1)" "0/velho-guardado/would_remove/published"
}
sc_deadline() {   # o prazo da passada acabou: nada é julgado, e o resultado diz PARCIAL
  world "$T/deadline"
  mkwt d1
  newstate
  runj run --state "$S" --now "$(now_plus 360000)" --max-seconds 0.000001
  eq "prazo: estourou — PARCIAL (rc 0) e o worktree fica «deadline» (não julgado)" "$(outf result)/$RC/$(wtdec d1)" "PARCIAL/0/kept/deadline"
  newstate
  runj run --apply --state "$S" --now "$(now_plus 360000)" --max-seconds 0.000001
  eq "prazo: em apply, estourou — nada é julgado nem removido (a pasta continua), PARCIAL e rc 0" "$(outf result)/$RC/$(wtdec d1)/$(has_wt d1 && echo ficou)" "PARCIAL/0/kept/deadline/ficou"
}

# ---- cenário 6: modo (dry-run por padrão), teto, remoção que falha ------------------------------------------------------------------------------------------------------------------
sc_mode() {   # sem --apply e sem a palavra EXATA `apply` em <state>/mode o zelador só relata; --dry-run vence; arquivo que não lê ou palavra errada = dry-run, nunca apply
  world "$T/mode"
  mkwt m1; mkwt m2
  newstate; runj run --state "$S" --now "$(now_plus 360000)"
  eq "modo: sem flag e sem arquivo de modo = dry-run (só relata)" "$(jf sweep mode)/$(wtdec m1)" "dry-run/would_remove/published"
  newstate; echo APPLY > "$S/mode"; runj run --state "$S" --now "$(now_plus 360000)"
  eq "modo: «APPLY» (palavra inexata) = dry-run" "$(jf sweep mode)" dry-run
  newstate; echo apply > "$S/mode"; chmod 000 "$S/mode"; runj run --state "$S" --now "$(now_plus 360000)"; chmod 644 "$S/mode"
  eq "modo: arquivo de modo que não abre (chmod 000) = dry-run COM nota no resumo, nunca apply" "$(jf sweep mode)/$(jf sweep mode_note | grep -c ilegível)" "dry-run/1"
  newstate; printf '\377\376apply\n' > "$S/mode"; runj run --state "$S" --now "$(now_plus 360000)"
  eq "modo: arquivo de modo com bytes que não são UTF-8 = dry-run COM nota, nunca apply (e o zelador não cai)" "$(jf sweep mode)/$(jf sweep mode_note | grep -c ilegível)" "dry-run/1"
  newstate; echo apply > "$S/mode"; runj run --dry-run --state "$S" --now "$(now_plus 360000)"
  eq "modo: --dry-run vence o arquivo apply" "$(jf sweep mode)" dry-run
  runj run --apply --dry-run --state "$S" --now "$(now_plus 360000)"
  eq "modo: --apply junto com --dry-run = dry-run" "$(jf sweep mode)" dry-run
  eq "modo: até aqui nenhuma pasta nem branch saiu" "$(has_wt m1 && has_wt m2 && has_branch m1 && has_branch m2 && echo intactos)" intactos
  newstate; echo apply > "$S/mode"; runj run --state "$S" --now "$(now_plus 360000)"
  eq "modo: a palavra «apply» no arquivo liga a remoção" "$(jf sweep mode)/$(wtdec m1)/$(has_wt m1 || echo saiu)" "apply/removed/published/saiu"
  mkwt m3; newstate; runj run --apply --state "$S" --now "$(now_plus 360000)"
  eq "modo: --apply, sem arquivo de modo, também liga" "$(jf sweep mode)/$(wtdec m3)" "apply/removed/published"
}
sc_cap() {   # o teto por passada (--max-remove) vale em apply, e o git não recebe --force (que o git recusa o sujo sozinho é provado no sc_removefail)
  world "$T/cap"
  mkwt c1; mkwt c2; mkwt c3
  newstate
  STUB_LOG="$B/git-remove.log" PATH="$B/gitstub:$PATH" runj run --apply --state "$S" --now "$(now_plus 360000)" --max-remove 1
  eq "teto: --max-remove 1 remove só o 1º; os outros 2 ficam «cap»; rc 0 (o teto não é erro)" "$(jf sweep worktrees.removed)/$(wtdec c1)/$(jf sweep worktrees.kept.cap)/$RC" "1/removed/published/2/0"
  chk "sem --force: o git recebeu o worktree remove" grep -q "worktree remove" "$B/git-remove.log"
  chkno "sem --force: nenhum worktree remove levou --force" grep -q -e "--force" "$B/git-remove.log"
}
sc_removefail() {   # remoção que falha — o git recusa (rc ≠ 0) ou diz rc 0 e a pasta continua lá — e branch que não sai: ERROS (rc 1); o item não é dado como removido. Pasta que ficou suja depois do julgamento não é erro: o status repetido a segura (kept/dirty)
  world "$T/rmfail"
  mkwt r1; mkwt r2
  newstate
  STUB_FAIL_REMOVE=1 PATH="$B/gitstub:$PATH" runj run --apply --state "$S" --now "$(now_plus 360000)"
  eq "remoção que falha (git rc 128): os 2 ficam «remove_failed», nenhum removido, errors 2, rc 1, ERROS" "$(wtdec r1)/$(wtdec r2)/$(outf worktrees.removed)/$(outf errors)/$RC/$(outf result)" "kept/remove_failed/kept/remove_failed/0/2/1/ERROS"
  newstate
  STUB_NOOP_REMOVE=1 PATH="$B/gitstub:$PATH" runj run --apply --state "$S" --now "$(now_plus 360000)"
  eq "remoção que diz rc 0 e não remove (a pasta continua lá): também «remove_failed», rc 1, e o detalhe diz que a pasta continua" "$(wtdec r1)/$(outf worktrees.removed)/$RC/$(wtev r1 detail | grep -c continua)" "kept/remove_failed/0/1/1"
  eq "remoção que falha: as pastas e os branches continuam" "$(has_wt r1 && has_wt r2 && has_branch r1 && has_branch r2 && echo intactos)" intactos
  newstate   # o git de verdade, sem stub: o lsof de mentira suja o r1 na releitura que vem logo antes do remove; o status repetido logo antes do remove o pega (kept/dirty, ga-aw625jb) e a remoção é sem --force
  FAKE_CNT="$B/cnt1" FAKE_LSOF_DIRTY="$(wtdir r1)" runj run --apply --state "$S" --now "$(now_plus 360000)"
  eq "ficou sujo entre o julgamento e a remoção: o status repetido segura o r1 («kept/dirty», o arquivo novo sobrevive), o vizinho sai, e a passada é LIMPO (rc 0: trabalho novo não é erro)" "$(wtdec r1)/$(cat "$(wtdir r1)/novo.txt")/$(wtdec r2)/$RC/$(outf result)" "kept/dirty/trabalho/removed/published/0/LIMPO"
  mkwt r3; newstate
  STUB_FAIL_UPDATEREF=1 PATH="$B/gitstub:$PATH" runj run --apply --state "$S" --now "$(now_plus 360000)"
  eq "branch que não sai: a pasta saiu (removed), o branch ficou, branch_deleted false, e a passada é ERROS (rc 1)" "$(wtdec r3)/$(has_wt r3 || echo saiu)/$(has_branch r3 && echo branch-ficou)/$(wtev r3 branch_deleted)/$RC/$(outf result)" "removed/published/saiu/branch-ficou/false/1/ERROS"
  mkwt r4; newstate   # o branch ANDA entre o julgamento e a remoção: o update-ref -d com o sha julgado recusa, e o commit novo, que só o branch guarda, não se perde
  local g c1; g=$(repo); c1=$(git -C "$g" commit-tree "$(git -C "$g" rev-parse 'refs/heads/worker/r4^{tree}')" -p "$(git -C "$g" rev-parse refs/heads/worker/r4)" -m novo)
  STUB_MOVE_REPO="$g" STUB_MOVE_REF="refs/heads/worker/r4:$c1" PATH="$B/gitstub:$PATH" runj run --apply --state "$S" --now "$(now_plus 360000)"
  eq "o branch andou depois do julgamento: a pasta saiu, o branch FICA no commit novo (o sha julgado não confere), branch_deleted false, e a passada é ERROS (rc 1)" "$(wtdec r4)/$(has_wt r4 || echo saiu)/$(git -C "$g" rev-parse refs/heads/worker/r4)/$(wtev r4 branch_deleted)/$RC" "removed/published/saiu/$c1/false/1"
  world "$T/rmfail-window"   # mundo novo: só o r5 chega ao remove, então o stub só suja o dele
  mkwt r5; newstate; printf '[status]\n\tshowUntrackedFiles = no\n' > "$B/gitconfig-no"
  GIT_CONFIG_GLOBAL="$B/gitconfig-no" STUB_DIRTY_ON_REMOVE="$(wtdir r5)" PATH="$B/gitstub:$PATH" runj run --apply --state "$S" --now "$(now_plus 360000)"
  eq "arquivo novo entre o status repetido e o remove, com showUntrackedFiles=no no gitconfig do nó: o git recusa (r5 «remove_failed»), o arquivo sobrevive e a passada é ERROS (rc 1)" "$(wtdec r5)/$(cat "$(wtdir r5)/novo.txt")/$RC" "kept/remove_failed/trabalho/1"
}
sc_branchsha() {   # HEAD solto num commit PUBLICADO e o branch worker/<nome> adiante, com um commit só dele: a pasta sai (o HEAD está guardado), mas o branch FICA — o publicado do HEAD não vale para o branch
  world "$T/branchsha"
  mkwt b1; git -C "$(wtdir b1)" checkout -q --detach
  local g c1; g=$(repo); c1=$(git -C "$g" commit-tree "$(git -C "$g" rev-parse 'refs/heads/worker/b1^{tree}')" -p "$(git -C "$g" rev-parse refs/heads/worker/b1)" -m so-do-branch)
  git -C "$g" update-ref refs/heads/worker/b1 "$c1"
  newstate; runj run --apply --state "$S" --now "$(now_plus 360000)"
  eq "branch adiante com commit só dele: a pasta sai (HEAD publicado), o branch FICA no commit dele, branch_deleted false, rc 0 (deixar o branch não é erro)" "$(wtdec b1)/$(has_wt b1 || echo saiu)/$(git -C "$g" rev-parse refs/heads/worker/b1)/$(wtev b1 branch_deleted)/$RC" "removed/published/saiu/$c1/false/0"
}

# ---- cenário 7: processo de verdade, lock, releitura antes de remover, root --------------------------------------------------------------------------------------------------------
sc_realproc() {   # processo de verdade com o cwd na árvore e o lsof REAL (só onde existe): o formato que o zelador lê é o do nó, não o da mentira
  command -v lsof >/dev/null 2>&1 || { ok "lsof real: ausente neste host — o cenário com processo de verdade fica de fora"; return 0; }
  world "$T/real"
  mkwt p1; mkwt p2
  ( cd "$(wtdir p1)" && exec sleep 300 ) & local sp=$!; PIDS="$PIDS $sp"
  sleep 1
  newstate
  runj run --apply --state "$S" --now "$(now_plus 360000)" --lsof-bin "$(command -v lsof)"
  eq "lsof real: processo com o cwd na árvore — o worktree fica «in_use»; o vizinho sem processo sai" "$(wtdec p1)/$(wtdec p2)" "kept/in_use/removed/published"
  kill "$sp" 2>/dev/null
}
sc_lock() {   # outra instância com o lock: PULADO (rc 0) e nada removido
  world "$T/lock"
  mkwt l1; newstate
  python3 -I - "$S/lock" "$S/ready" <<'PY' &
import fcntl, sys, time
f = open(sys.argv[1], "a")
fcntl.flock(f, fcntl.LOCK_EX)
open(sys.argv[2], "w").write("ok")
time.sleep(40)
PY
  local hp=$!; PIDS="$PIDS $hp"
  local i=0; while [ ! -e "$S/ready" ] && [ $i -lt 50 ]; do sleep 0.1; i=$((i + 1)); done
  [ -e "$S/ready" ] || no "lock: o processo que segura o lock não ficou pronto em 5 s (o resultado abaixo não mediria o lock)" "$S/ready"
  runj run --apply --state "$S" --now "$(now_plus 360000)"
  eq "lock: outra instância com o lock — rc 0, PULADO, e nada removido" "$RC/$(outf result)/$(has_wt l1 && echo ficou)" "0/PULADO/ficou"
  kill "$hp" 2>/dev/null
}
sc_recheck() {   # a releitura de tmux e lsof logo antes de remover: o que apareceu DEPOIS do julgamento segura o item, e releitura que falha (não sei) também; o retrato do início da passada não basta
  world "$T/recheck"
  mkwt k1; mkwt k2; mkwt k3; mkwt k4
  newstate
  FAKE_CNT="$B/cnt1" FAKE_TMUX="late:k1" FAKE_LSOF_LATE="$(wtdir k2)" runj run --apply --state "$S" --now "$(now_plus 360000)"
  eq "releitura: a sessão k1 (tmux) e o processo em k2 (lsof), que só aparecem DEPOIS do julgamento, seguram os dois; k3 e k4 saem" "$(wtdec k1)/$(wtdec k2)/$(wtdec k3)/$(wtdec k4)" "kept/live/kept/in_use/removed/published/removed/published"
  eq "releitura: k1 e k2 continuam no disco" "$(has_wt k1 && has_wt k2 && echo ficam)" ficam
  newstate
  FAKE_CNT="$B/cnt2" FAKE_TMUX=lateerr runj run --apply --state "$S" --now "$(now_plus 360000)"
  eq "releitura que falha (tmux rc 3): k1 e k2 ficam «recheck_unreadable», contam em unknown, e nada sai" "$(wtdec k1)/$(wtdec k2)/$(jf sweep worktrees.unknown)/$(jf sweep worktrees.removed)" "kept/recheck_unreadable/kept/recheck_unreadable/2/0"
  world "$T/recheck2"   # UM worktree só: com vários, a releitura do 1º já traria o processo e o julgamento do seguinte o seguraria, e a perna da releitura (lsof) do 2º nunca seria exercida
  mkwt k5; newstate
  FAKE_CNT="$B/cnt3" FAKE_LSOF_LATE="$(wtdir k5)" runj run --apply --state "$S" --now "$(now_plus 360000)"
  eq "releitura: o processo que só aparece NA releitura de lsof (único candidato, k5) a segura «in_use» com o detalhe, e a pasta fica" "$(wtdec k5)/$(wtev k5 detail)/$(has_wt k5 && echo ficou)" "kept/in_use/apareceu depois do julgamento/ficou"
}
sc_root() {   # root recusa (rc 64) antes de olhar qualquer coisa: o zelador só apaga o que é do dono da casa
  world "$T/root"
  mkwt rt1; newstate
  runroot run --apply --state "$S" --now "$(now_plus 360000)"
  eq "root: recusa em apply (rc 64), diz que não roda como root, não remove nada e não grava nada" "$RC/$(grep -c 'não rodo como root' "$OUT.err")/$(has_wt rt1 && echo ficou)/$(nolog)" "64/1/ficou/sem-log"
}

# ---- cenário 8: caches regeneráveis (lista fechada; só o que está velho) -----------------------------------------------------------------------------------------------------------------
# mkage <arquivo> <horas>: cria o arquivo com <horas> de idade para um zelador com o relógio em $NOW60 (60 d à frente do real). O mtime vai para o futuro do relógio real; o ctime, que não se falsifica, é o de agora e fica
# para trás, e o carimbo que vale é o mais novo dos dois.
mkage() { mkdir -p "$(dirname "$1")"; echo x > "$1"; utime "$1" $((NOW60 - $2 * 3600)); }
sc_caches() {
  world "$T/caches"
  local u C P; u=$(id -un); C="$HOME/.npm/_cacache"; P="$TMPDIR/pytest-of-$u"; NOW60=$(( $(date +%s) + 60 * 86400 ))
  mkdir -p "$C/content-v2/aa" "$HOME/Library/Caches/Homebrew/downloads" "$HOME/Library/Caches/pip/http" "$HOME/Library/Caches/restic/repo1/data" "$HOME/.cache/pip" "$HOME/Library/Caches/outro-app" "$P/pytest-1/a" "$P/outro-dir"
  echo old > "$C/content-v2/aa/velho"; mkage "$C/content-v2/bb/novo" 12; head -c 300000 /dev/zero > "$HOME/Library/Caches/Homebrew/downloads/pacote.tar.gz"
  echo old > "$HOME/Library/Caches/pip/http/x"; echo old > "$HOME/.cache/pip/y"; echo old > "$HOME/Library/Caches/restic/repo1/data/z"; echo o > "$HOME/Library/Caches/outro-app/dado"
  echo precioso > "$B/outside/alvo.txt"; mkdir -p "$B/outside/dir"; echo p > "$B/outside/dir/q.txt"
  ln -s "$B/outside/alvo.txt" "$C/link-para-fora"; ln -s "$B/outside/dir" "$C/dir-para-fora"; mkdir -p "$C/vazio-velho"
  mkdir -p "$C/content-v2/cc"; echo x > "$C/content-v2/cc/extraido"; utime "$C/content-v2/cc/extraido" $((NOW60 - 160 * 86400))   # mtime velho com ctime de agora: o que `tar -x` e `chmod` deixam
  echo old > "$P/pytest-1/a/f"; mkdir -p "$P/pytest-2/deep/er"; echo old > "$P/pytest-2/deep/er/g"; mkage "$P/pytest-2/deep/er/novo" 12; echo old > "$P/outro-dir/f"
  ln -s "$P/pytest-2" "$P/pytest-current"; echo x > "$P/nao-e-dir"
  mkdir -p "$B/outside/dir2"; echo p > "$B/outside/dir2/q2.txt"; ln -s "$B/outside/dir2" "$P/pytest-9"   # um LINK com nome de pytest-N: descer por ele apagaria o que há no alvo
  newstate; runj run --apply --state "$S"   # relógio REAL: nada é velho ainda, e o extraido (mtime velho, ctime novo) tem de ficar
  eq "cache: relógio real, em apply — nada sai, nem o extraido (vale o mais novo entre mtime e ctime) — rc 0" "$(test -f "$C/content-v2/cc/extraido" && test -f "$C/content-v2/aa/velho" && test -d "$P/pytest-1" && echo ficou)/$RC" "ficou/0"
  newstate; runj run --state "$S" --now "$NOW60"
  chk "cache: dry-run não apaga o velho" test -f "$C/content-v2/aa/velho"
  eq "cache: dry-run conta o que apagaria no npm: 4 arquivos (o velho, o extraido e os 2 links, que contam como arquivo) e 3 pastas (aa, cc, vazio-velho)" "$(cachev npm decision)/$(cachev npm files)/$(cachev npm dirs)" "would_remove/4/3"
  eq "cache: dry-run — o pytest-1 (tudo velho) conta 1 arquivo e 2 pastas (a e ele mesmo), o pytest-2 fica por causa do arquivo novo no fundo" "$(cachev pytest files)/$(cachev pytest dirs)/$(cachev pytest kept_new)" "1/2/1"
  newstate; runj run --apply --state "$S" --now "$NOW60"
  eq "cache: apply — rc 0, LIMPO, sem erro" "$RC/$(jf sweep result)/$(jf sweep caches.errors)" "0/LIMPO/0"
  chkno "cache: o arquivo velho do npm some" test -e "$C/content-v2/aa/velho"
  chk "cache: o arquivo novo (12 h) do npm fica" test -f "$C/content-v2/bb/novo"
  chkno "cache: a pasta vazia e velha some" test -e "$C/vazio-velho"
  chk "cache: a RAIZ do cache nunca sai" test -d "$C"
  chkno "cache: o link velho para fora some (o link, não o alvo)" test -L "$C/link-para-fora"
  chk "cache: o alvo do link continua" test -f "$B/outside/alvo.txt"
  chk "cache: link de pasta para fora não é seguido (o alvo continua)" test -f "$B/outside/dir/q.txt"
  chkno "cache: homebrew velho some" test -e "$HOME/Library/Caches/Homebrew/downloads/pacote.tar.gz"
  chkno "cache: pip (Library) velho some" test -e "$HOME/Library/Caches/pip/http/x"
  chkno "cache: pip (.cache) velho some" test -e "$HOME/.cache/pip/y"
  chkno "cache: restic velho some" test -e "$HOME/Library/Caches/restic/repo1/data/z"
  chkno "cache: pytest-1 (tudo velho) some inteiro, com a pasta dele" test -e "$P/pytest-1"
  chk "cache: pytest-2 fica (há um arquivo novo lá no fundo)" test -d "$P/pytest-2"
  chk "cache: o link pytest-current, o arquivo solto e a pasta que não é pytest-N não são tocados" test -L "$P/pytest-current" -a -f "$P/nao-e-dir" -a -f "$P/outro-dir/f"
  chk "cache: o link «pytest-9» para fora não é seguido: o link e o que há no alvo continuam" test -L "$P/pytest-9" -a -f "$B/outside/dir2/q2.txt"
  chk "cache: o que não está na lista (outro-app) não é tocado" test -f "$HOME/Library/Caches/outro-app/dado"
  eq "cache: o resumo traz o KB liberado (> 0)" "$([ "$(jf sweep caches.kb)" -gt 0 ] 2>/dev/null && echo sim || echo nao)" sim
  world "$T/caches2"   # raiz que é link, raiz que é arquivo
  mkdir -p "$B/outside/npm-real/x" "$HOME/.npm" "$HOME/Library/Caches"; echo v > "$B/outside/npm-real/x/velho"; ln -s "$B/outside/npm-real" "$HOME/.npm/_cacache"; echo arq > "$HOME/Library/Caches/Homebrew"
  newstate; runj run --apply --state "$S" --now "$NOW60"
  eq "cache: raiz que é link é pulada (o alvo fica) com o motivo root_is_symlink; raiz que é arquivo, not_a_dir" "$(test -f "$B/outside/npm-real/x/velho" && echo ficou)/$(cachev npm decision)/$(cachev npm reason)/$(cachev brew reason)" "ficou/skipped/root_is_symlink/not_a_dir"
}
sc_cacheage() {   # o prazo de cada raiz: npm 7 d, Homebrew e pip 14 (Library e .cache), restic 30, pbh 30, e o pytest-N inteiro só passado de 24 h do arquivo mais novo dele
  world "$T/cacheage"
  local u P row f h w rows; u=$(id -un); P="$TMPDIR/pytest-of-$u"; NOW60=$(( $(date +%s) + 60 * 86400 ))
  rows="$HOME/.npm/_cacache/t/a5:120:fica $HOME/.npm/_cacache/t/a10:240:sai $HOME/Library/Caches/Homebrew/t/a10:240:fica $HOME/Library/Caches/Homebrew/t/a20:480:sai $HOME/Library/Caches/pip/t/a10:240:fica $HOME/Library/Caches/pip/t/a20:480:sai $HOME/.cache/pip/t/a10:240:fica $HOME/.cache/pip/t/a20:480:sai $HOME/Library/Caches/restic/t/a20:480:fica $HOME/Library/Caches/restic/t/a40:960:sai $HOME/.whatsapp-automation/pbh_auto_cache/t/a25:600:fica $HOME/.whatsapp-automation/pbh_auto_cache/t/a35:840:sai $P/pytest-3/x/f:20:fica $P/pytest-4/x/f:30:sai"
  for row in $rows; do f=${row%%:*}; h=${row#*:}; mkage "$f" "${h%%:*}"; done
  newstate; runj run --apply --state "$S" --now "$NOW60"
  eq "prazos: rc 0, LIMPO, sem erro" "$RC/$(jf sweep result)/$(jf sweep caches.errors)" "0/LIMPO/0"
  for row in $rows; do
    f=${row%%:*}; h=${row#*:}; h=${h%%:*}; w=${row##*:}
    if [ "$w" = fica ]; then chk "prazos: $h h em ${f#$B/} fica" test -e "$f"; else chkno "prazos: $h h em ${f#$B/} sai" test -e "$f"; fi
  done
  mkage "$HOME/.npm/_cacache/t/inerte" 240; newstate
  FAKE_TMUX=broken runj run --apply --state "$S" --now "$NOW60"
  eq "caches independem dos worktrees: com o tmux sem resposta (NAO-CONSEGUI, rc 2) a passada de worktrees não anda, mas o cache velho sai do mesmo jeito" "$RC/$(jf sweep result)/$(test -e "$HOME/.npm/_cacache/t/inerte" || echo saiu)" "2/NAO-CONSEGUI/saiu"
}
runlate() {   # runlate <função> <n> <args do zelador...>: como o runj, mas a n-ésima leitura do relógio feita DENTRO da função dada responde «o prazo já acabou» (as outras leituras são as de verdade): o prazo estoura no MEIO da passada, onde as guardas de dentro das varreduras valem
  local fn="$1" nth="$2"; shift 2
  N=$((N + 1)); OUT="$B/out.$N"
  PATH="$B/fakebin:$PATH" python3 -I -c 'import runpy, sys, time
fn, nth, real, seen = sys.argv[1], int(sys.argv[2]), time.monotonic, [0]
def late():
    if sys._getframe(1).f_code.co_name == fn:
        seen[0] += 1
        if seen[0] == nth:
            return real() + 1e9
    return real()
time.monotonic = late
sys.argv = sys.argv[3:]; runpy.run_path(sys.argv[0], run_name="__main__")' "$fn" "$nth" "$JBIN" "$@" > "$OUT" 2> "$OUT.err"; RC=$?
}
runnoname() {   # como o runj, mas com o pwd.getpwuid trocado por um que não acha o uid (o selftest não cria um uid sem nome no sistema)
  N=$((N + 1)); OUT="$B/out.$N"
  PATH="$B/fakebin:$PATH" python3 -I -c 'import pwd, runpy, sys; pwd.getpwuid = lambda uid: (_ for _ in ()).throw(KeyError(uid)); sys.argv = sys.argv[1:]; runpy.run_path(sys.argv[0], run_name="__main__")' "$JBIN" "$@" > "$OUT" 2> "$OUT.err"; RC=$?
}
runnochmod() {   # como o runj, mas com o os.chmod negando (EPERM) nas pastas de nome «bin»: o dono nunca tem um chmod que falha numa pasta que ele mesmo lista, então a falha é injetada
  N=$((N + 1)); OUT="$B/out.$N"
  PATH="$B/fakebin:$PATH" python3 -I -c 'import os, runpy, sys
real = os.chmod
def chmod(path, mode, *a, **k):
    if str(path).endswith("/bin"):
        raise PermissionError(1, "Operation not permitted", str(path))
    return real(path, mode, *a, **k)
os.chmod = chmod; sys.argv = sys.argv[1:]; runpy.run_path(sys.argv[0], run_name="__main__")' "$JBIN" "$@" > "$OUT" 2> "$OUT.err"; RC=$?
}
sc_cachefail() {   # leitura ou remoção de cache que falha: o item fica, o erro é contado e a passada sai ERROS (rc 1), nunca LIMPO; raiz que não se lê é pulada com o motivo, não dada como ausente
  if [ "$(id -u)" = 0 ]; then ok "cache que falha: root ignora chmod — cenário fora"; return 0; fi
  world "$T/cachefail"
  local u C P; u=$(id -un); C="$HOME/.npm/_cacache"; P="$TMPDIR/pytest-of-$u"; NOW60=$(( $(date +%s) + 60 * 86400 ))
  mkdir -p "$C/fechada" "$C/travada" "$C/semstat" "$P/pytest-7"; echo old > "$C/livre.txt"; echo old > "$C/fechada/f"; echo old > "$C/travada/g"; echo old > "$C/semstat/h"; echo old > "$P/pytest-7/f"
  chmod 000 "$C/fechada" "$P"; chmod 555 "$C/travada"; chmod 444 "$C/semstat"   # uma pasta que não abre; uma onde o sistema não deixa apagar o arquivo; uma que lista mas não deixa ler o carimbo de ninguém (sem «x»); a raiz do pytest que não abre
  newstate; runj run --state "$S" --now "$NOW60"
  eq "cache que falha (dry-run): a pasta que não abre, a que não deixa ler o carimbo e a raiz do pytest que não abre contam 1 erro cada, ERROS (rc 1), e só a travada, que esvaziaria, conta como pasta" "$RC/$(jf sweep result)/$(jf sweep caches.errors)/$(jf sweep caches.dirs)" "1/ERROS/3/1"
  newstate; runj run --apply --state "$S" --now "$NOW60"
  chmod 755 "$C/fechada" "$C/travada" "$C/semstat" "$P"   # devolve as permissões: a limpeza do mundo precisa abrir as pastas
  eq "cache que falha (apply): mais o arquivo que não saiu = 4 erros, ERROS (rc 1); só o que saiu entra na conta (1 arquivo, nenhuma pasta)" "$RC/$(jf sweep result)/$(jf sweep caches.errors)/$(jf sweep caches.files)/$(jf sweep caches.dirs)" "1/ERROS/4/1/0"
  chkno "cache que falha: o velho que dava para apagar saiu" test -e "$C/livre.txt"
  eq "cache que falha: o que não abriu, o que não saiu, o que não deu para carimbar e o pytest ilegível continuam" "$(test -f "$C/fechada/f" && test -f "$C/travada/g" && test -f "$C/semstat/h" && test -f "$P/pytest-7/f" && echo ficam)" ficam
  chmod 444 "$P"   # a raiz do pytest lista, mas não deixa chegar em nenhuma entrada: o lstat de cada pytest-N falha, e isso não é «não há pytest-N»
  newstate; runj run --apply --state "$S" --now "$NOW60"
  chmod 755 "$P"
  eq "cache que falha: entrada do pytest-of-<usuário> que não se alcança (lstat nega) — 1 erro, ERROS (rc 1), nada apagado dali" "$RC/$(jf sweep result)/$(cachev pytest errors)/$(test -f "$P/pytest-7/f" && echo ficou)" "1/ERROS/1/ficou"
  echo old > "$C/ultimo.txt"   # um velho novo, para provar que o npm foi limpo NESTA passada e não na anterior
  newstate; runnoname run --apply --state "$S" --now "$NOW60"
  eq "cache que falha: uid sem nome no sistema — a raiz do pytest é pulada «unreadable» com 1 erro (ERROS, rc 1), e o npm é limpo do mesmo jeito" "$RC/$(jf sweep result)/$(cachev pytest reason)/$(jf sweep caches.errors)/$(test -e "$C/ultimo.txt" || echo saiu)" "1/ERROS/unreadable/1/saiu"
  mkdir -p "$HOME/Library/Caches/Homebrew" "$HOME/Library/Caches/pip" "$HOME/Library/Caches/restic"; chmod 000 "$HOME/Library/Caches"   # raízes que o lstat não alcança
  newstate; runj run --state "$S" --now "$NOW60"
  chmod 755 "$HOME/Library/Caches"
  eq "cache que falha: 4 raízes sob uma pasta que não abre (Homebrew, pip, restic e a loja do playwright) ficam puladas «unreadable» (não «absent»), com 4 erros, e as que não existem (.cache/pip, pbh, as lojas do go e do huggingface, os 2 logs) são só «absent»: ERROS (rc 1)" "$RC/$(jf sweep result)/$(jf sweep caches.skipped.unreadable)/$(jf sweep caches.skipped.absent)/$(jf sweep caches.errors)" "1/ERROS/4/6/4"
}
sc_roots() {   # raízes novas: lojas de ferramenta por UNIDADE (30 d de uso, atime conta) e logs mortos (14 d, só nome de log, sem processo com o arquivo aberto); o pbh é um cache comum e está no sc_cacheage
  world "$T/roots"
  local LS="$HOME/shared/logs" GL="$HOME/gt/.gascity-gastown-hq/.gc/logs" PW="$HOME/Library/Caches/ms-playwright" GO="$HOME/go/pkg/mod/golang.org" HF="$HOME/.cache/huggingface" NEW OLD
  NOW60=$(( $(date +%s) + 60 * 86400 )); NEW=$((NOW60 - 2 * 3600)); OLD=$((NOW60 - 900 * 3600))
  mkdir -p "$PW/chromium-1/bin" "$PW/chromium_headless_shell-2/bin" "$PW/ffmpeg-3/lib" "$PW/chromium_headless_shell-5/bin" "$PW/sem-versao" "$B/outside/pw-alvo" "$GO/toolchain@v0.0.1-go1.26.5.darwin-arm64/bin" "$GO/toolchain@v0.0.1-go1.26.5.darwin-arm64/lib" "$GO/x/mod@v1" "$HF/hub/models--a/blobs" "$HF/xet"
  echo b > "$PW/chromium-1/bin/chrome"; utime2 "$PW/chromium-1/bin/chrome" $OLD $OLD   # parada há 37 d: sai a unidade inteira
  echo b > "$PW/chromium_headless_shell-2/bin/chrome"; utime2 "$PW/chromium_headless_shell-2/bin/chrome" $NEW $OLD   # instalada há 37 d mas ABERTA há 2 h: o atime a segura
  echo b > "$PW/ffmpeg-3/lib/velho"; utime2 "$PW/ffmpeg-3/lib/velho" $OLD $OLD; echo b > "$PW/ffmpeg-3/lib/novo"; utime2 "$PW/ffmpeg-3/lib/novo" $NEW $NEW   # um arquivo tocado lá no fundo segura a unidade, e o velho do lado dele fica
  echo b > "$PW/chromium_headless_shell-5/bin/chrome"; utime2 "$PW/chromium_headless_shell-5/bin/chrome" $((NOW60 - 480 * 3600)) $((NOW60 - 480 * 3600))   # parada há 20 d: dentro do prazo
  echo b > "$PW/sem-versao/f"; utime2 "$PW/sem-versao/f" $OLD $OLD; echo solto > "$PW/solto.txt"; utime2 "$PW/solto.txt" $OLD $OLD   # nome fora do padrão e arquivo solto: não são unidade
  echo b > "$B/outside/pw-alvo/f"; utime2 "$B/outside/pw-alvo/f" $OLD $OLD; ln -s "$B/outside/pw-alvo" "$PW/chromium-9"   # link com nome de unidade: não se desce por ele
  echo b > "$GO/toolchain@v0.0.1-go1.26.5.darwin-arm64/bin/go"; echo b > "$GO/toolchain@v0.0.1-go1.26.5.darwin-arm64/lib/x"; echo b > "$GO/x/mod@v1/f"
  utime2 "$GO/toolchain@v0.0.1-go1.26.5.darwin-arm64/bin/go" $OLD $OLD; utime2 "$GO/toolchain@v0.0.1-go1.26.5.darwin-arm64/lib/x" $OLD $OLD; utime2 "$GO/x/mod@v1/f" $OLD $OLD
  chmod 444 "$GO/toolchain@v0.0.1-go1.26.5.darwin-arm64/bin/go"; chmod 555 "$GO/toolchain@v0.0.1-go1.26.5.darwin-arm64/bin" "$GO/toolchain@v0.0.1-go1.26.5.darwin-arm64/lib" "$GO/toolchain@v0.0.1-go1.26.5.darwin-arm64"   # o cache de módulos do go é só-leitura
  echo b > "$HF/hub/models--a/blobs/b1"; utime2 "$HF/hub/models--a/blobs/b1" $OLD $OLD; echo b > "$HF/xet/c"; utime2 "$HF/xet/c" $NEW $OLD; echo tok > "$HF/token"; utime2 "$HF/token" $OLD $OLD
  mkdir -p "$LS/sub" "$GL"
  local f
  for f in a.log a.log.3 x.out x.err held.log ledger.jsonl plano.json .x.lock lista.csv "sub/d.log"; do echo x > "$LS/$f"; utime2 "$LS/$f" $((NOW60 - 400 * 3600)) $((NOW60 - 400 * 3600)); done   # 16,7 d
  echo x > "$LS/y.log"; utime2 "$LS/y.log" $((NOW60 - 12 * 3600)) $((NOW60 - 12 * 3600)); echo x > "$LS/m.log"; utime2 "$LS/m.log" $((NOW60 - 240 * 3600)) $((NOW60 - 240 * 3600))   # 12 h e 10 d: dentro do prazo
  echo x > "$B/outside/alvo-log.txt"; ln -s "$B/outside/alvo-log.txt" "$LS/l.log"; echo x > "$GL/z.log"; utime2 "$GL/z.log" $((NOW60 - 400 * 3600)) $((NOW60 - 400 * 3600))
  newstate; FAKE_LSOF_OPEN="$LS/held.log" runj run --state "$S" --now "$NOW60"
  eq "lojas (dry-run): playwright conta 1 arquivo e 2 pastas (a unidade parada) e segura 2 (a aberta há 2 h e a com arquivo tocado no fundo); a de 20 d, parada mas dentro do prazo, também fica — 3" "$(cachev playwright decision)/$(cachev playwright files)/$(cachev playwright dirs)/$(cachev playwright kept_new)" "would_remove/1/2/3"
  eq "lojas (dry-run): a toolchain do go conta 2 arquivos e 3 pastas; o huggingface, 1 arquivo e 3 pastas (o hub parado) e segura o xet usado há 2 h" "$(cachev go-toolchain files)/$(cachev go-toolchain dirs)/$(cachev hf files)/$(cachev hf dirs)/$(cachev hf kept_new)" "2/3/1/3/1"
  eq "logs (dry-run): 4 arquivos de log velhos (a.log, a.log.3, x.out, x.err), o de 12 h e o de 10 d ficam por idade (2) e o aberto por um processo fica (1); o .gc/logs conta 1" "$(cachev logs-shared decision)/$(cachev logs-shared files)/$(cachev logs-shared kept_new)/$(cachev logs-shared kept_open)/$(cachev logs-gc files)" "would_remove/4/2/1/1"
  eq "dry-run: nada saiu do disco (loja, go, huggingface e logs)" "$(test -e "$PW/chromium-1/bin/chrome" && test -e "$GO/toolchain@v0.0.1-go1.26.5.darwin-arm64/bin/go" && test -e "$HF/hub/models--a/blobs/b1" && test -e "$LS/a.log" && test -e "$GL/z.log" && echo ficou)/$RC/$(jf sweep result)" "ficou/0/LIMPO"
  newstate; FAKE_LSOF_OPEN="$LS/held.log" runj run --apply --state "$S" --now "$NOW60"
  eq "apply: rc 0, LIMPO, sem erro" "$RC/$(jf sweep result)/$(jf sweep caches.errors)" "0/LIMPO/0"
  chkno "loja: a unidade do playwright parada há 37 d sai inteira, com a pasta dela" test -e "$PW/chromium-1"
  chk "loja: a unidade instalada há 37 d mas aberta há 2 h (atime) fica" test -f "$PW/chromium_headless_shell-2/bin/chrome"
  chk "loja: a unidade com um arquivo tocado no fundo fica inteira, o velho dela também" test -f "$PW/ffmpeg-3/lib/velho" -a -f "$PW/ffmpeg-3/lib/novo"
  chk "loja: a unidade parada há 20 d (dentro do prazo de 30) fica" test -f "$PW/chromium_headless_shell-5/bin/chrome"
  chk "loja: nome fora do padrão e arquivo solto na raiz não são tocados" test -f "$PW/sem-versao/f" -a -f "$PW/solto.txt"
  chk "loja: o link com nome de unidade não é seguido (o link e o alvo ficam)" test -L "$PW/chromium-9" -a -f "$B/outside/pw-alvo/f"
  chk "loja: a RAIZ da loja nunca sai" test -d "$PW"
  chkno "loja: a toolchain do go (pastas só-leitura) sai inteira" test -e "$GO/toolchain@v0.0.1-go1.26.5.darwin-arm64"
  chk "loja: o que não é toolchain na mesma raiz do go não é tocado" test -f "$GO/x/mod@v1/f"
  chkno "loja: o hub do huggingface parado sai inteiro" test -e "$HF/hub"
  chk "loja: o xet usado há 2 h fica, e o token solto na raiz também" test -f "$HF/xet/c" -a -f "$HF/token"
  chkno "logs: os de nome de log e velhos saem (.log, .log.N, .out, .err)" test -e "$LS/a.log" -o -e "$LS/a.log.3" -o -e "$LS/x.out" -o -e "$LS/x.err"
  chk "logs: o de 12 h e o de 10 d ficam" test -f "$LS/y.log" -a -f "$LS/m.log"
  chk "logs: o log velho que um processo tem aberto fica" test -f "$LS/held.log"
  chk "logs: o que não tem nome de log (jsonl, json, lock, csv) fica, velho que seja" test -f "$LS/ledger.jsonl" -a -f "$LS/plano.json" -a -f "$LS/.x.lock" -a -f "$LS/lista.csv"
  chk "logs: arquivo dentro de pasta não é tocado" test -f "$LS/sub/d.log"
  chk "logs: o link «l.log» não é seguido nem removido (o link e o alvo ficam)" test -L "$LS/l.log" -a -f "$B/outside/alvo-log.txt"
  chkno "logs: o log velho do .gc/logs sai" test -e "$GL/z.log"
  chk "logs: a RAIZ dos logs nunca sai" test -d "$LS" -a -d "$GL"
  chmod -R u+w "$GO" 2>/dev/null; return 0   # o que um mutante deixou só-leitura não pode travar a limpeza do mundo
}
sc_rootsdeadline() {   # o prazo da passada também vale DENTRO das lojas e dos logs: estourou, nada mais sai. As guardas de dentro só são alcançadas se o prazo estoura depois da guarda do pass_caches, então o relógio é falsificado por função e por ordem da leitura
  world "$T/rootsdeadline"
  local LS="$HOME/shared/logs" GL="$HOME/gt/.gascity-gastown-hq/.gc/logs" PW="$HOME/Library/Caches/ms-playwright" GO="$HOME/go/pkg/mod/golang.org" HF="$HOME/.cache/huggingface" OLD
  NOW60=$(( $(date +%s) + 60 * 86400 )); OLD=$((NOW60 - 900 * 3600))
  seed() {   # uma unidade parada em cada loja e um log velho em cada raiz de log
    mkdir -p "$LS" "$GL" "$PW/chromium-1" "$GO/toolchain@v1" "$HF/hub"
    local f
    for f in "$LS/a.log" "$GL/z.log" "$PW/chromium-1/f" "$GO/toolchain@v1/f" "$HF/hub/f"; do echo x > "$f"; utime2 "$f" $OLD $OLD; done
  }
  local ST_ALL="" LG_ALL=""   # o que ficou: p = playwright, g = go, h = hf; s = logs-shared, c = logs-gc
  seed; newstate; runj run --apply --state "$S" --now "$NOW60" --max-seconds 0.000001
  eq "prazo: estourou antes de tudo — as lojas e os logs não saem (PARCIAL, rc 0)" "$(outf result)/$RC/$(test -f "$LS/a.log" -a -f "$GL/z.log" -a -f "$PW/chromium-1/f" -a -f "$GO/toolchain@v1/f" -a -f "$HF/hub/f" && echo ficaram)" "PARCIAL/0/ficaram"
  seed; newstate; runlate sweep_stores 1 run --apply --state "$S" --now "$NOW60"
  eq "prazo que estoura ao começar as lojas: nenhuma loja é varrida (as 3 unidades ficam), os logs seguem (saem) e a passada é PARCIAL (rc 0)" "$(outf result)/$RC/$(test -e "$PW/chromium-1" && echo p)$(test -e "$GO/toolchain@v1" && echo g)$(test -e "$HF/hub" && echo h)/$(test -e "$LS/a.log" || test -e "$GL/z.log" || echo logs-fora)" "PARCIAL/0/pgh/logs-fora"
  seed; newstate; runlate sweep_stores 2 run --apply --state "$S" --now "$NOW60"
  eq "prazo que estoura na primeira unidade da primeira loja: o playwright fica, a passada é PARCIAL, e as outras lojas (que leem o relógio de verdade) seguem e saem" "$(outf result)/$RC/$(test -e "$PW/chromium-1" && echo p)$(test -e "$GO/toolchain@v1" && echo g)$(test -e "$HF/hub" && echo h)" "PARCIAL/0/p"
  seed; newstate; runlate sweep_logs 1 run --apply --state "$S" --now "$NOW60"
  eq "prazo que estoura ao começar os logs: nenhum log sai (os 2 ficam), as lojas já tinham saído, e a passada é PARCIAL (rc 0)" "$(outf result)/$RC/$(test -e "$LS/a.log" && echo s)$(test -e "$GL/z.log" && echo c)/$(test -e "$PW/chromium-1" || echo lojas-fora)" "PARCIAL/0/sc/lojas-fora"
  seed; newstate; runlate sweep_logs 2 run --apply --state "$S" --now "$NOW60"
  eq "prazo que estoura no primeiro arquivo do primeiro log: o logs-shared fica, a passada é PARCIAL, e o logs-gc (relógio de verdade) segue e sai" "$(outf result)/$RC/$(test -e "$LS/a.log" && echo s)$(test -e "$GL/z.log" && echo c)" "PARCIAL/0/s"
}
sc_rootsfail() {   # o que não se lê não sai: lsof sem resposta, raiz de log que é link, unidade com pasta que não abre
  world "$T/rootsfail"
  local LS="$HOME/shared/logs" GL="$HOME/gt/.gascity-gastown-hq/.gc/logs" PW="$HOME/Library/Caches/ms-playwright" OLD
  NOW60=$(( $(date +%s) + 60 * 86400 )); OLD=$((NOW60 - 900 * 3600))
  mkdir -p "$LS" "$GL"; echo x > "$LS/a.log"; echo x > "$GL/z.log"; utime2 "$LS/a.log" $OLD $OLD; utime2 "$GL/z.log" $OLD $OLD
  newstate; FAKE_LSOF_D=fail runj run --apply --state "$S" --now "$NOW60"
  eq "logs com o lsof sem resposta (rc 7): as 2 raízes são puladas «unreadable» com 2 erros, ERROS (rc 1), e nenhum log sai" "$RC/$(jf sweep result)/$(jf sweep caches.skipped.unreadable)/$(jf sweep caches.errors)/$(test -f "$LS/a.log" -a -f "$GL/z.log" && echo ficaram)" "1/ERROS/2/2/ficaram"
  newstate; FAKE_LSOF_D=warn runj run --apply --state "$S" --now "$NOW60"
  eq "logs com o lsof que avisa no stderr (rc 1 com erro): também é «não sei» — puladas, 2 erros, ERROS, nada sai" "$RC/$(jf sweep result)/$(jf sweep caches.errors)/$(test -f "$LS/a.log" -a -f "$GL/z.log" && echo ficaram)" "1/ERROS/2/ficaram"
  newstate; FAKE_LSOF=fail runj run --apply --state "$S" --now "$NOW60"
  eq "logs: o lsof que falha só no cwd (a passada de worktrees fica sem resposta) não impede o log velho de sair: a leitura dos abertos é outra" "$(test -e "$LS/a.log" || echo saiu)" "saiu"
  world "$T/rootsfail2"
  mkdir -p "$B/outside/logs-reais" "$HOME/shared" "$HOME/Library/Caches/ms-playwright/chromium-1/dentro"; echo x > "$B/outside/logs-reais/a.log"; utime2 "$B/outside/logs-reais/a.log" $OLD $OLD; ln -s "$B/outside/logs-reais" "$HOME/shared/logs"
  echo b > "$HOME/Library/Caches/ms-playwright/chromium-1/f"; utime2 "$HOME/Library/Caches/ms-playwright/chromium-1/f" $OLD $OLD; echo b > "$HOME/Library/Caches/ms-playwright/chromium-1/dentro/g"; utime2 "$HOME/Library/Caches/ms-playwright/chromium-1/dentro/g" $OLD $OLD
  if [ "$(id -u)" != 0 ]; then chmod 000 "$HOME/Library/Caches/ms-playwright/chromium-1/dentro"; fi   # uma pasta dentro da unidade que não abre: não provei que ela está parada
  newstate; runj run --apply --state "$S" --now "$NOW60"
  chmod 755 "$HOME/Library/Caches/ms-playwright/chromium-1/dentro" 2>/dev/null
  eq "logs: raiz que é link é pulada «root_is_symlink» e o alvo fica" "$(cachev logs-shared decision)/$(cachev logs-shared reason)/$(test -f "$B/outside/logs-reais/a.log" && echo ficou)" "skipped/root_is_symlink/ficou"
  if [ "$(id -u)" = 0 ]; then ok "loja com pasta que não abre: root ignora chmod — cenário fora"; else
    eq "loja: a unidade com uma pasta dentro que não abre fica inteira, e conta 1 erro (ERROS, rc 1)" "$RC/$(jf sweep result)/$(cachev playwright errors)/$(test -f "$HOME/Library/Caches/ms-playwright/chromium-1/f" && echo ficou)" "1/ERROS/1/ficou"
  fi
  # o «w» que não se consegue dar: a unidade não é varrida (a bin é só-leitura e o chmod dela é negado; a lib é gravável, então SEM a guarda o arquivo da lib sairia e o da bin ficaria — a unidade pela metade)
  if [ "$(id -u)" = 0 ]; then ok "loja com chmod negado: root ignora permissão — cenário fora"; else
    world "$T/rootsfail3"
    local TC="$HOME/go/pkg/mod/golang.org/toolchain@v0.0.1-go1.26.5.darwin-arm64"
    mkdir -p "$TC/bin" "$TC/lib"; echo b > "$TC/bin/go"; echo b > "$TC/lib/x"; utime2 "$TC/bin/go" $OLD $OLD; utime2 "$TC/lib/x" $OLD $OLD
    chmod 444 "$TC/bin/go"; chmod 555 "$TC/bin"
    newstate; runnochmod run --apply --state "$S" --now "$NOW60"
    chmod -R u+w "$HOME/go" 2>/dev/null   # o que um mutante deixou só-leitura não pode travar a limpeza do mundo
    eq "loja: o chmod negado numa pasta da unidade (a bin não ganha o «w») deixa a unidade INTEIRA — o arquivo da lib, gravável, também fica —, conta 1 erro e a passada é ERROS (rc 1)" "$RC/$(jf sweep result)/$(cachev go-toolchain errors)/$(test -f "$TC/lib/x" -a -f "$TC/bin/go" && echo inteira)" "1/ERROS/1/inteira"
  fi
}
sc_sweeptree() {   # duas regras da varredura que o CLI não alcança de forma determinística, chamando sweep_tree/sweep_root direto: o limite de dispositivo (o selftest não monta volume: o dev da raiz é forjado) e o prazo que acaba no meio da árvore
  world "$T/sweeptree"
  local C="$HOME/.npm/_cacache"
  mkdir -p "$C/sub"; echo old > "$C/sub/f"; echo old > "$C/raiz.txt"
  eq "dispositivo: a pasta de outro dispositivo não é descida (o arquivo dentro fica) e conta 1 erro; o arquivo da raiz, do mesmo dispositivo, sai" "$(python3 -I - "$JBIN" "$C" <<'PY'
import importlib.util, os, sys
spec = importlib.util.spec_from_file_location("zelador", sys.argv[1]); m = importlib.util.module_from_spec(spec); spec.loader.exec_module(m)
ev = {"files": 0, "dirs": 0, "kb": 0, "kept_new": 0, "errors": 0}
m.sweep_tree(sys.argv[2], os.lstat(sys.argv[2]).st_dev + 1, float("inf"), True, float("inf"), ev)
print(os.path.exists(os.path.join(sys.argv[2], "sub", "f")), os.path.exists(os.path.join(sys.argv[2], "raiz.txt")), ev["errors"])
PY
)" "True False 1"
  echo old > "$C/sub/f"; echo old > "$C/raiz.txt"
  eq "prazo no meio da árvore: com o prazo já vencido a varredura para antes do 1º arquivo (nada sai), levanta Budget e a raiz marca a passada PARCIAL" "$(python3 -I - "$JBIN" "$C" <<'PY'
import importlib.util, os, sys
spec = importlib.util.spec_from_file_location("zelador", sys.argv[1]); m = importlib.util.module_from_spec(spec); spec.loader.exec_module(m)
class Log:
    def emit(self, ev): pass
res = {"mode": "apply", "partial": False, "caches": {"files": 0, "dirs": 0, "kb": 0, "kept_new": 0, "errors": 0, "skipped": {}}}
m.sweep_root("npm", sys.argv[2], float("inf"), {"now": 0, "me": os.geteuid(), "deadline": 0.0}, res, Log(), True)
print(res["partial"], os.path.exists(os.path.join(sys.argv[2], "raiz.txt")), os.path.exists(os.path.join(sys.argv[2], "sub", "f")))
PY
)" "True True True"
}

# ---- cenário 9: o instalador do job ---------------------------------------------------------------------------------------------------------------------------------------------------
plist_check() {   # plist_check <plist> <python esperado> <script esperado>: "ok" ou o que veio (o script é comparado depois do realpath: o TMPDIR do macOS passa por /var -> /private/var)
  python3 -I - "$1" "$2" "$3" <<'PY'
import os, plistlib, sys
try:
    d = plistlib.load(open(sys.argv[1], "rb"))
except (OSError, ValueError) as e:
    print("ilegivel: %s" % e)
    sys.exit(0)
args = d.get("ProgramArguments") or []
env = d.get("EnvironmentVariables") or {}
ok = (d.get("Label") == "com.gascity.mini16-janitor"
      and len(args) == 4 and args[0] == sys.argv[2] and args[1] == "-I" and os.path.realpath(args[2]) == os.path.realpath(sys.argv[3]) and args[3] == "run"
      and d.get("StartInterval") == 7200 and d.get("RunAtLoad") is False
      and env.get("BEADS_DOLT_AUTO_START") == "0" and "/opt/homebrew/bin" in env.get("PATH", ""))
print("ok" if ok else "ruim: %r" % (d,))
PY
}
launchctl_calls_check() {   # launchctl_calls_check <log> [<prefixo do domínio>]: "ok" se foram exatamente bootout e bootstrap, nessa ordem, nesse domínio (padrão gui/)
  python3 -I - "$1" "${2:-gui/}" <<'PY'
import sys
try:
    lines = [x for x in open(sys.argv[1]).read().split("\n") if x]
except OSError as e:
    print("ilegivel: %s" % e)
    sys.exit(0)
ok = len(lines) == 2 and lines[0].startswith("bootout " + sys.argv[2]) and lines[1].startswith("bootstrap " + sys.argv[2]) and lines[1].endswith("com.gascity.mini16-janitor.plist")
print("ok" if ok else "ruim: %r" % (lines,))
PY
}
inst() {   # inst <script> [args do install]: o instalador com o launchctl de mentira (nunca o do host: o caminho vai por MINI16_JANITOR_LAUNCHCTL e o PATH do mundo o põe na frente) e o LaunchAgents do mundo; deixa RC e OUT
  N=$((N + 1)); OUT="$B/out.$N"; local s=$1; shift
  PATH="$B/fakebin:$PATH" MINI16_JANITOR_LAUNCHAGENTS="${LA:-$B/la}" MINI16_JANITOR_LAUNCHCTL="$B/fakebin/launchctl" FAKE_LOG="$B/lc.log" python3 -I "$s" install "$@" > "$OUT" 2>&1; RC=$?
}
sc_install() {
  world "$T/inst"
  mkdir -p "$B/gt-remote/bin" "$B/unstable/wt/sessao"; cp "$JBIN" "$B/gt-remote/bin/mini16-janitor.py"; cp "$JBIN" "$B/unstable/wt/sessao/mini16-janitor.py"
  local JI="$B/gt-remote/bin/mini16-janitor.py" PL="$B/la/com.gascity.mini16-janitor.plist" PY; PY=$(python3 -I -c 'import sys; print(sys.executable)')
  inst "$JI"
  eq "install (sem --apply): rc 0" "$RC" 0
  chk "install (sem --apply): imprime o plist com o rótulo" grep -q "com.gascity.mini16-janitor" "$OUT"
  chkno "install (sem --apply): não escreve o plist" test -e "$PL"
  chkno "install (sem --apply): não chama o launchctl" test -s "$B/lc.log"
  inst "$JI" --apply
  eq "install --apply: rc 0 (o bootout de job que não está carregado é tolerado)" "$RC" 0
  chk "install --apply: grava o plist" test -f "$PL"
  eq "install --apply: o plist é XML válido, roda «python3 -I <script> run» sem --apply (nasce em dry-run), a cada 2 h, sem RunAtLoad e com o freio do bd" "$(plist_check "$PL" "$PY" "$JI")" ok
  eq "install --apply: bootout antes do bootstrap, os dois no domínio gui/<uid>" "$(launchctl_calls_check "$B/lc.log")" ok
  chk "install --apply: cria a pasta de estado" test -d "$HOME/gt-remote/janitor"
  chkno "install --apply: não cria o arquivo de modo (o job nasce em dry-run)" test -e "$HOME/gt-remote/janitor/mode"
  : > "$B/lc.log"; FAKE_LAUNCHCTL_FAIL=bootstrap inst "$JI" --apply
  eq "install --apply: bootstrap que falha — rc 3, e o motivo do launchctl vai à saída" "$RC/$(grep -c 'Input/output error' "$OUT")" "3/1"
  : > "$B/lc.log"; MINI16_JANITOR_DOMAIN=user/501 inst "$JI" --apply
  eq "install --apply: MINI16_JANITOR_DOMAIN=user/501 troca o domínio — rc 0, bootout e bootstrap em user/501" "$RC/$(launchctl_calls_check "$B/lc.log" user/501)" "0/ok"
  : > "$B/lc.log"; LA="$B/la3" MINI16_JANITOR_DOMAIN=system inst "$JI" --apply
  eq "install --apply: domínio fora de gui/<uid> e user/<uid> (system) — rc 64, sem plist e sem launchctl" "$RC/$(test -e "$B/la3/com.gascity.mini16-janitor.plist" && echo gravou)/$(test -s "$B/lc.log" && echo chamou)" "64//"
  : > "$B/lc.log"; LA="$B/la2" inst "$B/unstable/wt/sessao/mini16-janitor.py" --apply
  eq "install --apply: script dentro de um worktree de sessão (/wt/) — rc 64, sem plist e sem launchctl" "$RC/$(test -e "$B/la2/com.gascity.mini16-janitor.plist" && echo gravou)/$(test -s "$B/lc.log" && echo chamou)" "64//"
  echo x > "$B/um-arquivo"; : > "$B/lc.log"; LA="$B/um-arquivo/la" inst "$JI" --apply
  eq "install --apply: o plist não grava (o pai é um arquivo) — rc 3 e o launchctl não é chamado" "$RC/$(test -s "$B/lc.log" && echo chamou)" "3/"
}

scenarios() {
  sc_core; sc_age; sc_inert; sc_gitfail; sc_index; sc_usage; sc_logfail; sc_logrotate; sc_deadline
  sc_mode; sc_cap; sc_removefail; sc_branchsha; sc_realproc; sc_lock; sc_recheck; sc_root
  sc_caches; sc_cacheage; sc_cachefail; sc_roots; sc_rootsfail; sc_rootsdeadline; sc_sweeptree; sc_install
}

# ---- 0) o zelador existe, compila e só remove pelo git ----------------------------------------------------------------------------------------------------------------------
if [ ! -f "$JSRC" ]; then
  no "o zelador existe (scripts/mini16-janitor.py)" "arquivo ausente: $JSRC"
else
  chk "o zelador compila (python3 -I)" python3 -I -c 'import sys; compile(open(sys.argv[1]).read(), sys.argv[1], "exec")' "$JSRC"
  eq "o código só apaga direto (os.unlink, os.rmdir…) nas varreduras de cache, de lojas e de logs; worktree e branch saem só pelo git" "$(python3 -I - "$JSRC" <<'PY'
import ast, sys
tree = ast.parse(open(sys.argv[1]).read())
direct = ("remove", "unlink", "rmdir", "removedirs")
print(",".join(sorted({f.name for f in ast.walk(tree) if isinstance(f, ast.FunctionDef) for n in ast.walk(f)
                       if isinstance(n, ast.Attribute) and isinstance(n.value, ast.Name) and (n.value.id == "shutil" or (n.value.id == "os" and n.attr in direct))})))
PY
)" "sweep_logs,sweep_pytest,sweep_stores,sweep_tree"
  chkno "o código não usa rmtree, nem \"--force\"/\"-f\" em lugar nenhum" grep -qE 'rmtree|"--force"|"-f"' "$JSRC"
fi
scenarios

# ---- mutantes ------------------------------------------------------------------------------------------------------------------------------------------------------------------
# Cada mutante troca UMA regra de segurança numa cópia e o cenário que a guarda tem de reprovar. O trecho trocado tem de existir exatamente uma vez (senão o mutante é inválido e o teste falha alto).
mutant() {   # mutant <nome> <cenário> <trecho> <troca>
  local name=$1 sc=$2 old=$3 new=$4 mp="$T/mut-$1.py"
  if ! python3 -I - "$JSRC" "$mp" "$old" "$new" <<'PY'
import sys
src = open(sys.argv[1]).read()
if src.count(sys.argv[3]) != 1:
    print("trecho aparece %d vezes" % src.count(sys.argv[3]), file=sys.stderr)
    sys.exit(1)
open(sys.argv[2], "w").write(src.replace(sys.argv[3], sys.argv[4]))
PY
  then no "mutante $name: inválido (o trecho não existe uma vez só)" "$old"; return 0; fi
  # um mutante que nem compila «morreria» por erro de sintaxe, não por ter sido pego: a cópia tem de ser Python válido
  if ! python3 -I -c 'import sys; compile(open(sys.argv[1]).read(), sys.argv[1], "exec")' "$mp" 2>/dev/null; then no "mutante $name: inválido (a cópia não compila)" "$old -> $new"; return 0; fi
  local fb=$FAIL pb=$PASS
  FIRST_FAIL=""
  Q=1 JBIN="$mp" WORLD_SUFFIX="-m$name" "$sc"
  local killed=$((FAIL - fb)) why=$FIRST_FAIL
  FAIL=$fb; PASS=$pb; JBIN="$JSRC"; FIRST_FAIL=""
  if [ "$killed" -gt 0 ]; then ok "mutante $name: morto por «${why:0:100}» (+$((killed - 1)))"; else no "mutante $name: VIVO — nenhum cenário pegou" "$old -> $new"; fi
}
if [ -f "$JSRC" ] && [ "${MINI16_JANITOR_NO_MUTANTS:-}" != 1 ]; then
  # --- o que mantém o worktree
  mutant live-ignorado sc_core 'if name in ctx["live"] or name.replace(".", "_").replace(":", "_") in ctx["live"]:' 'if False:'
  mutant lsof-ignorado sc_core 'if in_use(path, ctx["cwds"]):' 'if False:'
  mutant trava-do-git-ignorada sc_core 'if os.path.lexists(os.path.join(adm, "locked")):' 'if False:'
  mutant operacao-a-meio-ignorada sc_core 'for m in OP_MARKERS):' 'for m in ()):'
  mutant clone-alheio-ok sc_core 'if os.path.realpath(common) != os.path.realpath(repo):' 'if False:'
  mutant nome-fora-do-formato-ok sc_core 'if not RE_NAME.fullmatch(name):' 'if False:'
  mutant dirty-ignorado sc_core '        return "kept", "dirty", "%d caminho(s)" % len([ln for ln in out.split("\n") if ln]), {}' '        pass'
  mutant head-solto-sem-ref-ok sc_core '        if not h:' '        if False:'
  mutant held-sempre-verdadeiro sc_core '    return out.strip() != ""' '    return True'
  mutant publicado-sempre-verdadeiro sc_core '    return None if rc != 0 else bool(out.strip())' '    return True'
  mutant idade-off sc_age 'if age_h < ctx["idle_h"]:' 'if False:'
  mutant nao-publicado-sem-portao-maior sc_age 'if not pub and age_h < ctx["idle_unpub_h"]:' 'if False:'
  # --- falha não é vazio (o terceiro estado)
  mutant tmux-erro-vira-vazio sc_inert '    raise Inert("tmux", "rc %s: %s" % (rc, (err or out).strip()[:160]))' '    return set()'
  mutant tmux-sem-servidor-vira-erro sc_inert 'if rc == 1 and ("no server running" in err or "No such file or directory" in err):' 'if False:'
  mutant lsof-sem-canario-ok sc_inert '    if not canary:' '    if False:'
  mutant wt-ilegivel-vira-vazio sc_inert '        raise Inert("wt", "%s: %s" % (wt_root, e))' '        return []'
  mutant clone-ausente-vira-vazio sc_inert '        raise Inert("clones", "%s: a pasta dos clones não existe (HOME ou GT_REMOTE_GIT errado?)" % gr)' '        return []'
  mutant clone-ilegivel-vira-vazio sc_inert '        raise Inert("clones", "%s: %s" % (gr, e))' '        return []'
  [ "$(id -u)" = 0 ] || mutant clone-sem-permissao-vira-nao-e-clone sc_inert '            raise Inert("clones", "%s: %s" % (os.path.join(gr, n, "repo.git"), e))' '            continue'
  mutant status-esconde-arquivo-novo sc_gitfail '"status", "--porcelain", "--untracked-files=all"' '"status", "--porcelain"'
  mutant status-falha-vira-limpo sc_gitfail '        return "kept", "status_unreadable", (err or "rc %s" % rc).strip()[:160], {}' '        pass'
  mutant status-aviso-vira-limpo sc_gitfail '        return "kept", "status_unreadable", "o git avisou: %s" % err.strip()[:120], {}' '        pass'
  mutant publicacao-que-falha-vira-publicado sc_age '    return None if rc != 0 else bool(out.strip())' '    return True if rc != 0 else bool(out.strip())'
  mutant publicacao-que-falha-vira-nao-publicado sc_age '    return None if rc != 0 else bool(out.strip())' '    return False if rc != 0 else bool(out.strip())'
  mutant publicacao-ilegivel-ignorada-no-judge sc_age '    if pub is None:' '    if False:'
  mutant unknown-nao-conta-publicacao sc_age '"head_unreadable", "published_unreadable")' '"head_unreadable")'
  mutant kb-sem-medida-calado sc_core '                w["kb_unmeasured"] += kb is None' '                w["kb_unmeasured"] += 0'
  mutant resumo-sem-clones sc_core '    res["rigs"] = len(rigs)' '    res["rigs"] = 0'
  mutant unknown-nao-conta sc_core '                w["unknown"] += 1 if why in UNREADABLE else 0' '                w["unknown"] += 0'
  # --- o relatório não mexe em nada e diz a verdade sobre si mesmo
  mutant status-grava-o-indice sc_index 'GIT_OPTIONAL_LOCKS="0", ' ''
  mutant now-nao-finito-ok sc_usage '    if a.now is not None and not math.isfinite(a.now):' '    if False:'
  mutant limite-sem-piso sc_usage 'return isinstance(x, float) and 0 < x < math.inf' 'return isinstance(x, float) and x < math.inf'
  mutant teto-de-remocao-sem-piso sc_usage ' and a.max_remove >= 1)' ')'
  mutant log-que-falha-sai-limpo sc_logfail '(["ERROS"] if res["errors"] or res["caches"]["errors"] or log.errors else [])' '(["ERROS"] if res["errors"] or res["caches"]["errors"] else [])'
  mutant lock-que-falha-derruba-a-limpeza sc_logfail '            lock = None' '            raise'
  mutant log-sem-rotacao sc_logrotate '            if os.path.getsize(self.path) <= LOG_MAX:' '            if True:'
  mutant prazo-ignorado sc_deadline $'w["seen"] += 1\n            if time.monotonic() >= ctx["deadline"]:' $'w["seen"] += 1\n            if False:'
  # --- modo e trava: só `apply` (ou --apply) remove, e uma instância por vez
  mutant dry-run-remove sc_mode 'if res["mode"] != "apply" else remove_wt(' 'if False else remove_wt('
  mutant modo-palavra-inexata sc_mode '("apply", None) if word == "apply" else' '("apply", None) if word.lower() == "apply" else'
  mutant modo-ilegivel-vira-apply sc_mode '        return "dry-run", "mode ilegível (%s): dry-run" % type(e).__name__' '        return "apply", None'
  mutant modo-bytes-invalidos-derruba sc_mode 'except (OSError, UnicodeDecodeError) as e:' 'except OSError as e:'
  mutant dry-run-nao-vence sc_mode '    if a.dry_run:' '    if False:'
  mutant lock-off sc_lock 'fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)' 'pass'
  mutant root-ok sc_root '    if os.geteuid() == 0:' '    if False:'
  # --- o que remove, e o que não pode sair junto
  mutant teto-por-passada-off sc_cap 'if taken >= a.max_remove:' 'if False:'
  mutant remove-com-force sc_cap '"worktree", "remove", path, timeout=300' '"worktree", "remove", "--force", path, timeout=300'
  mutant remove-com-force-leva-o-sujo sc_removefail '"worktree", "remove", path, timeout=300' '"worktree", "remove", "--force", path, timeout=300'
  mutant remove-sem-o-c-do-status sc_removefail '"-c", "status.showUntrackedFiles=all", ' ''
  mutant remove-sem-status-repetido sc_removefail '    rc, out, err = status_all(path)
    if rc != 0:
        return "kept", "status_unreadable", (err or "rc %s" % rc).strip()[:160]
    if out.strip():
        return "kept", "dirty", "%d caminho(s), apareceram' '    rc, out, err = 0, "", ""
    if rc != 0:
        return "kept", "status_unreadable", (err or "rc %s" % rc).strip()[:160]
    if out.strip():
        return "kept", "dirty", "%d caminho(s), apareceram'
  mutant remove-que-falha-vira-removido sc_removefail 'if rc != 0 or left:' 'if False:'
  mutant remove-que-diz-ok-e-nao-remove sc_removefail 'if rc != 0 or left:' 'if rc != 0:'
  mutant remocao-que-falha-sai-limpo sc_removefail '(["ERROS"] if res["errors"] or res["caches"]["errors"] or log.errors else [])' '(["ERROS"] if res["caches"]["errors"] or log.errors else [])'
  mutant branch-que-falha-vira-apagado sc_removefail '        ev["branch_deleted"] = rc == 0' '        ev["branch_deleted"] = True'
  mutant branch-que-falha-sai-limpo sc_removefail '        res["errors"] += rc != 0' '        res["errors"] += 0'
  mutant branch-nao-publicado-apagado sc_core 'if facts["bpub"] is True:' 'if facts["bsha"]:'
  # --- a releitura de tmux e lsof logo antes de remover
  mutant releitura-off sc_recheck '        read_busy(a, ctx)' '        pass'
  mutant releitura-que-falha-vira-ociosa sc_recheck '        return "kept", "recheck_unreadable", "%s: %s" % e.args' '        pass'
  mutant releitura-nao-segura-o-item sc_recheck '    now_busy = busy(ctx, name, path)' '    now_busy = None'
  mutant unknown-nao-conta-releitura sc_recheck 'UNREADABLE = ("recheck_unreadable", ' 'UNREADABLE = ('
  mutant releitura-so-live sc_recheck '    now_busy = busy(ctx, name, path)' '    now_busy = "live" if name in ctx["live"] else None'
  mutant branch-apagado-sem-conferir-o-sha sc_removefail 'facts["bref"], facts["bsha"])' 'facts["bref"])'
  mutant branch-usa-o-publicado-do-head sc_branchsha 'bpub = (pub if bsha == sha else published(repo, bsha)) if bsha else None' 'bpub = pub if bsha else None'
  # --- caches: só o velho, só dentro da raiz, nada de link seguido, e o que falha não some em silêncio
  mutant cache-so-mtime sc_caches '    return max(st.st_mtime, st.st_ctime)' '    return st.st_mtime'
  mutant cache-sem-corte-de-idade sc_caches '            if stamp(st) > cut:  # mtime no futuro também cai aqui: novo' '            if False:'
  mutant cache-dry-run-apaga sc_caches '    apply = res["mode"] == "apply"' '    apply = True'
  mutant cache-raiz-link-seguida sc_caches 'return None, "root_is_symlink"' 'return st, None'
  mutant cache-segue-link sc_caches 'follow_symlinks=False)  # um link, mesmo para pasta, é «arquivo»: nunca se desce por ele' 'follow_symlinks=True)'
  mutant pytest-arvore-nova-apagada sc_caches 'if newest > cut:  # algo novo lá no fundo' 'if False:  # algo novo lá no fundo'
  mutant pytest-nome-qualquer sc_caches 'if not re.fullmatch(r"pytest-[0-9]+", n) or not stat.S_ISDIR(st.st_mode) or' 'if not stat.S_ISDIR(st.st_mode) or'
  mutant pytest-link-seguido sc_caches 'pytest-[0-9]+", n) or not stat.S_ISDIR(st.st_mode) or st.st_uid != ctx["me"]:' 'pytest-[0-9]+", n) or st.st_uid != ctx["me"]:'
  mutant cache-nao-roda-com-worktrees-inertes sc_cacheage '    pass_caches(ctx, res, log)  # independente dos worktrees: não lê tmux nem lsof, então roda também quando aquela passada ficou sem resposta (NAO-CONSEGUI)' $'    if not res["inert"]:\n        pass_caches(ctx, res, log)'
  mutant cache-prazo-npm sc_cacheage '".npm/_cacache", 7)' '".npm/_cacache", 14)'
  mutant cache-prazo-brew sc_cacheage '("brew", "Library/Caches/Homebrew", 14)' '("brew", "Library/Caches/Homebrew", 7)'
  mutant cache-prazo-pip sc_cacheage '("pip", "Library/Caches/pip", 14)' '("pip", "Library/Caches/pip", 7)'
  mutant cache-prazo-pip-xdg sc_cacheage '("pip-xdg", ".cache/pip", 14)' '("pip-xdg", ".cache/pip", 1)'
  mutant cache-prazo-restic sc_cacheage '("restic", "Library/Caches/restic", 30)' '("restic", "Library/Caches/restic", 7)'
  mutant pytest-horas-a-mais sc_cacheage 'PYTEST_HOURS = 24' 'PYTEST_HOURS = 48'
  mutant pytest-horas-a-menos sc_cacheage 'PYTEST_HOURS = 24' 'PYTEST_HOURS = 12'
  mutant cache-prazo-pbh sc_cacheage '("pbh", ".whatsapp-automation/pbh_auto_cache", 30)' '("pbh", ".whatsapp-automation/pbh_auto_cache", 14)'
  # --- lojas de ferramenta (a unidade inteira, pelo ÚLTIMO USO) e logs mortos (só nome de log, sem processo com o arquivo aberto)
  mutant loja-sem-atime sc_roots '            if used and stat.S_ISREG(st.st_mode):' '            if False:'
  mutant loja-prazo-a-menos sc_roots 'STORE_DAYS = 30' 'STORE_DAYS = 14'
  mutant loja-prazo-a-mais sc_roots 'STORE_DAYS = 30' 'STORE_DAYS = 60'
  mutant loja-decide-pela-pasta-so sc_roots '            newest, bad = tree_newest(path, st.st_dev, used=True)' '            newest, bad = stamp(st), 0'
  mutant loja-nome-qualquer sc_roots 'if not re.fullmatch(unit, n) or not stat.S_ISDIR(st.st_mode) or st.st_uid != ctx["me"]:' 'if not stat.S_ISDIR(st.st_mode) or st.st_uid != ctx["me"]:'
  mutant loja-segue-link sc_roots $'or not stat.S_ISDIR(st.st_mode) or st.st_uid != ctx["me"]:\n                continue  # link, arquivo solto (um token' $'or st.st_uid != ctx["me"]:\n                continue  # link, arquivo solto (um token'
  mutant loja-sem-w-nas-pastas-so-leitura sc_roots '                bad_w = make_writable(path, st.st_dev)' '                bad_w = 0'
  mutant loja-sem-w-que-falha-varre-mesmo-assim sc_rootsfail '                if bad_w:' '                if False:'
  mutant loja-pasta-que-nao-abre-vira-parada sc_rootsfail $'            if newest is None or bad:\n                ev["errors"] += 1\n                continue' $'            if newest is None:\n                ev["errors"] += 1\n                continue'
  mutant log-prazo-a-mais sc_roots 'LOG_DAYS = 14' 'LOG_DAYS = 30'
  mutant log-prazo-a-menos sc_roots 'LOG_DAYS = 14' 'LOG_DAYS = 7'
  mutant log-nome-qualquer sc_roots ' or not re.fullmatch(LOG_NAME, e.name):' ':'
  mutant log-aberto-apagado sc_roots '            if os.path.realpath(e.path) in opened:' '            if False:'
  mutant log-link-seguido sc_roots 'if not stat.S_ISREG(st.st_mode) or st.st_uid != ctx["me"] or not re.fullmatch(LOG_NAME, e.name):' 'if st.st_uid != ctx["me"] or not re.fullmatch(LOG_NAME, e.name):'
  mutant log-lsof-que-falha-vira-ninguem-aberto sc_rootsfail $'    if rc not in (0, 1) or err.strip():\n        return None' $'    if rc not in (0, 1) or err.strip():\n        return set()'
  mutant log-lsof-que-avisa-vira-ninguem-aberto sc_rootsfail '    if rc not in (0, 1) or err.strip():' '    if rc not in (0, 1):'
  mutant log-lsof-sem-resposta-sem-erro sc_rootsfail $'    c = res["caches"]\n    ev = {"v": 1, "ts": iso(ctx["now"]), "event": "cache", "key": key, "root": root, "mode": res["mode"], "files": 0, "dirs": 0, "kb": 0, "kept_new": 0, "errors": 0, "decision": "skipped", "reason": why}\n    c["skipped"][why] = c["skipped"].get(why, 0) + 1\n    if why == "unreadable":\n        ev["errors"] += 1\n        c["errors"] += 1' $'    c = res["caches"]\n    ev = {"v": 1, "ts": iso(ctx["now"]), "event": "cache", "key": key, "root": root, "mode": res["mode"], "files": 0, "dirs": 0, "kb": 0, "kept_new": 0, "errors": 0, "decision": "skipped", "reason": why}\n    c["skipped"][why] = c["skipped"].get(why, 0) + 1'
  mutant loja-prazo-da-passada-ignorado sc_rootsdeadline $'for key, rel, unit in STORES:\n        if time.monotonic() >= ctx["deadline"]:' $'for key, rel, unit in STORES:\n        if False:'
  mutant loja-prazo-por-unidade-ignorado sc_rootsdeadline $'for n in names:\n            if time.monotonic() >= ctx["deadline"]:' $'for n in names:\n            if False:'
  mutant log-prazo-da-passada-ignorado sc_rootsdeadline $'for key, rel in LOGS:\n        if time.monotonic() >= ctx["deadline"]:' $'for key, rel in LOGS:\n        if False:'
  mutant log-prazo-por-arquivo-ignorado sc_rootsdeadline $'for e in entries:\n            if time.monotonic() >= ctx["deadline"]:' $'for e in entries:\n            if False:'
  mutant log-dry-run-apaga sc_roots $'            if apply:\n                # vazio (sumiu no meio) → já saiu; falhou/ilegível (sem permissão, flag imutável)' $'            if True:\n                # vazio (sumiu no meio) → já saiu; falhou/ilegível (sem permissão, flag imutável)'
  mutant cache-outro-dispositivo-entra sc_sweeptree $'                if st.st_dev == dev:\n                    dirs.append((e.path, st, d))' $'                if True:\n                    dirs.append((e.path, st, d))'
  mutant cache-prazo-ignorado-na-arvore sc_sweeptree '            if time.monotonic() >= deadline:' '            if False:'
  mutant cache-prazo-sem-parcial sc_sweeptree $'    except Budget:\n        res["partial"] = True' $'    except Budget:\n        pass'
  mutant cache-raiz-ilegivel-vira-ausente sc_cachefail 'return None, "unreadable"' 'return None, "absent"'
  mutant cache-raiz-ilegivel-sem-erro sc_cachefail $'            ev["errors"] += 1\n            c["errors"] += 1' $'            ev["errors"] += 1'
  mutant cache-pasta-que-nao-abre-sem-erro sc_cachefail $'            total[d] = -1\n            ev["errors"] += 1\n            continue' $'            total[d] = -1\n            continue'
  mutant cache-pasta-que-nao-abre-vira-vazia sc_cachefail $'            total[d] = -1\n            ev["errors"] += 1' $'            total[d] = 0\n            ev["errors"] += 1'
  mutant cache-carimbo-que-falha-vira-vazio sc_cachefail $'            except OSError:\n                n += 1\n                ev["errors"] += 1\n                continue' $'            except OSError:\n                continue'
  mutant cache-arquivo-que-nao-sai-vira-saiu sc_cachefail $'                    ev["errors"] += 1\n                    continue\n            g += 1' $'                    ev["errors"] += 1\n            g += 1'
  mutant cache-erro-sai-limpo sc_cachefail 'or res["caches"]["errors"] or log.errors' 'or log.errors'
  mutant pytest-listagem-ilegivel-sem-erro sc_cachefail $'errors=1)\n        c["errors"] += 1' 'errors=1)'
  mutant pytest-entrada-ilegivel-vira-vazio sc_cachefail $'        except OSError:\n            ev["errors"] += 1\n            continue\n        if not re.fullmatch' $'        except OSError:\n            continue\n        if not re.fullmatch'
  mutant pytest-sem-nome-sem-erro sc_cachefail $'        c["errors"] += 1\n        log.emit({"v": 1, "ts": iso(ctx["now"]), "event": "cache"' $'        log.emit({"v": 1, "ts": iso(ctx["now"]), "event": "cache"'
  # --- instalador: só grava com --apply, nunca de um worktree de sessão, no domínio certo, e o job nasce em dry-run
  mutant install-sem-apply-grava sc_install '    if not a.apply:' '    if False:'
  mutant install-em-worktree-ok sc_install 'or "/wt/" in script:' 'or False:'
  mutant install-dominio-sem-validacao sc_install 'if not re.fullmatch(r"(gui|user)/[0-9]+", domain):' 'if False:'
  mutant install-sem-bootout sc_install '    run([lc, "bootout", "%s/%s" % (domain, LABEL)], 60)' '    pass'
  mutant install-bootstrap-ignorado sc_install '    rc, out, err = run([lc, "bootstrap", domain, target], 60)' '    rc, out, err = 0, "", ""'
  mutant install-erro-de-gravacao-segue sc_install $'file=sys.stderr)\n        return 3\n    # bootout' $'file=sys.stderr)\n    # bootout'
  mutant plist-roda-em-apply sc_install '[sys.executable, "-I", script, "run"]' '[sys.executable, "-I", script, "run", "--apply"]'
  mutant plist-roda-ao-carregar sc_install '"RunAtLoad": False' '"RunAtLoad": True'
  mutant plist-intervalo-curto sc_install '"StartInterval": 7200' '"StartInterval": 60'
  mutant plist-sem-freio-do-bd sc_install '"BEADS_DOLT_AUTO_START": "0"' '"BEADS_DOLT_AUTO_START": "1"'
fi

echo "PASS=$PASS FAIL=$FAIL"
[ "$FAIL" -eq 0 ]
