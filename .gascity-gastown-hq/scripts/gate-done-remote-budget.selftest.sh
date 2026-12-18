#!/usr/bin/env bash
# gate-done-remote-budget.selftest.sh — o teste que REPRODUZ o bug da ga-phpp1n9 (travado antes do conserto: docs/runbooks/repro-lock.md).
# O bug (medido em ~/.gastown/logs/remote-shim-{mini16,mbp}.log, 10-12/12): o gate-done-remote.py não sabe quanto prazo o wrapper lhe deu. Cada passo tem o seu teto
# (fetch 240 s, guards 270 s, worktree 240 s, push 240 s...) e a SOMA passa dos 300 s do wrapper, que então mata o grupo com SIGKILL (rc 124): 3 de 20 entregas reais do WA morreram
# assim, e cada kill deixa worktree + branch local, que a próxima tentativa recusa com «recolha à mão antes» (o worker do nó não alcança o mini: a bead trava).
# Dois sintomas, dois casos (+ um controle que passa antes e depois):
#   1. PRAZO CURTO: o wrapper diz o prazo dele em REMOTE_SHIM_TIMEOUT_S; sem sobra para o worktree + push + blocos do gate-done.md + soltar a bead, recusa 2 ANTES de escrever qualquer coisa.
#   2. KILL NO MEIO + RETRY: o grupo morre no meio dos blocos do gate-done.md (SIGKILL, como o wrapper); o resto que a PRÓPRIA execução criou é recolhido na tentativa seguinte.
# Casos de borda, mutantes e os rigs ficam em gate-done-remote.selftest.sh (este arquivo é o travado: mais casos vão em OUTRO arquivo).
# Uso: bash scripts/gate-done-remote-budget.selftest.sh   (EXE_UNDER_TEST=<caminho> prova outro executável)
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"
HQ="$(cd "$HERE/.." && pwd)"
EXE_SRC="${EXE_UNDER_TEST:-$HERE/gate-done-remote.py}"
# mktemp: vazio/não-pasta → sai 2; falhou/ilegível (mktemp, cd ou pwd -P) → sai 2 antes de armar o trap, nunca T vazio (bash 5.3) nem $PWD (bash 3.2) (ga-t37co63)
T=$(mktemp -d "${TMPDIR:-/tmp}/gdr-budget.XXXXXX") && [ -n "$T" ] && [ -d "$T" ] && T=$(cd "$T" && pwd -P) || { echo "mktemp falhou: sem diretório de trabalho" >&2; exit 2; }
trap 'chmod -R u+rwX "$T" 2>/dev/null; find "$T" -mindepth 1 -delete 2>/dev/null; rmdir "$T" 2>/dev/null' EXIT
n=0; fails=0
ok() { n=$((n+1)); if [ "$1" = 0 ]; then echo "ok   $2"; return; fi; echo "FAIL $2"; fails=$((fails+1)); [ -s "$T/err" ] && echo "     (stderr: $(head -c 400 "$T/err" | tr '\n' ' '))"; return 0; }
has() { grep -qF -- "$2" "$1" 2>/dev/null; }

BIN="$T/bin"; ORIGIN="$T/origin.git"; OUTER="$T/outer"; CITY="$OUTER/city"; MIRROR="$CITY/.gc/hetzner-mirror/repos/gascity.git"; DB="$T/db.json"; BDLOG="$T/bd.log"
SESS="dog-remote-abc123"; ALIAS="dog-remote-1"; SLUG="remoto-teste-do-atalho"; BR="fix/ga-t1-$SLUG"
mkdir -p "$BIN" "$T/home"

# ── bd e gc falsos (o mesmo desenho de gate-done-remote.selftest.sh): o "banco" é um JSON; cada chamada vai para bd.log. FAKE_BD_SLEEP="create:40" dorme 40 s DEPOIS de registrar a chamada `create` ──
cat > "$BIN/bd" <<'EOF'
#!/usr/bin/env python3
import json, os, sys, time
a = sys.argv[1:]; T = os.path.dirname(os.path.dirname(os.path.realpath(__file__))); db_path = T + "/db.json"; env = os.environ.get
with open(T + "/bd.log", "a") as f: f.write(" ".join(a) + "\n")
if a[:1] == ["-C"]: a = a[2:]
db = json.load(open(db_path)); beads = db["beads"]
def save(): json.dump(db, open(db_path, "w"))
def flag(name, default=None):
    for i, x in enumerate(a):
        if x == name and i + 1 < len(a): return a[i + 1]
        if x.startswith(name + "="): return x.split("=", 1)[1]
    return default
def multi(name): return [a[i + 1] for i, x in enumerate(a) if x == name and i + 1 < len(a)]
cmd = a[0] if a else ""
sl = (env("FAKE_BD_SLEEP") or ":").split(":")
if sl[0] == cmd and sl[1]: time.sleep(float(sl[1]))
if cmd == "list":
    st, asg, labels = flag("--status"), flag("--assignee"), multi("--label") + multi("-l")
    rows = [b for b in beads.values() if (not st or b["status"] == st) and (asg is None or b.get("assignee", "") == asg) and all(l in b["labels"] for l in labels)]
    if not st and "--all" not in a: rows = [b for b in rows if b["status"] != "closed"]
    print(json.dumps(rows)); sys.exit(0)
if cmd == "show":
    i = [x for x in a[1:] if not x.startswith("-")][0]
    if i not in beads: sys.stderr.write("not found\n"); sys.exit(1)
    print(json.dumps([beads[i]]) if "--json" in a else i); sys.exit(0)
if cmd == "create":
    db["n"] += 1; mid = "ga-mk%d" % db["n"]
    beads[mid] = {"id": mid, "title": a[1], "status": "open", "labels": multi("-l"), "description": flag("-d"), "metadata": {}, "issue_type": "chore", "created_at": "2026-10-19T20:00:%02dZ" % db["n"]}
    save(); print(json.dumps({"id": mid})); sys.exit(0)
if cmd == "label" and a[1] == "add":
    beads[a[2]]["labels"].append(a[3]); save(); sys.exit(0)
if cmd == "update":
    b = beads[a[1]]
    if flag("--if-assignee") is not None and b.get("assignee", "") != flag("--if-assignee"): sys.exit(13)
    for kv in multi("--set-metadata"):
        k, v = kv.split("=", 1); b["metadata"][k] = v
    for k in multi("--unset-metadata"): b["metadata"].pop(k, None)
    if "-a" in a: b["assignee"] = flag("-a")
    save(); sys.exit(0)
if cmd == "close":
    beads[a[1]]["status"] = "closed"; save(); sys.exit(0)
sys.stderr.write("fake bd: comando nao previsto: %s\n" % a); sys.exit(64)
EOF
cat > "$BIN/gc" <<'EOF'
#!/usr/bin/env python3
import json, os, sys
a = sys.argv[1:]
if "rig" in a and "list" in a:
    t = os.path.dirname(os.path.dirname(os.path.realpath(__file__)))
    print(json.dumps({"rigs": [{"name": "gascity", "path": t + "/outer/city", "prefix": "ga"}]})); sys.exit(0)
sys.stderr.write("fake gc: comando nao previsto: %s\n" % a); sys.exit(64)
EOF
chmod +x "$BIN/bd" "$BIN/gc"

# ── repositórios: origin (main), "~/gt" (outer, com a cidade dentro), espelho bare em FORMA DE PRODUÇÃO (o main em refs/remotes/origin/main) com worker/<sessão> ──────────────────────────────
G() { git -c user.name=t -c user.email=t@t.invalid -c commit.gpgsign=false "$@"; }
git init -q --bare -b main "$ORIGIN"
git clone -q "$ORIGIN" "$OUTER" 2>/dev/null
mkdir -p "$CITY/scripts" "$CITY/commands" "$CITY/packs/town-deltas/assets"
cp "$HQ/commands/gate-done.md" "$CITY/commands/gate-done.md"
cp "$HQ/scripts/gate-done.sh" "$CITY/scripts/gate-done.sh"   # ga-h92i9z3.2: o bash dos passos 1-4 mora aqui; o executável o lê de $CITY/scripts (sem ele toda submissão é recusada)
printf '#!/bin/sh\nexit 5\n' > "$CITY/packs/town-deltas/assets/pre-gate-review.sh"
printf 'base\n' > "$CITY/base.txt"
G -C "$OUTER" add city/base.txt city/commands city/packs >/dev/null && G -C "$OUTER" commit -qm "base" && G -C "$OUTER" push -q origin HEAD:main 2>/dev/null
git clone -q --bare "$ORIGIN" "$MIRROR"
s=$(git --git-dir="$MIRROR" rev-parse refs/heads/main) && git --git-dir="$MIRROR" update-ref refs/remotes/origin/main "$s" && git --git-dir="$MIRROR" update-ref -d refs/heads/main \
  && git --git-dir="$MIRROR" symbolic-ref HEAD refs/remotes/origin/main && git --git-dir="$MIRROR" config --replace-all remote.origin.fetch '+refs/heads/*:refs/remotes/origin/*'
G -C "$OUTER" checkout -q -b work-tmp && printf 'trabalho do dog remoto\n' > "$CITY/trabalho.txt" && G -C "$OUTER" add city/trabalho.txt >/dev/null \
  && G -C "$OUTER" commit -qm "feat(ga-t1): trabalho do dog remoto" && SHA=$(git -C "$OUTER" rev-parse HEAD) \
  && git -C "$OUTER" push -q "$MIRROR" "HEAD:refs/heads/worker/$SESS" && G -C "$OUTER" checkout -q main && git -C "$OUTER" branch -q -D work-tmp
cp -p "$EXE_SRC" "$CITY/scripts/gate-done-remote.py"; chmod +x "$CITY/scripts/gate-done-remote.py"
[ -n "${SHA:-}" ] || { echo "FAIL preparo: o fixture não montou o commit de trabalho"; exit 1; }

reset_db() {
  python3 -I - "$DB" "$ALIAS" <<'EOF'
import json, sys
db, alias = sys.argv[1:]
json.dump({"n": 0, "beads": {"ga-t1": {"id": "ga-t1", "title": "Remoto: teste do atalho", "status": "in_progress", "assignee": alias, "issue_type": "bug",
           "labels": ["story:approved"], "metadata": {"gc.routed_to": "dog-remote"}, "created_by": "gastown.mayor", "owner": "x@y"}}}, open(db, "w"))
EOF
  : > "$BDLOG"
}
dbq() { jq -r "$1" "$DB"; }
run_exe() {  # run_exe [VAR=valor ...] → RC, $T/out, $T/err. Ambiente do zero, como o wrapper o monta; cwd = cidade
  ( cd "$CITY" && env -i HOME="$T/home" USER=t LOGNAME=t LANG=en_US.UTF-8 PATH="$BIN:/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin" \
      BEADS_ACTOR="$ALIAS" GC_ALIAS="$ALIAS" GC_SESSION_NAME="$SESS" GC_TEMPLATE=dog-remote "$@" \
      "$CITY/scripts/gate-done-remote.py" ) > "$T/out" 2> "$T/err"; RC=$?
}
origin_has() { git --git-dir="$ORIGIN" rev-parse --verify -q "refs/heads/$1" 2>/dev/null; }
mut_count() { grep -cE '^(-C [^ ]+ )?(create|update|label|close) ' "$BDLOG"; }
clean_after() {  # nada do que a execução criou sobra: worktree, branch local, refs temporárias
  [ ! -e "$CITY/.gc/gate-done-remote/wt-ga-t1" ] && ! git -C "$OUTER" show-ref -q --verify "refs/heads/$BR" && [ -z "$(git -C "$OUTER" for-each-ref refs/gt-remote)" ] \
    && [ "$(git -C "$OUTER" worktree list | wc -l | tr -d ' ')" = 1 ]
}
kill_mid_script() {  # sobe o exe no grupo próprio (como o wrapper), espera os blocos do gate-done.md chegarem ao `bd create` do marcador (que dorme) e mata o GRUPO com SIGKILL: o que o wrapper faz aos 300 s (rc 124)
  python3 -I - "$CITY" "$BIN" "$T" "$ALIAS" "$SESS" <<'PYEOF'
import os, re, signal, subprocess, sys, time
city, binp, t, alias, sess = sys.argv[1:]
env = {"HOME": t + "/home", "USER": "t", "LOGNAME": "t", "LANG": "en_US.UTF-8", "PATH": binp + ":/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin", "BEADS_ACTOR": alias, "GC_ALIAS": alias,
       "GC_SESSION_NAME": sess, "GC_TEMPLATE": "dog-remote", "FAKE_BD_SLEEP": "create:60"}
p = subprocess.Popen([city + "/scripts/gate-done-remote.py"], cwd=city, env=env, stdout=open(t + "/out", "w"), stderr=open(t + "/err", "w"), start_new_session=True)
end = time.time() + 60; seen = False
while time.time() < end and p.poll() is None:
    if any(re.match(r"^(-C \S+ )?create ", ln) for ln in open(t + "/bd.log")): seen = True; break
    time.sleep(0.1)
os.killpg(p.pid, signal.SIGKILL); p.wait()
sys.exit(0 if seen else 3)   # 3 = a submissão nunca chegou ao `bd create` (o preparo do caso falhou, e o caso não vale)
PYEOF
}

# ── 0. controle (passa ANTES e DEPOIS do conserto): prazo folgado ou sem a variável → o caminho feliz segue igual ──────────────────────────────────────────────────────────────────────────────
reset_db; run_exe REMOTE_SHIM_TIMEOUT_S=900
[ "$RC" = 0 ] && has "$T/out" "Marker created: ga-mk1"; ok $? "controle: com 900 s de prazo o caminho feliz submete (rc 0, marcador criado)"
clean_after; ok $? "controle: nada sobrou"
git --git-dir="$ORIGIN" update-ref -d "refs/heads/$BR"
reset_db; run_exe
[ "$RC" = 0 ] && has "$T/out" "Marker created: ga-mk1"; ok $? "controle: sem a variável (wrapper antigo) o caminho feliz segue igual"
git --git-dir="$ORIGIN" update-ref -d "refs/heads/$BR"

# ── 1. PRAZO CURTO: o wrapper deu 100 s — não cabe worktree + push + blocos do gate-done.md + soltar a bead. Recusa limpa (rc 2) ANTES de escrever qualquer coisa ──────────────────────────────────
reset_db; run_exe REMOTE_SHIM_TIMEOUT_S=100
[ "$RC" = 2 ]; ok $? "prazo curto (100 s): recusa 2 em vez de começar o que não termina (rc $RC)"
has "$T/err" "prazo"; ok $? "prazo curto: a recusa diz que é o PRAZO (e não um erro de git ou de bd)"
[ "$(mut_count)" = 0 ] && ! origin_has "$BR" >/dev/null; ok $? "prazo curto: nenhuma escrita no banco e nada empurrado ao origin"
[ -z "$(dbq '[.beads | keys[] | select(startswith("ga-mk"))] | join(",")')" ] && [ "$(dbq '.beads["ga-t1"].assignee // ""')" = "$ALIAS" ]; ok $? "prazo curto: nenhum marcador e a bead segue com o alias"
clean_after; ok $? "prazo curto: nem worktree, nem branch local, nem ref temporária"

# ── 2. KILL NO MEIO + RETRY: o grupo morre dentro dos blocos do gate-done.md; a tentativa seguinte recolhe o que a execução morta criou e entrega ────────────────────────────────────────────────
reset_db; git --git-dir="$ORIGIN" update-ref -d "refs/heads/$BR"; rm -rf "$CITY/.gc/gate-done-remote"
kill_mid_script; KRC=$?
[ "$KRC" = 0 ] && [ -d "$CITY/.gc/gate-done-remote/wt-ga-t1" ] && git -C "$OUTER" show-ref -q --verify "refs/heads/$BR"; ok $? "preparo: o kill pegou a submissão no meio (worktree e branch local ficaram; kill_mid_script rc $KRC)"
[ -z "$(dbq '[.beads | keys[] | select(startswith("ga-mk"))] | join(",")')" ]; ok $? "preparo: nenhum marcador nasceu antes do kill"
: > "$T/bd.log"; run_exe
[ "$RC" = 0 ]; ok $? "retry depois do kill: submete (rc $RC), em vez de pedir 'recolha à mão' (o worker do nó não alcança o mini)"
! has "$T/err" "recolha à mão"; ok $? "retry depois do kill: não manda ninguém recolher à mão"
has "$T/out" "Marker created: ga-mk1"; ok $? "retry depois do kill: o marcador foi criado"
clean_after; ok $? "retry depois do kill: o resto da execução morta foi recolhido (worktree, branch local, refs)"

echo
echo "$((n - fails))/$n ok, $fails falhas"
[ "$fails" = 0 ]
