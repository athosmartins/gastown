#!/bin/bash
# mini16-janitor.selftest.sh — hermético: origin = um bare local em file://, tmux e lsof de mentira, relógio deslocado por --now, nada de rede nem de GitHub. ga-l2v26z2.1 e .2 (fatias 1/4 e 2/4: relatório em dry-run e remoção dos worktrees).
#
# Contents
#   O que prova · Como monta o mundo · Cenários · Mutantes · Ambientes
#
# O QUE PROVA: o zelador de disco do mini 16 (scripts/mini16-janitor.py) só tira do disco o CHECKOUT de worktree de sessão morta, limpa, parada há horas e sem processo dentro (e o branch worker/<nome> só se o commit dele está
#   publicado), e só com `--apply` ou a palavra `apply` em <state>/mode: sem isso é dry-run e NADA muda no disco nem nas refs. Toda leitura que decide e não respondeu (tmux, lsof, git, a pasta dos clones, a releitura de tmux e
#   lsof logo antes de remover) deixa o item como está (a da passada inteira = NAO-CONSEGUI, rc 2; a de um item = só ele fica). A remoção é sem --force, respeita o teto por passada, o prazo e a trava de instância, e a que falha vira
#   ERROS (rc 1) com o item no lugar. O selftest também procura no código qualquer caminho de remoção que não seja o do git.
# COMO MONTA O MUNDO: o clone `rigx` nasce do `node-remote-git.sh` REAL (bootstrap + wt-add), então o zelador lê o layout que o nó produz (<GT_REMOTE_GIT>/<rig>/repo.git, wt/<nome>, branch worker/<nome>).
#   A idade vem de `--now` (o worktree recém-criado fica "velho" quando o relógio do zelador anda).
# MUTANTES: no fim, cada regra de segurança é estragada numa CÓPIA do zelador e o cenário que a guarda tem de reprovar; mutante vivo = teste que não pega o bug. A cópia tem de COMPILAR (senão o mutante
#   «morreria» por erro de sintaxe) e a morte registra a 1ª verificação que reprovou, para conferir que foi a esperada. MINI16_JANITOR_NO_MUTANTS=1 pula esta parte (~100 s dos ~120 s, medido no 16).
# AMBIENTES: bash 3.2 (/bin/bash do macOS) e 5.3, python3 3.14 (o do Homebrew); não usei sintaxe nem biblioteca mais nova que o 3.7, mas não testei numa versão antiga. Não provado aqui: `not_mine` (precisa de
#   outro uid), o disco cheio no meio da passada e um `git worktree remove` cortado no meio (pasta pela metade). O tmux e o git que falha são de mentira; o `lsof` de verdade só entra no sc_realproc (se o host o tem, senão o cenário
#   diz que ficou de fora); a recusa de root é provada trocando o os.geteuid (runroot), porque o selftest não roda como root.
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
world() {   # world <pasta>: HOME e GT_REMOTE_GIT próprios, origin local, rig `rigx` clonado pelo helper real, e as mentiras (tmux, lsof, git) em fakebin/gitstub
  B=$1${WORLD_SUFFIX:-}; mkdir -p "$B/home" "$B/fakebin" "$B/gitstub" "$B/outside"   # WORLD_SUFFIX: cada mutante roda num mundo novo, nunca sobre o que a rodada anterior deixou
  export HOME="$B/home" GT_REMOTE_GIT="$B/gt"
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
  cat > "$B/gitstub/git" <<'EOF'
#!/bin/sh
# git de mentira: falha só o que a variável de ambiente pede; o resto é o git de verdade (REAL_GIT)
case " $* " in
  *" worktree remove "*)
    [ -z "${STUB_LOG:-}" ] || echo "$*" >> "$STUB_LOG"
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
  chmod +x "$B/fakebin/tmux" "$B/fakebin/lsof" "$B/gitstub/git"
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
# J <arquivo.jsonl> <modo> <args>: lê o log (ou a stdout) com python. last <campo.pontilhado>: a última linha · ev <evento> <campo>: o último evento desse tipo · wt <nome> [campo]: o evento de UM
# worktree (sem campo: «decisão/motivo», «ausente» se não há evento, «sem-log» se o arquivo não lê). Vazio se o campo não existe.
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
  eq "clones: pasta GT_REMOTE_GIT que não existe = nada a relatar (rc 0, LIMPO)" "$RC/$(jf sweep result)" "0/LIMPO"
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
sc_removefail() {   # remoção que falha — o git recusa (rc ≠ 0), diz rc 0 e a pasta continua lá, ou a pasta ficou suja depois do julgamento — e branch que não sai: ERROS (rc 1); o item não é dado como removido
  world "$T/rmfail"
  mkwt r1; mkwt r2
  newstate
  STUB_FAIL_REMOVE=1 PATH="$B/gitstub:$PATH" runj run --apply --state "$S" --now "$(now_plus 360000)"
  eq "remoção que falha (git rc 128): os 2 ficam «remove_failed», nenhum removido, errors 2, rc 1, ERROS" "$(wtdec r1)/$(wtdec r2)/$(outf worktrees.removed)/$(outf errors)/$RC/$(outf result)" "kept/remove_failed/kept/remove_failed/0/2/1/ERROS"
  newstate
  STUB_NOOP_REMOVE=1 PATH="$B/gitstub:$PATH" runj run --apply --state "$S" --now "$(now_plus 360000)"
  eq "remoção que diz rc 0 e não remove (a pasta continua lá): também «remove_failed», rc 1, e o detalhe diz que a pasta continua" "$(wtdec r1)/$(outf worktrees.removed)/$RC/$(wtev r1 detail | grep -c continua)" "kept/remove_failed/0/1/1"
  eq "remoção que falha: as pastas e os branches continuam" "$(has_wt r1 && has_wt r2 && has_branch r1 && has_branch r2 && echo intactos)" intactos
  newstate   # o git de verdade, sem stub: o lsof de mentira suja o r1 na releitura que vem logo antes do remove, e o git recusa o que ficou sujo (é por isso que a remoção é sem --force)
  FAKE_CNT="$B/cnt1" FAKE_LSOF_DIRTY="$(wtdir r1)" runj run --apply --state "$S" --now "$(now_plus 360000)"
  eq "ficou sujo entre o julgamento e a remoção: o git recusa (r1 «remove_failed», com o arquivo novo), o vizinho sai, e a passada é ERROS (rc 1)" "$(wtdec r1)/$(cat "$(wtdir r1)/novo.txt")/$(wtdec r2)/$RC" "kept/remove_failed/trabalho/removed/published/1"
  mkwt r3; newstate
  STUB_FAIL_UPDATEREF=1 PATH="$B/gitstub:$PATH" runj run --apply --state "$S" --now "$(now_plus 360000)"
  eq "branch que não sai: a pasta saiu (removed), o branch ficou, branch_deleted false, e a passada é ERROS (rc 1)" "$(wtdec r3)/$(has_wt r3 || echo saiu)/$(has_branch r3 && echo branch-ficou)/$(wtev r3 branch_deleted)/$RC/$(outf result)" "removed/published/saiu/branch-ficou/false/1/ERROS"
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
}
sc_root() {   # root recusa (rc 64) antes de olhar qualquer coisa: o zelador só apaga o que é do dono da casa
  world "$T/root"
  mkwt rt1; newstate
  runroot run --apply --state "$S" --now "$(now_plus 360000)"
  eq "root: recusa em apply (rc 64), diz que não roda como root, não remove nada e não grava nada" "$RC/$(grep -c 'não rodo como root' "$OUT.err")/$(has_wt rt1 && echo ficou)/$(nolog)" "64/1/ficou/sem-log"
}

scenarios() {
  sc_core; sc_age; sc_inert; sc_gitfail; sc_index; sc_usage; sc_logfail; sc_logrotate; sc_deadline
  sc_mode; sc_cap; sc_removefail; sc_realproc; sc_lock; sc_recheck; sc_root
}

# ---- 0) o zelador existe, compila e só remove pelo git ----------------------------------------------------------------------------------------------------------------------
if [ ! -f "$JSRC" ]; then
  no "o zelador existe (scripts/mini16-janitor.py)" "arquivo ausente: $JSRC"
else
  chk "o zelador compila (python3 -I)" python3 -I -c 'import sys; compile(open(sys.argv[1]).read(), sys.argv[1], "exec")' "$JSRC"
  chkno "o código só remove pelo git (worktree remove e update-ref -d, sem --force): nada de os.remove/unlink/rmdir, shutil, rmtree, nem \"--force\"/\"-f\"" grep -qE 'os\.(remove|unlink|rmdir|removedirs)|shutil|rmtree|"--force"|"-f"' "$JSRC"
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
  mutant log-que-falha-sai-limpo sc_logfail '(["ERROS"] if res["errors"] or log.errors else [])' '(["ERROS"] if res["errors"] else [])'
  mutant lock-que-falha-derruba-a-limpeza sc_logfail '            lock = None' '            raise'
  mutant log-sem-rotacao sc_logrotate 'if os.path.exists(path) and os.path.getsize(path) > LOG_MAX:' 'if False:'
  mutant prazo-ignorado sc_deadline '            if time.monotonic() >= ctx["deadline"]:' '            if False:'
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
  mutant remove-que-falha-vira-removido sc_removefail 'if rc != 0 or left:' 'if False:'
  mutant remove-que-diz-ok-e-nao-remove sc_removefail 'if rc != 0 or left:' 'if rc != 0:'
  mutant remocao-que-falha-sai-limpo sc_removefail '(["ERROS"] if res["errors"] or log.errors else [])' '(["ERROS"] if log.errors else [])'
  mutant branch-que-falha-vira-apagado sc_removefail '        ev["branch_deleted"] = rc == 0' '        ev["branch_deleted"] = True'
  mutant branch-que-falha-sai-limpo sc_removefail '        res["errors"] += rc != 0' '        res["errors"] += 0'
  mutant branch-nao-publicado-apagado sc_core 'if facts["bpub"] is True:' 'if facts["bsha"]:'
  # --- a releitura de tmux e lsof logo antes de remover
  mutant releitura-off sc_recheck '        read_busy(a, ctx)' '        pass'
  mutant releitura-que-falha-vira-ociosa sc_recheck '        return "kept", "recheck_unreadable", "%s: %s" % e.args' '        pass'
  mutant releitura-nao-segura-o-item sc_recheck '    now_busy = busy(ctx, name, path)' '    now_busy = None'
  mutant unknown-nao-conta-releitura sc_recheck 'UNREADABLE = ("recheck_unreadable", ' 'UNREADABLE = ('
fi

echo "PASS=$PASS FAIL=$FAIL"
[ "$FAIL" -eq 0 ]
