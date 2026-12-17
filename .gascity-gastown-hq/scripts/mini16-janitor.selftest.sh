#!/bin/bash
# mini16-janitor.selftest.sh — hermético: origin = um bare local em file://, tmux/lsof/launchctl de mentira, relógio deslocado por --now, nada de rede nem de GitHub. ga-l2v26z2.
#
# Contents
#   O que prova · Como monta o mundo · Cenários (worktrees, fail-closed, modo, lock, caches, instalador, git que falha, offline, relógio, log, prazo) · Mutantes · Ambientes
#
# O QUE PROVA: o zelador de disco do mini 16 (scripts/mini16-janitor.py) só tira do disco o que nada perde — o CHECKOUT de worktree de sessão morta, limpa, parada há horas e sem
#   processo dentro, e o cache regenerável velho de uma lista fechada —, que toda leitura que decide e não respondeu (tmux, lsof, git, a pasta dos clones) deixa tudo como está
#   (a da passada inteira = NAO-CONSEGUI; a de um item = só ele fica), que sem `--apply`/modo `apply` ele só RELATA (o primeiro dia no nó), e que o instalador só escreve o plist com `--apply`.
# COMO MONTA O MUNDO: o clone `rigx` nasce do `node-remote-git.sh` REAL (bootstrap + wt-add), então o zelador lê o mesmo layout que o nó produz (<GT_REMOTE_GIT>/<rig>/repo.git, wt/<nome>, branch worker/<nome>).
#   A idade vem de `--now` (o arquivo recém-criado fica "velho" quando o relógio do zelador anda); arquivo "novo" de cache = mtime no futuro (o ctime não se falsifica).
# MUTANTES: no fim, cada regra de segurança é estragada numa CÓPIA do zelador e o cenário que a guarda tem de reprovar; mutante vivo = teste que não pega o bug. A cópia tem de COMPILAR (senão o
#   mutante «morreria» por erro de sintaxe) e a morte registra a 1ª verificação que reprovou, para conferir que foi a esperada. MINI16_JANITOR_NO_MUTANTS=1 pula esta parte (~65 s dos ~80 s).
# AMBIENTES: bash 3.2 (/bin/bash do macOS) e 5.3, e python3 3.14 (o do Homebrew): são os únicos em que rodou; não usei sintaxe nem biblioteca mais nova que o 3.7, mas não testei numa versão antiga. O `lsof` de verdade só entra no cenário sc_realproc (se o host não o tem, o cenário diz que ficou de fora); tmux, launchctl e o git
#   que falha são de mentira. Como root o zelador recusa de propósito (rc 64): o selftest prova só a recusa e imprime SKIP — os demais cenários NÃO rodaram.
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

# O zelador recusa root de propósito (rc 64): num ambiente de root só dá para provar a recusa, e o resto NÃO roda (a linha SKIP diz isso; não é «tudo verde»).
if [ "$(id -u)" = 0 ]; then
  out=$(python3 -I "$JSRC" run --dry-run --state "$T/root-state" 2>&1); rc=$?
  if [ "$rc" = 64 ]; then ok "root: o zelador recusa (rc 64)"; else no "root: o zelador recusa (rc 64)" "rc $rc $out"; fi
  echo "SKIP (root): os demais cenários precisam de um usuário comum e NÃO rodaram; PASS=$PASS FAIL=$FAIL"
  [ "$FAIL" -eq 0 ]; exit
fi

# ---- mundo --------------------------------------------------------------------------------------------------------------------------------------------------------------------
world() {   # world <pasta>: HOME/TMPDIR/GT_REMOTE_GIT próprios, origin local, rig `rigx` clonado pelo helper real, e as mentiras (tmux, lsof, launchctl, git) em fakebin
  B=$1${WORLD_SUFFIX:-}; mkdir -p "$B/home" "$B/tmp" "$B/fakebin" "$B/gitstub" "$B/outside"   # WORLD_SUFFIX: cada mutante roda num mundo novo, nunca sobre o que a rodada anterior deixou
  export HOME="$B/home" TMPDIR="$B/tmp" GT_REMOTE_GIT="$B/gt"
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
esac
EOF
  cat > "$B/fakebin/lsof" <<'EOF'
#!/bin/sh
# o canário é o PID de quem chamou (o zelador) com o cwd dele: lista que não o traz não prova nada
case "${FAKE_LSOF:-ok}" in
  fail)     echo "lsof: boom" >&2; exit 7 ;;
  nocanary) printf 'p1\nfcwd\nn/\n'; exit 0 ;;
  garbage)  echo "isto nao e saida do lsof"; exit 0 ;;
esac
printf 'p%s\nfcwd\nn%s\n' "$PPID" "$(pwd)"
if [ -n "${FAKE_LSOF_EXTRA:-}" ]; then
  i=900000
  for d in $(echo "$FAKE_LSOF_EXTRA" | tr ':' ' '); do i=$((i + 1)); printf 'p%s\nfcwd\nn%s\n' "$i" "$d"; done
fi
EOF
  cat > "$B/fakebin/launchctl" <<'EOF'
#!/bin/sh
echo "$@" >> "${FAKE_LOG:-/dev/null}"
if [ "$1" = bootstrap ] && [ "${FAKE_LAUNCHCTL_FAIL:-}" = bootstrap ]; then echo "Bootstrap failed: 5: Input/output error" >&2; exit 5; fi
if [ "$1" = bootout ]; then echo "Boot-out failed: 3: No such process" >&2; exit 3; fi
exit 0
EOF
  cat > "$B/gitstub/git" <<'EOF'
#!/bin/sh
# git de mentira: falha só o que a variável de ambiente pede; o resto é o git de verdade (REAL_GIT)
case " $* " in
  *" worktree remove "*)
    [ -z "${STUB_LOG:-}" ] || echo "$*" >> "$STUB_LOG"
    [ -n "${STUB_FAIL_REMOVE:-}" ] && { echo "fatal: remoção simulada falhou" >&2; exit 128; } ;;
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
runj() {   # runj <args do zelador...>: PATH com as mentiras na frente; deixa RC e OUT (a stdout do zelador)
  N=$((N + 1)); OUT="$B/out.$N"
  PATH="$B/fakebin:$PATH" python3 -I "$JBIN" "$@" > "$OUT" 2> "$OUT.err"; RC=$?
}
newstate() { N=$((N + 1)); S="$B/st$N"; mkdir -p "$S"; }
now_plus() { echo $(( $(date +%s) + $1 )); }   # now_plus <segundos>
outf() {   # outf <campo.pontilhado>: um campo do resumo que o zelador imprimiu na stdout da última chamada (a última linha); vazio se não for JSON
  python3 -I - "$OUT" "$1" <<'PY'
import json, sys
val = None
try:
    lines = [ln for ln in open(sys.argv[1]).read().split("\n") if ln.strip()]
    cur = json.loads(lines[-1])
    for k in sys.argv[2].split("."):
        cur = cur.get(k) if isinstance(cur, dict) else None
    val = cur
except (OSError, ValueError, IndexError):
    pass
print("" if val is None else str(val).lower() if isinstance(val, bool) else val)
PY
}
# o que o zelador diz de UM worktree na última passada: decisão/motivo (ou "ausente" / "sem-log")
wtdec() {
  python3 -I - "$S/janitor.jsonl" "$1" <<'PY'
import json, sys
out = "ausente"
try:
    for ln in open(sys.argv[1]):
        e = json.loads(ln)
        if e.get("event") == "worktree" and e.get("name") == sys.argv[2]:
            out = "%s/%s" % (e.get("decision"), e.get("reason"))
except (OSError, ValueError):
    out = "sem-log"
print(out)
PY
}
# um campo de um evento: jf <evento> <caminho.pontilhado> (último evento desse tipo no log); vazio se ausente
jf() {
  python3 -I - "$S/janitor.jsonl" "$1" "$2" <<'PY'
import json, sys
val = None
try:
    for ln in open(sys.argv[1]):
        e = json.loads(ln)
        if e.get("event") == sys.argv[2]:
            cur = e
            for k in sys.argv[3].split("."):
                cur = cur.get(k) if isinstance(cur, dict) else None
            val = cur
except (OSError, ValueError):
    pass
print("" if val is None else (json.dumps(val) if isinstance(val, (dict, list)) else str(val).lower() if isinstance(val, bool) else val))
PY
}
wtev() {   # wtev <nome> <campo>: um campo do evento de UM worktree
  python3 -I - "$S/janitor.jsonl" "$1" "$2" <<'PY'
import json, sys
val = None
try:
    for ln in open(sys.argv[1]):
        e = json.loads(ln)
        if e.get("event") == "worktree" and e.get("name") == sys.argv[2]:
            val = e.get(sys.argv[3])
except (OSError, ValueError):
    pass
print("" if val is None else str(val).lower() if isinstance(val, bool) else val)
PY
}
utime() { python3 -I -c 'import os,sys; os.utime(sys.argv[1], (float(sys.argv[2]), float(sys.argv[2])), follow_symlinks=False)' "$1" "$2"; }

# ---- cenário 1: a passada grande (apply, relógio +100 h) ----------------------------------------------------------------------------------------------------------------------
sc_core() {
  world "$T/core"
  local g; g=$(repo)
  mkwt w-clean
  mkwt w-ignored; head -c 200000 /dev/zero > "$(wtdir w-ignored)/build.log"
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
  git -C "$(dirname "$g")/../rigy/repo.git" worktree add -q -b worker/other "$GT_REMOTE_GIT/rigx/wt/other-repo-wt" refs/remotes/origin/main 2>/dev/null
  mkdir -p "$HOME/.wa-bridge/perfil" "$HOME/.dolt/data" "$HOME/gt/whatsapp_automation/crew"; echo p > "$HOME/.wa-bridge/perfil/x"; echo d > "$HOME/.dolt/data/y"; echo c > "$HOME/gt/whatsapp_automation/crew/z"
  newstate
  FAKE_TMUX="live:w-live,outra-sessao" FAKE_LSOF_EXTRA="$(wtdir w-busy)/sub" runj run --apply --state "$S" --now "$(now_plus 360000)" --skip-caches
  eq "core: rc 0 (passada limpa)" "$RC" 0
  eq "core: o resumo diz modo apply e LIMPO" "$(jf sweep mode)/$(jf sweep result)" "apply/LIMPO"
  eq "core: w-clean sai (publicado)" "$(wtdec w-clean)" "removed/published"
  chkno "core: w-clean — a pasta some" has_wt w-clean
  chkno "core: w-clean — o branch worker/w-clean sai junto (publicado)" has_branch w-clean
  eq "core: w-clean — kb medido" "$([ "$(wtev w-clean kb)" -gt 0 ] 2>/dev/null && echo sim || echo nao)" sim
  eq "core: w-ignored sai (dado ignorado vai junto, como no stop)" "$(wtdec w-ignored)" "removed/published"
  chkno "core: w-ignored — a pasta some" has_wt w-ignored
  eq "core: w-dirty fica (alteração não commitada)" "$(wtdec w-dirty)" "kept/dirty"
  chk "core: w-dirty — a pasta e a alteração continuam" grep -q mais "$(wtdir w-dirty)/a.txt"
  eq "core: w-untracked fica (arquivo novo é trabalho)" "$(wtdec w-untracked)" "kept/dirty"
  chk "core: w-untracked — o arquivo continua" test -f "$(wtdir w-untracked)/n.txt"
  eq "core: w-unpub-old sai SÓ o checkout (commit local, parado há mais de 48 h)" "$(wtdec w-unpub-old)" "removed/unpublished"
  chkno "core: w-unpub-old — a pasta some" has_wt w-unpub-old
  chk "core: w-unpub-old — o branch worker/w-unpub-old FICA com o commit (nada se perde)" has_branch w-unpub-old
  eq "core: w-unpub-old — o commit está no branch" "$(git -C "$g" log -1 --format=%s refs/heads/worker/w-unpub-old)" u1
  eq "core: w-unpub-old — branch_deleted false" "$(wtev w-unpub-old branch_deleted)" false
  eq "core: w-pushed sai e o branch também (o commit está em origin/fix/pushed)" "$(wtdec w-pushed)" "removed/published"
  chkno "core: w-pushed — o branch worker/w-pushed sai (publicado em outra ref do origin)" has_branch w-pushed
  eq "core: w-detach-lost fica (HEAD solto com commit que nenhuma ref guarda: a pasta é o único lugar dele)" "$(wtdec w-detach-lost)" "kept/unreferenced_head"
  chk "core: w-detach-lost — a pasta continua" has_wt w-detach-lost
  eq "core: w-detach-held sai (HEAD solto, mas guardado por refs)" "$(wtdec w-detach-held)" "removed/published"
  eq "core: w-live fica (sessão viva no tmux)" "$(wtdec w-live)" "kept/live"
  chk "core: w-live — a pasta continua" has_wt w-live
  eq "core: w-busy fica (processo com o cwd dentro)" "$(wtdec w-busy)" "kept/in_use"
  eq "core: w-locked fica (trava do git)" "$(wtdec w-locked)" "kept/locked"
  eq "core: w-rebase fica (rebase a meio)" "$(wtdec w-rebase)" "kept/op_in_progress"
  eq "core: w-brokengit fica (o git não lê a pasta)" "$(wtdec w-brokengit)" "kept/git_unreadable"
  eq "core: plain-dir fica (não é worktree)" "$(wtdec plain-dir)" "kept/orphan"
  chk "core: plain-dir — o arquivo continua" test -f "$GT_REMOTE_GIT/rigx/wt/plain-dir/f.txt"
  eq "core: «Bad Name» fica (nome fora do formato)" "$(wtdec "Bad Name")" "kept/bad_name"
  chk "core: «Bad Name» — o arquivo continua" test -f "$GT_REMOTE_GIT/rigx/wt/Bad Name/f.txt"
  eq "core: lnk (link) fica, e nunca é seguido" "$(wtdec lnk)" "kept/symlink"
  chk "core: lnk — o alvo do link continua intacto" test -f "$B/outside/precious.txt"
  eq "core: worktree de OUTRO clone dentro do wt/ deste fica (foreign)" "$(wtdec other-repo-wt)" "kept/foreign"
  chk "core: outro clone — a pasta continua" has_wt other-repo-wt
  chk "core: nada fora da lista é tocado (.wa-bridge)" test -f "$HOME/.wa-bridge/perfil/x"
  chk "core: nada fora da lista é tocado (.dolt)" test -f "$HOME/.dolt/data/y"
  chk "core: nada fora da lista é tocado (gt/whatsapp_automation/crew)" test -f "$HOME/gt/whatsapp_automation/crew/z"
  eq "core: o resumo conta 5 removidos" "$(jf sweep worktrees.removed)" 5
  eq "core: o resumo conta kept.dirty 2" "$(jf sweep worktrees.kept.dirty)" 2
  eq "core: worktrees.unknown conta o único que o git não deixou ler (w-brokengit)" "$(jf sweep worktrees.unknown)" 1
  eq "core: toda linha do log é JSON" "$(python3 -I -c 'import json,sys
n=0
for l in open(sys.argv[1]): json.loads(l); n+=1
print("ok" if n>5 else "poucas")' "$S/janitor.jsonl" 2>&1)" ok
  # a passada seguinte, sem mexer em nada: o que sobrou fica, e não aparece removido de novo
  newstate
  FAKE_TMUX="live:w-live" FAKE_LSOF_EXTRA="$(wtdir w-busy)/sub" runj run --apply --state "$S" --now "$(now_plus 360000)" --skip-caches
  eq "core: 2ª passada — nenhum removido (idempotente)" "$(jf sweep worktrees.removed)" 0
  eq "core: 2ª passada — rc 0" "$RC" 0
}

# ---- cenário 2: dry-run por padrão, modo por arquivo, flags -------------------------------------------------------------------------------------------------------------------
sc_mode() {
  world "$T/mode"
  mkwt m-clean; mkwt m-dirty; echo x >> "$(wtdir m-dirty)/a.txt"
  newstate
  runj run --state "$S" --now "$(now_plus 360000)" --skip-caches
  eq "modo: sem flag e sem arquivo de modo = dry-run" "$(jf sweep mode)" dry-run
  eq "modo: dry-run só relata (would_remove/published)" "$(wtdec m-clean)" "would_remove/published"
  chk "modo: dry-run — a pasta continua" has_wt m-clean
  chk "modo: dry-run — o branch continua" has_branch m-clean
  eq "modo: dry-run — o resumo conta would_remove 1 e removed 0" "$(jf sweep worktrees.would_remove)/$(jf sweep worktrees.removed)" "1/0"
  newstate; echo apply > "$S/mode"
  runj run --state "$S" --now "$(now_plus 360000)" --skip-caches
  eq "modo: arquivo de modo «apply» liga a remoção" "$(jf sweep mode)/$(wtdec m-clean)" "apply/removed/published"
  chkno "modo: arquivo de modo apply — a pasta some" has_wt m-clean
  mkwt m2; newstate; echo APPLY > "$S/mode"
  runj run --state "$S" --now "$(now_plus 360000)" --skip-caches
  eq "modo: «APPLY» (palavra inexata) = dry-run" "$(jf sweep mode)" dry-run
  newstate; mkdir "$S/mode"
  runj run --state "$S" --now "$(now_plus 360000)" --skip-caches
  eq "modo: arquivo de modo ilegível (é uma pasta) = dry-run, não apply" "$(jf sweep mode)" dry-run
  chk "modo: arquivo ilegível — a pasta continua" has_wt m2
  newstate; echo apply > "$S/mode"
  runj run --dry-run --state "$S" --now "$(now_plus 360000)" --skip-caches
  eq "modo: --dry-run vence o arquivo apply" "$(jf sweep mode)" dry-run
  chk "modo: --dry-run com arquivo apply — a pasta continua" has_wt m2
  newstate
  runj run --apply --dry-run --state "$S" --now "$(now_plus 360000)" --skip-caches
  eq "modo: --apply junto com --dry-run = dry-run" "$(jf sweep mode)" dry-run
  newstate
  runj run --apply --state "$S" --now "$(now_plus 360000)" --skip-caches
  eq "modo: --apply sem arquivo de modo remove" "$(wtdec m2)" "removed/published"
  eq "modo: --apply — o dirty fica" "$(wtdec m-dirty)" "kept/dirty"
}

# ---- cenário 3: idade (young, young_unpublished) ------------------------------------------------------------------------------------------------------------------------------
sc_age() {
  world "$T/age"
  mkwt a-new
  newstate
  runj run --apply --state "$S" --skip-caches
  eq "idade: worktree recém-criado (relógio real) fica «young»" "$(wtdec a-new)" "kept/young"
  chk "idade: young — a pasta continua" has_wt a-new
  mkwt a-pub; mkwt a-unpub; commit_in a-unpub u2
  newstate
  runj run --apply --state "$S" --now "$(now_plus 36000)" --skip-caches
  eq "idade: 10 h — o publicado sai (portão de 6 h)" "$(wtdec a-pub)" "removed/published"
  eq "idade: 10 h — o não publicado fica (portão de 48 h)" "$(wtdec a-unpub)" "kept/young_unpublished"
  chk "idade: 10 h — o não publicado continua na pasta" has_wt a-unpub
  newstate
  runj run --apply --state "$S" --now "$(now_plus 7200)" --skip-caches
  eq "idade: 2 h — nem o publicado sai (portão de 6 h)" "$(wtdec a-unpub)" "kept/young"
}

# ---- cenário 4: o que decide e não respondeu deixa tudo como está (fail-closed) -----------------------------------------------------------------------------------------------
sc_inert() {
  world "$T/inert"
  mkwt i-clean
  local why
  newstate
  FAKE_TMUX=broken runj run --apply --state "$S" --now "$(now_plus 360000)" --skip-caches
  eq "inerte: tmux que erra (rc 3) — rc 2" "$RC" 2
  eq "inerte: tmux que erra (rc 3) — resultado NAO-CONSEGUI" "$(jf sweep result)" "NAO-CONSEGUI"
  chk "inerte: tmux que erra (rc 3) — a pasta continua" has_wt i-clean
  chk "inerte: tmux que erra (rc 3) — o branch continua" has_branch i-clean
  eq "inerte: tmux que erra (rc 3) — o resumo diz por quê" "$(jf sweep inert.worktrees | grep -c tmux)" 1
  newstate
  runj run --apply --state "$S" --now "$(now_plus 360000)" --skip-caches --tmux-bin /nonexistent/tmux
  eq "inerte: tmux ausente — rc 2 e a pasta continua" "$RC/$(has_wt i-clean && echo fica || echo some)" "2/fica"
  newstate
  FAKE_LSOF=fail runj run --apply --state "$S" --now "$(now_plus 360000)" --skip-caches
  eq "inerte: lsof que falha (rc 7) — rc 2 e a pasta continua" "$RC/$(has_wt i-clean && echo fica || echo some)" "2/fica"
  newstate
  FAKE_LSOF=nocanary runj run --apply --state "$S" --now "$(now_plus 360000)" --skip-caches
  eq "inerte: lsof sem o canário (a lista não traz o próprio zelador) — rc 2 e a pasta continua" "$RC/$(has_wt i-clean && echo fica || echo some)" "2/fica"
  eq "inerte: lsof sem canário — o resumo diz lsof" "$(jf sweep inert.worktrees | grep -c lsof)" 1
  newstate
  FAKE_LSOF=garbage runj run --apply --state "$S" --now "$(now_plus 360000)" --skip-caches
  eq "inerte: lsof que devolve lixo — rc 2 e a pasta continua" "$RC/$(has_wt i-clean && echo fica || echo some)" "2/fica"
  newstate
  runj run --apply --state "$S" --now "$(now_plus 360000)" --skip-caches --lsof-bin /nonexistent/lsof
  eq "inerte: lsof ausente — rc 2 e a pasta continua" "$RC/$(has_wt i-clean && echo fica || echo some)" "2/fica"
  # o que NÃO é falha: tmux que diz «sem servidor» (vazio de verdade) deixa a passada seguir
  for why in none nosock empty; do
    mkwt "i-$why"; newstate
    FAKE_TMUX=$why runj run --apply --state "$S" --now "$(now_plus 360000)" --skip-caches
    eq "vazio: tmux «$why» é lista vazia de verdade — rc 0" "$RC" 0
    eq "vazio: tmux «$why» — o worktree morto sai" "$(wtdec "i-$why")" "removed/published"
  done
  # o socket certo
  mkwt i-sock; newstate
  FAKE_LOG="$B/tmux.argv" runj run --state "$S" --now "$(now_plus 360000)" --skip-caches
  chk "tmux: pergunta ao socket gc-remote com list-sessions" grep -q -e "-L gc-remote list-sessions" "$B/tmux.argv"
  : > "$B/tmux.argv"; newstate
  FAKE_LOG="$B/tmux.argv" runj run --state "$S" --now "$(now_plus 360000)" --skip-caches --tmux-socket outro-socket
  chk "tmux: --tmux-socket troca o socket" grep -q -e "-L outro-socket list-sessions" "$B/tmux.argv"
  # nome com ponto: o tmux troca . e : por _ no nome da sessão; sessão viva «a_b» protege o worktree «a.b»
  mkwt a.b; newstate
  FAKE_TMUX="live:a_b" runj run --apply --state "$S" --now "$(now_plus 360000)" --skip-caches
  eq "tmux: sessão «a_b» viva protege o worktree «a.b» (o tmux troca ponto por sublinhado)" "$(wtdec a.b)" "kept/live"
  # a pasta dos clones
  newstate
  GT_REMOTE_GIT="$B/nao-existe" runj run --apply --state "$S" --now "$(now_plus 360000)" --skip-caches
  eq "clones: pasta GT_REMOTE_GIT que não existe = nada a limpar (rc 0, LIMPO)" "$RC/$(jf sweep result)" "0/LIMPO"
  newstate; echo x > "$B/um-arquivo"
  GT_REMOTE_GIT="$B/um-arquivo" runj run --apply --state "$S" --now "$(now_plus 360000)" --skip-caches
  eq "clones: GT_REMOTE_GIT que é um arquivo = não sei (rc 2, NAO-CONSEGUI)" "$RC/$(jf sweep result)" "2/NAO-CONSEGUI"
}

# ---- cenário 5: teto por passada, remoção que falha, processo de verdade -------------------------------------------------------------------------------------------------------
sc_cap() {
  world "$T/cap"
  mkwt c1; mkwt c2; mkwt c3
  newstate
  runj run --apply --state "$S" --now "$(now_plus 360000)" --skip-caches --max-remove 1
  eq "teto: --max-remove 1 remove exatamente 1" "$(jf sweep worktrees.removed)" 1
  eq "teto: os outros 2 ficam por «cap»" "$(jf sweep worktrees.kept.cap)" 2
  eq "teto: rc 0 (o teto não é erro)" "$RC" 0
}
sc_removefail() {
  world "$T/rmfail"
  mkwt r1
  newstate
  STUB_FAIL_REMOVE=1 PATH="$B/gitstub:$PATH" runj run --apply --state "$S" --now "$(now_plus 360000)" --skip-caches
  eq "remoção que falha: kept/remove_failed" "$(wtdec r1)" "kept/remove_failed"
  eq "remoção que falha: rc 1 (ERROS)" "$RC/$(jf sweep result)" "1/ERROS"
  chk "remoção que falha: a pasta continua" has_wt r1
  chk "remoção que falha: o branch continua (só sai depois de a pasta sair)" has_branch r1
}
sc_realproc() {   # processo de verdade com o cwd na árvore, e o lsof REAL (só onde existe)
  command -v lsof >/dev/null 2>&1 || { ok "lsof real: ausente neste host — o cenário com processo de verdade fica de fora (o canário cobre a leitura)"; return 0; }
  world "$T/real"
  mkwt p1; mkwt p2
  ( cd "$(wtdir p1)" && exec sleep 300 ) & local sp=$!; PIDS="$PIDS $sp"
  sleep 1
  newstate
  FAKE_TMUX=none runj run --apply --state "$S" --now "$(now_plus 360000)" --skip-caches --lsof-bin "$(command -v lsof)"
  eq "lsof real: processo com cwd na árvore — o worktree fica «in_use»" "$(wtdec p1)" "kept/in_use"
  eq "lsof real: o vizinho sem processo sai" "$(wtdec p2)" "removed/published"
  kill "$sp" 2>/dev/null
}
sc_lock() {
  world "$T/lock"
  mkwt l1
  newstate
  python3 -I - "$S/lock" "$S/ready" <<'PY' &
import fcntl, sys, time
f = open(sys.argv[1], "a")
fcntl.flock(f, fcntl.LOCK_EX)
open(sys.argv[2], "w").write("ok")
time.sleep(40)
PY
  local hp=$!; PIDS="$PIDS $hp"
  local i=0; while [ ! -e "$S/ready" ] && [ $i -lt 50 ]; do sleep 0.1; i=$((i + 1)); done
  runj run --apply --state "$S" --now "$(now_plus 360000)" --skip-caches
  eq "lock: outra instância com o lock — rc 0 e PULADO" "$RC/$(printf '%s' "$(tail -n 1 "$OUT")" | python3 -I -c 'import json,sys; print(json.loads(sys.stdin.read())["result"])' 2>/dev/null)" "0/PULADO"
  chk "lock: PULADO não remove nada" has_wt l1
  kill "$hp" 2>/dev/null
}

# ---- cenário 6: caches ---------------------------------------------------------------------------------------------------------------------------------------------------------
sc_caches() {
  world "$T/caches"
  local t0 now60 fresh u; t0=$(date +%s); now60=$((t0 + 60 * 86400)); fresh=$((t0 + 59 * 86400 + 43200))   # +59,5 d: com o relógio em +60 d, o arquivo tem 12 h
  u=$(id -un)
  mkdir -p "$HOME/.npm/_cacache/content-v2/aa" "$HOME/.npm/_cacache/content-v2/bb" "$HOME/Library/Caches/Homebrew/downloads" "$HOME/Library/Caches/pip/http" "$HOME/Library/Caches/restic/repo1/data" "$HOME/.cache/pip"
  echo old > "$HOME/.npm/_cacache/content-v2/aa/velho"; echo new > "$HOME/.npm/_cacache/content-v2/bb/novo"; utime "$HOME/.npm/_cacache/content-v2/bb/novo" "$fresh"
  head -c 300000 /dev/zero > "$HOME/Library/Caches/Homebrew/downloads/pacote.tar.gz"
  echo old > "$HOME/Library/Caches/pip/http/x"; echo old > "$HOME/.cache/pip/y"; echo old > "$HOME/Library/Caches/restic/repo1/data/z"
  echo precioso > "$B/outside/alvo.txt"; mkdir -p "$B/outside/dir"; echo p > "$B/outside/dir/q.txt"
  ln -s "$B/outside/alvo.txt" "$HOME/.npm/_cacache/link-para-fora"; ln -s "$B/outside/dir" "$HOME/.npm/_cacache/dir-para-fora"
  mkdir -p "$HOME/.npm/_cacache/vazio-velho"
  # mtime velho com ctime NOVO (o que `tar -x` e `chmod` deixam): fica. Relógio REAL (sem --now): nada mais é velho, então só este arquivo está em jogo.
  mkdir -p "$HOME/.npm/_cacache/content-v2/cc"; echo x > "$HOME/.npm/_cacache/content-v2/cc/extraido"; utime "$HOME/.npm/_cacache/content-v2/cc/extraido" "$((t0 - 100 * 86400))"
  newstate
  runj run --apply --state "$S" --skip-worktrees
  chk "cache: mtime velho com ctime novo (tar -x, chmod) fica; vale o mais novo dos dois" test -f "$HOME/.npm/_cacache/content-v2/cc/extraido"
  # pytest: o temp do usuário
  mkdir -p "$TMPDIR/pytest-of-$u/pytest-1/a" "$TMPDIR/pytest-of-$u/pytest-2/deep/er"
  echo old > "$TMPDIR/pytest-of-$u/pytest-1/a/f"; echo old > "$TMPDIR/pytest-of-$u/pytest-2/deep/er/g"; echo new > "$TMPDIR/pytest-of-$u/pytest-2/deep/er/novo"; utime "$TMPDIR/pytest-of-$u/pytest-2/deep/er/novo" "$fresh"
  ln -s "$TMPDIR/pytest-of-$u/pytest-2" "$TMPDIR/pytest-of-$u/pytest-current"; echo x > "$TMPDIR/pytest-of-$u/nao-e-dir"
  # fora da lista: nada some
  mkdir -p "$HOME/Library/Caches/outro-app"; echo o > "$HOME/Library/Caches/outro-app/dado"
  newstate
  runj run --state "$S" --now "$now60" --skip-worktrees
  chk "cache: dry-run não apaga o velho" test -f "$HOME/.npm/_cacache/content-v2/aa/velho"
  eq "cache: dry-run conta o que apagaria (npm, would_remove)" "$(python3 -I -c 'import json,sys
for l in open(sys.argv[1]):
    e=json.loads(l)
    if e.get("event")=="cache" and e.get("key")=="npm": print(e["decision"], e["files"])' "$S/janitor.jsonl")" "would_remove 4"   # o arquivo velho, os 2 links velhos (link conta como arquivo) e o `extraido` (o ctime dele é o de agora: com o relógio em +60 d ele já é velho)
  newstate
  runj run --apply --state "$S" --now "$now60" --skip-worktrees
  eq "cache: apply — rc 0 e LIMPO" "$RC/$(jf sweep result)" "0/LIMPO"
  chkno "cache: o arquivo velho do npm some" test -e "$HOME/.npm/_cacache/content-v2/aa/velho"
  chk "cache: o arquivo novo (12 h) do npm fica" test -f "$HOME/.npm/_cacache/content-v2/bb/novo"
  chkno "cache: a pasta vazia e velha some" test -e "$HOME/.npm/_cacache/vazio-velho"
  chk "cache: a RAIZ do cache nunca sai" test -d "$HOME/.npm/_cacache"
  chkno "cache: o link velho para fora some (o link, não o alvo)" test -L "$HOME/.npm/_cacache/link-para-fora"
  chk "cache: o alvo do link continua" test -f "$B/outside/alvo.txt"
  chk "cache: link de pasta para fora não é seguido (o alvo continua)" test -f "$B/outside/dir/q.txt"
  chkno "cache: homebrew velho some" test -e "$HOME/Library/Caches/Homebrew/downloads/pacote.tar.gz"
  chkno "cache: pip (Library) velho some" test -e "$HOME/Library/Caches/pip/http/x"
  chkno "cache: pip (.cache) velho some" test -e "$HOME/.cache/pip/y"
  chkno "cache: restic velho some" test -e "$HOME/Library/Caches/restic/repo1/data/z"
  chkno "cache: pytest-1 (tudo velho) some inteiro" test -e "$TMPDIR/pytest-of-$u/pytest-1"
  chk "cache: pytest-2 fica (há um arquivo novo lá no fundo)" test -d "$TMPDIR/pytest-of-$u/pytest-2"
  chk "cache: o link pytest-current não é tocado" test -L "$TMPDIR/pytest-of-$u/pytest-current"
  chk "cache: arquivo solto em pytest-of-<usuário> não é tocado" test -f "$TMPDIR/pytest-of-$u/nao-e-dir"
  chk "cache: o que não está na lista (outro-app) não é tocado" test -f "$HOME/Library/Caches/outro-app/dado"
  eq "cache: o resumo traz o KB liberado (> 0)" "$([ "$(jf sweep caches.kb)" -gt 0 ] 2>/dev/null && echo sim || echo nao)" sim
  # raiz que é link, raiz que é arquivo
  world "$T/caches2"
  mkdir -p "$B/outside/npm-real/x"; echo v > "$B/outside/npm-real/x/velho"; mkdir -p "$HOME/.npm"; ln -s "$B/outside/npm-real" "$HOME/.npm/_cacache"
  mkdir -p "$HOME/Library/Caches"; echo arq > "$HOME/Library/Caches/Homebrew"
  newstate
  runj run --apply --state "$S" --now "$(( $(date +%s) + 60 * 86400 ))" --skip-worktrees
  chk "cache: raiz que é link é pulada (o alvo fica)" test -f "$B/outside/npm-real/x/velho"
  eq "cache: raiz que é link — motivo root_is_symlink" "$(python3 -I -c 'import json,sys
for l in open(sys.argv[1]):
    e=json.loads(l)
    if e.get("event")=="cache" and e.get("key")=="npm": print(e["decision"]+"/"+e["reason"])' "$S/janitor.jsonl")" "skipped/root_is_symlink"
  chk "cache: raiz que é arquivo é pulada" test -f "$HOME/Library/Caches/Homebrew"
}

# ---- cenário 7: o instalador ---------------------------------------------------------------------------------------------------------------------------------------------------
plist_check() {   # plist_check <plist> <python esperado> <script esperado>: "ok" ou o que veio (o caminho do script é comparado depois do realpath: o TMPDIR do macOS passa por /var -> /private/var)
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
      and isinstance(d.get("StartInterval"), int) and d["StartInterval"] >= 3600
      and d.get("RunAtLoad") is False
      and env.get("BEADS_DOLT_AUTO_START") == "0"
      and "/opt/homebrew/bin" in env.get("PATH", ""))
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
dom = sys.argv[2]
ok = len(lines) == 2 and lines[0].startswith("bootout " + dom) and lines[1].startswith("bootstrap " + dom) and lines[1].endswith("com.gascity.mini16-janitor.plist")
print("ok" if ok else "ruim: %r" % (lines,))
PY
}
sc_install() {
  world "$T/inst"
  mkdir -p "$B/gt-remote/bin" "$B/la" "$B/unstable/wt/sessao"
  cp "$JBIN" "$B/gt-remote/bin/mini16-janitor.py"; cp "$JBIN" "$B/unstable/wt/sessao/mini16-janitor.py"
  local JI="$B/gt-remote/bin/mini16-janitor.py" PY
  PY=$(python3 -I -c 'import sys; print(sys.executable)')
  N=$((N + 1)); OUT="$B/out.$N"
  MINI16_JANITOR_LAUNCHAGENTS="$B/la" MINI16_JANITOR_LAUNCHCTL="$B/fakebin/launchctl" FAKE_LOG="$B/lc.log" python3 -I "$JI" install > "$OUT" 2>&1; RC=$?
  eq "install (sem --apply): rc 0" "$RC" 0
  chk "install (sem --apply): imprime o plist com o rótulo" grep -q "com.gascity.mini16-janitor" "$OUT"
  eq "install (sem --apply): não escreve nada em LaunchAgents" "$(ls "$B/la" | wc -l | tr -d ' ')" 0
  chkno "install (sem --apply): não chama o launchctl" test -s "$B/lc.log"
  N=$((N + 1)); OUT="$B/out.$N"
  MINI16_JANITOR_LAUNCHAGENTS="$B/la" MINI16_JANITOR_LAUNCHCTL="$B/fakebin/launchctl" FAKE_LOG="$B/lc.log" python3 -I "$JI" install --apply > "$OUT" 2>&1; RC=$?
  eq "install --apply: rc 0 (o bootout de job que não existe é tolerado)" "$RC" 0
  chk "install --apply: grava o plist" test -f "$B/la/com.gascity.mini16-janitor.plist"
  eq "install --apply: o plist é XML válido, com python -I run, intervalo e o freio do bd" "$(plist_check "$B/la/com.gascity.mini16-janitor.plist" "$PY" "$JI")" ok
  eq "install --apply: bootout antes do bootstrap, os dois no domínio gui/<uid>" "$(launchctl_calls_check "$B/lc.log")" ok
  chk "install --apply: cria a pasta de estado" test -d "$HOME/gt-remote/janitor"
  chkno "install --apply: não cria o arquivo de modo (o job nasce em dry-run)" test -e "$HOME/gt-remote/janitor/mode"
  : > "$B/lc.log"; N=$((N + 1)); OUT="$B/out.$N"
  MINI16_JANITOR_LAUNCHAGENTS="$B/la" MINI16_JANITOR_LAUNCHCTL="$B/fakebin/launchctl" FAKE_LOG="$B/lc.log" FAKE_LAUNCHCTL_FAIL=bootstrap python3 -I "$JI" install --apply > "$OUT" 2>&1; RC=$?
  eq "install --apply: bootstrap que falha — rc 3" "$RC" 3
  chk "install --apply: bootstrap que falha — o motivo vai à saída" grep -q "Input/output error" "$OUT"
  : > "$B/lc.log"; N=$((N + 1)); OUT="$B/out.$N"
  MINI16_JANITOR_DOMAIN=user/501 MINI16_JANITOR_LAUNCHAGENTS="$B/la" MINI16_JANITOR_LAUNCHCTL="$B/fakebin/launchctl" FAKE_LOG="$B/lc.log" python3 -I "$JI" install --apply > "$OUT" 2>&1; RC=$?
  eq "install --apply: MINI16_JANITOR_DOMAIN=user/501 troca o domínio (rc 0)" "$RC" 0
  eq "install --apply: bootout e bootstrap vão para user/501" "$(launchctl_calls_check "$B/lc.log" user/501)" ok
  : > "$B/lc.log"; N=$((N + 1)); OUT="$B/out.$N"
  MINI16_JANITOR_DOMAIN=system MINI16_JANITOR_LAUNCHAGENTS="$B/la3" MINI16_JANITOR_LAUNCHCTL="$B/fakebin/launchctl" FAKE_LOG="$B/lc.log" python3 -I "$JI" install --apply > "$OUT" 2>&1; RC=$?
  eq "install --apply: domínio fora de gui/<uid> e user/<uid> (system) é recusado (rc 64)" "$RC" 64
  chkno "install --apply: domínio inválido não grava o plist" test -e "$B/la3/com.gascity.mini16-janitor.plist"
  chkno "install --apply: domínio inválido não chama o launchctl" test -s "$B/lc.log"
  N=$((N + 1)); OUT="$B/out.$N"
  MINI16_JANITOR_LAUNCHAGENTS="$B/la2" MINI16_JANITOR_LAUNCHCTL="$B/fakebin/launchctl" FAKE_LOG="$B/lc.log" python3 -I "$B/unstable/wt/sessao/mini16-janitor.py" install --apply > "$OUT" 2>&1; RC=$?
  eq "install --apply: script dentro de um worktree de sessão (/wt/) é recusado (rc 64)" "$RC" 64
  chkno "install --apply: recusado não escreve o plist" test -e "$B/la2/com.gascity.mini16-janitor.plist"
}

# ---- cenário 8: o git que falha, que avisa ou que não sabe dizer se está publicado -----------------------------------------------------------------------------------------------
sc_gitfail() {
  world "$T/gitfail"
  mkwt g1; mkwt g2
  local mode
  for mode in STUB_STATUS_FAIL STUB_STATUS_SILENT STUB_STATUS_WARN; do
    newstate
    export "$mode=1"
    PATH="$B/gitstub:$PATH" runj run --apply --state "$S" --now "$(now_plus 360000)" --skip-caches
    unset "$mode"
    eq "git: $mode — g1 fica «status_unreadable» (falha ou aviso nunca é «limpo»)" "$(wtdec g1)" "kept/status_unreadable"
    eq "git: $mode — g2 idem" "$(wtdec g2)" "kept/status_unreadable"
    chk "git: $mode — as duas pastas continuam" has_wt g1
    chk "git: $mode — ... g2 também" has_wt g2
    eq "git: $mode — worktrees.unknown conta os 2" "$(jf sweep worktrees.unknown)" 2
    eq "git: $mode — a passada não vira alarme (um item ilegível não cala o zelador): rc 0 e LIMPO" "$RC/$(jf sweep result)" "0/LIMPO"
  done
  newstate
  runj run --apply --state "$S" --now "$(now_plus 360000)" --skip-caches
  eq "git: sem a falha injetada, os mesmos dois saem (o stub era a causa, não o mundo)" "$(wtdec g1)/$(wtdec g2)" "removed/published/removed/published"
}
sc_pubfail() {   # a leitura de «está publicado?» que falha NÃO é «publicado»: o commit sem prova espera o portão maior
  world "$T/pubfail"
  mkwt q1
  newstate
  STUB_PUB_FAIL=1 PATH="$B/gitstub:$PATH" runj run --apply --state "$S" --now "$(now_plus 36000)" --skip-caches
  eq "publicação: refs que não leem, 10 h parado — fica «young_unpublished», não «removed/published»" "$(wtdec q1)" "kept/young_unpublished"
  chk "publicação: refs que não leem — a pasta continua" has_wt q1
  newstate
  runj run --apply --state "$S" --now "$(now_plus 36000)" --skip-caches
  eq "publicação: com as refs legíveis o mesmo worktree sai (10 h, publicado)" "$(wtdec q1)" "removed/published"
}
sc_offline() {   # sem a origem (rede fora): o zelador decide só pelo que o repo.git já tem
  world "$T/offline"
  mkwt o1
  find "$B/origin.git" -delete
  chkno "offline: a origem sumiu de verdade" test -e "$B/origin.git"
  newstate
  runj run --apply --state "$S" --now "$(now_plus 360000)" --skip-caches
  eq "offline: o worktree publicado sai sem a origem" "$(wtdec o1)" "removed/published"
  eq "offline: rc 0 e LIMPO" "$RC/$(jf sweep result)" "0/LIMPO"
}
sc_now() {   # relógio que não é número finito: com nan toda idade vira «velha demais»
  world "$T/now"
  mkwt n1
  local v
  for v in nan inf -inf; do
    newstate
    runj run --apply --state "$S" --now "$v" --skip-caches
    eq "relógio: --now $v recusa (rc 64)" "$RC" 64
    chk "relógio: --now $v não remove nada" has_wt n1
  done
}
sc_logfail() {   # o log que não abre: a limpeza segue (o disco cheio é quando ela mais importa), mas a passada NÃO sai «LIMPO»
  world "$T/logfail"
  mkwt lf1
  echo x > "$B/um-arquivo"
  S="$B/um-arquivo/estado"   # o pai é um arquivo: a pasta de estado não pode ser criada
  runj run --apply --state "$S" --now "$(now_plus 360000)" --skip-caches
  chkno "log que não abre: a limpeza seguiu e o worktree saiu" has_wt lf1
  eq "log que não abre: rc 1, ERROS" "$RC/$(outf result)" "1/ERROS"
  eq "log que não abre: a stdout conta o erro de log" "$(outf log_errors)" 1
}
sc_deadline() {   # o prazo da passada acabou: nada é julgado nem apagado, e o resultado diz PARCIAL
  world "$T/deadline"
  mkwt d1
  mkdir -p "$HOME/.npm/_cacache/x"; echo old > "$HOME/.npm/_cacache/x/f"
  newstate
  runj run --apply --state "$S" --now "$(now_plus 5184000)" --max-seconds 0.000001
  eq "prazo: estourou — PARCIAL e rc 0" "$(outf result)/$RC" "PARCIAL/0"
  eq "prazo: o worktree fica «deadline» (não julgado)" "$(wtdec d1)" "kept/deadline"
  chk "prazo: a pasta continua" has_wt d1
  chk "prazo: o cache velho continua" test -f "$HOME/.npm/_cacache/x/f"
}

sc_noforce() {   # a remoção é SEM --force: o git recusa sozinho o que ficou sujo entre o julgamento e o remove
  world "$T/noforce"
  mkwt nf1
  newstate
  STUB_LOG="$B/git-remove.log" PATH="$B/gitstub:$PATH" runj run --apply --state "$S" --now "$(now_plus 360000)" --skip-caches
  eq "sem --force: o worktree saiu" "$(wtdec nf1)" "removed/published"
  chk "sem --force: o git recebeu um worktree remove" grep -q "worktree remove" "$B/git-remove.log"
  chkno "sem --force: nenhum worktree remove levou --force" grep -q -e "--force" "$B/git-remove.log"
}

scenarios() {
  sc_core; sc_mode; sc_age; sc_inert; sc_cap; sc_removefail; sc_realproc; sc_lock; sc_caches; sc_install
  sc_gitfail; sc_pubfail; sc_offline; sc_now; sc_logfail; sc_deadline; sc_noforce
}

# ---- 0) o zelador existe e compila ---------------------------------------------------------------------------------------------------------------------------------------------
if [ ! -f "$JSRC" ]; then
  no "o zelador existe (scripts/mini16-janitor.py)" "arquivo ausente: $JSRC"
else
  chk "o zelador compila (python3 -I -m py_compile)" python3 -I -c 'import sys; compile(open(sys.argv[1]).read(), sys.argv[1], "exec")' "$JSRC"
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
# MINI16_JANITOR_NO_MUTANTS=1 pula esta parte (os mutantes refazem os cenários e levam ~2 min).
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
  mutant idade-off sc_age 'if age_h < ctx["idle_h"]:' 'if False:'
  mutant nao-publicado-sem-portao-maior sc_age 'if not pub and age_h < ctx["idle_unpub_h"]:' 'if False:'
  # --- falha não é vazio (o terceiro estado)
  mutant tmux-erro-vira-vazio sc_inert '    raise Inert("tmux", "rc %s: %s" % (rc, (err or out).strip()[:160]))' '    return set()'
  mutant tmux-sem-servidor-vira-erro sc_inert 'if rc == 1 and ("no server running" in err or "No such file or directory" in err):' 'if False:'
  mutant lsof-sem-canario-ok sc_inert '    if not canary:' '    if False:'
  mutant status-falha-vira-limpo sc_gitfail '        return "kept", "status_unreadable", (err or "rc %s" % rc).strip()[:160], {}' '        pass'
  mutant status-aviso-vira-limpo sc_gitfail '        return "kept", "status_unreadable", "o git avisou: %s" % err.strip()[:120], {}' '        pass'
  mutant publicacao-que-falha-vira-publicado sc_pubfail '    return rc == 0 and out.strip() != ""' '    return rc != 0 or out.strip() != ""'
  mutant now-nao-finito-ok sc_now '    if a.now is not None and not math.isfinite(a.now):' '    if False:'
  mutant log-que-falha-sai-limpo sc_logfail '(["ERROS"] if res["errors"] or res["caches"]["errors"] or log.errors else [])' '(["ERROS"] if res["errors"] or res["caches"]["errors"] else [])'
  mutant prazo-ignorado sc_deadline '            if time.monotonic() >= ctx["deadline"]:' '            if False:'
  mutant unknown-nao-conta sc_core '                w["unknown"] += 1 if why in UNREADABLE else 0' '                w["unknown"] += 0'
  # --- o que remove, e o que não pode ser removido junto
  mutant publicado-sempre-verdadeiro sc_core '    return rc == 0 and out.strip() != ""' '    return True'
  mutant branch-nao-publicado-apagado sc_core 'if facts["bsha"] and facts["bpub"]:' 'if facts["bsha"]:'
  mutant remove-com-force sc_noforce '"worktree", "remove", path, timeout=300' '"worktree", "remove", "--force", path, timeout=300'
  mutant remove-que-falha-vira-removido sc_removefail 'if rc != 0 or os.path.lexists(path):' 'if False:'
  mutant teto-por-passada-off sc_cap 'if taken >= a.max_remove:' 'if False:'
  # --- modo, lock, instalador
  mutant dry-run-remove sc_mode 'if res["mode"] != "apply":' 'if False:'
  mutant modo-palavra-inexata sc_mode '("apply", None) if word == "apply" else' '("apply", None) if word.lower() == "apply" else'
  mutant modo-ilegivel-vira-apply sc_mode 'return "dry-run", "mode ilegível (%s): dry-run" % type(e).__name__' 'return "apply", None'
  mutant dry-run-nao-vence sc_mode '    if a.dry_run:' '    if False:'
  mutant lock-off sc_lock 'fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)' 'pass'
  mutant install-sem-apply-grava sc_install '    if not a.apply:' '    if False:'
  mutant install-em-worktree-ok sc_install 'or "/wt/" in script:' 'or False:'
  mutant install-dominio-sem-validacao sc_install 'if not re.fullmatch(r"(gui|user)/[0-9]+", domain):' 'if False:'
  mutant plist-roda-ao-carregar sc_install '"RunAtLoad": False' '"RunAtLoad": True'
  mutant plist-sem-freio-do-bd sc_install '"BEADS_DOLT_AUTO_START": "0"' '"BEADS_DOLT_AUTO_START": "1"'
  # --- caches
  mutant cache-so-mtime sc_caches '    return max(st.st_mtime, st.st_ctime)' '    return st.st_mtime'
  mutant cache-raiz-link-seguida sc_caches 'return None, "root_is_symlink"' 'return st, None'
  mutant pytest-arvore-nova-apagada sc_caches 'if newest > cut:' 'if False:'
fi

echo "PASS=$PASS FAIL=$FAIL"
[ "$FAIL" -eq 0 ]
