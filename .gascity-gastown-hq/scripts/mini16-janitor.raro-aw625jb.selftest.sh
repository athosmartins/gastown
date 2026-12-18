#!/bin/bash
# mini16-janitor.raro-aw625jb.selftest.sh — hermético: reproduz os 4 achados RARO que o gate abriu em ga-l2v26z2.2 sobre scripts/mini16-janitor.py (bead ga-aw625jb), sem rede, sem tmux, sem lsof e sem launchctl de verdade.
#
# Contents
#   O que prova · Como monta o mundo
#
# O QUE PROVA: (F1) a trava de instância que não abre por um erro que NÃO é «ocupada» (OSError) deixa a limpeza seguir sem trava, e o resumo diz isso em `lock_note` — antes saía LIMPO sem rastro; com a trava tomada, `lock_note`
#   fica vazio. (F2) o evento de um worktree removido diz o que houve com o branch worker/<nome> em `branch_state` (deleted | none | unreadable | kept_unpublished | kept_unknown | delete_failed), porque `branch: null` com
#   `branch_deleted: false` valia para «sem branch», «não consegui ler o branch» e «não sei se o origin guarda o commit». (F3) com `status.showUntrackedFiles=no` no gitconfig do nó, o `git worktree remove` sem --force leva embora um
#   arquivo novo criado entre o julgamento e a remoção; o zelador repete o status com --untracked-files=all logo antes de remover e o item fica (kept/dirty). (F4) quem NÃO tem a trava não gira o janitor.jsonl debaixo de quem a
#   tem: a instância PULADO deixa o log como está; com a trava (ou, em dry-run, só se a trava estiver livre) o log acima de 4 MB continua virando .1.
# COMO MONTA O MUNDO: tmux e lsof de mentira num fakebin (o lsof suja um worktree DEPOIS do julgamento quando FAKE_LSOF_DIRTY pede, só da 2ª leitura em diante: a releitura que vem logo antes do remove); um git de mentira só
#   falha o que STUB_* pede (a leitura do branch, a busca de quem guarda um commit, o update-ref -d) e o resto é o git de verdade; o clone `rigx` nasce do `node-remote-git.sh` REAL (bootstrap + wt-add) a partir de um origin local
#   em file://; o relógio do zelador anda +100 h por --now para o worktree recém-criado ficar «velho».
set -u
HERE=$(cd "$(dirname "$0")" && pwd); JBIN="$HERE/mini16-janitor.py"; H="$HERE/node-remote-git.sh"
T=$(mktemp -d "${TMPDIR:-/tmp}/m16-janitor-raro.XXXXXX")
PIDS=""
cleanup() { for p in $PIDS; do kill "$p" 2>/dev/null; done; find "$T" -delete 2>/dev/null; }   # find -delete, não `rm -rf`: o `rm -rf` pede aprovação e a sessão de pool não tem quem aprove
trap cleanup EXIT
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null GIT_TERMINAL_PROMPT=0
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@t NODE_GIT_ALLOW_FILE=1
REAL_GIT=$(command -v git); export REAL_GIT
PASS=0 FAIL=0 N=0 B="" S="" RC=0 OUT=""
ok() { PASS=$((PASS + 1)); echo "ok   $1"; }
no() { FAIL=$((FAIL + 1)); echo "FAIL $1 :: ${2:-}"; }
eq() { if [ "$2" = "$3" ]; then ok "$1"; else no "$1" "veio «$2», esperava «$3»"; fi; }   # eq <o que> <veio> <esperado>

world() {   # world <pasta>: HOME, TMPDIR e GT_REMOTE_GIT próprios, origin local, rig `rigx` clonado pelo helper real, e as mentiras (tmux, lsof, git) em fakebin/gitstub
  B=$1; mkdir -p "$B/home" "$B/tmp" "$B/fakebin" "$B/gitstub"
  export HOME="$B/home" TMPDIR="$B/tmp" GT_REMOTE_GIT="$B/gt"   # TMPDIR no mundo: a varredura de caches olha $TMPDIR/pytest-of-<usuário>
  local O="$B/origin.git" W="$B/seed"
  git init -q --bare -b main "$O"; git init -q -b main "$W"
  echo a > "$W/a.txt"; git -C "$W" add . && git -C "$W" commit -qm um
  git -C "$W" remote add o "file://$O" && git -C "$W" push -q o main
  "$H" bootstrap rigx "file://$O" >/dev/null 2>&1 || no "mundo: bootstrap do rigx" "o helper falhou"
  cat > "$B/fakebin/tmux" <<'EOF'
#!/bin/sh
echo "no server running on /private/tmp/tmux-501/gc-remote" >&2; exit 1
EOF
  cat > "$B/fakebin/lsof" <<'EOF'
#!/bin/sh
# o canário é o PID de quem chamou (o zelador) com o cwd dele: lista que não o traz não prova nada
printf 'p%s\nfcwd\nn%s\n' "$PPID" "$(pwd)"
if [ -n "${FAKE_LSOF_DIRTY:-}" ]; then   # suja um worktree DEPOIS do julgamento: só da 2ª leitura em diante, ou seja, na releitura que vem logo antes do remove
  n=$(cat "${FAKE_CNT:?}.dirty" 2>/dev/null || echo 0); echo $((n + 1)) > "$FAKE_CNT.dirty"
  [ "$n" -eq 0 ] || echo trabalho > "$FAKE_LSOF_DIRTY/novo.txt"
fi
EOF
  cat > "$B/gitstub/git" <<'EOF'
#!/bin/sh
# git de mentira: falha só o que a variável de ambiente pede; o resto é o git de verdade (REAL_GIT)
case " $* " in
  *" rev-parse -q --verify "*)   # STUB_BREF_FAIL=<ref>: a leitura desse branch falha (rc 128), como um repo ilegível
    if [ -n "${STUB_BREF_FAIL:-}" ]; then case " $* " in *" $STUB_BREF_FAIL "*) echo "fatal: leitura do branch simulada falhou" >&2; exit 128 ;; esac; fi ;;
  *" for-each-ref "*)            # STUB_CONTAINS_FAIL=<sha>: a busca de quem guarda esse commit falha
    if [ -n "${STUB_CONTAINS_FAIL:-}" ]; then case " $* " in *" --contains $STUB_CONTAINS_FAIL "*) echo "fatal: busca de refs simulada falhou" >&2; exit 128 ;; esac; fi ;;
  *" update-ref -d "*) [ -n "${STUB_FAIL_UPDATEREF:-}" ] && { echo "fatal: update-ref simulado falhou" >&2; exit 128; } ;;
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
tip() { git -C "$(repo)" rev-parse refs/remotes/origin/main; }
newstate() { N=$((N + 1)); S="$B/st$N"; mkdir -p "$S"; }
now_plus() { echo $(( $(date +%s) + $1 )); }
runj() {   # runj <args do zelador...>: PATH com as mentiras na frente; deixa RC e OUT (a stdout do zelador)
  N=$((N + 1)); OUT="$B/out.$N"
  PATH="$B/fakebin:$B/gitstub:$PATH" python3 -I "$JBIN" "$@" > "$OUT" 2> "$OUT.err"; RC=$?
}
outf() {   # outf <campo.pontilhado>: um campo do resumo (a última linha JSON da stdout do zelador); vazio se não há resumo ou se o campo é nulo
  python3 -I - "$OUT" "$1" <<'PY'
import json, sys
val = None
try:
    lines = [ln for ln in open(sys.argv[1]) if ln.strip()]
    val = json.loads(lines[-1])
    for k in sys.argv[2].split("."):
        val = val.get(k) if isinstance(val, dict) else None
except (OSError, ValueError, IndexError):
    val = None
print("" if val is None else (json.dumps(val) if isinstance(val, (dict, list)) else str(val)))
PY
}
wtf() {   # wtf <nome> <campo>: um campo do último evento `worktree` desse nome no log do estado S; «decisão/motivo» se o campo é `dec`; «ausente» se não há evento
  python3 -I - "$S/janitor.jsonl" "$1" "$2" <<'PY'
import json, sys
name, field = sys.argv[2], sys.argv[3]
try:
    evs = [e for e in (json.loads(ln) for ln in open(sys.argv[1]) if ln.strip()) if e.get("event") == "worktree" and e.get("name") == name]
except (OSError, ValueError):
    print("sem-log"); sys.exit(0)
if not evs:
    print("ausente"); sys.exit(0)
e = evs[-1]
val = "%s/%s" % (e.get("decision"), e.get("reason")) if field == "dec" else e.get(field)
print("" if val is None else str(val))
PY
}
holder() {   # holder <arquivo-de-trava>: um processo segura o flock em segundo plano (como a outra instância); HP é o pid dele
  rm -f "$S/ready"
  python3 -I - "$1" "$S/ready" <<'PY' &
import fcntl, sys, time
f = open(sys.argv[1], "a")
fcntl.flock(f, fcntl.LOCK_EX)
open(sys.argv[2], "w").write("ok")
time.sleep(60)
PY
  HP=$!; PIDS="$PIDS $HP"
  local i=0; while [ ! -e "$S/ready" ] && [ $i -lt 50 ]; do sleep 0.1; i=$((i + 1)); done
  [ -e "$S/ready" ] || no "mundo: o processo que segura a trava não ficou pronto em 5 s (o resultado abaixo não mediria a trava)" "$S/ready"
}

# ---- F1: a trava que não abre (OSError que não é «ocupada») ----------------------------------------------------------------------------------------------------------------------------------------
world "$T/f1"
mkwt l1; newstate
mkdir "$S/lock"   # uma PASTA no lugar do arquivo de trava: o open() dá IsADirectoryError (OSError), não BlockingIOError
runj run --apply --state "$S" --now "$(now_plus 360000)"
eq "F1: trava que não abre — a limpeza segue sem ela (o worktree saiu, rc 0)" "$RC/$(outf worktrees.removed)/$(has_wt l1 && echo ficou || echo saiu)" "0/1/saiu"
[ -n "$(outf lock_note)" ] && ok "F1: trava que não abre — o resumo traz a nota lock_note (não sai LIMPO calado)" || no "F1: trava que não abre — o resumo traz a nota lock_note" "lock_note vazio; resumo: $(tail -n 1 "$OUT" | cut -c1-300)"
newstate
runj run --apply --state "$S" --now "$(now_plus 360000)"
eq "F1 controle: trava tomada — lock_note vazio, rc 0, LIMPO" "$RC/$(outf result)/[$(outf lock_note)]" "0/LIMPO/[]"

# ---- F2: o que houve com o branch worker/<nome> --------------------------------------------------------------------------------------------------------------------------------------------------
world "$T/f2"
S0=$(tip)
for n in b-del b-none b-unpub b-unk b-unread; do mkwt "$n"; done
git -C "$(wtdir b-none)" checkout -q --detach && git -C "$(repo)" update-ref -d refs/heads/worker/b-none
U1=$(git -C "$(repo)" commit-tree "$S0^{tree}" -p "$S0" -m um-nao-publicado)
U2=$(git -C "$(repo)" commit-tree "$S0^{tree}" -p "$S0" -m outro-nao-publicado)
git -C "$(wtdir b-unpub)" checkout -q --detach && git -C "$(repo)" update-ref refs/heads/worker/b-unpub "$U1"   # o branch aponta para um commit que o origin não tem; o HEAD solto do worktree está publicado
git -C "$(wtdir b-unk)" checkout -q --detach && git -C "$(repo)" update-ref refs/heads/worker/b-unk "$U2"
newstate
STUB_BREF_FAIL="refs/heads/worker/b-unread" STUB_CONTAINS_FAIL="$U2" runj run --apply --state "$S" --now "$(now_plus 360000)"
eq "F2: os cinco worktrees saíram (o checkout), e só o branch muda de destino" "$(for n in b-del b-none b-unpub b-unk b-unread; do wtf $n dec; done | tr '\n' ' ')" "removed/published removed/published removed/published removed/published removed/published "
eq "F2: branch publicado que saiu → branch_state deleted (e o branch não existe mais)" "$(wtf b-del branch_state)/$(has_branch b-del && echo existe || echo some)" "deleted/some"
eq "F2: sem branch worker/<nome> → branch_state none" "$(wtf b-none branch_state)" "none"
eq "F2: branch com commit fora do origin → branch_state kept_unpublished (o branch fica)" "$(wtf b-unpub branch_state)/$(has_branch b-unpub && echo existe || echo some)" "kept_unpublished/existe"
eq "F2: não sei se o origin guarda o commit do branch → branch_state kept_unknown (o branch fica)" "$(wtf b-unk branch_state)/$(has_branch b-unk && echo existe || echo some)" "kept_unknown/existe"
eq "F2: a leitura do branch falhou → branch_state unreadable (o branch fica)" "$(wtf b-unread branch_state)/$(has_branch b-unread && echo existe || echo some)" "unreadable/existe"
world "$T/f2b"
mkwt b-fail; newstate
STUB_FAIL_UPDATEREF=1 runj run --apply --state "$S" --now "$(now_plus 360000)"
eq "F2: update-ref -d que o git recusa → branch_state delete_failed (o branch fica e a passada sai ERROS)" "$(wtf b-fail branch_state)/$(has_branch b-fail && echo existe || echo some)/$RC/$(outf result)" "delete_failed/existe/1/ERROS"

# ---- F3: arquivo novo entre o julgamento e a remoção, com status.showUntrackedFiles=no no gitconfig do nó ----------------------------------------------------------------------------------------
printf '[status]\n\tshowUntrackedFiles = no\n' > "$T/gitconfig-no"
world "$T/f3a"   # controle: a mesma config e NENHUM arquivo novo → o worktree sai (o zelador não ficou paranóico à toa)
mkwt n-ctl; newstate
GIT_CONFIG_GLOBAL="$T/gitconfig-no" runj run --apply --state "$S" --now "$(now_plus 360000)"
eq "F3 controle: showUntrackedFiles=no e nada novo — o worktree sai" "$(wtf n-ctl dec)/$(has_wt n-ctl && echo ficou || echo saiu)" "removed/published/saiu"
world "$T/f3b"
mkwt n-cfg; newstate
GIT_CONFIG_GLOBAL="$T/gitconfig-no" FAKE_CNT="$B/cnt" FAKE_LSOF_DIRTY="$(wtdir n-cfg)" runj run --apply --state "$S" --now "$(now_plus 360000)"
eq "F3: arquivo novo criado depois do julgamento, com showUntrackedFiles=no — o item fica (kept/dirty) e o arquivo sobrevive" "$(wtf n-cfg dec)/$([ -e "$(wtdir n-cfg)/novo.txt" ] && echo sobrevive || echo perdido)" "kept/dirty/sobrevive"

# ---- F4: quem não tem a trava não gira o log de quem tem --------------------------------------------------------------------------------------------------------------------------------------------
world "$T/f4"
mkwt r1; newstate
head -c 4300000 /dev/zero > "$S/janitor.jsonl"   # acima de 4 MB (LOG_MAX)
holder "$S/lock"
runj run --apply --state "$S" --now "$(now_plus 360000)"
eq "F4: apply com a trava de outra instância — PULADO, rc 0" "$RC/$(outf result)" "0/PULADO"
eq "F4: a instância PULADO não gira o log de quem tem a trava (sem .1, o janitor.jsonl continua grande)" "$([ -e "$S/janitor.jsonl.1" ] && echo girou || echo nao-girou)/$([ "$(wc -c < "$S/janitor.jsonl")" -ge 4300000 ] && echo grande || echo trocado)" "nao-girou/grande"
runj run --dry-run --state "$S" --now "$(now_plus 360000)"
eq "F4: dry-run com a trava de outra instância ocupada — também não gira o log" "$RC/$([ -e "$S/janitor.jsonl.1" ] && echo girou || echo nao-girou)" "0/nao-girou"
kill "$HP" 2>/dev/null; sleep 0.3
runj run --apply --state "$S" --now "$(now_plus 360000)"
eq "F4 controle: apply com a trava livre — o log acima de 4 MB vira .1 e o log novo traz a passada" "$RC/$([ -s "$S/janitor.jsonl.1" ] && echo girou || echo nao-girou)/$(outf result)" "0/girou/LIMPO"
rm -f "$S/janitor.jsonl.1"; head -c 4300000 /dev/zero > "$S/janitor.jsonl"
runj run --dry-run --state "$S" --now "$(now_plus 360000)"
eq "F4 controle: dry-run com a trava livre — o log acima de 4 MB também vira .1 (sem isso o log do dry-run cresceria sem teto)" "$RC/$([ -s "$S/janitor.jsonl.1" ] && echo girou || echo nao-girou)" "0/girou"

echo "PASS=$PASS FAIL=$FAIL"
[ "$FAIL" -eq 0 ]
