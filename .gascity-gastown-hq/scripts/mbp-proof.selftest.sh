#!/usr/bin/env bash
# mbp-proof.selftest.sh — hermético: o "MBP" é uma pasta ($SRV) e o "ssh" é um falso que roda o comando no próprio mini com OUTRO HOME e um PATH limpo; o provider,
# o tmux, o claude, o puxador, o cliente do atalho e o bd do mini são falsos; o origin é um repositório bare local com um arquivo de "lead" de isca. O builder é o
# DE VERDADE (a CLI que o mbp-proof usa tem que casar com ele). Nada conecta em MBP, servidor, GitHub ou Dolt.
#
# Contents
#   Grupos · Controle negativo · Variáveis · O que NÃO prova
#
# GRUPOS: unit — host padrão do MBP sem MBP_PROOF_SSH (ga-bmmxka: Tailscale, LAN só com a porta 22 respondendo, saída ilegível = Tailscale, a variável vale como está), judge_tree (todo processo com folga tem de ser rebaixado, e ao menos um tinha folga), PAUSE/CLEAN/SWEEP rodados de verdade (CLEAN também tira o cache do zsh, zdot/.zcompdump*, que a rodada criou e só ele — ga-w7qwl1.2.4.5), judge_blobs (o clone depois do commit confere por NOME), pre_zcomp, pedido de start, identidade, padrões de segredo ·
#   cli — argumento com cara de comando, sessão real, install sem --apply (nada conecta), plan contra o dry-run do provider (pula sem scripts/gc-session-ssh, p.ex. no nó Linux) ·
#   install — instalação com o builder real: bundle conferido LÁ, run/ preservada, cliente + links + config, spool 0700, nada em ~/.claude nem ~/.ssh, config do wrapper diferente = não sobrescreve, transferência adulterada = reprova sem trocar, ssh fora / MBP não livre = 3 ·
#   e2e — a prova inteira (a–g) contra o MBP falso (o provider falso recusa o que o de verdade recusa: host que dorme sem gui_agent, teto de 2 sessões; deixa a marca .stop em run/; (f) o agente do domínio gráfico e (g) 2 sessões, parar a 1ª, a 2ª vive), com modos de falha: cada prova reprova sozinha, o diálogo NUNCA é respondido, a sessão é parada em todo caminho, a pausa do Athos nunca é removida por nós, e o MBP volta ao que era (arquivos, ~/.claude.json, ~/.ssh, spool, bundle); o origin de isca tem .gitignore e .gitattributes na RAIZ, então o clone esparso termina com 3 blobs nomeados (como o vivo), e a sessão falsa grava o cache do zsh no zdot/ (a limpeza o tira; arquivo novo que não é cache, link e blob de dado/sem nome reprovam); no nó compartilhado (ga-azo0gm3) o censo de processos do (a) olha SÓ este host — um vigia PRESENCE_LIB_ONLY de OUTRO home (outro mbp-proof, o WATCH do gc-session-ssh) vivo durante a prova não reprova e vem contado no (a); `ps` do censo que falha ou volta vazio REPROVA (nunca "nenhum processo"); e o kill_leftovers só mata os brinquedos DESTA rodada (`$T/toysleep`), nunca um `sleep 6007` qualquer
# CONTROLE NEGATIVO: cada guarda é trocada numa cópia (python, uma ocorrência exata) e os casos que a cobrem TÊM que passar a falhar.
# VARIÁVEIS: MBPT_UNDER_TEST (script a testar) · MBPT_ONLY (grupos separados por vírgula; ou --only=a,b) · MBPT_CASES (casos; ou --cases=a,b) · MBPT_NO_MUTANTS=1 (ou --no-mutants) · MBPT_DEBUG=1 (ou --debug: mostra a saída do driver em cada e2e)
# O QUE NÃO PROVA: o MBP de verdade (macOS, tmux, claude, a biblioteca de presença, o git/ssh com a credencial dele) — isso é o `e2e` ao vivo. Aqui o vigia falso olha o arquivo PAUSE e dá `renice`; a árvore de processos, o ps, o nice e o julgamento são reais.
set -u
for a in "$@"; do case "$a" in --no-mutants) MBPT_NO_MUTANTS=1;; --debug) MBPT_DEBUG=1;; --only=*) MBPT_ONLY="${a#--only=}";; --cases=*) MBPT_CASES="${a#--cases=}";; esac; done  # (o nó Linux repassa argumentos, não ambiente)
HERE="$(cd "$(dirname "$0")" && pwd)"
P="${MBPT_UNDER_TEST:-$HERE/mbp-proof.py}"
BUILDER="$HERE/remote-bundle-build.py"
for v in $(env | sed -n 's/^\(GC_[A-Za-z0-9_]*\|MBP_PROOF_[A-Za-z0-9_]*\|FAKE_[A-Za-z0-9_]*\)=.*/\1/p') GIT_AUTHOR_NAME GIT_AUTHOR_EMAIL GIT_COMMITTER_NAME GIT_COMMITTER_EMAIL GIT_DIR GIT_WORK_TREE TMUX_TMPDIR; do unset "$v"; done
if [ -n "${MBPT_T:-}" ]; then T=$MBPT_T; OWNER=0; else T=$(mktemp -d "${TMPDIR:-/tmp}/mbpt.XXXXXX") || exit 2; T=$(cd "$T" && pwd -P); OWNER=1; fi  # (o controle negativo reaproveita o mundo do pai)
ln -sf "$(command -v sleep)" "$T/toysleep" 2> /dev/null   # o brinquedo da sessão dorme POR ESTE caminho (único desta rodada): o `pkill -f 'sleep 6007'` de antes, a cada fim de caso, matava os brinquedos de qualquer outro mbp-proof rodando no nó (ga-azo0gm3)
kill_leftovers() { pkill -f -- "$T/srv/gt-remote" > /dev/null 2>&1; pkill -f -- "$T/toysleep 6007" > /dev/null 2>&1; return 0; }
trap 'if [ "$OWNER" = 1 ]; then kill_leftovers; find "$T" -delete 2>/dev/null; fi' EXIT  # (sem `exit`: o trap não pode trocar o código de saída do teste)
n=0; fails=0; skipped=0
ok() { n=$((n+1)); if [ "$1" = 0 ]; then echo "ok   $2"; else echo "FAIL $2"; fails=$((fails+1)); fi; }
skip() { skipped=$((skipped+1)); echo "SKIP $1"; }
group() { [ -z "${MBPT_ONLY:-}" ] || case ",$MBPT_ONLY," in *",$1,"*) return 0;; *) return 1;; esac; }
c() { [ -z "${MBPT_CASES:-}" ] || case ",$MBPT_CASES," in *",$1,"*) return 0;; *) return 1;; esac; }  # c NOME — o caso roda?
has() { grep -qF -- "$2" "$1" 2>/dev/null; }
sha() { python3 -I -c 'import hashlib,sys; print(hashlib.sha256(open(sys.argv[1],"rb").read()).hexdigest())' "$1"; }
dsig() {  # dsig DIR... — assinatura de nomes (relativos à raiz) e conteúdo (nada muda sem mudar isto)
  python3 -I -c '
import hashlib, os, sys
h = hashlib.sha256()
for root in sys.argv[1:]:
    for d, dirs, names in sorted(os.walk(root)):
        dirs.sort()
        h.update(("D" + os.path.relpath(d, root)).encode())  # relativo à raiz: a cópia de referência (GOLD) e o mundo vivo (SRV) ficam em caminhos diferentes
        for x in sorted(names):
            p = os.path.join(d, x)
            h.update(os.path.relpath(p, root).encode())
            if not os.path.islink(p):
                h.update(open(p, "rb").read())
print(h.hexdigest())' "$@"
}
py() { python3 -I -c 'import importlib.machinery as m,sys; M=m.SourceFileLoader("mp",sys.argv[1]).load_module(); '"$1" "$P"; }
# sonda de host falsa (ga-bmmxka): rc 0 só para os hosts de HOSTPROBE_UP (separados por espaço) e registra "host porta" em HOSTPROBE_LOG; nada toca a rede
mk_hostprobe() { printf '#!/bin/sh\n[ -z "${HOSTPROBE_LOG:-}" ] || echo "$1 $2" >> "$HOSTPROBE_LOG"\ncase " ${HOSTPROBE_UP:-} " in *" $1 "*) exit 0 ;; esac\nexit 1\n' > "$T/hostprobe"; chmod +x "$T/hostprobe"; }

SRV="$T/srv"; MINI="$T/mini"; CITY="$T/city"; GOLD="$T/golden"; export SRV CITY FAKE_STATE="$T/state" T
ROLE="$CITY/.gc/agents/dogs/gastown.dog-1"
export HOME="$MINI" GC_CITY_PATH="$CITY" GC_SSH_BIN="$T/bin/ssh" MBP_PROOF_HOME="$SRV" MBP_PROOF_SSH="fake@mbp" MBP_PROOF_POLL=0.2 MBP_PROOF_SHIM_WAIT=3 MBP_PROOF_WATCH_CYCLE=0.3 \
  MBP_PROOF_PROV="$T/fakeprov" MBP_PROOF_PUMP="$T/fakepump.py" MBP_PROOF_SHIM_CLIENT="$T/fake-remote-shim.py" MBP_PROOF_BUILDER="$BUILDER" \
  MBP_PROOF_PATHX="$SRV/gt-remote/shim-bin:$SRV/fakebin" MBP_PROOF_SESSION_PATH="$SRV/gt-remote/shim-bin:/usr/bin:/bin" MBP_PROOF_CLAUDE="$SRV/fakebin/claude"  # (a sessão só enxerga o atalho e o sistema; o claude vai por caminho absoluto)

if [ -z "${MBPT_T:-}" ]; then
mkdir -p "$T/bin" "$T/seed" "$MINI/.claude/hooks" "$CITY/.gc/agents/dogs/gastown.dog-1/.claude" "$FAKE_STATE"
cat > "$T/bin/ssh" <<'EOF'
#!/bin/sh
echo x >> "$FAKE_STATE/sshcalls"
[ -z "${FAKE_SSH_DEAD:-}" ] || { echo "ssh: connect to host fake port 22: Connection refused" >&2; exit 255; }
while [ "${1#-}" != "$1" ]; do case $1 in -o) shift 2;; *) shift;; esac; done
shift
cmd=$1
if [ -n "${FAKE_UPLOAD_FAIL:-}" ]; then case $cmd in *"cat > "*"remote-bundle-build.py"*) cat > /dev/null; echo "cat: cannot write: Read-only file system" >&2; exit 1;; esac; fi
if [ "${FAKE_MODE:-}" = snapfail ]; then case $cmd in *proofs_new*) touch "$FAKE_STATE/cleaned";; *'"plib"'*) [ ! -e "$FAKE_STATE/cleaned" ] || { cat > /dev/null; echo "snap: boom" >&2; exit 1; };; esac; fi  # a leitura DEPOIS da limpeza falha
[ "${FAKE_MODE:-}" != markfail ] || case $cmd in *'"stop_rx"'*'"workdir"'*|*'"workdir"'*'"stop_rx"'*) ;; *'"stop_rx"'*) cat > /dev/null; echo "marks: boom" >&2; exit 1;; esac  # só a leitura que tira as marcas .stop de rodadas anteriores falha: o resto do ssh responde
[ "${FAKE_MODE:-}" != measurefail ] || case $cmd in *'"marker"'*) cat > /dev/null; echo "measure: boom" >&2; exit 1;; esac  # a leitura da transcrição (a medição de dentro da sessão) falha
[ "${FAKE_MODE:-}" != lostpause ] || case $cmd in *'"mode": "on"'*) HOME="$SRV" TMUX_TMPDIR="$SRV/tmp" ON_MBP=1 PATH="$SRV/fakebin:/usr/bin:/bin" sh -c "$cmd" > /dev/null; echo "client_loop: send disconnect: Broken pipe" >&2; exit 255;; esac  # a pausa É criada no MBP, mas a resposta se perde
HOME="$SRV" TMUX_TMPDIR="$SRV/tmp" ON_MBP=1 PATH="$SRV/fakebin:/usr/bin:/bin" sh -c "$cmd"; rc=$?
if [ -n "${FAKE_TAMPER:-}" ]; then case $cmd in *"; tar -C "*" -xf -") d=${cmd##*tar -C }; d=${d% -xf -}; echo adulterado > "$d/injetado.txt";; esac; fi
exit $rc
EOF
cat > "$T/bin/bd" <<'EOF'
#!/bin/sh
case "$1" in
  comments) printf '['; sep=; while IFS= read -r l; do printf '%s{"text":"%s"}' "$sep" "$l"; sep=,; done < "$FAKE_STATE/comments" 2>/dev/null; printf ']\n';;
esac
EOF
cat > "$T/fakepump.py" <<'EOF'
import os, sys
open(os.environ["FAKE_STATE"] + "/pumpcalls", "a").write(" ".join(sys.argv[1:]) + "\n")
if os.environ.get("FAKE_PUMP_FAIL") and sys.argv[1] == "ensure":
    print("pump: falhou"); sys.exit(1)
print("ok")
EOF
cat > "$T/fake-remote-shim.py" <<'EOF'
#!/usr/bin/env python3
import os, shutil, sys
me = os.path.basename(sys.argv[0])
if sys.argv[1:2] == ["install"]:
    if "--apply" not in sys.argv:
        print("plano"); sys.exit(0)
    d = sys.argv[sys.argv.index("--bin-dir") + 1]
    os.makedirs(d, exist_ok=True)
    dst = os.path.join(d, "remote-shim")
    shutil.copyfile(sys.argv[0], dst); os.chmod(dst, 0o755)
    for n in ("bd", "gc", "gate-done") + (("dolt",) if "--refuse-dolt" in sys.argv else ()):
        p = os.path.join(d, n)
        if os.path.lexists(p):
            os.unlink(p)
        os.symlink("remote-shim", p)
    print("instalado"); sys.exit(0)
if me == "dolt":
    sys.stderr.write("remote-shim: `dolt` não existe nesta sessão (o MBP não ganha credencial de bd/Dolt)\n"); sys.exit(77)
if not os.environ.get("GC_SESSION_NAME", "").startswith("remote-test-remote-mbp-"):
    sys.stderr.write("remote-shim: recusado: identidade fora do padrão\n"); sys.exit(77)
if os.environ.get("FAKE_SHIM_DEAD"):
    sys.stderr.write("remote-shim: o mini não está puxando pedidos\n"); sys.exit(75)
if me == "bd" and sys.argv[1:2] == ["show"]:
    print('[{"id": "%s", "title": "falsa"}]' % sys.argv[2])
elif me == "bd" and sys.argv[1:2] == ["comment"]:
    open(os.environ["FAKE_STATE"] + "/comments", "a").write(" ".join(sys.argv[3:]) + "\n")
EOF
cat > "$T/watch.body" <<'EOF'
export PRESENCE_LIB_ONLY=1; me=$1; pause=$2; nowatch=$3; killcore=$4
desc() { ps -axo pid=,ppid= | awk -v r="$me" -v w="$$" '{pp[$1]=$2} END{for(i in pp){q=i;n=0;while(q>1&&n<64){if(q==r&&i!=w){print i;break};q=pp[q];n++}}}'; }
while :; do
  if [ -e "$pause" ] && [ -z "$nowatch" ]; then
    for p in $(desc); do
      if [ -n "$killcore" ]; then case "$(ps -o args= -p "$p" 2>/dev/null)" in *--settings*) kill "$p" 2>/dev/null; continue;; esac; fi
      renice -n 19 -p "$p" >/dev/null 2>&1
    done
  fi
  sleep 0.3
done
EOF
cat > "$T/fakeprov" <<'EOF'
#!/bin/bash
S="$FAKE_STATE"; echo "$*" >> "$S/provcalls"; op=${1:-}; shift
S1=remote-test-remote-mbp-1; NAME=${1:-$S1}; G="$SRV/gt-remote"; BUNDLE="$G/bundle"; PAUSE="$G/PAUSE"; SOCK="$SRV/tmp/tmux-$(id -u)/gc-remote"; mode=${FAKE_MODE:-ok}
# estado por sessão: a da prova (S1) usa os nomes de sempre (running, panepid, screen); as sessões leves de (g) levam o nome no sufixo. O agente do domínio gráfico (agent[.nome]) é carregado no start e sai no stop, como no provider.
sx=; [ "$NAME" = "$S1" ] || sx=".$NAME"; LABEL="com.gascity.remote-session.$NAME"
nrun() { ls "$S"/running "$S"/running.* 2> /dev/null | wc -l | tr -d ' '; }  # sessões abertas agora (o teto do host é 2, como no provider)
kids() { ps -axo pid=,ppid= | awk -v r="$1" '{p[$1]=$2} END{for(i in p){q=i;n=0;while(q>1&&n<64){if(q==r){print i;break};q=p[q];n++}}}'; }
killtree() { local k; k=$(kids "$1"); [ -n "$k" ] || return 0; kill -TERM $k 2>/dev/null; sleep 0.3; kill -KILL $k 2>/dev/null; return 0; }
measure() {  # o passo 1 do prompt: o "modelo" copia o comando do pedido de start, a ferramenta Bash o roda (bash aqui, zsh no MBP) e o claude grava o uso e o resultado na transcrição
  local cmd out p="$PATH" pre= ub="$T/ub-$mode"
  cmd=$(python3 -I -c 'import json,shlex,sys; s=shlex.split(json.load(open(sys.argv[1]))["prompt_suffix"])[0]; print([l for l in s.split("\n") if l.startswith("1. (a measurement")][0].split("exactly) ",1)[1], end="")' "$S/startreq") || return
  mkdir -p "$ub"
  case $mode in
    userbd) printf '#!/bin/sh\nexit 0\n' > "$ub/bd"; chmod +x "$ub/bd"; p="$ub:$p";;                 # o bd do usuário à frente de tudo (o que o .zshrc dele faria sem o ZDOTDIR limpo)
    realdolt) printf '#!/bin/sh\nexit 0\n' > "$ub/dolt"; chmod +x "$ub/dolt"; p="$ub:$p";;           # um dolt de verdade alcançável
    fnbd) pre='bd() { :; }; ';;                                                                       # uma função bd que entrou no snapshot do claude
    pathhome) p="$p:$HOME/.local/bin";;                                                               # o atalho segue primeiro, mas ~/.local/bin está no PATH
    pathfirst) p="/usr/bin:$p";;                                                                      # o atalho não é a primeira pasta
    altered) cmd="$cmd # alterado pelo modelo";;
  esac
  out=$(PATH="$p" bash -c "$pre$cmd" 2> /dev/null)
  [ $mode != cutout ] || out=$(printf '%s\n' "$out" | sed '/^MEASEND-/d')
  python3 -I -c '
import json, sys
t, cmd, out, mode = sys.argv[1:5]
res = {"type": "user", "message": {"content": [{"type": "tool_result", "tool_use_id": "tu1", "content": out}]}, "toolUseResult": {"stdout": out, "stderr": "", "interrupted": False}}
if mode in ("contentonly", "contentlist"):
    del res["toolUseResult"]
if mode == "contentlist":
    res["message"]["content"][0]["content"] = [{"type": "text", "text": out}]
use = {"type": "assistant", "message": {"content": [{"type": "tool_use", "id": "tu1", "name": "Bash", "input": {"command": cmd}}]}}
blob = {"type": "api-request-blob", "message": {"content": [{"type": "tool_use", "id": "tu1", "name": "Bash", "input": {"command": cmd + " # copia no pedido da API"}}]}}  # a isca: só as linhas da conversa valem
open(t, "a").write("".join(json.dumps(r) + "\n" for r in (use, blob, res)))' "$t" "$cmd" "$out" "$mode"
}
agent() {  # a "sessão": os 6 passos do prompt, com o modo de falha pedido
  local wd=$1 run=$2 idopt= d t
  cd "$wd" || return
  export HOME="$SRV" PATH="$G/shim-bin:$SRV/fakebin:/usr/bin:/bin" GC_ALIAS=$NAME GC_AGENT=$NAME GC_SESSION_NAME=$NAME GC_TEMPLATE=$NAME
  sleep "${FAKE_DELAY:-0.5}"
  case $mode in
    dialog) echo "Is this a project you created or one you trust? Yes, I trust this folder" > "$S/screen"; return;;
    die) echo "claude: morreu" > "$S/screen"; killtree "$(cat "$S/panepid")"; return;;
    hang) echo "pensando..." > "$S/screen"; return;;
  esac
  d="$SRV/.claude/projects/-fake-$run"; mkdir -p "$d"; t="$d/s.jsonl"
  [ $mode = nomeasure ] || measure
  bd show ga-x --json > /dev/null
  [ $mode = nocomment ] || bd comment ga-x "$NAME: sessao remota no MBP $run leu esta bead"
  [ $mode != wrongid ] || idopt="-c user.name=outro -c user.email=outro@x.invalid"
  mkdir -p mbp-proof
  if [ $mode = wrongcontent ]; then echo "outro conteudo" > "mbp-proof/$run.txt"; else echo "mbp-proof $run" > "mbp-proof/$run.txt"; fi
  git add "mbp-proof/$run.txt"
  git $idopt commit -q -m "chore(mbp-proof): $run (sem dado, descartavel)" || { echo "commit falhou" >> "$S/screen"; return; }
  [ $mode = nozcomp ] || echo "#files: 1	version: 5.9" > "$BUNDLE/zdot/.zcompdump"  # o zsh da sessão (medido ao vivo: zdot/.zcompdump de 49 KB depois de uma rodada)
  [ $mode != evilpush ] || git push -q origin HEAD:refs/heads/evil 2>> "$S/pusherr"
  [ $mode = nopush ] || git push -q origin "HEAD:refs/heads/worker/$run" 2>> "$S/pusherr"
  [ $mode != shamismatch ] || git commit -q --amend -m "outra mensagem"
  case $mode in
    zextra) echo "x" > "$BUNDLE/zdot/.zshrc.local";;
    zbundle) echo "x" > "$BUNDLE/novo.txt";;
    zlink) rm -f "$BUNDLE/zdot/.zcompdump"; ln -s /etc/hosts "$BUNDLE/zdot/.zcompdump";;
    blobdata) git cat-file -p HEAD:data/leads.csv > /dev/null 2>&1;;
    blobstray) echo "bytes-soltos" | git hash-object -w --stdin > /dev/null;;
    secret) printf 'token ghp_aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa\n' > "$G/shim/vazou.txt";;
    leadfile) echo "joao@example.com" > "$wd/leads.csv";;
    badclaudejson) echo "isto nao e json" > "$SRV/.claude.json";;
    bigfile) head -c 3100000 /dev/zero > "$wd/grande.bin";;
    credleak) echo "https://u:pppppppp@github.com" > "$SRV/.git-credentials";;
    sshkey) echo "chave" > "$SRV/.ssh/id_ed25519";;
    secretb64) mkdir -p "$G/shim/resp"; python3 -I -c 'import base64,json,sys; open(sys.argv[1]+"/resp/1-1-aaaaaaaa.json","w").write(json.dumps({"id":"1-1-aaaaaaaa","rc":0,"stdout_b64":base64.b64encode(b"token ghp_"+b"a"*40).decode(),"stderr_b64":""}))' "$G/shim";;
    secretcmd) mkdir -p "$G/shim/req"; python3 -I -c 'import base64,json,sys; p=json.dumps({"tool":"bd","argv":["comment","ga-x","ghp_"+"a"*40],"env":{}},separators=(",",":")); open(sys.argv[1]+"/req/1-1-bbbbbbbb.json","w").write(json.dumps({"v":1,"id":"1-1-bbbbbbbb","cmd":"rs1 "+base64.urlsafe_b64encode(p.encode()).decode().rstrip("="),"stdin_b64":""}))' "$G/shim";;
    badb64) mkdir -p "$G/shim/req"; echo '{"v":1,"id":"1-1-cccccccc","cmd":"rs1 e30","stdin_b64":"@@@"}' > "$G/shim/req/1-1-cccccccc.json";;
    transcriptsecret) mkdir -p "$SRV/.claude/projects/-fake-$run"; printf 'ghp_aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa\n' > "$SRV/.claude/projects/-fake-$run/vazou.txt";;
  esac
  hk() { printf '{"attachment":{"type":"hook_success","hookEvent":"%s","command":"%s","durationMs":%s,"exitCode":%s}}\n' "$1" "$2" "$3" "$4" >> "$t"; }
  [ $mode != gctimeout ] || echo '{"attachment":{"type":"hook_cancelled","hookEvent":"UserPromptSubmit","command":"export PATH=x && gc mail check --inject","durationMs":30512,"timedOut":true,"timeoutMs":30000}}' >> "$t"
  [ $mode != gcfail ] || hk UserPromptSubmit 'export PATH=x && gc mail check --inject' 700 1
  [ $mode = nogchooks ] || { hk SessionStart 'export PATH=x && GC_MANAGED_SESSION_HOOK=1 gc prime --hook' 2100 0; hk UserPromptSubmit 'export PATH=x && gc nudge drain --inject' 900 0; }
  [ $mode != badline ] || echo 'garbage: isto nao e json' >> "$t"
  [ $mode != foreignpause ] || echo "origem=athos desde=2026-10-18T10:00:00" > "$PAUSE"
  echo "E2E-42-OK" >> "$S/screen"
}
case "$op" in
  gate)
    if [ -e "$PAUSE" ]; then
      [ $mode != swappause ] || [ -f "$S/swapped" ] || { echo "origem=athos desde=2026-10-18T10:00:00" > "$PAUSE"; touch "$S/swapped"; }   # o Athos pausa de verdade, por cima da marca da prova
      echo '{"ok":false,"reason":"pausa do Athos ativa"}'; exit 1
    fi
    g=${FAKE_GATE:-free}; [ ! -f "$S/started" ] || [ -z "${FAKE_GATE_AFTER_START:-}" ] || g=$FAKE_GATE_AFTER_START
    # a janela entre o stop da sessão da prova e o (g): o gate só muda DEPOIS de a linha `stop remote-test-remote-mbp-1` estar no registro (FAKE_GATE_AFTER_START vira já no start e cai na prova principal)
    [ -z "${FAKE_GATE_AFTER_STOP:-}" ] || ! grep -qx 'stop remote-test-remote-mbp-1' "$S/provcalls" 2> /dev/null || g=$FAKE_GATE_AFTER_STOP
    case $g in
      free) echo '{"ok":true,"reason":"livre","cap":2,"slot_cap":2}';;
      athos) echo '{"ok":false,"reason":"Athos está no MBP (presença=mbp)"}'; exit 1;;
      health) echo '{"ok":false,"reason":"MBP sem saúde ou fora do ar (rc 98)"}'; exit 1;;
      flag) echo '{"ok":false,"reason":"bandeira mbp-offload desligada"}'; exit 1;;
      garbage) echo 'not-json {{{'; exit 0;;
      nodict) echo '[1]'; exit 0;;
    esac;;
  start)
    req=$(cat); [ $mode != startfail ] || { echo "gc-session-ssh: start recusado: falha falsa" >&2; exit 1; }
    # a recusa de login do provider de verdade (ga-w7qwl1.2.4.2): a causa primeiro, depois o diag do agente (só metadados); a última linha leva um token plantado que NUNCA pode chegar ao log da prova
    refuse_diag() { printf '%s\n' "gc-session-ssh: start recusado em mbp: o claude está DESLOGADO no domínio gráfico do host (claude auth status → loggedIn false): faça o login na sessão gráfica do MBP" \
      "diagnostico do agente (so metadados):" "agente-diag v1 2026-10-30T13:00:00Z so metadados: nenhum conteudo de credencial, e-mail ou organizacao" "uid=501" "HOME=/Users/athos" "CLAUDE_CONFIG_DIR=nao-definida" \
      "credenciais_home=/Users/athos/.claude/.credentials.json existe=sim legivel=sim tamanho_bytes=524" "auth_status_rc=1" 'auth_status_campos="loggedIn":false "authMethod":"none" ' "item_cofre_claude=ausente (rc=44)" \
      "claude=/opt/homebrew/bin/claude real=/opt/homebrew/Caskroom/claude/2.1.0/claude" "lixo com token plantado sk-ant-oat01-PLANTEDSECRET0123456789ABCDEF" >&2; exit 1; }
    [ $mode != startdiag ] || refuse_diag
    # as mesmas recusas do provider de verdade (scripts/gc-session-ssh:431-438, ga-w7qwl1.1.8): sem isto o falso aceitava um bloco de host que o real recusa e o e2e "passava" contra uma config que nunca abriria sessão no MBP
    guierr=$(python3 -I -c '
import json, os, sys
try:
    h = json.load(open(os.environ["GC_SSH_CONFIG"]))["hosts"]["mbp"]
except (OSError, ValueError, KeyError) as e:
    print(f"config do host ilegível: {type(e).__name__}"); sys.exit(0)  # ilegível NÃO é "sem erro": o falso recusa (inerte)
if "gui_agent" in h and not isinstance(h["gui_agent"], bool):
    print("host mbp: gui_agent tem que ser true ou false")
elif h.get("sleeps") and not h.get("gui_agent", False):
    print("host mbp: gui_agent é obrigatório num host que dorme (notebook): sem ele o tmux nasce no ssh e o claude da sessão fica deslogado (Keychain)")
elif h.get("gui_agent") and not (h.get("session_env") or {}).get("claude"):
    print("host mbp: gui_agent exige session_env.claude")')
    [ -z "$guierr" ] || { echo "gc-session-ssh start: $guierr" >&2; exit 1; }
    n=$(nrun); [ "$n" -lt 2 ] || { echo "host mbp está no teto: $n de 2 sessões" >&2; exit 10; }  # o teto do provider: com a sessão da prova aberta não cabem as duas leves de (g)
    mkdir -p "$BUNDLE/run"; rm -f "$BUNDLE/run/$NAME.stop"  # o start de verdade apaga a marca do stop anterior antes de preparar
    gm=$mode; [ "$NAME" = "$S1" ] || gm=ok  # os modos de falha do agente valem para a sessão da prova (f); as leves de (g) têm os seus
    agent_up() {  # o agente do domínio gráfico: carregado, com o veredito `ok` e o plist em run/ (e NÃO em ~/Library/LaunchAgents)
      [ $gm = notloaded ] || touch "$S/agent$sx"
      case $gm in nores) ;; badres) echo "ilegivel rc=1" > "$BUNDLE/run/$LABEL.agent.res";; *) echo ok > "$BUNDLE/run/$LABEL.agent.res";; esac
      : > "$BUNDLE/run/$LABEL.plist"
      [ $gm != plisthome ] || { mkdir -p "$SRV/Library/LaunchAgents"; : > "$SRV/Library/LaunchAgents/$LABEL.plist"; }
      [ $gm != plisthomebad ] || { mkdir -p "$SRV/Library"; : > "$SRV/Library/LaunchAgents"; }  # um ARQUIVO onde devia haver a pasta: olhar o plist dá ENOTDIR (não dá para saber), não ENOENT (não está lá)
    }
    if [ "$NAME" != "$S1" ]; then  # sessão leve de (g): só um sleep, sem claude e sem login de API
      [ $mode != startfail2 ] || [ "$NAME" != remote-test-remote-mbp-92 ] || { echo "gc-session-ssh: start recusado: falha falsa (2ª sessão leve)" >&2; exit 1; }
      [ $mode != startdiag2 ] || [ "$NAME" != remote-test-remote-mbp-92 ] || refuse_diag
      mkdir -p "$(dirname "$SOCK")"; : > "$SOCK"
      nohup sh -c "$T/toysleep 6007; : sessao-leve" > /dev/null 2>&1 < /dev/null &
      echo $! > "$S/panepid$sx"; touch "$S/running$sx"; agent_up; echo "$NAME" >> "$S/order"
      [ $mode != tmuxbad ] || touch "$S/tmuxbad"  # a partir daqui o tmux responde com erro de versão: o estado das sessões vira "não sei"
      exit 0
    fi
    printf '%s' "$req" > "$S/startreq"
    wd=$(printf '%s' "$req" | python3 -I -c 'import json,sys; print(json.load(sys.stdin)["work_dir"])')
    mkdir -p "$BUNDLE/run" "$(dirname "$SOCK")"; : > "$SOCK"; : > "$S/screen"; touch "$S/running" "$S/started"; agent_up; echo "$NAME" >> "$S/order"
    L="$BUNDLE/run/$NAME.sh"; nw=${FAKE_NOWATCH:-}; kc=${FAKE_KILLCORE:-}   # os modos do vigia vêm do MODO do caso (fail1 só define FAKE_MODE)
    [ $mode != nowatch ] || nw=1; [ $mode != killcore ] || kc=1
    cat > "$L" <<EOS
#!/bin/bash
bash -c "\$(cat '$T/watch.body')" _ \$\$ '$PAUSE' '$nw' '$kc' &
nice -n 10 sh -c '$T/toysleep 6007; : --settings $BUNDLE/city/settings.json' &
wait
EOS
    nohup bash "$L" > /dev/null 2>&1 < /dev/null &
    echo $! > "$S/panepid"
    ( agent "$wd" "$(basename "$wd")" ) > /dev/null 2>&1 < /dev/null &
    ;;
  peek) cat "$S/screen$sx" 2>/dev/null;;
  nudge) cat > "$S/nudged"; [ $mode != nonudge ] || { echo "nudge: falha falsa" >&2; exit 1; }
         [ $mode = nonudgeanswer ] || { ( sleep 0.4; echo "NUDGE-25-OK" >> "$S/screen" ) > /dev/null 2>&1 < /dev/null & };;
  is-running) if [ -f "$S/running$sx" ] && kill -0 "$(cat "$S/panepid$sx")" 2>/dev/null; then echo true; else echo false; fi;;
  list-running) for f in "$S"/running "$S"/running.*; do [ -f "$f" ] || continue; case $f in */running) echo "$S1";; *) echo "${f##*/running.}";; esac; done;;
  stop) [ $mode != stopfail ] || { echo "stop: falha falsa" >&2; exit 1; }
        if [ -f "$S/panepid$sx" ] && [ $mode != leaveproc ] && [ $mode != stopfail ]; then killtree "$(cat "$S/panepid$sx")"; fi
        # serverdies: o servidor do tmux nasceu no agente da 1ª sessão ABERTA; o bootout desse agente leva o servidor e as outras sessões junto (o defeito que (g) existe para pegar)
        first=$(head -1 "$S/order" 2> /dev/null)
        if [ $mode = serverdies ] && [ "$NAME" = "$first" ]; then
          for o in $(grep -vxF "$NAME" "$S/order" 2> /dev/null); do
            osx=; [ "$o" = "$S1" ] || osx=".$o"
            [ ! -f "$S/panepid$osx" ] || killtree "$(cat "$S/panepid$osx")"
            rm -f "$S/running$osx" "$S/agent$osx"
          done
        fi
        grep -vxF "$NAME" "$S/order" > "$S/order.tmp" 2> /dev/null; mv -f "$S/order.tmp" "$S/order" 2> /dev/null
        mkdir -p "$BUNDLE/run"; : > "$BUNDLE/run/$NAME.stop"   # a marca do provider (ga-0k82lw): o stop grava, o start seguinte do mesmo nome a apaga
        # o agente sai com a sessão (bootout + apaga + prova); `agentleak` é o stop que deixa o agente da 1ª sessão leve carregado, com o provider dizendo 0
        { [ $mode = agentleak ] && [ "$NAME" = remote-test-remote-mbp-91 ]; } || rm -f "$S/agent$sx" "$BUNDLE/run/$LABEL.agent.res" "$BUNDLE/run/$LABEL.plist"
        [ $mode = leavefile ] || rm -f "$BUNDLE/run/$NAME.sh"
        [ $mode != cleansock ] || rm -f "$SOCK"   # o tmux de verdade (medido, 3.7c) deixa o ARQUIVO do socket quando a última sessão morre e o servidor sai; `cleansock` é um stop que o remove
        [ $mode = leavesession ] || rm -f "$S/running$sx";;   # `leavesession`: o stop que NÃO derruba a sessão (o tmux ainda a lista)
esac
exit 0
EOF
mkdir -p "$T/fake"
cat > "$T/fake/tmux" <<'EOF'
#!/bin/sh
S="$FAKE_STATE"
[ "$1" != -L ] || shift 2
case "$1" in
  list-sessions)
    case "${FAKE_TMUX:-}" in mismatch) echo "protocol version mismatch (client 8, server 7)" >&2; exit 1;; nosock) echo "error connecting to /tmp/tmux-501/gc-remote (No such file or directory)" >&2; exit 1;; esac
    [ ! -e "$S/tmuxbad" ] || { echo "protocol version mismatch (client 8, server 7)" >&2; exit 1; }  # (g) com o estado do tmux ilegível: nunca "sem sessão"
    names=; [ ! -f "$S/running" ] || names=remote-test-remote-mbp-1
    for f in "$S"/running.*; do [ -f "$f" ] && names="$names ${f##*/running.}"; done
    if [ -n "$names" ]; then for n in $names; do echo "$n"; done; exit 0; fi; echo "no server running" >&2; exit 1;;
  list-panes) if [ -f "$S/running" ]; then cat "$S/panepid"; exit 0; fi; echo "can't find session" >&2; exit 1;;
esac
exit 1
EOF
printf '#!/bin/sh\n[ "$1 $2" != "auth status" ] || { echo "{\\"loggedIn\\": false}"; exit 0; }  # pelo ssh o claude do MBP está deslogado (o Keychain é da sessão gráfica)\nexit 0\n' > "$T/fake/claude"
cat > "$T/fake/launchctl" <<'EOF'
#!/bin/sh
# o launchctl do "MBP": só `print gui/<uid>[/<label>]`. O agente de uma sessão está carregado se o estado dela tem agent[.nome] (o provider o carrega no start e o tira no stop); ausente = 113, como no macOS
S="$FAKE_STATE"
[ "${1:-}" = print ] || exit 2
t=${2:-}; lab=${t#gui/*/}
[ "$lab" != "$t" ] || exit 0
n=${lab#com.gascity.remote-session.}; [ "$n" != "$lab" ] || exit 113
if [ "$n" = remote-test-remote-mbp-1 ]; then [ -f "$S/agent" ] && exit 0; exit 113; fi
[ -f "$S/agent.$n" ] && exit 0; exit 113
EOF
chmod +x "$T/bin/"* "$T/fakeprov" "$T/fake/"* "$T/fake-remote-shim.py"
# origin de isca: tem dado de "lead" que NUNCA pode aparecer no MBP
git init -q "$T/seed" 2>/dev/null; mkdir -p "$T/seed/data" "$T/seed/.beads"
echo "LEAD-DATA-9981,joao@example.com" > "$T/seed/data/leads.csv"; echo '{"id":"ga-x"}' > "$T/seed/.beads/issues.jsonl"; echo "# repo" > "$T/seed/README.md"
echo "*.pyc" > "$T/seed/.gitignore"; echo "* text=auto" > "$T/seed/.gitattributes"  # na RAIZ, como no repositório real: sob sparse-checkout o `git add` os busca no remoto promisor (ga-w7qwl1.2.4.5)
git -C "$T/seed" add -A; git -C "$T/seed" -c user.name=t -c user.email=t@t commit -q -m seed
# o mini: ~/.claude e a cidade com o mínimo que o builder de verdade exige
printf '#!/bin/sh\nexit 0\n' > "$MINI/.claude/hooks/ntfy-on-stop.sh"; chmod +x "$MINI/.claude/hooks/ntfy-on-stop.sh"
echo '{"hooks": {"Stop": [{"hooks": [{"type": "command", "command": "~/.claude/hooks/ntfy-on-stop.sh"}]}]}}' > "$MINI/.claude/settings.json"
cat > "$CITY/.gc/settings.json" <<'EOF'
{"hooks": {"SessionStart": [{"matcher": "startup", "hooks": [{"type": "command", "command": "export PATH=\"$HOME/go/bin:$HOME/.local/bin:$PATH\" && GC_MANAGED_SESSION_HOOK=1 gc prime --hook"}]}],
 "UserPromptSubmit": [{"matcher": "", "hooks": [{"type": "command", "command": "export PATH=\"$HOME/go/bin:$HOME/.local/bin:$PATH\" && gc nudge drain --inject"}]}]}}
EOF
echo '{"autoMemoryEnabled": false}' > "$ROLE/.claude/settings.json"
fi
export PATH="$T/bin:$PATH"

srv_skeleton() {  # o "MBP" antes da instalação: o que o Athos já tem (claude, tmux, git, python3, a biblioteca de presença, ~/.ssh, ~/.claude.json)
  find "$SRV" -mindepth 1 -delete 2> /dev/null; mkdir -p "$SRV/fakebin" "$SRV/tmp" "$SRV/gt-remote/bin" "$SRV/.ssh" "$SRV/.claude"
  cp "$T/fake/tmux" "$T/fake/claude" "$T/fake/launchctl" "$SRV/fakebin/"
  for t in python3 git; do [ -x "/usr/bin/$t" ] || [ -x "/bin/$t" ] || ln -s "$(command -v $t)" "$SRV/fakebin/$t"; done
  find "$SRV/fakebin/git" -delete 2> /dev/null; printf '#!/bin/sh\n[ -z "${FAKE_GITFAIL:-}" ] || case " $* " in *" $FAKE_GITFAIL "*) echo "git: boom" >&2; exit 128;; esac\nexec %s "$@"\n' "$(command -v git)" > "$SRV/fakebin/git"; chmod +x "$SRV/fakebin/git"; rp=$(command -v ps); printf '#!/bin/sh\ncase "$*" in *nice=*) [ -z "${FAKE_PSNICE:-}" ] || { %s "$@" | sed "s/^\\( *[0-9]* *[0-9]* *\\)[-0-9]*/\\1-/"; exit 0; };; "-axo pid=,args=") case "${FAKE_PSCENSUS:-}" in fail) echo "ps: boom" >&2; exit 1;; empty) exit 0;; esac;; esac\nexec %s "$@"\n' "$rp" "$rp" > "$SRV/fakebin/ps"; chmod +x "$SRV/fakebin/ps"  # git que falha só no subcomando pedido (FAKE_GITFAIL); ps que não dá o nice (FAKE_PSNICE), como o "-" das tarefas de tempo real no nó Linux; ps do censo de processos que falha (rc 1) ou volta vazio (rc 0) só nessa chamada (FAKE_PSCENSUS=fail|empty)
  printf '#!/bin/sh\n' > "$SRV/gt-remote/bin/mbp-presence.sh"
  printf '{"projects": {}, "numStartups": 3}\n' > "$SRV/.claude.json"
  echo "github.com ssh-ed25519 AAAAfake" > "$SRV/.ssh/known_hosts"; echo "ssh-ed25519 AAAAfake athos@mbp" > "$SRV/.ssh/authorized_keys"
}
world_reset() {
  find "$FAKE_STATE" -mindepth 1 -delete 2> /dev/null; find "$T/origin.git" "$CITY/.gc/runtime" "$CITY/.gc/logs" "$MINI/.gastown" -delete 2> /dev/null
  git clone -q --bare "$T/seed" "$T/origin.git"; git -C "$T/origin.git" config uploadpack.allowFilter true; git -C "$T/origin.git" config uploadpack.allowAnySHA1InWant true
  kill_leftovers
}
URL="file://$T/origin.git"
proof() { python3 -I "$P" "$@"; }
inst() { world_reset; proof install --apply > "$T/out" 2> "$T/err"; RC=$?; [ -z "${MBPT_DEBUG:-}" ] || cat "$T/out" "$T/err" >&2; }
calls() { grep -c "^$1" "$FAKE_STATE/provcalls" 2> /dev/null || true; }
mkgold() {  # a instalação de referência (feita pelo próprio script sob teste): cada e2e parte de uma cópia dela
  [ -d "$GOLD" ] && return 0
  srv_skeleton; inst; [ $RC = 0 ] || { echo "FAIL a instalação de referência não saiu (rc=$RC): $(tail -3 "$T/out")"; return 1; }
  cp -a "$SRV" "$GOLD"
}

# ---------------------------------------------------------------- unit
g_unit() {
  J='b=[dict(pid=10,ppid=1,ni=0,pri=31,comm="pane"),dict(pid=11,ppid=10,ni=10,pri=41,comm="claude"),dict(pid=12,ppid=10,ni=0,pri=31,comm="PRESENCE_LIB_ONLY"),dict(pid=13,ppid=12,ni=0,pri=31,comm="sleep")]
a=[dict(r,ni=19 if r["pid"] in (10,11) else r["ni"]) for r in b]'
  c judge-ok && { py "$J"'
ok,rows,why=M.judge_tree(b,a,12); assert ok and [r[0] for r in rows]==[10,11] and why=="", (ok,rows,why)
assert M.judge_tree(b,a,0)[0] is False
b.append(dict(pid=14,ppid=10,ni=0,pri=31,comm="git")); assert M.judge_tree(b,a,12)[0] is True'; ok $? "unit: judge_tree — todos os processos comparáveis rebaixados (19 e acima do que eram); o vigia e o filho dele (sleep) ficam de fora; sem o vigia identificado não há o que julgar (reprova); processo passageiro que sumiu não conta contra (o chamador confere à parte que a sessão não morreu)"; }
  c judge-one && { py "$J"'
a[1]["ni"]=10
ok,rows,why=M.judge_tree(b,a,12); assert not ok and "11" in why, (ok,why)'; ok $? "unit: judge_tree — UM processo sem rebaixar reprova e é nomeado"; }
  c judge-floor && { py "$J"'
b[1]["ni"]=19
ok,rows,why=M.judge_tree(b,a,12); assert ok and why=="", (ok,why)'; ok $? "unit: judge_tree — processo que já estava em 19 (sem folga) e segue em 19 não reprova, desde que outro tinha folga e foi rebaixado"; }
  c judge-room && { py "$J"'
for r in b: r["ni"]=19
ok,rows,why=M.judge_tree(b,b,12); assert not ok and "folga" in why, (ok,why)'; ok $? "unit: judge_tree — ninguém tinha folga (todos já em 19): nada prova o vigia, reprova"; }
  c judge-up && { py "$J"'
b[1]["ni"]=19; a[1]["ni"]=5
ok,rows,why=M.judge_tree(b,a,12); assert not ok and "11" in why, (ok,why)'; ok $? "unit: judge_tree — processo que estava em 19 e voltou a prioridade maior reprova e é nomeado"; }
  c judge-none && { py "$J"'
a=[dict(r,pid=r["pid"]+100,ppid=r["ppid"]+100 if r["ppid"]>1 else 1) for r in a]
ok,rows,why=M.judge_tree(b,a,112); assert not ok and "nada a comparar" in why, (ok,why)'; ok $? "unit: judge_tree — nenhum processo existe antes e depois: nada a comparar (reprova, não passa em silêncio)"; }
  c family && { py 'r=[dict(pid=2,ppid=1),dict(pid=3,ppid=2),dict(pid=4,ppid=3),dict(pid=5,ppid=1)]
assert M.family(r,2)=={2,3,4}'; ok $? "unit: family — o processo e todos os descendentes, nada além"; }
  c startreq && { py 'r=M.start_request("ga-w7qwl1.1","haiku","mbp-20260101-000000","/w/x")
assert r["work_dir"]=="/w/x" and r["prompt_flag"]=="" and all(r["env"][k]==M.SESSION for k in ("GC_ALIAS","GC_AGENT","GC_SESSION_NAME","GC_TEMPLATE")), r["env"]
assert r["command"].rstrip().endswith("--settings "+M.CITY+"/.gc/settings.json") and "--model haiku" in r["command"]
assert "ga-w7qwl1.1" in r["prompt_suffix"] and "mbp-20260101-000000" in r["prompt_suffix"] and "E2E-$((6*7))-OK" in r["prompt_suffix"] and "E2E-42-OK" not in r["prompt_suffix"]
assert M.measure_cmd("mbp-20260101-000000") in r["prompt_suffix"] or "MEAS-mbp-20260101-000000" in r["prompt_suffix"], r["prompt_suffix"][:300]'; ok $? "unit: o pedido de start — identidade da sessão de teste, o --settings do city por ÚLTIMO, e o prompt só tem a conta (o número só aparece se o comando rodou) e o passo 1 de medição"; }
  c hostblock && { py 'h=M.host_block(); assert h["shim"]["spool_dir"]==M.SPOOL and h["path_extra"][0]==M.SHIMBIN and h["remote_root"]==M.BUNDLE and h["remote_home"]==M.MHOME
assert M.client_config()=={"transport":"spool","spool_dir":M.SPOOL,"timeout_s":960}
se=h["session_env"]; assert se=={"path":M.SESSION_PATH,"claude":M.CLAUDE_BIN} and se["path"][0]==M.SHIMBIN and se["claude"].startswith("/"), se
assert h["sleeps"] is True and h.get("gui_agent") is True, h  # ga-w7qwl1.2.4: host que dorme sem gui_agent = o provider (1.8) recusa o start; tem de ser o booleano true, não "truthy"
ca=h.get("claude_account"); assert ca=={"current_file":M.POOL_FILE} and M.POOL_FILE.startswith("/") and M.POOL_FILE.endswith("/shared/data/claude_pool_current_account.json"), (ca, M.POOL_FILE)  # ga-w7qwl1.2.4.3: a conta do cofre (como o hetzner), nunca o login do Keychain do domínio gráfico; sem "secret" (o padrão do provider vale)'; ok $? "unit: o bloco do host mbp — o atalho PRIMEIRO no PATH; session_env leva o PATH explícito (atalho primeiro) e o claude por caminho absoluto; gui_agent true (o host dorme; sem isso o provider recusa); claude_account aponta o arquivo da conta atual do pool (a chave vem do cofre, não do Keychain); a config do cliente é só a puxada (sem host, usuário nem chave)"; }
  c sessionpath && { MBP_PROOF_SESSION_PATH= MBP_PROOF_CLAUDE= py 'import os
assert M.SESSION_PATH==[M.SHIMBIN,"/opt/homebrew/bin","/usr/local/bin","/usr/bin","/bin","/usr/sbin","/sbin"], M.SESSION_PATH
assert not any(d.startswith(M.MHOME) and d!=M.SHIMBIN for d in M.SESSION_PATH) and M.CLAUDE_BIN==M.MHOME+"/.local/bin/claude", M.CLAUDE_BIN'; ok $? "unit: o PATH explícito padrão da sessão — o atalho primeiro, só pastas do sistema e do Homebrew, nem ~/.local/bin nem ~/go/bin; o claude por caminho absoluto"; }
  RV='sb="/m/gt-remote/shim-bin"; hm="/m"; run="mbp-1"
def mk(cv=None, ta=None, rc="77", path=None, begin=True, end=True, extra=()):
    c={"bd":sb+"/bd","gc":sb+"/gc","gate-done":sb+"/gate-done","dolt":sb+"/dolt"}; c.update(cv or {})
    t={k:(k+" is "+v if v else k+" not found") for k,v in c.items()}; t.update(ta or {})
    L=(["MEAS-"+run] if begin else [])+["CMDV %s %s" % (k,v) for k,v in c.items()]+["TYPEA "+t[k] for k in c]+list(extra)+(["DOLTRC "+rc] if rc is not None else [])+(["PATHV "+(sb+":/usr/bin:/bin" if path is None else path)] if path is not False else [])+(["MEASEND-"+run] if end else [])
    return "\n".join(L)+"\n"
V=lambda o: M.resolution_verdict(o,run,sb,hm)'
  c verdict-ok && { py "$RV"'
ok,why=V(mk()); assert ok and "rc 77" in why, why
ok,why=V(mk(cv={"dolt":""}, rc="127")); assert ok and "inalcançável" in why, why'; ok $? "unit: resolution_verdict — bd, gc e gate-done no atalho e dolt recusado (rc 77) ou inalcançável (nada e rc 127) passam"; }
  c verdict-bad && { py "$RV"'
for o in (None, 7, "", mk(begin=False), mk(end=False), mk(rc=None), mk(rc="x"), mk(path=False), "MEAS-mbp-1\nMEASEND-mbp-1\n", mk().replace("mbp-1","mbp-2")):
    ok,why=V(o); assert not ok and why.startswith("sem medição"), (o,why)
ok,why=V(mk().replace("CMDV gc "+sb+"/gc\n","")); assert not ok and "faltam linhas" in why, why'; ok $? "unit: resolution_verdict — sem medição (nada lido, sem marcador, linha faltando, número ilegível, outra rodada) reprova como \"sem medição\", nunca como \"resolve para o atalho\""; }
  c verdict-tool && { py "$RV"'
for cv,ta,needle in (({"bd":"/m/.local/bin/bd"},{},"bd resolve"), ({"gc":"gc"},{"gc":"gc is a shell function"},"gc resolve"), ({}, {"gate-done":"gate-done is /m/.local/bin/gate-done"},"gate-done resolve"),
                     ({"bd":""},{},"(nada)")):
    ok,why=V(mk(cv=cv,ta=ta)); assert not ok and needle in why, (cv,ta,why)
ok,why=V(mk(extra=("TYPEA bd is /m/.local/bin/bd",))); assert ok, why
o=mk().replace("TYPEA bd is "+sb+"/bd\n","TYPEA bd is /m/.local/bin/bd\nTYPEA bd is "+sb+"/bd\n"); ok,why=V(o); assert not ok and "bd resolve" in why, why'; ok $? "unit: resolution_verdict — bd que resolve fora do atalho, função/alias e gate-done fora do atalho reprovam; só a PRIMEIRA linha do type -a decide (a que roda)"; }
  c verdict-dolt && { py "$RV"'
for kw in (dict(rc="0"), dict(rc="1"), dict(cv={"dolt":"/opt/homebrew/bin/dolt"},rc="0"), dict(cv={"dolt":""},rc="0"), dict(cv={"dolt":""},rc="77"), dict(cv={"dolt":sb+"/dolt"},rc="127")):
    ok,why=V(mk(**kw)); assert not ok and "dolt alcançável" in why, (kw,why)'; ok $? "unit: resolution_verdict — dolt de verdade, link que não recusa (rc ≠ 77) e rc que não bate com o que se vê reprovam"; }
  c verdict-path && { py "$RV"'
for pth in ("/usr/bin:"+"/m/gt-remote/shim-bin", sb+":/m/.local/bin:/usr/bin", sb+":/usr/bin:/m/go/bin", "/m/.local/bin:"+sb):
    ok,why=V(mk(path=pth)); assert not ok and "PATH da ferramenta Bash" in why, (pth,why)
ok,why=V(mk(path=sb+":/opt/homebrew/bin:/usr/bin:/bin")); assert ok, why'; ok $? "unit: resolution_verdict — o PATH da ferramenta Bash tem o atalho em primeiro e nem ~/.local/bin nem ~/go/bin"; }
  c measure-cmd && { mkdir -p "$T/mc/sb"; for t in bd gc gate-done; do printf '#!/bin/sh\nexit 0\n' > "$T/mc/sb/$t"; done; printf '#!/bin/sh\nexit 77\n' > "$T/mc/sb/dolt"; chmod +x "$T/mc/sb/"*
    MCD="$T/mc" py 'import os,subprocess
d=os.environ["MCD"]+"/sb"; run="mbp-9"; cmd=M.measure_cmd(run)
assert run in cmd and "$((" not in cmd and "type -a bd gc gate-done dolt" in cmd
def go(sh,path): return subprocess.run([sh,"-c",cmd],capture_output=True,text=True,env={"PATH":path,"HOME":"/nonexistent"}).stdout
for sh in ("bash","zsh"):
    if subprocess.run(["sh","-c","command -v "+sh],capture_output=True).returncode: continue
    ok,why=M.resolution_verdict(go(sh,d+":/usr/bin:/bin"),run,d,"/nonexistent"); assert ok, (sh,why)
    os.rename(d+"/dolt",d+"/dolt.off"); ok,why=M.resolution_verdict(go(sh,d+":/usr/bin:/bin"),run,d,"/nonexistent"); os.rename(d+"/dolt.off",d+"/dolt"); assert ok and "inalcançável" in why, (sh,why)
    ok,why=M.resolution_verdict(go(sh,"/usr/bin:/bin"),run,d,"/nonexistent"); assert not ok and "bd resolve" in why, (sh,why)'; ok $? "unit: measure_cmd — o comando do passo 1 rodado de verdade (bash, e zsh quando existe) dá uma saída que o veredito entende: atalho + dolt recusado ou ausente passam, PATH sem o atalho reprova"; }
  c identity && { py 'import re
rx=re.compile(M.wrapper_config()["identity_pattern"])
good=("remote-test-remote-mbp-1","remote-test-remote-mbp-123","wa-worker-remote-mbp","wa-worker-remote-mbp-1","wa-worker-remote-mbp-12","wa-worker-remote-mbp-123","wa-worker-remote-mbp-a2lb9b","wa-worker-remote-mbp-gawisp1x2y3z","gate-reviewer-remote-mbp","gate-reviewer-remote-mbp-adhoc-0123456789","gate-reviewer-remote-mbp-adhoc-aB3dE5gH7j")
assert all(rx.fullmatch(x) for x in good), [x for x in good if not rx.fullmatch(x)]
bad=("remote-test-remote-mbp-1234","remote-e2e-1","gastown.dog-1","remote-test-remote-mbp-1; x","remote-mbp-1","gastown.mayor","wa-worker-remote","wa-worker-remote-1","wa-worker-remote-adhoc-abcdefghij","wa-worker-remote-mbp-adhoc-abcdefghij","wa-worker-mbp","dog-remote-mbp","dog-remote-mbp-1","gate-reviewer-remote-mbp-1","ps-worker-remote-mbp-1","kimi-worker-remote-mbp-1","wa-worker-remote-mbp-","wa-worker-remote-mbp-ab","wa-worker-remote-mbp-abcdefghijklm","wa-worker-remote-mbp-a b","wa-worker-remote-mbp-1;x","wa-worker-remote-mbp-1/x","xwa-worker-remote-mbp","wa-worker-remote-mbpx","wa-worker-remote-mbp\n","gate-reviewer-remote-mbp-adhoc-012345678","gate-reviewer-remote-mbp-adhoc-01234567890","gate-reviewer-remote-mbp-adhoc-0123456789x","gate-reviewer-remote-mbp-adhoc-","gate-reviewer-remote-mbp-adhoc-0123456789\n","gate-reviewer-remote-mbp-gawisp1x2y3z","xgate-reviewer-remote-mbp","gate-reviewer-remote-mbpx","gate-reviewer-remote-adhoc-0123456789","gate-reviewer-remote-mini16-adhoc-0123456789","gate-reviewer-adhoc-0123456789","dog-remote-mbp-adhoc-0123456789","ps-worker-remote-mbp-adhoc-0123456789")
assert not any(rx.fullmatch(x) for x in bad), [x for x in bad if rx.fullmatch(x)]
assert M.wrapper_config()["gate_done_bin"] == M.CITY + "/scripts/gate-done-remote.py"'; ok $? "unit: a identidade do wrapper do MBP aceita a sessão de teste, a REAL do wa-worker (template e <template>-<cauda>) e o REVISOR do gate (template e adhoc-<10>, ga-2wsr0pn), e nada de outro papel, outro host ou sem a cauda -mbp (ga-gkm3hbn)"; }
  # ga-gkm3hbn: quem confere é o wrapper de verdade (fullmatch em GC_ALIAS, GC_AGENT, GC_SESSION_NAME e GC_TEMPLATE): com a config que o install grava, os QUATRO têm de casar, e um só fora derruba o pedido
  c identity-wrapper && { py 'import importlib.util,os
sp=importlib.util.spec_from_file_location("rsw", os.path.join(os.path.dirname(os.path.abspath(M.__file__)), "remote-shim-wrapper.py")); W=importlib.util.module_from_spec(sp); sp.loader.exec_module(W)
cfg=dict(M.wrapper_config()); cfg["identity_re"]=W.re.compile(cfg["identity_pattern"])
def ident(env):
    try: W.decide(cfg, "bd", ["ready"], env)
    except W.Refused as e: return "identity_pattern" not in str(e), str(e)
    return True, ""
real={"GC_ALIAS":"wa-worker-remote-mbp-gawisp1","GC_AGENT":"wa-worker-remote-mbp-gawisp1","GC_SESSION_NAME":"wa-worker-remote-mbp-gawisp1","GC_TEMPLATE":"wa-worker-remote-mbp"}
r,why=ident(real); assert r, ("sessão real recusada pela identidade", why)
test={k:"remote-test-remote-mbp-7" for k in ("GC_ALIAS","GC_AGENT","GC_SESSION_NAME","GC_TEMPLATE")}
r,why=ident(test); assert r, ("sessão de teste recusada pela identidade", why)
rev={"GC_ALIAS":"gate-reviewer-remote-mbp-adhoc-0123456789","GC_AGENT":"gate-reviewer-remote-mbp-adhoc-0123456789","GC_SESSION_NAME":"gate-reviewer-remote-mbp-adhoc-0123456789","GC_TEMPLATE":"gate-reviewer-remote-mbp"}
r,why=ident(rev); assert r, ("sessão real do REVISOR recusada pela identidade", why)
for k in rev:
    for bad in ("gastown.dog-1","gate-reviewer-remote-adhoc-0123456789","gate-reviewer-remote-mini16-adhoc-0123456789","dog-remote-mbp-adhoc-0123456789"):
        r,why=ident(dict(rev, **{k: bad})); assert not r, (k, bad, "passou pela identidade com um dos quatro do revisor fora")
for k in real:
    for bad in ("gastown.dog-1","wa-worker-remote-gawisp1","dog-remote-mbp-1"):
        r,why=ident(dict(real, **{k: bad})); assert not r, (k, bad, "passou pela identidade com um dos quatro fora")'; ok $? "unit: o wrapper de verdade aceita a sessão real do wa-worker e a do REVISOR do gate com GC_ALIAS/AGENT/SESSION_NAME/TEMPLATE casando, e recusa quando QUALQUER um dos quatro não casa (ga-gkm3hbn, ga-2wsr0pn)"; }
  c tmuxstate && { py 'T=lambda rc,out="",err="": {"tmux":{"rc":rc,"out":out,"err":err}}
want={"livre":[T(1,"","no server running on /tmp/x"),T(1,"","error connecting to /tmp/x (No such file or directory)"),T(0,"")],
 "aberta":[T(0,"remote-test-remote-mbp-1")],
 "nao-sei":[T(1,"","protocol version mismatch"),T(1,"","error connecting to /tmp/x (Permission denied)"),T(127,"","[Errno 2] tmux"),T(1),{"_erro":"ssh"},{"tmux":None},{},{"tmux":{"rc":None,"out":"","err":""}}]}
for k,v in want.items():
    for s in v: assert M.tmux_state(s)==k,(k,s)'; ok $? "unit: tmux_state — só lista vazia ou \"sem servidor\"/\"sem socket\" é livre; falha de outro tipo, rc 127, erro do ssh e leitura sem forma são \"não sei\""; }
  c patterns && { py 'import re
S=[re.compile(x) for x in M.SECRET_RX]; F=[re.compile(x) for x in M.FORBIDDEN]
hit=lambda s: any(x.search(s) for x in S)
assert hit("ghp_"+"a"*36) and hit("-----BEGIN OPENSSH PRIVATE KEY-----") and hit("https://u:senha123@github.com/x") and hit("\"token\": \"abcdefgh1234\"")
assert not hit("tokenizer") and not hit("git@github.com:athosmartins/gastown.git") and not hit("mbp-proof mbp-20260101-000000")
bad=lambda n: any(x.fullmatch(n) for x in F)
assert all(bad(n) for n in (".env",".env.local","leads.csv","id_ed25519","x.sqlite3","dados.xlsx",".beads",".dolt","k.pem","credentials.json"))
assert not any(bad(n) for n in ("README.md","mbp-proof","mbp-20260101-000000.txt","settings.json","remote-shim"))'; ok $? "unit: padrões de segredo e de arquivo de dado/credencial — pega o que tem que pegar e não pega o que a prova grava"; }
  c defaulturls && { git init -q "$T/u-city" 2>/dev/null; git -C "$T/u-city" remote add origin https://github.com/x/y.git
    GC_CITY_PATH="$T/u-city" py 'assert M.Proof.default_urls()==["https://github.com/x/y.git","git@github.com:x/y.git"], M.Proof.default_urls()'; ok $? "unit: URLs do origin — https primeiro, ssh depois, a partir do remote da cidade"; }
  c pausepy && { mkdir -p "$T/u"; UD="$T/u" py 'import subprocess,json,os
p=os.environ["UD"]+"/gt/PAUSE"
def run(mode,mark): return json.loads(subprocess.run(["python3","-I","-",json.dumps({"pause":p,"mark":mark,"mode":mode})],input=M.PAUSE_PY.encode(),capture_output=True).stdout.decode().strip().split("\n")[-1])
assert run("on","origem=mbp-proof:A")["ok"] and open(p).readline().startswith("origem=mbp-proof:A")
assert not run("on","origem=mbp-proof:B")["ok"]
r=run("off","origem=mbp-proof:B"); assert not r["ok"] and os.path.exists(p) and open(p).readline().startswith("origem=mbp-proof:A")
assert run("off","origem=mbp-proof:A")["ok"] and not os.path.exists(p)
assert run("off","origem=mbp-proof:A")["ok"]
open(p,"w").write("origem=athos desde=x\n")
r=run("off","origem=mbp-proof:A"); assert not r["ok"] and os.path.exists(p) and "NÃO é desta rodada" in r["why"]
assert not run("on","origem=mbp-proof:A")["ok"] and open(p).readline().startswith("origem=athos")'; ok $? "unit: PAUSE — liga só se não houver pausa; desliga SÓ a que tem a marca desta rodada; a pausa do Athos nunca é removida nem sobrescrita"; }
  c cleanpy && { mkdir -p "$T/u2/gt-remote/proof/mbp-20260101-000000/.git" "$T/u2/gt-remote/bundle/run"; echo '{"projects": {"/x": {"a": 1}, "'"$T"'/u2/gt-remote/proof/mbp-20260101-000000": {"hasTrustDialogAccepted": true}}, "keep": 7}' > "$T/u2/.claude.json"
    UD="$T/u2" py 'import subprocess,json,os
U=os.environ["UD"]; wd=U+"/gt-remote/proof/mbp-20260101-000000"
def run(**kw):
    a={"workdir":wd,"proofs":U+"/gt-remote/proof","home":U,"bundle":U+"/gt-remote/bundle","socket":"gc-test-x","proofs_new":True,"run_new":True,"socket_new":False}; a.update(kw)
    return json.loads(subprocess.run(["python3","-I","-",json.dumps(a)],input=M.CLEAN.encode(),capture_output=True).stdout.decode().strip().split("\n")[-1])
r=run(workdir="/etc/passwd"); assert not r["ok"] and "fora do padrão" in r["why"]
r=run(workdir=U+"/gt-remote/proof/../x"); assert not r["ok"]
r=run(); assert r["ok"] and not os.path.exists(wd) and not os.path.exists(U+"/gt-remote/proof") and not os.path.exists(U+"/gt-remote/bundle/run"), r
cj=json.load(open(U+"/.claude.json")); assert cj=={"projects":{"/x":{"a":1}},"keep":7}, cj
r=run(); assert r["ok"]'; ok $? "unit: CLEAN — recusa pasta fora do padrão; apaga a pasta de teste e SÓ a chave dela no ~/.claude.json; remove só as pastas que a prova criou; repetir é inofensivo"; }
  c cleanmarks && { mkdir -p "$T/u5/gt-remote/proof" "$T/u5/gt-remote/bundle/run"; echo '{}' > "$T/u5/.claude.json"
    : > "$T/u5/gt-remote/bundle/run/remote-test-remote-mbp-1.stop"; : > "$T/u5/gt-remote/bundle/run/remote-test-remote-mbp-3.stop"; : > "$T/u5/gt-remote/bundle/run/outro.txt"
    UD="$T/u5" py 'import subprocess,json,os
U=os.environ["UD"]; run=U+"/gt-remote/bundle/run"
# uma marca que o listdir devolve e some antes do unlink (outra limpeza, o próprio provider no start): vem ANTES das reais na ordem do sorted
PRE="import os\n_l = os.listdir\nos.listdir = lambda p: ([\"remote-test-remote-mbp-0.stop\"] if p.endswith(\"/run\") else []) + _l(p)\n"
def clean():
    a={"workdir":U+"/gt-remote/proof/mbp-20260101-000000","proofs":U+"/gt-remote/proof","home":U,"bundle":U+"/gt-remote/bundle","socket":"gc-test-x","proofs_new":False,"run_new":False,"socket_new":False,"stop_rx":M.STOP_RX}
    return json.loads(subprocess.run(["python3","-I","-",json.dumps(a)],input=(PRE+M.CLEAN).encode(),capture_output=True).stdout.decode().strip().split("\n")[-1])
r=clean()
assert r["ok"] and "errors" not in r, r
assert sorted(os.listdir(run))==["outro.txt"], os.listdir(run)
assert [x for x in r["removed"] if "marca do provider" in x]==["run/remote-test-remote-mbp-1.stop (marca do provider)","run/remote-test-remote-mbp-3.stop (marca do provider)"], r
os.mkdir(run+"/remote-test-remote-mbp-2.stop"); open(run+"/remote-test-remote-mbp-4.stop","w").close()
r=clean()
assert not r["ok"] and any("run/" in e for e in r["errors"]), r
assert sorted(os.listdir(run))==["outro.txt","remote-test-remote-mbp-2.stop"], os.listdir(run)'; ok $? "unit: CLEAN — marca que some entre o listdir e o unlink não para o laço (as outras saem), a que não dá para apagar vira erro e \`ok\` falso sem impedir as seguintes, e outro arquivo de run/ nunca sai"; }
  c judgeblobs && { py 'R="mbp-20260101-000000"; T=f"mbp-proof/{R}.txt"
def b(o, *paths): return {"oid": o*40, "paths": list(paths)}
ok, why = M.judge_blobs([b("a",".gitignore"), b("b",".gitattributes"), b("c",T)], R); assert ok, why                # o clone vivo (05/11): 3 blobs, todos nomeados e permitidos
assert M.judge_blobs([], R)[0] and M.judge_blobs([b("c",T)], R)[0] and M.judge_blobs([b("a",".gitignore")], R)[0]  # 0, 1 ou 2 também valem: não se exige ter todos
ok, why = M.judge_blobs([b("d","data/leads.csv")], R)                                                              # 1 blob de DADO no lugar do arquivo de teste: a contagem (<= 1) deixava passar
assert not ok and "data/leads.csv" in why and "NÃO permitidos" in why, why
ok, why = M.judge_blobs([b("a",".gitignore"), b("c",T), b("d","data/leads.csv")], R); assert not ok and "data/leads.csv" in why, why
ok, why = M.judge_blobs([b("e")], R); assert not ok and "sem nome na árvore do HEAD" in why, why                       # blob que não se sabe de que arquivo é
ok, why = M.judge_blobs([b("c","mbp-proof/OUTRA-RODADA.txt")], R); assert not ok, why                                # o arquivo de teste de OUTRA rodada não é o desta
ok, why = M.judge_blobs([b("a","sub/.gitignore")], R); assert not ok, why                                            # .gitignore de subpasta não é o da raiz
ok, why = M.judge_blobs([b("a","sub/x.csv",".gitignore")], R); assert ok, why                                        # mesmo oid = mesmos bytes de um arquivo permitido
for bad in (None, "x", [{"oid": "a"}], [{"paths": []}], [1]): assert not M.judge_blobs(bad, R)[0], bad               # "não sei" (git falhou, forma errada) nunca é "só o do teste"
assert "não consegui listar" in M.judge_blobs(None, R)[1]'; ok $? "unit: judge_blobs — o clone depois do commit confere por NOME (arquivo de teste desta rodada + .gitignore/.gitattributes da raiz); blob de dado no lugar do de teste, sem nome, de outra rodada, de subpasta, e o git que falhou, reprovam"; }
  c prezcomp && { py 'f=lambda *n: {"roots": {"bundle": {"files": {x: [1, "h"] for x in n}, "truncated": False}}}
assert M.pre_zcomp(f("manifest.json", "zdot/.zshrc"))==[], M.pre_zcomp(f("manifest.json"))
assert M.pre_zcomp(f("zdot/.zcompdump", "zdot/.zcompdump-mbp-5.9", "zdot/.zshrc", "zdot/", "x/.zcompdump"))==["zdot/.zcompdump", "zdot/.zcompdump-mbp-5.9"]
t=f("zdot/.zshrc"); t["roots"]["bundle"]["truncated"]=True; assert M.pre_zcomp(t) is None          # a varredura truncou: não sei o que havia
for bad in ({}, {"roots": {}}, {"roots": {"bundle": None}}, {"roots": {"bundle": {"files": None, "truncated": False}}}, None): assert M.pre_zcomp(bad) is None, bad  # sem bundle/ilegível: não sei'; ok $? "unit: pre_zcomp — lista os caches do zsh que o bundle já tinha; bundle ausente, ilegível ou varredura truncada = None (não sei), nunca []"; }
  c cleanzcomp && { UD="$T/u6" py 'import subprocess,json,os
U=os.environ["UD"]; B=U+"/gt-remote/bundle"; Z=B+"/zdot"
os.makedirs(Z); os.makedirs(U+"/gt-remote/proof"); open(U+"/.claude.json","w").write("{}")
for n in (".zshenv", ".zshrc", "env.sh"): open(Z+"/"+n,"w").write("export PATH=x\n")
open(B+"/manifest.json","w").write("{}")
def clean(drop=False, **kw):  # drop=True: sem a chave pre_zcomp (como os outros testes de CLEAN a chamam)
    a={"workdir":U+"/gt-remote/proof/mbp-20260101-000000","proofs":U+"/gt-remote/proof","home":U,"bundle":B,"socket":"gc-test-x","proofs_new":False,"run_new":False,"socket_new":False,"stop_rx":M.STOP_RX,"zcomp_rx":M.ZCOMP_RX,"pre_zcomp":[]}; a.update(kw)
    if drop: del a["pre_zcomp"]
    return json.loads(subprocess.run(["python3","-I","-",json.dumps(a)],input=M.CLEAN.encode(),capture_output=True).stdout.decode().strip().split("\n")[-1])
names=lambda: sorted(os.listdir(Z))
# 1) o cache desta rodada (não estava antes) sai, e SÓ ele: os arquivos do bundle ficam, e a remoção aparece em `removed`
open(Z+"/.zcompdump","w").write("cache"); open(Z+"/.zcompdump-mbp-5.9","w").write("cache"); open(Z+"/.zcompdump.zwc","w").write("cache")
r=clean(); assert r["ok"] and "errors" not in r, r
assert names()==[".zshenv",".zshrc","env.sh"] and os.path.exists(B+"/manifest.json"), names()
assert sorted(x for x in r["removed"] if "zdot/" in x)==["zdot/.zcompdump (cache do zsh desta rodada)","zdot/.zcompdump-mbp-5.9 (cache do zsh desta rodada)","zdot/.zcompdump.zwc (cache do zsh desta rodada)"], r
# 2) repetir é inofensivo
r=clean(); assert r["ok"] and not [x for x in r["removed"] if "zdot/" in x], r
# 3) o que JÁ estava no snapshot de antes fica (a limpeza não apaga o que não criou)
open(Z+"/.zcompdump","w").write("cache"); open(Z+"/.zcompdump-mbp-5.9","w").write("cache")
r=clean(pre_zcomp=["zdot/.zcompdump"]); assert r["ok"], r
assert names()==[".zcompdump",".zshenv",".zshrc","env.sh"], names()
os.unlink(Z+"/.zcompdump")
# 4) não sei o que havia (None, ou a chave ausente como nos outros testes de CLEAN): nada é apagado
open(Z+"/.zcompdump","w").write("cache")
for r in (clean(pre_zcomp=None), clean(drop=True)):
    assert r["ok"] and ".zcompdump" in names() and not [x for x in r["removed"] if "zdot/" in x], r
# 5) link com nome de cache e pasta com nome de cache NÃO são apagados: erro, ok falso, e as outras saem
os.unlink(Z+"/.zcompdump"); open(Z+"/.zcompdump-b","w").write("cache"); os.symlink("/etc/hosts", Z+"/.zcompdump"); os.mkdir(Z+"/.zcompdump-dir")
r=clean(); assert not r["ok"] and sum("não é arquivo comum" in e for e in r["errors"])==2, r
assert os.path.islink(Z+"/.zcompdump") and os.path.isdir(Z+"/.zcompdump-dir") and not os.path.exists(Z+"/.zcompdump-b"), names()
# 6) nenhuma outra coisa sai: nome parecido que não é de cache fica
os.unlink(Z+"/.zcompdump"); os.rmdir(Z+"/.zcompdump-dir")
for n in ("zcompdump", ".zcomp", ".zcompdump!x", ".zshrc.local"): open(Z+"/"+n,"w").write("x")
r=clean(); assert r["ok"] and sorted(os.listdir(Z))==sorted([".zshenv",".zshrc","env.sh","zcompdump",".zcomp",".zcompdump!x",".zshrc.local"]), (names(), r)
# 7) sem zdot/ (bundle sem ZDOTDIR): nada a fazer
os.rename(Z, Z+".fora"); r=clean(); assert r["ok"] and "errors" not in r, r'; ok $? "unit: CLEAN — o cache do zsh (zdot/.zcompdump*) que NÃO estava antes sai e só ele; o que já havia, link, pasta, nome parecido e os arquivos do bundle ficam; sem a lista do antes (None/ausente) não apaga nada; sem zdot/ é inofensivo"; }
  c sweeppy && { mkdir -p "$T/u3/ok" "$T/u3/g/.git/objects/ab" "$T/u3/glob1"; echo "tudo limpo" > "$T/u3/ok/a.txt"; printf 'ghp_%s\n' "$(printf 'b%.0s' 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20 21 22 23 24 25 26 27 28 29 30 31 32 33 34 35 36)" > "$T/u3/ok/leak.txt"
    echo x > "$T/u3/ok/.env"; echo ghp_cccccccccccccccccccccccccccccccccccccc > "$T/u3/g/.git/objects/ab/pack"; echo "-----BEGIN RSA PRIVATE KEY-----" > "$T/u3/glob1/t.jsonl"
    UD="$T/u3" py 'import subprocess,json,os
U=os.environ["UD"]
def run(roots,globs=[]): return json.loads(subprocess.run(["python3","-I","-",json.dumps({"roots":roots,"globs":globs,"secret_rx":M.SECRET_RX,"forbidden":M.FORBIDDEN})],input=M.SWEEP.encode(),capture_output=True).stdout.decode().strip().split("\n")[-1])
r=run([U+"/ok"]); assert len(r["hits"])==1 and r["hits"][0][0].endswith("leak.txt") and r["forbidden"]==[U+"/ok/.env"] and r["unverified"]==[], r
os.makedirs(U+"/big"); open(U+"/big/b.bin","wb").write(b"x"*3000001); r=run([U+"/big"]); assert r["unverified"][0]==U+"/big/b.bin (>3MB)", r
import socket; os.makedirs(U+"/sk"); os.chdir(U+"/sk"); open("a.txt","w").write("limpo"); socket.socket(socket.AF_UNIX).bind("x.sock"); r=run([U+"/sk"]); assert r["unverified"]==[U+"/sk/x.sock"], r
r=run([U+"/nao-existe"]); assert r["unverified"]==["nenhum arquivo lido"], r; r=run([U+"/ok/a.txt"]); assert r["unverified"][0]==U+"/ok/a.txt", r
r=run([U+"/g"]); assert r["hits"]==[] and r["forbidden"]==[], r
r=run([U+"/nao-existe"],[U+"/glob*"]); assert len(r["hits"])==1 and r["hits"][0][0].endswith("t.jsonl"), r
os.makedirs(U+"/m")
open(U+"/m/manifest.json","w").write("{\"hooks\": [{\"token\": \"bd-wrapper-guard\"}]}")
open(U+"/m/outro.json","w").write("{\"token\": \"bd-wrapper-guard\"}")
def runs(roots,skip): return json.loads(subprocess.run(["python3","-I","-",json.dumps({"roots":roots,"globs":[],"secret_rx":M.SECRET_RX,"forbidden":M.FORBIDDEN,"skip":skip})],input=M.SWEEP.encode(),capture_output=True).stdout.decode().strip().split("\n")[-1])
r=runs([U+"/m"],{}); assert sorted(h[0].rsplit("/",1)[1] for h in r["hits"])==["manifest.json","outro.json"], r
r=runs([U+"/m"],{U+"/m/manifest.json":[M.SECRET_KV]}); assert [h[0].rsplit("/",1)[1] for h in r["hits"]]==["outro.json"], r
open(U+"/m/manifest.json","w").write("{\"x\": \"ghp_"+"d"*36+"\"}")
r=runs([U+"/m"],{U+"/m/manifest.json":[M.SECRET_KV]}); assert "manifest.json" in [h[0].rsplit("/",1)[1] for h in r["hits"]], r'; ok $? "unit: SWEEP — acha segredo e arquivo proibido, lista o que não deu para ler (arquivo >3MB, socket, raiz que não é pasta, varredura vazia; pasta ausente não conta), não lê dentro de .git/objects, varre também a transcrição (glob), e só dispensa o padrão genérico \"token\": no manifest do bundle (um segredo de verdade nele ainda reprova)"; }
  c sweepb64 && { mkdir -p "$T/u4/sp"
    UD="$T/u4" py 'import subprocess,json,os,base64
U=os.environ["UD"]
def run(roots): return json.loads(subprocess.run(["python3","-I","-",json.dumps({"roots":roots,"globs":[],"secret_rx":M.SECRET_RX,"forbidden":M.FORBIDDEN})],input=M.SWEEP.encode(),capture_output=True).stdout.decode().strip().split("\n")[-1])
b=lambda t: base64.b64encode(t).decode()
SEC=b"token ghp_"+b"e"*36; f=U+"/sp/x.json"
def put(d): open(f,"w").write(d if isinstance(d,str) else json.dumps(d))
put({"id":"1","rc":0,"stdout_b64":b(b"tudo bem\n"),"stderr_b64":"","cmd":"rs1 "+base64.urlsafe_b64encode(b"{}").decode().rstrip("=")})
r=run([U+"/sp"]); assert r["hits"]==[] and r["unverified"]==[] and r["scanned"]==1, r
import re; assert not any(re.search(x,b(SEC)) for x in M.SECRET_RX), "o texto cru do base64 não casa com padrão nenhum: sem decodificar a varredura é cega"
for campo in ("stdin_b64","stdout_b64","stderr_b64"):
    d={"id":"1","rc":0,"stdin_b64":"","stdout_b64":"","stderr_b64":""}; d[campo]=b(SEC); put(d)
    r=run([U+"/sp"]); assert [h[0] for h in r["hits"]]==[f+"#/"+campo] and r["unverified"]==[], (campo, r)
payload=json.dumps({"tool":"bd","argv":["comment","ga-x","ghp_"+"e"*36],"env":{}},separators=(",",":")).encode()
put({"v":1,"id":"1","cmd":"rs1 "+base64.urlsafe_b64encode(payload).decode().rstrip("="),"stdin_b64":""})
r=run([U+"/sp"]); assert [h[0] for h in r["hits"]]==[f+"#/cmd"] and r["unverified"]==[], r
put({"id":"1","rc":0,"stdout_b64":"@@@","stderr_b64":""}); r=run([U+"/sp"]); assert r["hits"]==[] and r["unverified"]==[f+"#/stdout_b64 (base64 que não decodifica)"], r
put({"id":"1","rc":0,"stdout_b64":"abcde","stderr_b64":""}); r=run([U+"/sp"]); assert len(r["unverified"])==1, r
put({"id":"1","rc":0,"stdout_b64":7,"stderr_b64":""}); r=run([U+"/sp"]); assert len(r["unverified"])==1, r
put({"v":1,"id":"1","cmd":"rs1 !!!!","stdin_b64":""}); r=run([U+"/sp"]); assert r["unverified"]==[f+"#/cmd (base64 que não decodifica)"], r
put("{\"id\":\"1\",\"stdout_b64\":\""+b(SEC)[:20]); r=run([U+"/sp"]); assert r["hits"]==[] and len(r["unverified"])==1 and "JSON não abre" in r["unverified"][0], r
put("#!/usr/bin/env python3\nrequest = {\"stdin_b64\": 1}\n"); r=run([U+"/sp"]); assert r["hits"]==[] and r["unverified"]==[], r
put([{"stdout_b64":b(SEC)}]); r=run([U+"/sp"]); assert [h[0] for h in r["hits"]]==[f+"#/0/stdout_b64"], r
put({"stdout_b64":b(SEC)}); sk=json.dumps({"roots":[U+"/sp"],"globs":[],"secret_rx":M.SECRET_RX,"forbidden":M.FORBIDDEN,"skip":{f:[M.SECRET_RX[0]]}})
r=json.loads(subprocess.run(["python3","-I","-",sk],input=M.SWEEP.encode(),capture_output=True).stdout.decode().strip().split("\n")[-1]); assert r["hits"]==[], r'; ok $? "unit: SWEEP — olha DENTRO do base64 do spool: segredo em stdin_b64/stdout_b64/stderr_b64 e no cmd (rs1 + base64 url-safe) é achado e dito em qual campo; campo que não decodifica, que não é texto, ou JSON cortado vira \"sem verificar\" (terceiro estado); arquivo que não é JSON não conta; o que não tem segredo continua limpo"; }

  # ga-bmmxka: host padrão do MBP (sem MBP_PROOF_SSH) = o que o mbp-host.sh imprime, mas só QUANDO se vai conectar (resolve_ssh_target, chamada por main() em
  # e2e e install --apply); falhou/ilegível = o nome do Tailscale; importar o módulo e rodar plan/install sem --apply não sonda nada. A sonda é um stub: nada toca a rede.
  mk_hostprobe
  c host-default && { MBP_HOST_PROBE="$T/hostprobe" HOSTPROBE_UP="athoss-macbook-pro athoss-macbook-pro.local" MBP_PROOF_SSH= py '
assert M.resolve_ssh_target() == "athos@athoss-macbook-pro", M.SSH_TARGET
assert M.SSH_TARGET == "athos@athoss-macbook-pro", M.SSH_TARGET
assert M.default_ssh_target() == "athos@athoss-macbook-pro"'; ok $? "unit: host padrão — sem MBP_PROOF_SSH (vazia vale como ausente) e com o Tailscale respondendo, o alvo é o nome do Tailscale, nunca o .local"; }
  c host-lan && { MBP_HOST_PROBE="$T/hostprobe" HOSTPROBE_UP="athoss-macbook-pro.local" MBP_PROOF_SSH= py '
assert M.resolve_ssh_target() == "athos@athoss-macbook-pro.local", M.SSH_TARGET
assert M.SSH_TARGET == "athos@athoss-macbook-pro.local", M.SSH_TARGET'; ok $? "unit: host padrão — o Tailscale mudo e a LAN respondendo (evidência positiva): o alvo é o .local"; }
  c host-none && { MBP_HOST_PROBE="$T/hostprobe" HOSTPROBE_UP="" MBP_PROOF_SSH= py '
assert M.resolve_ssh_target() == "athos@athoss-macbook-pro", M.SSH_TARGET
assert M.SSH_TARGET == "athos@athoss-macbook-pro", M.SSH_TARGET'; ok $? "unit: host padrão — nenhum responde: volta ao nome do Tailscale (o padrão inerte, nunca a LAN)"; }
  c host-import && { : > "$T/hostprobe.log"; MBP_HOST_PROBE="$T/hostprobe" HOSTPROBE_UP="athoss-macbook-pro.local" HOSTPROBE_LOG="$T/hostprobe.log" MBP_PROOF_SSH= py '
assert M.SSH_TARGET == "athos@athoss-macbook-pro", M.SSH_TARGET
assert open(M.os.environ["HOSTPROBE_LOG"]).read() == "", "importar o módulo sondou a rede"'; ok $? "unit: importar o módulo não sonda a rede — sem MBP_PROOF_SSH o alvo começa no Tailscale, mesmo com só a LAN respondendo"; }
  c host-needs && { MBP_PROOF_SSH= py '
import argparse as A
N = A.Namespace
assert M.needs_host(N(cmd="e2e")) is True
assert M.needs_host(N(cmd="install", apply=True)) is True
assert M.needs_host(N(cmd="install", apply=False)) is False
assert M.needs_host(N(cmd="plan")) is False'; ok $? "unit: só e2e e install --apply precisam do host (conectam); plan e install sem --apply não"; }
  # main() de verdade, com os comandos trocados por um registro do alvo que cada um enxergaria; a LAN é a única que responde, então "sondou" = ".local".
  c host-main-offline && { : > "$T/hostprobe.log"; MBP_HOST_PROBE="$T/hostprobe" HOSTPROBE_UP="athoss-macbook-pro.local" HOSTPROBE_LOG="$T/hostprobe.log" MBP_PROOF_SSH= py '
seen = []
M.cmd_plan = lambda a: seen.append(("plan", M.SSH_TARGET)) or 0
M.cmd_install = lambda a: seen.append(("install", M.SSH_TARGET)) or 0
assert M.main(["plan"]) == 0 and M.main(["install"]) == 0
assert seen == [("plan", "athos@athoss-macbook-pro"), ("install", "athos@athoss-macbook-pro")], seen
assert open(M.os.environ["HOSTPROBE_LOG"]).read() == "", "plan/install sem --apply sondaram a rede"'; ok $? "unit: main() — plan e install sem --apply não sondam a rede (continuam \"sem conectar\") e enxergam o nome do Tailscale"; }
  c host-main-apply && { : > "$T/hostprobe.log"; MBP_HOST_PROBE="$T/hostprobe" HOSTPROBE_UP="athoss-macbook-pro.local" HOSTPROBE_LOG="$T/hostprobe.log" MBP_PROOF_SSH= py '
seen = []
M.cmd_install = lambda a: seen.append(("install", M.SSH_TARGET)) or 0
assert M.main(["install", "--apply"]) == 0
assert seen == [("install", "athos@athoss-macbook-pro.local")], seen'; ok $? "unit: main() — install --apply resolve o host ANTES de conectar (só a LAN responde: o alvo é o .local)"; }
  c host-main-e2e && { : > "$T/hostprobe.log"; MBP_HOST_PROBE="$T/hostprobe" HOSTPROBE_UP="athoss-macbook-pro.local" HOSTPROBE_LOG="$T/hostprobe.log" MBP_PROOF_SSH= py '
seen = []
class P:
    def __init__(self, a): pass
    def go(self): seen.append(("e2e", M.SSH_TARGET)); return 0
M.Proof = P
assert M.main(["e2e"]) == 0
assert seen == [("e2e", "athos@athoss-macbook-pro.local")], seen'; ok $? "unit: main() — e2e resolve o host ANTES de conectar (só a LAN responde: o alvo é o .local)"; }
  c host-junk && { MBP_HOST_PROBE="$T/hostprobe" HOSTPROBE_UP="x;y" MBP_TS_HOST="x;y" MBP_PROOF_SSH= py '
assert M.default_ssh_target() == M.TS_TARGET == "athos@athoss-macbook-pro", M.default_ssh_target()'; ok $? "unit: host padrão — saída do helper que não é user@host (ilegível) cai no nome do Tailscale, nunca vira alvo do ssh"; }
  c host-explicit && { : > "$T/hostprobe.log"; MBP_HOST_PROBE="$T/hostprobe" HOSTPROBE_UP="athoss-macbook-pro.local" HOSTPROBE_LOG="$T/hostprobe.log" MBP_PROOF_SSH="u@alvo" py '
assert M.SSH_TARGET == "u@alvo", M.SSH_TARGET
assert M.resolve_ssh_target() == "u@alvo", M.SSH_TARGET
assert open(M.os.environ["HOSTPROBE_LOG"]).read() == "", "MBP_PROOF_SSH definida foi sondada"'; ok $? "unit: host padrão — MBP_PROOF_SSH definida vale como está e nunca é sondada"; }
}

# ---------------------------------------------------------------- cli
g_cli() {
  world_reset
  c cli-bead && { proof e2e --bead 'ga-x; touch /tmp/mbpt-pwned' > "$T/out" 2> "$T/err"; RC=$?; [ $RC = 2 ] && has "$T/err" "id de bead inválido" && [ ! -e /tmp/mbpt-pwned ] && [ ! -e "$FAKE_STATE/provcalls" ]; ok $? "cli: --bead com cara de comando → erro de uso 2 antes de tocar no MBP ou no provider (rc=$RC)"; }
  c cli-model && { proof e2e --model 'haiku --allow-all' > "$T/out" 2> "$T/err"; RC=$?; [ $RC = 2 ] && has "$T/err" "modelo inválido" && [ ! -e "$FAKE_STATE/provcalls" ]; ok $? "cli: --model com espaço/flag extra → erro de uso 2 (rc=$RC)"; }
  c cli-url && { proof e2e --repo-url 'http://evil.example/x.git' > "$T/out" 2> "$T/err"; RC=$?; [ $RC = 2 ] && has "$T/err" "url do origin inválido"; ok $? "cli: --repo-url que não é GitHub nem file:/// → erro de uso 2 (rc=$RC)"; }
  c cli-session && { MBP_PROOF_SESSION=remote-mbp-1 proof e2e > "$T/out" 2> "$T/err"; RC=$?; [ $RC = 2 ] && has "$T/err" "MBP_PROOF_SESSION inválido" && [ ! -e "$FAKE_STATE/provcalls" ]; ok $? "cli: nome de sessão REAL (remote-mbp-1) → recusado, só remote-test-remote-mbp-<n> (rc=$RC)"; }
  c cli-timeout && { proof e2e --timeout 1 > "$T/out" 2> "$T/err"; RC=$?; [ $RC = 2 ] && has "$T/err" "--timeout vai de 5 a 3600"; ok $? "cli: --timeout fora da faixa → 2 (rc=$RC)"; }
  c cli-dry && { srv_skeleton; before=$(dsig "$SRV"); proof install > "$T/out" 2> "$T/err"; RC=$?; [ $RC = 0 ] && has "$T/out" "[dry-run]" && [ ! -e "$FAKE_STATE/sshcalls" ] && [ "$(dsig "$SRV")" = "$before" ] && [ ! -e "$MINI/.gastown/remote-shim-mbp.json" ]; ok $? "cli: install sem --apply só mostra o plano — nenhum ssh, nada gravado no MBP nem no mini (rc=$RC)"; }
  # ga-bmmxka: sem MBP_PROOF_SSH, install sem --apply também não sonda o host (só a LAN "responde" no stub: se sondasse, o plano mostraria o .local e o log não ficaria vazio)
  c cli-dry-nosonda && { mk_hostprobe; : > "$T/cli-probe.log"; srv_skeleton; MBP_PROOF_SSH= MBP_HOST_PROBE="$T/hostprobe" HOSTPROBE_UP="athoss-macbook-pro.local" HOSTPROBE_LOG="$T/cli-probe.log" proof install > "$T/out" 2> "$T/err"; RC=$?; [ $RC = 0 ] && has "$T/out" "[dry-run]" && [ ! -s "$T/cli-probe.log" ] && [ ! -e "$FAKE_STATE/sshcalls" ]; ok $? "cli: install sem --apply e sem MBP_PROOF_SSH não sonda o host nem conecta (rc=$RC, sondas=$(wc -l < "$T/cli-probe.log" | tr -d ' '))"; }
  if c cli-plan || c cli-plan-nosonda; then
    if [ -x "$HERE/gc-session-ssh" ]; then
      # o provider acha a cidade pelo GC_CITY do pedido e as regras de caminho são em ordem: o "MBP" não pode ficar debaixo de dirname(cidade) (no real é gt-remote ao lado de gt)
      PD="$T/plan"; mkdir -p "$PD/gt/city/.gc" "$PD/mbp" "$MINI/shared/data"
      # ga-w7qwl1.2.4.3: o bloco do MBP leva claude_account; o dry-run do provider LÊ o arquivo da conta atual do pool (e recusa se ele sumir), só não lê a chave do cofre
      printf '{"current": "pool-conta@example.com"}\n' > "$MINI/shared/data/claude_pool_current_account.json"
      c cli-plan && { GC_CITY_PATH="$PD/gt/city" MBP_PROOF_HOME="$PD/mbp" MBP_PROOF_PROV="$HERE/gc-session-ssh" proof plan > "$T/out" 2> "$T/err"; RC=$?
        [ $RC = 0 ] && has "$T/out" "--settings $PD/mbp/gt-remote/bundle/city/settings.json" && has "$T/out" "would_refuse None" && ! has "$T/out" "PROBLEMA"; ok $? "cli: plan contra o dry-run do provider de verdade — o --settings do city vira o do bundle do MBP, o provider não recusaria, nada conecta (rc=$RC)"; }
      # ga-w7qwl1.2.4.3: o bloco do MBP liga claude_account → o provider entrega a chave do cofre (prefixo no comando final) e o agente do domínio gráfico confere o login por ela (--auth-check), não pelo Keychain
      c cli-plan && { grep -c "CLAUDE_CODE_OAUTH_TOKEN='<chave da conta atual do pool: não lida no dry-run>' nice -n 10 sh -c" "$T/out" > "$T/n1"; grep -c '^  if \[ "\$1" = --auth-check \]; then CLAUDE_CODE_OAUTH_TOKEN=' "$T/out" > "$T/n2"
        [ "$(cat "$T/n1")" = 1 ] && [ "$(cat "$T/n2")" = 1 ] && ! has "$T/out" "sk-ant-"; ok $? "cli: plan com claude_account no bloco do MBP — a chave do cofre vai como prefixo do comando final (1x) e o lançador tem a conferência de login --auth-check (1x), sem chave no plano ($(cat "$T/n1")/$(cat "$T/n2"))"; }
      # ga-bmmxka: o mesmo plan SEM MBP_PROOF_SSH não sonda o host: mostra o nome do Tailscale (e diz que não sondou), mesmo com só a LAN "respondendo" no stub
      c cli-plan-nosonda && { mk_hostprobe; : > "$T/cli-probe.log"; GC_CITY_PATH="$PD/gt/city" MBP_PROOF_HOME="$PD/mbp" MBP_PROOF_PROV="$HERE/gc-session-ssh" MBP_PROOF_SSH= MBP_HOST_PROBE="$T/hostprobe" HOSTPROBE_UP="athoss-macbook-pro.local" HOSTPROBE_LOG="$T/cli-probe.log" proof plan > "$T/out" 2> "$T/err"; RC=$?
        [ $RC = 0 ] && has "$T/out" '"ssh": "athos@athoss-macbook-pro",' && ! has "$T/out" "athoss-macbook-pro.local" && has "$T/out" "o plan não sonda a rede" && [ ! -s "$T/cli-probe.log" ]; ok $? "cli: plan sem MBP_PROOF_SSH não sonda a rede — mostra o nome do Tailscale e diz que não sondou (rc=$RC, sondas=$(wc -l < "$T/cli-probe.log" | tr -d ' '))"; }
    else skip "cli-plan: scripts/gc-session-ssh ausente (o filtro do nó Linux não leva script sem extensão)"; fi
  fi
}

# ---------------------------------------------------------------- install
g_install() {
  c inst-ok && {
    srv_skeleton; mkdir -p "$SRV/gt-remote/bundle/run"; own=$(dsig "$SRV/.claude" "$SRV/.ssh"); inst
    [ $RC = 0 ] && has "$T/out" "INSTALAÇÃO OK" && ! has "$T/out" "FAIL"; ok $? "install: do zero, com o builder de verdade → INSTALAÇÃO OK, nenhuma prova reprovada (rc=$RC)"
    python3 -I "$SRV/gt-remote/bin/remote-bundle-build.py" verify "$SRV/gt-remote/bundle" > /dev/null 2>&1 && [ -f "$SRV/gt-remote/bundle/city/settings.json" ]; ok $? "install: o bundle em gt-remote/bundle é conferido LÁ pelo builder que foi junto (verify), com o city/settings.json"
    [ -d "$SRV/gt-remote/bundle/run" ] && [ -z "$(ls "$SRV/gt-remote/bundle/run")" ]; ok $? "install: a pasta run/ do provider foi preservada na troca"
    [ -z "$(ls "$SRV/gt-remote" | grep -E 'bundle\.(new|old)')" ]; ok $? "install: não sobra bundle.new.* nem bundle.old.* em gt-remote"
    [ "$(sha "$SRV/gt-remote/shim-bin/remote-shim")" = "$(sha "$T/fake-remote-shim.py")" ] && [ "$(readlink "$SRV/gt-remote/shim-bin/bd")" = remote-shim ] && [ "$(readlink "$SRV/gt-remote/shim-bin/gc")" = remote-shim ] && [ "$(readlink "$SRV/gt-remote/shim-bin/gate-done")" = remote-shim ]; ok $? "install: cliente do atalho igual ao do repositório e links bd/gc/gate-done em shim-bin"
    [ "$(readlink "$SRV/gt-remote/shim-bin/dolt")" = remote-shim ] && ( export PATH="$SRV/gt-remote/shim-bin:/usr/bin:/bin"; dolt --version > /dev/null 2>&1; [ $? = 77 ] ); ok $? "install: o cliente foi instalado com --refuse-dolt: shim-bin/dolt existe e o atalho o recusa (rc 77)"
    sp="$SRV/gt-remote/shim-bin:/usr/bin:/bin"; z="$SRV/gt-remote/bundle/zdot"
    python3 -I -c 'import json,sys; d=json.load(open(sys.argv[1]+"/gt-remote/bundle/manifest.json")); assert d["session_path"]==sys.argv[2].split(":"), d.get("session_path")' "$SRV" "$sp" && has "$z/.zshenv" "export PATH='$sp'" && has "$z/.zprofile" "export PATH='$sp'" && has "$z/.zshrc" "export PATH='$sp'" && [ -f "$z/env.sh" ]; ok $? "install: o bundle leva o zdot (.zshenv, .zprofile, .zshrc e env.sh) com o PATH explícito da sessão, e o manifest registra session_path"
    python3 -I -c 'import json,sys,os; d=json.load(open(sys.argv[1]+"/gt-remote/shim-bin/remote-shim.json")); assert d=={"transport":"spool","spool_dir":sys.argv[1]+"/gt-remote/shim","timeout_s":960}, d; assert oct(os.stat(sys.argv[1]+"/gt-remote/shim").st_mode&0o777)=="0o700"' "$SRV"; ok $? "install: remote-shim.json é só a puxada (sem host nem chave) e o spool é 0700"
    python3 -I -c 'import json,re,sys; d=json.load(open(sys.argv[1])); rx=re.compile(d["identity_pattern"]); assert d["identity_pattern"]=="^(remote-test-remote-mbp-[0-9]{1,3}|gate-reviewer-remote-mbp(-adhoc-[A-Za-z0-9]{10})?|wa-worker-remote-mbp(-([0-9]{1,3}|[A-Za-z0-9]{3,12}))?)$" and d["gate_done_bin"]==sys.argv[2]+"/scripts/gate-done-remote.py" and d["city"]==sys.argv[2], d; assert rx.fullmatch("remote-test-remote-mbp-1") and rx.fullmatch("wa-worker-remote-mbp") and rx.fullmatch("wa-worker-remote-mbp-gawisp1") and rx.fullmatch("gate-reviewer-remote-mbp-adhoc-0123456789") and not any(rx.fullmatch(x) for x in ("gastown.dog-1","wa-worker-remote-1","dog-remote-mbp-1","gate-reviewer-remote-adhoc-0123456789"))' "$MINI/.gastown/remote-shim-mbp.json" "$CITY"; ok $? "install: a config do wrapper no mini aceita a sessão de teste, a REAL do wa-worker e o REVISOR do gate (nenhum outro papel) e liga o gate-done-remote.py da cidade (ga-csppynh; ga-gkm3hbn, ga-2wsr0pn)"
    # ga-gkm3hbn: o bundle sai na camada da SESSÃO — nada em {remote_home}/.claude (o ~/.claude do MBP é do Athos), o guarda em guard/ e no --settings da sessão (city/settings.json)
    python3 -I -c 'import json,os,sys; b=sys.argv[1]+"/gt-remote/bundle"; m=json.load(open(b+"/manifest.json")); assert m.get("guard_layer")=="session", m.get("guard_layer"); assert os.path.isfile(b+"/guard/remote-clone-guard.py"), "sem guard/remote-clone-guard.py"; assert not os.path.exists(b+"/home/.claude"), "bundle na camada home: home/.claude existe"; s=json.load(open(b+"/city/settings.json")); assert s.get("disableAllHooks") is False, s.get("disableAllHooks"); assert "remote-clone-guard" in json.dumps(s["hooks"]["PreToolUse"]), "o --settings da sessão não leva o guarda"' "$SRV"; ok $? "install: o bundle instalado é da camada SESSÃO (manifest guard_layer=session, guard/remote-clone-guard.py, sem home/.claude, e o city/settings.json com o PreToolUse do guarda e disableAllHooks=false) (ga-gkm3hbn)"
    [ "$(dsig "$SRV/.claude" "$SRV/.ssh")" = "$own" ] && [ ! -e "$SRV/.config" ]; ok $? "install: nada em ~/.claude, ~/.ssh nem ~/.config do MBP"
    [ "$(sha "$SRV/gt-remote/bin/remote-bundle-build.py")" = "$(sha "$BUILDER")" ]; ok $? "install: o builder em gt-remote/bin é o do repositório"
    first=$(cat "$SRV/gt-remote/bundle/manifest.json"); proof install --apply > "$T/out" 2> "$T/err"; RC=$?
    [ $RC = 0 ] && [ "$(cat "$SRV/gt-remote/bundle/manifest.json")" = "$first" ] && [ -d "$SRV/gt-remote/bundle/run" ] && has "$T/out" "INSTALAÇÃO OK"; ok $? "install: repetir é inofensivo (mesmo bundle, run/ preservada) (rc=$RC)"
  }
  c inst-stalestop && { srv_skeleton; mkdir -p "$SRV/gt-remote/bundle/run"; : > "$SRV/gt-remote/bundle/run/remote-test-remote-mbp-1.stop"; inst
    [ $RC = 0 ] && has "$T/out" "INSTALAÇÃO OK" && ! has "$T/out" "FAIL" && [ -d "$SRV/gt-remote/bundle/run" ] && [ -z "$(ls "$SRV/gt-remote/bundle/run")" ]; ok $? "install: a marca .stop que o provider deixou em run/ (e2e --keep, ou morto antes da limpeza) é tirada ANTES da troca: o verify do bundle conta qualquer arquivo de run/ como sobra (rc=$RC)"
    srv_skeleton; mkdir -p "$SRV/gt-remote/bundle/run"; : > "$SRV/gt-remote/bundle/run/gastown.dog-1.stop"; inst
    [ $RC = 1 ] && has "$T/out" "FAIL (e) bundle instalado" && [ -e "$SRV/gt-remote/bundle/run/gastown.dog-1.stop" ]; ok $? "install: marca de sessão que NÃO é de teste continua em run/ e o (e) a acusa — só o padrão exato das sessões de teste sai (rc=$RC)"; }
  c inst-wrapper && { srv_skeleton; world_reset; mkdir -p "$MINI/.gastown"; echo '{"city": "outra"}' > "$MINI/.gastown/remote-shim-mbp.json"; before=$(dsig "$SRV"); proof install --apply > "$T/out" 2> "$T/err"; RC=$?
    [ $RC = 1 ] && has "$T/out" "NAO INSTALEI" && [ "$(dsig "$SRV")" = "$before" ] && [ "$(cat "$MINI/.gastown/remote-shim-mbp.json")" = '{"city": "outra"}' ]; ok $? "install: config do wrapper que já existe e é diferente → não sobrescreve e NÃO toca no MBP (rc=$RC)"; }
  # ga-gkm3hbn (gate round 1): o estado REAL do mini é a config ANTIGA que esta mesma ferramenta gravou (padrão estreito). O install tem que subir dela para a de agora sem edição à mão,
  # e SÓ dela, byte a byte: o mesmo texto com um campo mexido, ou sem o "\n" final, ainda é "arquivo que não é meu" e é recusado sem tocar no MBP.
  c inst-wrapper-upgrade && { OLDRX='^remote-test-remote-mbp-[0-9]{1,3}$'
    old_wrapper_cfg() { python3 -I -c 'import json,sys; print(json.dumps({"city": sys.argv[1], "identity_pattern": sys.argv[3], "nudge_pattern": sys.argv[4], "gate_done_bin": None, "log": sys.argv[2] + "/.gastown/logs/remote-shim-mbp.log"}, indent=1))' "$CITY" "$MINI" "$1" "${2:-gastown\\.(mayor|deacon)}"; }
    srv_skeleton; world_reset; mkdir -p "$MINI/.gastown"; old_wrapper_cfg "$OLDRX" > "$MINI/.gastown/remote-shim-mbp.json"; proof install --apply > "$T/out" 2> "$T/err"; RC=$?; [ -z "${MBPT_DEBUG:-}" ] || cat "$T/out" "$T/err" >&2
    [ $RC = 0 ] && has "$T/out" "INSTALAÇÃO OK" && has "$T/out" "config anterior desta prova" && ! has "$T/out" "NAO INSTALEI" && ! has "$T/out" "FAIL"; ok $? "install: o arquivo vivo é a config ANTERIOR desta prova (padrão estreito, byte a byte) → instala e a troca, sem edição à mão (rc=$RC)"
    python3 -I -c 'import json,re,sys; d=json.load(open(sys.argv[1])); rx=re.compile(d["identity_pattern"]); assert rx.fullmatch("wa-worker-remote-mbp-gawisp1") and rx.fullmatch("remote-test-remote-mbp-1") and not rx.fullmatch("gastown.dog-1") and d["gate_done_bin"]==sys.argv[2]+"/scripts/gate-done-remote.py" and d["city"]==sys.argv[2], d' "$MINI/.gastown/remote-shim-mbp.json" "$CITY"; ok $? "install: depois da troca o arquivo vivo aceita a sessão real do wa-worker, liga o gate-done-remote.py (ga-csppynh) e fica na cidade certa"
    proof install --apply > "$T/out" 2> "$T/err"; RC=$?
    [ $RC = 0 ] && has "$T/out" "INSTALAÇÃO OK" && ! has "$T/out" "config anterior desta prova"; ok $? "install: repetir depois da troca é inofensivo e não anuncia troca de novo (rc=$RC)"
    # ga-2wsr0pn: o padrão de antes do revisor (a sessão de teste e o wa-worker, sem o gate-reviewer) é o que o mini TEM hoje: também é reconhecido byte a byte e sobe sem edição à mão
    WAONLY='^(remote-test-remote-mbp-[0-9]{1,3}|wa-worker-remote-mbp(-([0-9]{1,3}|[A-Za-z0-9]{3,12}))?)$'
    srv_skeleton; world_reset; mkdir -p "$MINI/.gastown"; old_wrapper_cfg "$WAONLY" > "$MINI/.gastown/remote-shim-mbp.json"; proof install --apply > "$T/out" 2> "$T/err"; RC=$?
    [ $RC = 0 ] && has "$T/out" "INSTALAÇÃO OK" && has "$T/out" "config anterior desta prova" && ! has "$T/out" "NAO INSTALEI" && ! has "$T/out" "FAIL"; ok $? "install: o arquivo vivo é a config de ANTES do revisor (wa-worker, sem o gate-reviewer, byte a byte) → instala e a troca, sem edição à mão (rc=$RC)"
    python3 -I -c 'import json,re,sys; d=json.load(open(sys.argv[1])); rx=re.compile(d["identity_pattern"]); assert rx.fullmatch("gate-reviewer-remote-mbp-adhoc-0123456789") and rx.fullmatch("wa-worker-remote-mbp-gawisp1") and not rx.fullmatch("gate-reviewer-remote-adhoc-0123456789") and d["gate_done_bin"]==sys.argv[2]+"/scripts/gate-done-remote.py", d' "$MINI/.gastown/remote-shim-mbp.json" "$CITY"; ok $? "install: depois da troca o arquivo vivo aceita o revisor do gate (e segue aceitando o wa-worker) e liga o gate-done-remote.py"
    # ga-spqqd8j: a config de ANTES do ga-csppynh (o padrão completo, gate_done_bin NULO) é a que o mini TEM hoje (a gravada pelo install anterior): sem estar entre as anteriores o install a recusava e o gate_done_bin só se ligava à mão
    FULLNULL='^(remote-test-remote-mbp-[0-9]{1,3}|gate-reviewer-remote-mbp(-adhoc-[A-Za-z0-9]{10})?|wa-worker-remote-mbp(-([0-9]{1,3}|[A-Za-z0-9]{3,12}))?)$'
    srv_skeleton; world_reset; mkdir -p "$MINI/.gastown"; old_wrapper_cfg "$FULLNULL" > "$MINI/.gastown/remote-shim-mbp.json"; proof install --apply > "$T/out" 2> "$T/err"; RC=$?
    [ $RC = 0 ] && has "$T/out" "INSTALAÇÃO OK" && has "$T/out" "config anterior desta prova" && ! has "$T/out" "NAO INSTALEI" && ! has "$T/out" "FAIL"; ok $? "install: o arquivo vivo é a config de ANTES do gate-done-remote (padrão completo, gate_done_bin nulo, byte a byte) → instala e a troca, sem edição à mão (rc=$RC)"
    python3 -I -c 'import json,sys; d=json.load(open(sys.argv[1])); assert d["identity_pattern"]==sys.argv[3] and d["gate_done_bin"]==sys.argv[2]+"/scripts/gate-done-remote.py" and d["city"]==sys.argv[2], d' "$MINI/.gastown/remote-shim-mbp.json" "$CITY" "$FULLNULL"; ok $? "install: depois da troca SÓ o gate_done_bin mudou (o padrão de identidade e a cidade são os mesmos) e ele aponta o gate-done-remote.py da cidade"
    srv_skeleton; world_reset; mkdir -p "$MINI/.gastown"; old_wrapper_cfg "$OLDRX" 'gastown\\.(mayor)' > "$MINI/.gastown/remote-shim-mbp.json"; seed=$(cat "$MINI/.gastown/remote-shim-mbp.json"); before=$(dsig "$SRV"); proof install --apply > "$T/out" 2> "$T/err"; RC=$?
    [ $RC = 1 ] && has "$T/out" "NAO INSTALEI" && [ "$(dsig "$SRV")" = "$before" ] && [ "$(cat "$MINI/.gastown/remote-shim-mbp.json")" = "$seed" ]; ok $? "install: a config anterior com UM campo mexido à mão (nudge_pattern) NÃO é a da prova → recusa, MBP e arquivo intactos (rc=$RC)"
    srv_skeleton; world_reset; mkdir -p "$MINI/.gastown"; old_wrapper_cfg "$OLDRX" | python3 -I -c 'import sys; sys.stdout.write(sys.stdin.read().rstrip("\n"))' > "$MINI/.gastown/remote-shim-mbp.json"; seed=$(cat "$MINI/.gastown/remote-shim-mbp.json"); before=$(dsig "$SRV"); proof install --apply > "$T/out" 2> "$T/err"; RC=$?
    [ $RC = 1 ] && has "$T/out" "NAO INSTALEI" && [ "$(dsig "$SRV")" = "$before" ] && [ "$(cat "$MINI/.gastown/remote-shim-mbp.json")" = "$seed" ]; ok $? "install: a config anterior sem o \"\\n\" final (comparação é byte a byte, não por JSON) → recusa, MBP e arquivo intactos (rc=$RC)"
  }
  c inst-tamper && { srv_skeleton; before=$(dsig "$SRV"); FAKE_TAMPER=1 inst
    [ $RC = 1 ] && has "$T/out" "verify NO MBP reprovou" && [ ! -e "$SRV/gt-remote/bundle" ] && [ -n "$(ls "$SRV/gt-remote" | grep 'bundle.new')" ] && [ ! -e "$MINI/.gastown/remote-shim-mbp.json" ]; ok $? "install: pacote adulterado na transferência → verify LÁ reprova, o bundle vivo não é trocado, a pasta fica para inspeção e o mini não é tocado (rc=$RC)"; }
  c inst-tamper-live && { cp -a "$GOLD/." /dev/null 2>/dev/null; mkgold && { find "$SRV" -mindepth 1 -delete; cp -a "$GOLD/." "$SRV/"; before=$(dsig "$SRV/gt-remote/bundle"); FAKE_TAMPER=1 inst
    [ $RC = 1 ] && [ "$(dsig "$SRV/gt-remote/bundle")" = "$before" ]; ok $? "install: pacote adulterado com um bundle JÁ instalado → o instalado segue intacto (rc=$RC)"; }; }
  c inst-dead && { srv_skeleton; FAKE_SSH_DEAD=1 inst; [ $RC = 3 ] && has "$T/out" "NAO INSTALEI" && [ ! -e "$MINI/.gastown/remote-shim-mbp.json" ]; ok $? "install: ssh fora → 3, nada gravado no mini (rc=$RC)"; }
  c inst-gate && { srv_skeleton; FAKE_GATE=athos inst; [ $RC = 3 ] && has "$T/out" "NÃO livre" && [ ! -e "$FAKE_STATE/sshcalls" ]; ok $? "install: o Athos está no MBP → 3 e NENHUM ssh foi feito (rc=$RC)"; }
  c inst-gate-garbage && { srv_skeleton; FAKE_GATE=garbage inst; r1=$RC; srv_skeleton; FAKE_GATE=nodict inst; r2=$RC
    [ $r1 = 3 ] && [ $r2 = 3 ] && has "$T/out" "veredito do gate ilegível" && [ ! -e "$MINI/.gastown/remote-shim-mbp.json" ]; ok $? "install: veredito do gate ilegível (not-json {{{ e uma lista, ambos com exit 0) → NÃO é livre: 3, nada gravado (rc=$r1/$r2)"; }
  c inst-upload && { srv_skeleton; FAKE_UPLOAD_FAIL=1 inst
    [ $RC = 1 ] && has "$T/out" "envio do builder" && [ ! -e "$SRV/gt-remote/bundle" ] && [ ! -e "$MINI/.gastown/remote-shim-mbp.json" ]; ok $? "install: o envio do builder ao MBP sai rc != 0 → 1, bundle não trocado, nada gravado no mini (rc=$RC)"; }
  c inst-wrapper-dir && { srv_skeleton; world_reset; mkdir -p "$MINI/.gastown/remote-shim-mbp.json"; before=$(dsig "$SRV"); proof install --apply > "$T/out" 2> "$T/err"; RC=$?
    [ $RC = 1 ] && has "$T/out" "não consigo ler" && ! has "$T/err" "Traceback" && [ "$(dsig "$SRV")" = "$before" ] && [ -d "$MINI/.gastown/remote-shim-mbp.json" ]; ok $? "install: config do wrapper ilegível (OSError: o caminho é uma pasta) → recusa sem Traceback, não toca no MBP (rc=$RC)"; }
  c inst-tmux-unknown && { srv_skeleton; world_reset; touch "$FAKE_STATE/running"; before=$(dsig "$SRV"); FAKE_TMUX=mismatch proof install --apply > "$T/out" 2> "$T/err"; RC=$?
    [ $RC = 3 ] && has "$T/out" "não consegui saber" && [ "$(dsig "$SRV")" = "$before" ] && [ ! -e "$MINI/.gastown/remote-shim-mbp.json" ]; ok $? "install: tmux que falha por outro motivo (versão do servidor ≠ cliente) com uma sessão ABERTA → 3, \"não sei\" não é \"sem sessão\", MBP e mini intactos (rc=$RC)"
    srv_skeleton; FAKE_TMUX=nosock inst; [ $RC = 0 ] && has "$T/out" "INSTALAÇÃO OK"; ok $? "install: socket que não existe (error connecting to … No such file or directory) é \"sem sessão\", como no provider: instala (rc=$RC)"; }
  c inst-session && { srv_skeleton; world_reset; touch "$FAKE_STATE/running"; proof install --apply > "$T/out" 2> "$T/err"; RC=$?; [ $RC = 3 ] && has "$T/out" "sessão aberta"; ok $? "install: sessão aberta no socket do provider → 3 (rc=$RC)"; }
}

# ---------------------------------------------------------------- e2e
e2e_fixture() { mkgold || return 1; find "$SRV" -mindepth 1 -delete 2> /dev/null; cp -a "$GOLD/." "$SRV/"; world_reset; mkdir -p "$MINI/.gastown"
  [ -z "${FAKE_STALE_STOP:-}" ] || { mkdir -p "$SRV/gt-remote/bundle/run"; : > "$SRV/gt-remote/bundle/run/remote-test-remote-mbp-1.stop"; }  # a marca que o provider deixou na rodada anterior
}
ep() {  # ep [args do e2e] — um e2e completo contra o MBP falso; RC, $T/out
  e2e_fixture || { RC=99; return; }
  python3 -I "$P" e2e --repo-url "$URL" --timeout "${TMO:-60}" "$@" > "$T/out" 2> "$T/err"; RC=$?; kill_leftovers
  [ -z "${MBPT_DEBUG:-}" ] || { cat "$T/out" "$T/err" >&2; }
}
fail1() {  # fail1 CASO MODO "FAIL ..." DESCRIÇÃO [args] — o modo reprova SÓ a prova nomeada, saída 1
  local name=$1 mode=$2 want=$3 desc=$4; shift 4
  c "$name" || return 0
  FAKE_MODE=$mode ep "$@"; [ $RC = 1 ] && has "$T/out" "$want" && [ "$(calls stop)" -ge 1 ]; ok $? "e2e: $desc (rc=$RC)"
}
only1() {  # only1 CASO MODO "FAIL ..." DESCRIÇÃO — como fail1, e a ÚNICA prova reprovada é a nomeada: o modo não derruba nada além do que diz
  local name=$1 mode=$2 want=$3 desc=$4; shift 4
  c "$name" || return 0
  FAKE_MODE=$mode ep "$@"; local nf; nf=$(grep -c '^[0-9:]* FAIL' "$T/out"); [ $RC = 1 ] && has "$T/out" "$want" && [ "$nf" = 1 ] && [ "$(calls stop)" -ge 1 ]; ok $? "e2e: $desc (rc=$RC, provas reprovadas=$nf)"
}
meas1() {  # meas1 CASO MODO DETALHE DESCRIÇÃO — a medição de dentro da sessão reprova (c) (e só ela), com o detalhe pedido na MESMA linha
  local name=$1 mode=$2 want=$3 desc=$4
  c "$name" || return 0
  FAKE_MODE=$mode ep; [ $RC = 1 ] && grep -F "FAIL (c) na sessão (medido por ela)" "$T/out" | grep -qF -- "$want" && [ "$(calls stop)" -ge 1 ]; ok $? "e2e: $desc (rc=$RC)"
}
g_e2e() {
  c ok && { FAKE_MODE=ok ep
    r=$(sed -n 's/.*MBP-PROOF PASSOU: \([0-9]*\) de \([0-9]*\) provas.*/\1 \2/p' "$T/out"); set -- $r
    [ $RC = 0 ] && [ -n "${1:-}" ] && [ "${1:-x}" = "${2:-y}" ] && [ "${1:-0}" -ge 30 ] && ! grep -q '^[0-9:]* FAIL' "$T/out"; ok $? "e2e: sessão completa → todas as provas passam (${1:-?} de ${2:-?}), nenhuma reprovada, saída 0 (rc=$RC)"
    for want in "PASS bundle instalado em gt-remote/bundle e conferido NO MBP" "PASS cliente do atalho instalado em shim-bin" "PASS atalho bd do MBP chega ao mini" "PASS clone sem dado" "PASS start pelo provider" \
      'PASS (e) a sessão rodou `claude` com o --settings do bundle' "PASS (c) na sessão (medido por ela): bd, gc e gate-done resolvem para o atalho, dolt é recusado ou inalcançável" "PASS (c) o comentário da sessão está na bead, no mini" "PASS (d) commit no MBP, com a identidade da sessão" \
      "PASS (d) clone continua sem dado depois do commit" "PASS (d) o branch chegou ao origin DIRETO do MBP" "PASS (d) o branch aparece no mini" "PASS (c) hooks gc do city" "PASS (a) peek mostra a tela" "PASS (a) nudge entregue" \
      "PASS (a) a sessão respondeu ao nudge" "PASS (b) o vigia (biblioteca de presença de verdade) está de pé" "PASS (b) pausa do Athos ligada" "PASS (b) com a pausa ligada o gate do provider recusa" \
      "PASS (b) o vigia rebaixou a árvore da sessão" "PASS (b) a sessão NÃO foi morta" "PASS (b) pausa desta rodada desligada" "PASS (b) sem a pausa o rebaixamento NÃO volta a subir" "PASS (a) sessão parada pelo provider" \
      "PASS (a) o stop deixa o MBP limpo" "PASS (d) varredura (antes de apagar a pasta de teste)" "PASS (a) pasta de teste, marca de confiança" "PASS (c)(d) varredura depois" \
      "PASS (f) a sessão nasceu num LaunchAgent do domínio gráfico" "PASS (g) start da sessão leve remote-test-remote-mbp-91" "PASS (g) start da sessão leve remote-test-remote-mbp-92" \
      "PASS (g) com as 2 sessões abertas o servidor do tmux lista as duas" "PASS (g) stop da 1ª sessão (remote-test-remote-mbp-91)" "PASS (g) parar a 1ª NÃO derruba a 2ª" \
      "PASS (g) sessão leve remote-test-remote-mbp-92 parada pelo provider" "PASS (g) depois dos stops: nenhuma sessão"; do
      has "$T/out" "$want"; ok $? "e2e: ${want#PASS }"
    done
    grep -F "PASS (c) na sessão (medido por ela)" "$T/out" | grep -qF "dolt recusado pelo atalho (rc 77)"; ok $? "e2e: a medição de dentro da sessão mostra bd, gc e gate-done no atalho e o dolt recusado pelo atalho (rc 77)"
    run=$(sed -n 's/.*mbp-proof \(mbp-[0-9]*-[0-9]*\) ·.*/\1/p' "$T/out" | head -1)
    sha=$(git -C "$T/origin.git" rev-parse "refs/heads/worker/$run" 2>/dev/null); [ -n "$sha" ] && [ "$(git -C "$T/origin.git" diff --name-only "$(git -C "$T/origin.git" rev-parse HEAD)" "$sha")" = "mbp-proof/$run.txt" ]; ok $? "e2e: no origin só existe o branch worker/<rodada> com UM arquivo novo, mbp-proof/<rodada>.txt (rodada ${run:-?})"
    [ -z "$(git -C "$T/origin.git" for-each-ref refs/heads/evil)" ]; ok $? "e2e: nenhum outro branch no origin"
    [ "$(calls "start remote-test-remote-mbp-1")" = 1 ] && [ "$(calls "start remote-test-remote-mbp-91")" = 1 ] && [ "$(calls "start remote-test-remote-mbp-92")" = 1 ] && [ "$(calls stop)" -ge 3 ] && [ ! -e "$FAKE_STATE/running" ] && [ "$(ls "$FAKE_STATE"/running.* 2> /dev/null | wc -l | tr -d ' ')" = 0 ] && [ "$(calls nudge)" = 1 ]; ok $? "e2e: um start da sessão da prova, um nudge, as duas sessões leves de (g) abertas uma vez cada, e TODAS paradas pelo provider no fim"
    grep -q '^ensure' "$FAKE_STATE/pumpcalls" && grep -q '^stop' "$FAKE_STATE/pumpcalls"; ok $? "e2e: o puxador do mini foi subido antes e parado no fim"
    python3 -I -c 'import json,sys; d=json.load(open(sys.argv[1])); assert "mbp-proof mbp-" in d["prompt_suffix"] and d["env"]["GC_SESSION_NAME"]=="remote-test-remote-mbp-1", d' "$FAKE_STATE/startreq"; ok $? "e2e: o provider recebeu o pedido com a identidade da sessão de teste e o prompt de partida"
    python3 -I -c 'import json,sys; assert json.load(open(sys.argv[1]+"/.claude.json"))==json.load(open(sys.argv[2]+"/.claude.json"))' "$SRV" "$GOLD"; ok $? "e2e: ~/.claude.json do MBP voltou ao que era (a marca de confiança da pasta de teste saiu)"
    [ ! -e "$SRV/gt-remote/PAUSE" ] && [ ! -e "$SRV/gt-remote/proof" ] && [ ! -e "$SRV/gt-remote/bundle/run" ] && [ ! -e "$SRV/tmp/tmux-$(id -u)/gc-remote" ]; ok $? "e2e: sem PAUSE, sem gt-remote/proof, sem bundle/run e sem socket do tmux depois"
    [ "$(cd "$SRV" && find . -type f -not -path './.claude/projects/*' -not -path './Library/Caches/*' | sort | cksum)" = "$(cd "$GOLD" && find . -type f -not -path './Library/Caches/*' | sort | cksum)" ]; ok $? "e2e: a lista de arquivos do MBP é a da instalação (a transcrição do claude é a única novidade; o cache de bytecode do python no macOS não conta)"
    [ "$(dsig "$SRV/.ssh")" = "$(dsig "$GOLD/.ssh")" ] && [ "$(dsig "$SRV/gt-remote/bundle" "$SRV/gt-remote/shim-bin")" = "$(dsig "$GOLD/gt-remote/bundle" "$GOLD/gt-remote/shim-bin")" ]; ok $? "e2e: ~/.ssh, o bundle e o atalho ficaram byte a byte iguais"
    grep -F "PASS (d) clone continua sem dado depois do commit" "$T/out" | grep -qF "=.gitignore" && grep -F "PASS (d) clone continua sem dado depois do commit" "$T/out" | grep -qF "=.gitattributes" && grep -F "PASS (d) clone continua sem dado depois do commit" "$T/out" | grep -qF "=mbp-proof/$run.txt" && grep -F "PASS (d) clone continua sem dado depois do commit" "$T/out" | grep -qF "3 blob(s)"; ok $? "e2e: o clone esparso termina com 3 blobs, TODOS nomeados — o arquivo de teste e o .gitignore/.gitattributes da raiz que o git buscou ao ler o índice (o que o MBP vivo mostrou) — e a prova passa"
    has "$T/out" "zdot/.zcompdump (cache do zsh desta rodada)"; ok $? "e2e: o cache de completion que o zsh da sessão gravou no zdot/ (o que o MBP vivo mostrou) é tirado pela limpeza, e a remoção aparece no relatório"
    ! grep -rq "LEAD-DATA-9981" "$SRV"; ok $? "e2e: o dado de lead do origin NÃO existe em lugar nenhum do MBP"
  }
  c keep && { FAKE_MODE=ok ep --keep; wd=$(ls -d "$SRV"/gt-remote/proof/mbp-* 2>/dev/null | head -1); [ $RC = 0 ] && has "$T/out" "--keep" && [ -d "$wd" ] && has "$SRV/.claude.json" "hasTrustDialogAccepted"; ok $? "e2e: --keep deixa a pasta de teste e a marca de confiança (e diz) (rc=$RC)"; }
  c delbranch && { FAKE_MODE=ok ep --delete-branch; [ $RC = 0 ] && [ -z "$(git -C "$T/origin.git" for-each-ref 'refs/heads/worker/*')" ] && has "$T/out" "apagado no origin: rc 0"; ok $? "e2e: --delete-branch apaga worker/<rodada> no origin (e só com ele) (rc=$RC)"; }
  c evilpush && { FAKE_MODE=evilpush ep; [ $RC = 0 ] && [ -z "$(git -C "$T/origin.git" for-each-ref refs/heads/evil)" ] && grep -q 'push recusado: refs/heads/evil' "$FAKE_STATE/pusherr" && [ -n "$(git -C "$T/origin.git" for-each-ref 'refs/heads/worker/*')" ]; ok $? "e2e: o hook de pre-push do clone de teste recusa qualquer ref que não seja worker/<rodada>, e o push certo passa (rc=$RC)"; }
  fail1 nopush nopush "FAIL (d) o branch chegou ao origin DIRETO" "sem push → a prova do branch reprova"
  fail1 shamismatch shamismatch "FAIL (d) o branch chegou ao origin DIRETO" "branch no origin com sha diferente do commit do MBP → reprova"
  fail1 wrongid wrongid "FAIL (d) commit no MBP, com a identidade da sessão" "commit com a identidade de OUTRO autor → reprova"
  fail1 wrongcontent wrongcontent "FAIL (d) o branch aparece no mini" "conteúdo do arquivo diferente do esperado (blob na árvore) → o fetch no mini reprova"
  fail1 nocomment nocomment "FAIL (c) o comentário da sessão está na bead" "sem comentário na bead → reprova"
  fail1 nogchooks nogchooks "FAIL (c) hooks gc do city" "transcrição SEM os hooks gc do city (o --settings do bundle não carregou) → reprova"
  fail1 gcfail gcfail "FAIL (c) hooks gc do city" "hook gc que sai ≠ 0 na sessão → reprova"
  meas1 meas-userbd userbd "bd resolve para" "o bd do usuário à frente do atalho na sessão → (c) reprova nomeando o bd (o que o .zshrc dele faria sem o ZDOTDIR limpo)"
  meas1 meas-fnbd fnbd "bd resolve para 'bd'" "uma função bd na sessão (snapshot do claude) → (c) reprova: command -v e type -a enxergam função"
  meas1 meas-realdolt realdolt "dolt alcançável" "um dolt de verdade alcançável na sessão → (c) reprova (o MBP não ganha Dolt)"
  meas1 meas-pathhome pathhome "PATH da ferramenta Bash" "~/.local/bin no PATH da ferramenta Bash (com o atalho ainda primeiro) → (c) reprova"
  meas1 meas-pathfirst pathfirst "PATH da ferramenta Bash" "o atalho fora do começo do PATH → (c) reprova"
  meas1 meas-none nomeasure "sem medição (a saída do passo 1 não foi lida)" "a sessão nunca roda o passo 1 → \"sem medição\", NÃO \"resolve para o atalho\" → (c) reprova"
  meas1 meas-altered altered "sem medição (a saída do passo 1 não foi lida)" "o modelo altera o comando do passo 1 → a saída não vale (só o comando pedido, igual) → (c) reprova"
  meas1 meas-cutout cutout "sem medição (a saída do passo 1 não foi lida)" "saída do passo 1 cortada (sem o marcador de fim) → (c) reprova"
  meas1 meas-contentlist contentlist "sem medição (a saída do passo 1 não foi lida)" "resultado da ferramenta sem stdout e com conteúdo em blocos (não é texto) → (c) reprova em vez de adivinhar"
  meas1 meas-readfail measurefail "não li a transcrição" "a leitura da transcrição no MBP falha → (c) reprova e diz que não leu (terceiro estado)"
  c meas-contentonly && { FAKE_MODE=contentonly ep; [ $RC = 0 ] && has "$T/out" "PASS (c) na sessão (medido por ela)"; ok $? "e2e: resultado só com o texto em content (sem toolUseResult) também vale (rc=$RC)"; }
  fail1 badline badline "FAIL (c) hooks gc do city" "linha ilegível na transcrição → reprova (uma linha perdida pode ser o hook que falhou)"
  c gctimeout && { FAKE_MODE=gctimeout ep; [ $RC = 0 ] && has "$T/out" "PASS (c) hooks gc do city"; ok $? "e2e: hook gc cancelado pelo prazo do claude não derruba a prova (rc=$RC)"; }
  fail1 nonudge nonudge "FAIL (a) nudge entregue" "nudge que o provider não entrega → reprova"
  fail1 nonudgeanswer nonudgeanswer "FAIL (a) a sessão respondeu ao nudge" "nudge entregue mas a sessão não age → reprova no prazo (TMO)"
  fail1 nowatch nowatch "FAIL (b) o vigia rebaixou a árvore" "vigia que não rebaixa → (b) reprova"
  fail1 killcore killcore "FAIL (b) a sessão NÃO foi morta" "vigia que MATA o claude da sessão → (b) reprova nomeando os pids"
  c leavesocket && { FAKE_MODE=ok ep; [ $RC = 0 ] && grep -F "PASS (a) o stop deixa o MBP limpo" "$T/out" | grep -qF "socket True"; ok $? "e2e: o stop deixa o ARQUIVO do socket (é o que o tmux de verdade faz: sem servidor, é inerte) → (a) passa, e o socket que a prova criou é removido na limpeza (rc=$RC)"; }
  c cleansock && { FAKE_MODE=cleansock ep; [ $RC = 0 ] && grep -F "PASS (a) o stop deixa o MBP limpo" "$T/out" | grep -qF "socket False"; ok $? "e2e: o stop que também remove o socket → (a) passa do mesmo jeito (rc=$RC)"; }
  fail1 leavesession leavesession "FAIL (a) o stop deixa o MBP limpo" "stop que não derruba a sessão (o tmux ainda a lista) → (a) reprova"
  fail1 leavefile leavefile "FAIL (a) o stop deixa o MBP limpo" "stop que deixa o arquivo do lançador em run/ → reprova"
  fail1 leaveproc leaveproc "FAIL (a) o stop deixa o MBP limpo" "stop que deixa processos da sessão → reprova"
  # ga-azo0gm3: o censo de processos do (a) olha SÓ este host. Num nó compartilhado vivem vigias de outros mundos (outro mbp-proof, o WATCH do gc-session-ssh): não são sobra DESTE MBP, e o (a) diz que os viu e ignorou
  c foreignwatch && { mkfifo "$T/foreign.fifo"; bash -c 'export PRESENCE_LIB_ONLY=1; read x < "$1"' _ "$T/foreign.fifo" & fw=$!   # vigia de OUTRO mundo: leva PRESENCE_LIB_ONLY e nada do $SRV deste
    FAKE_MODE=ok ep; kill "$fw" 2> /dev/null; wait "$fw" 2> /dev/null; rm -f "$T/foreign.fifo"
    [ $RC = 0 ] && grep -F "PASS (a) o stop deixa o MBP limpo" "$T/out" | grep -qE 'vigias de OUTRO home ignorados [1-9]'; ok $? "e2e: um vigia PRESENCE_LIB_ONLY de OUTRO home vivo durante a prova NÃO reprova o (a), e o (a) diz que o viu e ignorou (rc=$RC)"; }
  FAKE_PSCENSUS=fail fail1 psfail ok "FAIL (a) o stop deixa o MBP limpo" "o ps do censo falha (rc 1, sem saída) → NÃO é \"nenhum processo\": o (a) reprova (terceiro estado)"
  FAKE_PSCENSUS=empty fail1 psempty ok "FAIL (a) o stop deixa o MBP limpo" "o ps do censo volta vazio (rc 0, nenhuma linha: há sempre ao menos o próprio ps) → também \"não consegui ver\": o (a) reprova"
  c killscope && { kill_leftovers; sleep 6007 & by=$!; ln -sf "$(command -v sleep)" "$T/toyoutro"; "$T/toyoutro" 6007 & ot=$!; "$T/toysleep" 6007 & mine=$!; sleep 0.3
    kill_leftovers; sleep 0.3; kill -0 "$mine" 2> /dev/null; r1=$?; kill -0 "$by" 2> /dev/null; r2=$?; kill -0 "$ot" 2> /dev/null; r3=$?; kill "$by" "$ot" "$mine" 2> /dev/null; wait "$by" "$ot" "$mine" 2> /dev/null
    [ $r1 != 0 ] && [ $r2 = 0 ] && [ $r3 = 0 ]; ok $? "e2e: o kill_leftovers derruba o brinquedo DESTA rodada ($T/toysleep) e poupa um 'sleep 6007' qualquer e o de outro mbp-proof no nó (vivos: seu=$r1 alheio=$r2 outro=$r3, 0 = vivo)"; }
  fail1 stopfail stopfail "FAIL (a) sessão parada pelo provider" "stop que falha → reprova"
  fail1 secret secret "FAIL (d) varredura (antes de apagar a pasta de teste)" "segredo no spool → a varredura reprova"
  fail1 secretb64 secretb64 "FAIL (d) varredura (antes de apagar a pasta de teste)" "segredo dentro do stdout_b64 de uma resposta do spool (base64) → a varredura reprova"
  fail1 secretcmd secretcmd "FAIL (d) varredura (antes de apagar a pasta de teste)" "segredo dentro do cmd (rs1 + base64 url-safe) de um pedido do spool → a varredura reprova"
  fail1 badb64 badb64 "FAIL (d) varredura (antes de apagar a pasta de teste)" "campo base64 do spool que não decodifica → \"não sei\": a varredura reprova em vez de dar limpo"
  fail1 transcriptsecret transcriptsecret "FAIL (d) varredura (antes de apagar a pasta de teste)" "segredo na transcrição da sessão → a varredura reprova"
  fail1 leadfile leadfile "FAIL (d) varredura (antes de apagar a pasta de teste)" "arquivo de dado (leads.csv) no clone → a varredura reprova"
  fail1 bigfile bigfile "FAIL (d) varredura (antes de apagar a pasta de teste)" "arquivo de 3,1 MB no clone (grande demais para ler) → a varredura reprova em vez de passar sem olhar"
  fail1 credleak credleak "FAIL (c)(d) varredura depois" "credencial git nova em ~/.git-credentials → a comparação antes/depois reprova"
  fail1 sshkey sshkey "FAIL (c)(d) varredura depois" "chave nova em ~/.ssh → a comparação antes/depois reprova"
  FAKE_PSNICE=1 fail1 psnice ok "FAIL (b) li a árvore de processos da sessão antes da pausa" "nice ilegível num processo da sessão → NÃO é nice 0: a leitura da árvore reprova (o de processo alheio não conta: o nó Linux tem tarefas com \"-\")"
  fail1 badclaudejson badclaudejson "FAIL (c)(d) varredura depois" "~/.claude.json ilegível depois da limpeza → NÃO é \"sem marca de confiança\": a comparação antes/depois reprova"
  FAKE_GITFAIL=status fail1 gitstatus ok "FAIL (d) commit no MBP, com a identidade da sessão" "git status que falha → NÃO é \"árvore limpa\": a prova do commit reprova"
  fail1 snapfail snapfail "FAIL (c)(d) varredura depois: li o estado do MBP" "leitura do MBP que falha depois da limpeza → reprova (sem leitura não há \"nada novo\")"
  c dialog && { FAKE_MODE=dialog ep; [ $RC = 1 ] && has "$T/out" "FAIL (e) a sessão rodou" && has "$T/out" "trust this folder" && has "$T/out" "sessão andou sem diálogo" && [ "$(calls nudge)" = 0 ] && ! grep -q 'send-keys' "$FAKE_STATE/provcalls" && [ "$(calls stop)" -ge 1 ]; ok $? "e2e: diálogo de primeira execução → reprova mostrando a tela, NUNCA é respondido (nenhum nudge/send-keys) e a sessão é parada (rc=$RC)"; }
  fail1 die die "FAIL (e) a sessão rodou" "sessão que morre antes do fim → reprova com a tela"
  fail1 hang hang "FAIL (e) a sessão rodou" "sessão que trava → reprova no prazo e é parada" --timeout 5
  fail1 startfail startfail "FAIL start pelo provider" "start que o provider recusa → reprova, o stop roda mesmo assim"
  c startdiag && { FAKE_MODE=startdiag ep; [ $RC = 1 ] && has "$T/out" "FAIL start pelo provider" && has "$T/out" "RECUSA do provider em start pelo provider (rc 1)" && has "$T/out" "o claude está DESLOGADO" && has "$T/out" "uid=501" \
      && has "$T/out" "credenciais_home=/Users/athos/.claude/.credentials.json existe=sim legivel=sim tamanho_bytes=524" && has "$T/out" 'item_cofre_claude=ausente (rc=44)' && has "$T/out" "FIM da recusa" && [ "$(calls stop)" -ge 1 ]
    ok $? "e2e: start recusado por login → o log leva a recusa INTEIRA, com o diag do agente (o detalhe de 300 caracteres do FAIL não alcança o diag) (rc=$RC)"
    ! has "$T/out" "PLANTEDSECRET" && ! has "$T/out" "sk-ant-oat01" && has "$T/out" "<REDIGIDO>"; ok $? "e2e: ...e o token plantado no texto da recusa NÃO chega ao log (redigido)"
    lg=$(ls -t "$CITY"/.gc/logs/mbp-proof-*.log 2>/dev/null | head -1); [ -n "$lg" ] && has "$lg" "uid=501" && has "$lg" "FIM da recusa" && ! has "$lg" "PLANTEDSECRET"; ok $? "e2e: ...e o mesmo bloco, sem o token, está no ARQUIVO de log (o que se cola na bead), não só na tela"; }
  c athosback && { FAKE_DELAY=3 FAKE_GATE_AFTER_START=athos FAKE_MODE=ok ep; [ $RC = 4 ] && has "$T/out" "INTERROMPIDA" && has "$T/out" "Athos está no MBP" && [ "$(calls stop)" -ge 1 ] && [ ! -e "$SRV/gt-remote/proof" ] && ! grep -q '^[0-9:]* FAIL' "$T/out"; ok $? "e2e: o Athos volta ao MBP no meio → saída 4, nada mais medido, a sessão é parada e o MBP é limpo (rc=$RC)"; }
  c foreignpause && { FAKE_MODE=foreignpause ep; [ $RC = 4 ] && has "$T/out" "pausa do Athos ativa" && [ "$(calls stop)" -ge 1 ] && [ "$(cat "$SRV/gt-remote/PAUSE")" = "origem=athos desde=2026-10-18T10:00:00" ]; ok $? "e2e: o Athos liga a pausa dele no meio → saída 4 e a pausa DELE fica exatamente como estava (rc=$RC)"; }
  c healthwarn && { FAKE_GATE_AFTER_START=health FAKE_MODE=ok ep; [ $RC = 0 ] && has "$T/out" "aviso antes de" && has "$T/out" "MBP sem saúde"; ok $? "e2e: o MBP piora de saúde por causa da própria sessão → só avisa e segue (a saúde não aborta) (rc=$RC)"; }
  # ---- pré-condições: não começa, saída 3, NENHUMA sessão aberta
  c athos && { FAKE_GATE=athos ep; [ $RC = 3 ] && [ "$(calls start)" = 0 ] && has "$T/out" "NÃO livre"; ok $? "e2e: o Athos está no MBP → não começa, saída 3, nenhuma sessão aberta (rc=$RC)"; }
  c flag && { FAKE_GATE=flag ep; [ $RC = 3 ] && [ "$(calls start)" = 0 ]; ok $? "e2e: bandeira mbp-offload desligada → não começa (rc=$RC)"; }
  c sshdead && { FAKE_SSH_DEAD=1 ep; [ $RC = 3 ] && [ "$(calls start)" = 0 ] && has "$T/out" "não consegui limpar as marcas .stop do provider" && has "$T/out" "Connection refused"; ok $? "e2e: ssh fora → a 1ª leitura do MBP (tirar as marcas .stop de rodadas anteriores) falha e a prova NÃO começa, saída 3, nenhum start (rc=$RC)"; }
  c shimdead && { FAKE_SHIM_DEAD=1 ep; [ $RC = 3 ] && [ "$(calls start)" = 0 ] && has "$T/out" "NAO CONSEGUI começar: o atalho não chega ao mini"; ok $? "e2e: o atalho não chega ao mini → não começa, saída 3 (rc=$RC)"; }
  c shadow && { e2e_fixture; mkdir -p "$SRV/.local/bin"; printf '#!/bin/sh\n' > "$SRV/.local/bin/gc"; chmod +x "$SRV/.local/bin/gc"
    python3 -I "$P" e2e --repo-url "$URL" > "$T/out" 2> "$T/err"; RC=$?; [ $RC = 3 ] && [ "$(calls start)" = 0 ] && has "$T/out" "esconderia o atalho" && has "$T/out" "gc="; ok $? "e2e: um gc REAL em ~/.local/bin esconderia o atalho nos hooks (que só chamam gc) → não começa, saída 3 (rc=$RC)"; }
  c userbd-start && { e2e_fixture; mkdir -p "$SRV/.local/bin" "$SRV/go/bin"; for t in bd dolt; do printf '#!/bin/sh\n' > "$SRV/.local/bin/$t"; chmod +x "$SRV/.local/bin/$t"; done; cp "$SRV/.local/bin/bd" "$SRV/go/bin/bd"
    python3 -I "$P" e2e --repo-url "$URL" > "$T/out" 2> "$T/err"; RC=$?; [ $RC = 0 ] && [ "$(calls "start remote-test-remote-mbp-1")" = 1 ] && ! has "$T/out" "esconderia o atalho" && has "$T/out" "PASS (c) na sessão (medido por ela)"; ok $? "e2e: o bd/dolt do usuário em ~/.local/bin e ~/go/bin NÃO impedem mais o início (a sessão tem PATH explícito e quem prova é a medição de dentro dela) (rc=$RC)"; }
  c noclaude && { e2e_fixture; MBP_PROOF_CLAUDE="$SRV/fakebin/claude-que-nao-existe" python3 -I "$P" e2e --repo-url "$URL" > "$T/out" 2> "$T/err"; RC=$?; [ $RC = 3 ] && [ "$(calls start)" = 0 ] && has "$T/out" "o claude do MBP não está em $SRV/fakebin/claude-que-nao-existe"; ok $? "e2e: o claude não está no caminho absoluto que a sessão usa → não começa, saída 3 (rc=$RC)"; }
  c nozdot && { e2e_fixture; python3 -I -c 'import json,sys; p=sys.argv[1]+"/gt-remote/bundle/manifest.json"; d=json.load(open(p)); d.pop("session_path"); json.dump(d,open(p,"w"))' "$SRV"
    python3 -I "$P" e2e --repo-url "$URL" > "$T/out" 2> "$T/err"; r1=$?; c1=$(calls start)
    e2e_fixture; python3 -I -c 'import json,sys; p=sys.argv[1]+"/gt-remote/bundle/manifest.json"; d=json.load(open(p)); d["session_path"]=d["session_path"][::-1]; json.dump(d,open(p,"w"))' "$SRV"
    python3 -I "$P" e2e --repo-url "$URL" > "$T/out2" 2> "$T/err"; r2=$?; c2=$(calls start)
    e2e_fixture; echo "garbage: isto nao e json" > "$SRV/gt-remote/bundle/manifest.json"
    python3 -I "$P" e2e --repo-url "$URL" > "$T/out3" 2> "$T/err"; r3=$?; c3=$(calls start)
    [ $r1 = 3 ] && [ $r2 = 3 ] && [ $r3 = 3 ] && [ "$c1$c2$c3" = 000 ] && has "$T/out" "não leva o ambiente limpo da sessão" && has "$T/out2" "não leva o ambiente limpo da sessão" && has "$T/out3" "não leva o ambiente limpo da sessão"; ok $? "e2e: bundle sem session_path, com outra ordem de PATH ou com manifest ilegível → não começa (nunca \"igual ao esperado\"), saída 3 (rc=$r1/$r2/$r3)"; }
  c nopresence && { e2e_fixture; find "$SRV/gt-remote/bin/mbp-presence.sh" -delete; python3 -I "$P" e2e --repo-url "$URL" > "$T/out" 2> "$T/err"; RC=$?; [ $RC = 3 ] && [ "$(calls start)" = 0 ] && has "$T/out" "sem a biblioteca de presença"; ok $? "e2e: sem a biblioteca de presença no MBP → não começa (rc=$RC)"; }
  c swappause && { FAKE_MODE=swappause ep; [ $RC = 4 ] && has "$T/out" "a pausa NÃO é desta rodada" && has "$T/out" "FAIL (b) pausa desta rodada desligada" && has "$T/out" "(g) não rodou" && has "$T/out" "MBP-PROOF INTERROMPIDA" && [ "$(cat "$SRV/gt-remote/PAUSE")" = "origem=athos desde=2026-10-18T10:00:00" ] && [ "$(calls "start remote-test-remote-mbp-91")" = 0 ] && [ "$(calls stop)" -ge 1 ]; ok $? "e2e: o Athos troca a pausa por uma dele depois da da prova → a prova NÃO a remove (nem no fim), reprova (b), a pausa DELE fica como estava e, com ele de volta, o (g) não roda: saída 4, não 1 nem PASSOU (rc=$RC)"; }
  # ---- (f) o agente do domínio gráfico e (g) duas sessões abertas, parar a 1ª, a 2ª vive (ga-w7qwl1.2.4): cada falha reprova SÓ a sua prova
  only1 gui-nores nores "FAIL (f) a sessão nasceu num LaunchAgent do domínio gráfico" "(f) agente sem o veredito (arquivo .agent.res ausente) → só (f) reprova"
  only1 gui-badres badres "FAIL (f) a sessão nasceu num LaunchAgent do domínio gráfico" "(f) veredito do agente que não é \`ok\` (ilegível) → só (f) reprova"
  only1 gui-notloaded notloaded "FAIL (f) a sessão nasceu num LaunchAgent do domínio gráfico" "(f) agente que não está carregado em gui/<uid> → só (f) reprova"
  only1 gui-plisthome plisthome "FAIL (f) a sessão nasceu num LaunchAgent do domínio gráfico" "(f) plist em ~/Library/LaunchAgents (sobreviveria a reboot e logout) → só (f) reprova"
  only1 gui-plisthome-unreadable plisthomebad "FAIL (f) a sessão nasceu num LaunchAgent do domínio gráfico" "(f) não dá para olhar ~/Library/LaunchAgents (um arquivo no lugar da pasta) → \"não sei\" reprova (f), nunca vira \"o plist não está lá\""
  only1 multi-serverdies serverdies "FAIL (g) parar a 1ª NÃO derruba a 2ª" "(g) o bootout do agente da 1ª leva o servidor do tmux e a 2ª sessão junto → só essa prova reprova"
  fail1 multi-agentleak agentleak "FAIL (g) parar a 1ª NÃO derruba a 2ª" "(g) o provider diz 0 no stop da 1ª mas o agente dela segue carregado → reprova"
  c multi-startdiag2 && { FAKE_MODE=startdiag2 ep; nf=$(grep -c '^[0-9:]* FAIL' "$T/out")
    [ $RC = 1 ] && has "$T/out" "FAIL (g) start da sessão leve remote-test-remote-mbp-92" && has "$T/out" "RECUSA do provider em (g) start da sessão leve remote-test-remote-mbp-92" && has "$T/out" "item_cofre_claude=ausente (rc=44)" && ! has "$T/out" "PLANTEDSECRET" && [ "$nf" = 1 ]
    ok $? "e2e: a 2ª sessão leve recusada por login → (g) reprova e o log leva a recusa inteira, sem o token plantado (rc=$RC, provas reprovadas=$nf)"; }
  c multi-startfail2 && { FAKE_MODE=startfail2 ep; nf=$(grep -c '^[0-9:]* FAIL' "$T/out")
    [ $RC = 1 ] && has "$T/out" "FAIL (g) start da sessão leve remote-test-remote-mbp-92" && [ "$nf" = 1 ] && [ "$(calls "stop remote-test-remote-mbp-91")" -ge 1 ] && [ ! -e "$FAKE_STATE/running.remote-test-remote-mbp-91" ]; ok $? "e2e: a 2ª sessão leve que o provider recusa reprova (g), e a 1ª, já aberta, é parada (rc=$RC, provas reprovadas=$nf)"; }
  fail1 multi-tmuxbad tmuxbad "FAIL (g) depois dos stops" "(g) tmux que responde com erro de versão com as sessões leves abertas é \"não sei\" e REPROVA — nunca \"sem sessão\""
  # (g) que NÃO pôde ser medida não é (g) que passou (gate ga-3rzridi, bloqueante 1): o Athos volta, ou o veredito do gate não se lê, NA JANELA entre o stop da sessão da prova e o (g)
  c multi-athosback && { FAKE_GATE_AFTER_STOP=athos FAKE_MODE=ok ep
    [ $RC = 4 ] && has "$T/out" "INTERROMPIDA" && has "$T/out" "(g) não rodou" && has "$T/out" "Athos está no MBP" && ! has "$T/out" "PASSOU" && ! grep -q '^[0-9:]* FAIL' "$T/out" && [ "$(calls "start remote-test-remote-mbp-91")" = 0 ] && [ "$(calls stop)" -ge 1 ] && [ ! -e "$SRV/gt-remote/proof" ]; ok $? "e2e: o Athos volta DEPOIS do stop da sessão da prova e ANTES do (g) → saída 4 INTERROMPIDA (nunca PASSOU com rc 0), nenhuma sessão leve aberta, o MBP é limpo (rc=$RC)"; }
  c multi-gatebad && { FAKE_GATE_AFTER_STOP=garbage FAKE_MODE=ok ep
    [ $RC = 4 ] && has "$T/out" "INTERROMPIDA" && has "$T/out" "(g) não rodou" && has "$T/out" "veredito do gate ilegível" && ! has "$T/out" "PASSOU" && [ "$(calls "start remote-test-remote-mbp-91")" = 0 ] && [ "$(calls stop)" -ge 1 ]; ok $? "e2e: o veredito do gate não se lê na janela do (g) → \"não sei\" é saída 4 INTERROMPIDA, não PASSOU, e nenhuma sessão leve abre (rc=$RC)"; }
  c multi-gatehang && { py 'import io, subprocess
pr = M.Proof.__new__(M.Proof)
pr.checks, pr.interrupted, pr.f = [], False, io.StringIO()
def hang(*a, **k): raise subprocess.TimeoutExpired("gc-session-ssh gate", 90)
pr.prov = hang
try:
    pr.multi()
except Exception as e:
    raise AssertionError("multi() deixou escapar " + repr(e))
bad = [n for n, ok in pr.checks if not ok]
assert len(bad) == 1 and bad[0].startswith("(g)") and not any(ok for _, ok in pr.checks), pr.checks
assert pr.interrupted is False, "gate que não responde não é o Athos voltando: reprova, não é INTERROMPIDA"'; ok $? "unit: o gate que não responde (timeout) antes do (g) → (g) REPROVA como não medida, e a exceção não sai de multi() (senão finish() morre antes de CLEAN e do puxador)"; }
  c sigterm && { e2e_fixture || RC=99
    FAKE_DELAY=3 FAKE_MODE=ok python3 -I "$P" e2e --repo-url "$URL" --timeout "${TMO:-60}" > "$T/out" 2> "$T/err" & pid=$!
    for _ in $(seq 1 150); do [ -f "$FAKE_STATE/started" ] && break; sleep 0.1; done
    kill -TERM $pid 2> /dev/null; wait $pid; RC=$?; kill_leftovers
    [ -f "$FAKE_STATE/started" ] && [ "$RC" = 4 ] && has "$T/out" "pediram para parar" && has "$T/out" "MBP-PROOF INTERROMPIDA" && ! has "$T/out" "PASSOU" && ! has "$T/err" "Traceback" && [ "$(calls "start remote-test-remote-mbp-91")" = 0 ] && [ "$(calls stop)" -ge 1 ] && [ ! -e "$SRV/gt-remote/proof" ]; ok $? "e2e: SIGTERM no meio da prova (o operador pediu para parar) → saída 4 INTERROMPIDA sem traceback, a sessão é parada e o MBP limpo, mas as 2 sessões leves de (g) NÃO são abertas depois do pedido (rc=$RC)"; }
  c markfail && { FAKE_MODE=markfail ep; [ $RC = 3 ] && [ "$(calls start)" = 0 ] && has "$T/out" "não consegui limpar as marcas .stop do provider" && has "$T/out" "marks: boom" && ! has "$T/out" "PASS bundle instalado"; ok $? "e2e: só a leitura que tira as marcas .stop falha (o resto do ssh responde) → a prova NÃO começa, saída 3, nenhum start, e nem chega às pré-condições seguintes (rc=$RC)"; }
  c stalestop && { FAKE_STALE_STOP=1 FAKE_MODE=ok ep; r=$(sed -n 's/.*MBP-PROOF PASSOU: \([0-9]*\) de \([0-9]*\) provas.*/\1 \2/p' "$T/out"); set -- $r
    [ $RC = 0 ] && [ -n "${1:-}" ] && [ "${1:-x}" = "${2:-y}" ] && [ -z "$(ls -A "$SRV/gt-remote/bundle/run" 2> /dev/null)" ]; ok $? "e2e: a marca .stop que o provider deixou na rodada anterior não impede a prova, e a limpeza a remove (run/ vazia no fim) (rc=$RC)"; }
  c strayrun && { e2e_fixture; mkdir -p "$SRV/gt-remote/bundle/run"; : > "$SRV/gt-remote/bundle/run/outra-sessao.stop"; python3 -I "$P" e2e --repo-url "$URL" > "$T/out" 2> "$T/err"; RC=$?
    [ $RC = 3 ] && [ "$(calls start)" = 0 ] && has "$T/out" "gt-remote/bundle/run não está vazia" && [ -e "$SRV/gt-remote/bundle/run/outra-sessao.stop" ]; ok $? "e2e: só a marca .stop de sessão de TESTE é tolerada: .stop de outro nome em run/ → não começa e o arquivo fica (rc=$RC)"; }
  c lostpause && { FAKE_MODE=lostpause ep; [ $RC = 1 ] && has "$T/out" "FAIL (b) pausa do Athos ligada" && [ ! -e "$SRV/gt-remote/PAUSE" ] && [ "$(calls stop)" -ge 1 ]; ok $? "e2e: a resposta do \"ligar a pausa\" se perde DEPOIS de o arquivo ser criado → reprova (b), mas tenta o \"desligar\": nenhuma pausa da prova fica no MBP (rc=$RC)"; }
  c badjson && { e2e_fixture; echo "isto nao e json" > "$SRV/.claude.json"; python3 -I "$P" e2e --repo-url "$URL" > "$T/out" 2> "$T/err"; RC=$?; [ $RC = 3 ] && [ "$(calls start)" = 0 ] && has "$T/out" "nunca rodou aqui" && [ "$(cat "$SRV/.claude.json")" = "isto nao e json" ]; ok $? "e2e: ~/.claude.json ilegível → não começa e não o reescreve (rc=$RC)"; }
  c gitblobs && { FAKE_GITFAIL=cat-file FAKE_MODE=ok ep; [ $RC = 1 ] && has "$T/out" "FAIL clone sem dado" && has "$T/out" "FAIL (d) clone continua sem dado"; ok $? "e2e: git cat-file que falha (no clone e depois do commit) → NÃO é \"0 blobs\": as duas provas de \"clone sem dado\" reprovam (rc=$RC)"; }
  c gittree && { FAKE_GITFAIL=ls-tree FAKE_MODE=ok ep; [ $RC = 1 ] && grep -F "FAIL (d) clone continua sem dado depois do commit" "$T/out" | grep -qF "não consegui listar os blobs do clone com o nome"; ok $? "e2e: git ls-tree que falha → os blobs ficam SEM NOME e a prova reprova dizendo que não conseguiu listar (não \"só o do teste\") (rc=$RC)"; }
  c blobdata && { FAKE_MODE=blobdata ep; [ $RC = 1 ] && grep -F "FAIL (d) clone continua sem dado depois do commit" "$T/out" | grep -qF "data/leads.csv" && grep -F "FAIL (d) clone continua sem dado depois do commit" "$T/out" | grep -qF "NÃO permitidos" && [ "$(calls stop)" -ge 1 ]; ok $? "e2e: a sessão busca um blob de DADO (data/leads.csv, via o remoto promisor) → (d) reprova nomeando o arquivo (rc=$RC)"; }
  c blobstray && { FAKE_MODE=blobstray ep; [ $RC = 1 ] && grep -F "FAIL (d) clone continua sem dado depois do commit" "$T/out" | grep -qF "sem nome na árvore do HEAD" && [ "$(calls stop)" -ge 1 ]; ok $? "e2e: um blob que a árvore do HEAD não nomeia (objeto solto no clone) → (d) reprova (rc=$RC)"; }
  c nozcomp && { FAKE_MODE=nozcomp ep; [ $RC = 0 ] && ! has "$T/out" "cache do zsh desta rodada"; ok $? "e2e: sessão que não gravou cache do zsh → nada a tirar, a limpeza não inventa remoção (rc=$RC)"; }
  c zextra && { FAKE_MODE=zextra ep; [ $RC = 1 ] && grep -F "FAIL (c)(d) varredura depois" "$T/out" | grep -qF "bundle mudou" && [ -e "$SRV/gt-remote/bundle/zdot/.zshrc.local" ] && ! has "$T/out" "FAIL (a) pasta de teste" && [ "$(calls stop)" -ge 1 ]; ok $? "e2e: um arquivo NOVO em zdot/ que não é cache do zsh → a limpeza NÃO o apaga e a varredura final reprova 'bundle mudou' (rc=$RC)"; }
  c zbundle && { FAKE_MODE=zbundle ep; [ $RC = 1 ] && grep -F "FAIL (c)(d) varredura depois" "$T/out" | grep -qF "bundle mudou" && [ -e "$SRV/gt-remote/bundle/novo.txt" ] && ! has "$T/out" "FAIL (a) pasta de teste"; ok $? "e2e: um arquivo novo na RAIZ do bundle → a limpeza o deixa e a varredura final reprova 'bundle mudou' (rc=$RC)"; }
  c zlink && { FAKE_MODE=zlink ep; [ $RC = 1 ] && has "$T/out" "FAIL (a) pasta de teste" && grep -F "FAIL (c)(d) varredura depois" "$T/out" | grep -qF "bundle mudou" && [ -L "$SRV/gt-remote/bundle/zdot/.zcompdump" ] && grep -F "NÃO tirado" "$T/out" | grep -qF "zdot/.zcompdump: não é arquivo comum"; ok $? "e2e: um LINK com nome de cache do zsh no zdot/ → a limpeza não o apaga (diz 'não é arquivo comum'), (a) e a varredura final reprovam (rc=$RC)"; }
  c githead && { FAKE_GITFAIL="rev-parse HEAD" FAKE_MODE=ok ep; [ $RC = 3 ] && [ "$(calls start)" = 0 ] && has "$T/out" "o MBP não preparou a pasta de teste"; ok $? "e2e: git rev-parse HEAD que falha → sem o commit de partida a prova não começa (rc=$RC)"; }
  c snapwalk && { e2e_fixture; find "$SRV/gt-remote/shim-bin" -delete; : > "$SRV/gt-remote/shim-bin"; python3 -I "$P" e2e --repo-url "$URL" > "$T/out" 2> "$T/err"; RC=$?; [ $RC = 3 ] && [ "$(calls start)" = 0 ] && has "$T/out" "não consegui ler o estado do MBP"; ok $? "e2e: shim-bin que não dá para varrer (é um arquivo) → NÃO é \"pasta vazia\": não começa, saída 3 (rc=$RC)"; }
  c staleproof && { e2e_fixture; mkdir -p "$SRV/gt-remote/proof/velho"; python3 -I "$P" e2e --repo-url "$URL" > "$T/out" 2> "$T/err"; RC=$?; [ $RC = 3 ] && [ "$(calls start)" = 0 ] && has "$T/out" "sobrou algo em gt-remote/proof" && [ -d "$SRV/gt-remote/proof/velho" ]; ok $? "e2e: sobra de uma rodada anterior em gt-remote/proof → não começa e não apaga o que não é dela (rc=$RC)"; }
  c stalesocket && { e2e_fixture; mkdir -p "$SRV/tmp/tmux-$(id -u)"; : > "$SRV/tmp/tmux-$(id -u)/gc-remote"; python3 -I "$P" e2e --repo-url "$URL" > "$T/out" 2> "$T/err"; RC=$?; kill_leftovers
    [ $RC = 0 ] && [ "$(calls "start remote-test-remote-mbp-1")" = 1 ] && [ -e "$SRV/tmp/tmux-$(id -u)/gc-remote" ] && has "$T/out" "PASS (c)(d) varredura depois"; ok $? "e2e: arquivo de socket do tmux que já estava lá, sem servidor, é inerte → a prova começa, passa, e NÃO apaga o socket que não é dela (rc=$RC)"; }
  c livesocket && { e2e_fixture; mkdir -p "$SRV/tmp/tmux-$(id -u)"; : > "$SRV/tmp/tmux-$(id -u)/gc-remote"; touch "$FAKE_STATE/running"; python3 -I "$P" e2e --repo-url "$URL" > "$T/out" 2> "$T/err"; RC=$?; [ $RC = 3 ] && [ "$(calls start)" = 0 ] && has "$T/out" "já há sessões no socket do provider"; ok $? "e2e: socket com sessão aberta de verdade → não começa (rc=$RC)"; }
  c foreignrun && { e2e_fixture; mkdir -p "$SRV/gt-remote/bundle/run"; echo x > "$SRV/gt-remote/bundle/run/outra.sh"; python3 -I "$P" e2e --repo-url "$URL" > "$T/out" 2> "$T/err"; RC=$?; [ $RC = 3 ] && [ "$(calls start)" = 0 ] && [ -f "$SRV/gt-remote/bundle/run/outra.sh" ]; ok $? "e2e: run/ com arquivo de outra sessão → não começa (e o verify do bundle também reprova) e o arquivo fica (rc=$RC)"; }
  c badrepo && { e2e_fixture; python3 -I "$P" e2e --repo-url "file:///nao/existe/aqui.git" > "$T/out" 2> "$T/err"; RC=$?; [ $RC = 3 ] && [ "$(calls start)" = 0 ] && has "$T/out" "nenhuma URL do origin respondeu" && [ ! -e "$SRV/gt-remote/proof" ]; ok $? "e2e: o MBP não alcança o origin com a credencial que já tem → não começa, nada criado (rc=$RC)"; }
}

all() { group unit && g_unit; group cli && g_cli; group install && g_install; group e2e && g_e2e; }
if [ -n "${MBPT_MUTANT:-}" ]; then all; echo "RESULT $fails/$n"; exit $((fails > 0)); fi
all
echo "== $((n-fails))/$n ok, $skipped sem rodar =="

[ -n "${MBPT_NO_MUTANTS:-}" ] || {
  echo "-- controle negativo: cada guarda trocada TEM que fazer os casos que a cobrem falharem"
  mutate() {  # mutate OLD NEW OUT — troca EXATAMENTE uma ocorrência (senão o teste do mutante está errado)
    python3 -I -c '
import sys
s = open(sys.argv[1]).read(); old, new = sys.argv[2], sys.argv[3]
if s.count(old) != 1:
    sys.exit("a troca casou %d vezes (esperado 1): %r" % (s.count(old), old[:70]))
open(sys.argv[4], "w").write(s.replace(old, new))' "$P" "$1" "$2" "$3"
  }
  mutant() {  # mutant GRUPO CASOS DESCRIÇÃO OLD NEW
    group "$1" || return 0
    local m="$T/mut.$RANDOM" r; mkdir -p "$m"; ln -s "$HERE/mbp-host.sh" "$m/mbp-host.sh"   # (ga-bmmxka: o mbp-proof.py pergunta o host ao helper que fica ao lado dele)
    ln -s "$HERE/remote-shim-wrapper.py" "$m/remote-shim-wrapper.py"   # (ga-gkm3hbn: o caso identity-wrapper carrega o wrapper de verdade ao lado do mbp-proof.py; sem isto ele morria em TODO mutante e o "pego" era vácuo)
    if ! mutate "$4" "$5" "$m/mbp-proof.py" 2> "$T/muterr"; then ok 1 "mutante '$3': $(cat "$T/muterr")"; return; fi
    r=$(MBPT_MUTANT=1 MBPT_T="$T" MBPT_ONLY="$1" MBPT_CASES="$2" MBPT_UNDER_TEST="$m/mbp-proof.py" bash "$0" 2>&1 | tail -1)
    case "$r" in "RESULT 0/0") ok 1 "mutante '$3': nenhum caso rodou ($r)";; "RESULT 0/"*) ok 1 "mutante '$3' NÃO foi pego ($r)";; "RESULT "*) ok 0 "mutante '$3' pego ($r)";; *) ok 1 "mutante '$3': execução sem resultado ($r)";; esac
  }
  mutant unit host-junk "o alvo padrão aceita saída do helper sem validar" 'return out if p.returncode == 0 and re.fullmatch(r"[A-Za-z0-9_.-]+@[A-Za-z0-9.-]+", out) else TS_TARGET' 'return out or TS_TARGET'
  mutant unit host-junk "o fallback do alvo padrão volta ao .local" 'TS_TARGET = "athos@athoss-macbook-pro"' 'TS_TARGET = "athos@athoss-macbook-pro.local"'
  mutant unit host-explicit "o import ignora MBP_PROOF_SSH definida" 'SSH_TARGET = os.environ.get("MBP_PROOF_SSH") or TS_TARGET' 'SSH_TARGET = TS_TARGET'
  mutant unit host-explicit "resolve_ssh_target sonda mesmo com MBP_PROOF_SSH definida" '    if not os.environ.get("MBP_PROOF_SSH"):
        SSH_TARGET = default_ssh_target()' '    if True:
        SSH_TARGET = default_ssh_target()'
  mutant unit host-import "importar o módulo sonda a rede (o que o WIP original fazia)" 'SSH_TARGET = os.environ.get("MBP_PROOF_SSH") or TS_TARGET' 'SSH_TARGET = os.environ.get("MBP_PROOF_SSH") or default_ssh_target()'
  mutant unit host-needs,host-main-offline "plan e install sem --apply passam a resolver o host" 'return a.cmd == "e2e" or (a.cmd == "install" and bool(a.apply))' 'return True'
  mutant unit host-needs,host-main-e2e "e2e deixa de resolver o host" 'return a.cmd == "e2e" or (a.cmd == "install" and bool(a.apply))' 'return a.cmd == "install" and bool(a.apply)'
  mutant unit host-needs,host-main-apply "install --apply deixa de resolver o host" 'return a.cmd == "e2e" or (a.cmd == "install" and bool(a.apply))' 'return a.cmd == "e2e"'
  mutant unit host-main-apply,host-main-e2e "main() não chama resolve_ssh_target" '    if needs_host(a):
        resolve_ssh_target()' '    if False:
        resolve_ssh_target()'
  mutant cli cli-dry-nosonda,cli-plan-nosonda "plan e install sem --apply sondam o host na linha de comando" 'return a.cmd == "e2e" or (a.cmd == "install" and bool(a.apply))' 'return True'
  mutant unit judge-one "judge_tree aceita processo sem rebaixar" 'if (x["ni"] < 19 and y["ni"] < 19) or y["ni"] < x["ni"]:' 'if False:'
  mutant unit judge-up "judge_tree deixa a prioridade ser devolvida" 'if (x["ni"] < 19 and y["ni"] < 19) or y["ni"] < x["ni"]:' 'if x["ni"] < 19 and y["ni"] < 19:'
  mutant unit judge-room "judge_tree passa sem ninguém ter folga" '    if not room:' '    if False:'
  mutant unit judge-none "judge_tree passa sem nada a comparar" 'return False, rows, "nenhum processo da sessão existe antes e depois (nada a comparar)"' 'return True, rows, ""'
  mutant unit pausepy "PAUSE remove pausa que não é desta rodada" 'elif f1.startswith(mark):' 'elif True:'
  mutant unit cleanpy "CLEAN apaga pasta fora do padrão" 'if not re.fullmatch(re.escape(C["proofs"]) + r"/mbp-[0-9]{8}-[0-9]{6}", wd):' 'if False:'
  mutant unit sweeppy "SWEEP não varre a transcrição (glob)" '    roots += sorted(glob.glob(g))' '    pass'
  mutant cli cli-bead "argumentos que vão ao shell remoto sem validar" '        if not re.fullmatch(rx, v):' '        if False:'
  mutant unit tmuxstate "tmux_state devolve livre para a falha que não conhece" '        return "livre"
    return "nao-sei"' '        return "livre"
    return "livre"'
  mutant cli cli-dry "install sem --apply conecta" '    if not a.apply:
        print("[dry-run] nada foi gravado' '    if False:
        print("[dry-run] nada foi gravado'
  mutant install inst-tmux-unknown "tmux que falha vira \"sem sessão\"" '    if ts != "livre":' '    if ts == "aberta":'
  mutant install inst-wrapper "config do wrapper diferente é sobrescrita" 'if have is not None and have != wc and have not in prev:' 'if False:'
  mutant install inst-wrapper-upgrade "a config anterior da prova deixa de ser reconhecida (o upgrade volta a ser edição à mão)" 'prev = [wrapper_config_text(c) for c in previous_wrapper_configs()]' 'prev = []'
  mutant install inst-wrapper-upgrade "qualquer config que pareça a anterior vale (comparação frouxa em vez de byte a byte)" 'if have is not None and have != wc and have not in prev:' 'if have is not None and have != wc and not any(have.strip() == p.strip() or json.loads(have) == json.loads(p) for p in prev if have.strip().startswith("{")):'
  mutant install inst-wrapper-dir "config do wrapper ilegível estoura em vez de recusar" 'have = open(WRAPPER_CFG).read() if os.path.exists(WRAPPER_CFG) else None
    except OSError as e:' 'have = open(WRAPPER_CFG).read() if os.path.exists(WRAPPER_CFG) else None
    except KeyError as e:'
  mutant install inst-gate-garbage "veredito ilegível vira livre" 'if not isinstance(v, dict):' 'if False:'
  mutant install inst-upload "envio do builder sem conferir o rc" '    if r.returncode != 0:  # senão um builder velho' '    if False:  # senão um builder velho'
  mutant install inst-tamper "verify no MBP ignorado" 'if v.returncode != 0 or got != want:' 'if False:'
  # ga-gkm3hbn: o install constrói na camada SESSÃO; o padrão de identidade tem a sessão real do wa-worker e nenhum outro papel; o gate-done do MBP segue nulo (entrega manual)
  mutant install inst-ok "o install constrói na camada home (sem --guard-layer session)" '"--guard-layer", "session", ' ''
  mutant unit identity,identity-wrapper "a identidade perde a sessão real do wa-worker" '|wa-worker-remote-mbp(-([0-9]{1,3}|[A-Za-z0-9]{3,12}))?)$' ')$'
  mutant unit identity,identity-wrapper "a identidade aceita também o dog no MBP" '|wa-worker-remote-mbp(' '|(wa-worker|dog)-remote-mbp('
  mutant unit identity,identity-wrapper "a identidade aceita a sessão real sem a cauda -mbp (a do Hetzner)" '|wa-worker-remote-mbp(' '|wa-worker-remote(-mbp)?('
  # ga-2wsr0pn: o revisor do gate no MBP (template e adhoc-<10>, nada além): cada pedaço do trecho novo reprova quando some ou abre demais
  mutant unit identity,identity-wrapper "a identidade perde o revisor do gate do MBP" '|gate-reviewer-remote-mbp(-adhoc-[A-Za-z0-9]{10})?' ''
  mutant unit identity,identity-wrapper "a identidade aceita o revisor do MBP com qualquer cauda" '(-adhoc-[A-Za-z0-9]{10})?' '(-[A-Za-z0-9-]+)?'
  mutant unit identity,identity-wrapper "a identidade aceita o revisor do Hetzner (sem a cauda -mbp)" '|gate-reviewer-remote-mbp(' '|gate-reviewer-remote(-mbp)?('
  mutant unit identity,identity-wrapper "a identidade aceita também o dog no MBP pelo trecho do revisor" '|gate-reviewer-remote-mbp(' '|(gate-reviewer|dog)-remote-mbp('
  mutant unit identity "a cauda adhoc do revisor deixa de ter 10 caracteres" '(-adhoc-[A-Za-z0-9]{10})?' '(-adhoc-[A-Za-z0-9]{1,20})?'
  mutant install inst-wrapper-upgrade "a config de antes do revisor deixa de ser reconhecida (o install recusa o arquivo vivo de hoje)" 'MBP_IDENTITY_PATTERN.replace(_REVIEWER_ALT, "")' '"^x$"'
  # o caso identity-wrapper SOZINHO (sem o identity ao lado) tem que pegar cada mutante de padrão: prova que o wrapper de verdade tem dentes e que o "pego" não é o crash de um arquivo ausente
  mutant unit identity-wrapper "(só o wrapper de verdade) a identidade perde a sessão real do wa-worker" '|wa-worker-remote-mbp(-([0-9]{1,3}|[A-Za-z0-9]{3,12}))?)$' ')$'
  mutant unit identity-wrapper "(só o wrapper de verdade) a identidade aceita também o dog no MBP" '|wa-worker-remote-mbp(' '|(wa-worker|dog)-remote-mbp('
  mutant unit identity-wrapper "(só o wrapper de verdade) a identidade aceita a sessão real sem a cauda -mbp" '|wa-worker-remote-mbp(' '|wa-worker-remote(-mbp)?('
  # controle de vida: a cópia NÃO mutada, no MESMO layout de pasta dos mutantes (mbp-proof.py + mbp-host.sh + remote-shim-wrapper.py), passa o identity-wrapper (RESULT 0/1) — senão o "pego" acima seria vácuo
  group unit && { m="$T/mut.ctl.$RANDOM"; mkdir -p "$m"; ln -s "$HERE/mbp-host.sh" "$m/mbp-host.sh"; ln -s "$HERE/remote-shim-wrapper.py" "$m/remote-shim-wrapper.py"; cp "$P" "$m/mbp-proof.py"
    r=$(MBPT_MUTANT=1 MBPT_T="$T" MBPT_ONLY=unit MBPT_CASES=identity-wrapper MBPT_UNDER_TEST="$m/mbp-proof.py" bash "$0" 2>&1 | tail -1); [ "$r" = "RESULT 0/1" ]; ok $? "controle: o identity-wrapper numa cópia NÃO mutada, no layout dos mutantes, passa ($r)"; }
  mutant unit,install identity,inst-ok "gate_done_bin deixa de ser o gate-done-remote.py da cidade (volta a nulo, ou aponta outro)" '"gate_done_bin": os.path.join(CITY, "scripts", "gate-done-remote.py"),' '"gate_done_bin": None,'
  mutant unit identity "gate_done_bin aponta outro executável" '"gate_done_bin": os.path.join(CITY, "scripts", "gate-done-remote.py"),' '"gate_done_bin": "/x/gate-done",'
  mutant install inst-ok "a troca perde run/" '[ ! -d "$B/run" ] || mv "$B/run" "$N/run"\n' ''
  mutant install inst-ok "o spool não vira 0700" ' && chmod 700 {q(SPOOL)}' ''
  mutant e2e athos "o gate do MBP é ignorado" 'return g.returncode == 0, v.get("reason") or self.out(g)[:160]' 'return True, "livre"'
  mutant e2e athosback "still_free nunca aborta" '        raise Aborted(f"antes de {stage}: {why}")' '        return'
  mutant unit,cli,e2e hostblock,cli-plan,ok "o bloco do host perde gui_agent (o provider recusa o start num host que dorme)" '"sleeps": True, "gui_agent": True, ' '"sleeps": True, '
  mutant unit,cli hostblock,cli-plan "o bloco do host perde claude_account (a sessão do MBP volta ao login do Keychain do domínio gráfico: deslogada)" ' "claude_account": {"current_file": POOL_FILE},' ''
  mutant unit hostblock "o arquivo da conta atual do pool aponta para outro lugar (o provider leria a conta errada, ou recusaria)" '"shared", "data", "claude_pool_current_account.json"' '"shared", "data", "pool.json"'
  # ---- ga-w7qwl1.2.4: a marca .stop do provider, o agente do domínio gráfico (f) e as duas sessões (g)
  mutant e2e ok,stalestop "a limpeza deixa as marcas .stop do provider em run/" 'if not re.fullmatch(C["stop_rx"], m):' 'if True:'
  mutant e2e stalestop "a marca .stop que o provider deixou na rodada anterior não é tirada antes das pré-condições" 'if re.fullmatch(C["stop_rx"], n):' 'if False:'
  mutant e2e strayrun "qualquer .stop em run/ é tolerado, não só o de sessão de teste" 'STOP_RX = r"remote-test-remote-mbp-[0-9]{1,3}\.stop"' 'STOP_RX = r".*\.stop"'
  mutant e2e ok "o stop deixar a marca .stop passa a reprovar o MBP limpo" '[x for x in (s["run_dir"] or []) if not STOP_RE.fullmatch(x)] == [] and s["procs"] == []' 's["run_dir"] in (None, []) and s["procs"] == []'
  mutant e2e ok "(g) nunca roda" '            self.multi()
' '            pass
'
  mutant e2e gui-plisthome-unreadable "(f) olha o plist em ~/Library/LaunchAgents com lexists: erro de leitura vira \"ausente\"" 'try:
    os.lstat("%s/Library/LaunchAgents/%s.plist" % (C["home"], label))
    out["plist_home"] = True
except FileNotFoundError:
    out["plist_home"] = False
except OSError:
    out["plist_home"] = None
' 'out["plist_home"] = os.path.lexists("%s/Library/LaunchAgents/%s.plist" % (C["home"], label))
'
  mutant e2e multi-serverdies,multi-agentleak "(g) não confere o estado depois de parar a 1ª" 'names2 == {b} and run_b == "true" and s2.get("labels", {}).get(lb) == 0 and absent(s2.get("labels", {}).get(la)),' 'True,'
  mutant e2e gui-nores,gui-badres,gui-notloaded,gui-plisthome "(f) passa sem conferir o agente" 'ok = g.get("loaded_rc") == 0 and g.get("res") == "ok" and g.get("plist_run") is True and g.get("plist_home") is False' 'ok = True'
  mutant e2e multi-tmuxbad "tmux que não responde vira \"nenhuma sessão\" em (g)" '        return set()
    return None


def new_run() -> str:' '        return set()
    return set()


def new_run() -> str:'
  mutant e2e multi-athosback,multi-gatebad "(g) que não pôde ser medida (Athos voltou / gate ilegível) não marca a prova como interrompida" '            self.interrupted = True
            self.say(f"(g) não rodou: {e}")' '            self.say(f"(g) não rodou: {e}")'
  mutant e2e multi-athosback,multi-gatebad "go() ignora a interrupção descoberta dentro de finish()" '            code = code or 4' '            code = code'
  mutant e2e multi-gatehang "o gate que não responde antes do (g) deixa a exceção escapar de multi()" '        except (OSError, subprocess.SubprocessError) as e:  # o gate não respondeu (prazo, ssh)' '        except ZeroDivisionError as e:  # o gate não respondeu (prazo, ssh)'
  mutant e2e multi-gatehang "o gate que não responde antes do (g) vira \"passou\" (nenhuma prova registrada)" '            self.check("(g) 2 sessões abertas, parar a 1ª, a 2ª vive: o gate do MBP não respondeu antes de abrir as sessões leves", False,' '            self.check("(g) 2 sessões abertas, parar a 1ª, a 2ª vive: o gate do MBP não respondeu antes de abrir as sessões leves", True,'
  mutant e2e sigterm "SIGTERM não marca a prova como interrompida (as sessões leves de (g) abrem depois do pedido para parar)" '        except KeyboardInterrupt:  # SIGTERM/Ctrl-C' '        except ZeroDivisionError:  # SIGTERM/Ctrl-C'
  mutant unit cleanmarks "CLEAN para o laço das marcas na primeira que sumiu entre o listdir e o unlink" '    except FileNotFoundError:
        pass
    except OSError as e:
        res.setdefault("errors", []).append("run/%s: %s" % (m, e.strerror))' '    except FileNotFoundError:
        break
    except OSError as e:
        res.setdefault("errors", []).append("run/%s: %s" % (m, e.strerror))'
  mutant unit cleanmarks "CLEAN engole a marca que não dá para apagar (\"não consegui limpar\" virando \"limpo\")" '        res.setdefault("errors", []).append("run/%s: %s" % (m, e.strerror))' '        pass'
  mutant install inst-stalestop "o install --apply não tira a marca .stop antes da troca (o verify do bundle novo a acusa)" '    if not pr.clear_markers():  # a troca leva run/ junto' '    if False:  # a troca leva run/ junto'
  mutant install inst-stalestop "o install --apply tira QUALQUER .stop de run/, não só o padrão das sessões de teste" 'STOP_RX = r"remote-test-remote-mbp-[0-9]{1,3}\.stop"' 'STOP_RX = r".*\.stop"'
  mutant e2e markfail "clear_markers que falha deixa a prova seguir (\"não consegui limpar\" virando \"limpo\")" '            return False
        if m["removed"]:' '            return True
        if m["removed"]:'
  mutant e2e ok "o clone traz blobs" '"--no-checkout", "--depth", "1", "--filter=blob:none", ' '"--no-checkout", "--depth", "1", '
  mutant e2e evilpush "o hook de pre-push deixa passar qualquer ref" '[ "$rref" = "refs/heads/worker/%s" ] ||' 'true ||'
  mutant e2e shamismatch "o sha do origin não é comparado" 'bool(sha) and got == sha and g["remote_sha"] == sha,' 'bool(got),'
  mutant e2e wrongcontent "o conteúdo do arquivo no mini não é conferido" 'and bool(want) and blob == want,' 'and True,'
  mutant e2e nocomment "o comentário da bead não é conferido" 'and self.run in c.stdout.decode("utf-8", "replace")' 'and True'
  mutant e2e nogchooks "os hooks gc não precisam ter disparado" 'bool(prime) and any("nudge drain" in r["cmd"] for r in ups)' 'True'
  mutant e2e badline "linha ilegível da transcrição não conta" ' and unreadable == 0' ''
  mutant e2e nowatch "o vigia que não rebaixa passa" 'ok, rows, why = judge_tree(rows0, last.get("rows") or [], t0["watcher"])' 'ok, rows, why = True, [], ""'
  mutant e2e killcore "sessão morta pelo vigia passa" 'and bool(core) and not gone,' 'and True,'
  mutant e2e nonudgeanswer "a resposta ao nudge não é conferida" '(rodou o comando pedido)", NMARK in seen)' '(rodou o comando pedido)", True)'
  mutant e2e leavesession "o (a) não olha se a sessão ainda existe" 'clean = (tmux_state(s) == "livre" and ' 'clean = ('
  mutant e2e ok,leavesocket "o (a) volta a exigir que o arquivo do socket suma" 'clean = (tmux_state(s) == "livre" and ' 'clean = (tmux_state(s) == "livre" and not s["tmux_socket"] and '
  mutant e2e ok,leavesocket "a limpeza não remove o socket que a prova criou" 'if C["socket_new"] and os.path.exists(sock):' 'if False:'
  mutant e2e livesocket "sessão aberta no socket do provider não impede a prova" '        if ts == "aberta":' '        if False:'
  mutant e2e stalesocket "o antes/depois acusa o socket que já existia" '(post["tmux_socket"] and not pre["tmux_socket"])' 'post["tmux_socket"]'
  mutant e2e leavefile "o arquivo do lançador sobrando não conta" '[x for x in (s["run_dir"] or []) if not STOP_RE.fullmatch(x)] == [] and s["procs"] == [])' 's["procs"] == [])'
  mutant e2e leaveproc "processo sobrando não conta" ' and s["procs"] == [])' ')'
  mutant e2e foreignwatch "vigia de OUTRO home conta como sobra deste MBP" '("PRESENCE_LIB_ONLY" in f[1] and home.rstrip("/") + "/" in f[1])' '"PRESENCE_LIB_ONLY" in f[1]'
  mutant e2e psfail "ps do censo com rc != 0 e sem saída vira \"nenhum processo\"" 'if r.returncode != 0 or not any(f[0].isdigit() for f in rows):' 'if False:'
  mutant e2e psempty "ps do censo vazio (rc 0, nenhuma linha) vira \"nenhum processo\"" 'if r.returncode != 0 or not any(f[0].isdigit() for f in rows):' 'if r.returncode != 0:'
  mutant unit sweepb64 "SWEEP não decodifica os campos *_b64" '            if key.endswith("_b64"):' '            if False:'
  mutant unit sweepb64 "SWEEP não decodifica o cmd rs1" '            elif key == "cmd" and isinstance(v, str) and v.startswith("rs1 "):' '            elif False:'
  mutant unit sweepb64 "SWEEP perde o que não decodificou" '            unv += badb' '            pass'
  mutant unit sweepb64 "SWEEP dá limpo para o JSON que não abre" 'return got, ["%s (tem campo em base64 mas o JSON não abre)" % p]' 'return got, bad'
  mutant unit sweepb64 "SWEEP procura base64 também em arquivo que não é JSON" 'if not data.lstrip().startswith(("{", "[")) or not any(m in data for m in B64_MARK):' 'if not any(m in data for m in B64_MARK):'
  mutant unit sweeppy "arquivo grande demais some da varredura" 'unv.append(p + " (>3MB)")' 'pass'
  mutant unit sweeppy "arquivo que não abre some da varredura" '                unv.append(p)' '                pass'
  mutant unit sweeppy "erro ao descer na pasta some da varredura" 'e.errno == errno.ENOENT or unv.append(e.filename)' 'True'
  mutant unit sweeppy "varredura vazia passa" 'if not scanned:' 'if False:'
  mutant unit sweeppy "o manifest do bundle dispensa TODOS os padrões" 'x.pattern not in C.get("skip", {}).get(p, [])' 'p not in C.get("skip", {})'
  mutant e2e ok "a varredura reprova o manifest do bundle (campo token do hook)" '"skip": {f"{BUNDLE}/manifest.json": [SECRET_KV]}})' '"skip": {}})'
  mutant e2e snapfail "estado ilegível depois da limpeza passa em branco" 'else self.check("(c)(d) varredura depois: li o estado do MBP", False, post["_erro"])' 'else None'
  mutant e2e bigfile "o veredito ignora o que não deu para ler" ' and not sw["unverified"], f"' ', f"'
  mutant e2e secret "a varredura não olha segredo" '"_erro" not in sw and not sw["hits"] and not sw["forbidden"]' '"_erro" not in sw and not sw["forbidden"]'
  mutant e2e sshkey "a comparação antes/depois ignora ~/.ssh e credenciais" 'for k in ("ssh_dir", "creds", "links", "client_conf", "shim_sha"):' 'for k in ("links", "client_conf", "shim_sha"):'
  mutant e2e dialog "o diálogo é ignorado" '            if any(d in seen for d in DIALOGS):' '            if False:'
  mutant e2e ok "a sessão não é parada no fim" $'        if self.started:\n            try:' $'        if False:\n            try:'
  mutant e2e swappause "a pausa é removida sem conferir de quem é" 'self.rpy(PAUSE_PY, {"pause": PAUSE, "mark": f"origem=mbp-proof:{self.run}", "mode": "off"})' 'self.rpy(PAUSE_PY, {"pause": PAUSE, "mark": "origem=", "mode": "off"})'
  mutant e2e lostpause "resposta perdida do \"ligar a pausa\" vira \"não criei nada\"" 'self.paused_by_us = "_erro" in p or bool(p.get("ok"))' 'self.paused_by_us = bool(p.get("ok"))'
  mutant e2e shadow "um gc real escondendo o atalho passa" '        if shadow:' '        if False:'
  mutant e2e badjson "~/.claude.json ilegível passa" '        if not s["claude_json"]["ok"]:' '        if False:'
  mutant e2e badclaudejson "~/.claude.json ilegível depois da limpeza passa por limpo" ' or not post["claude_json"]["ok"]' ''
  mutant unit judgeblobs "judge_blobs aceita qualquer nome" '        elif not allowed.intersection(paths):' '        elif False:'
  mutant unit judgeblobs "judge_blobs aceita blob sem nome" '        if not paths:
            bad.append(f"{b['"'"'oid'"'"'][:12]} sem nome na árvore do HEAD")' '        if not paths:
            pass'
  mutant unit,e2e judgeblobs,gitblobs,gittree "judge_blobs lê a lista que não veio como \"nenhum blob\"" '        return False, "não consegui listar os blobs do clone com o nome (git cat-file/ls-tree falhou)"' '        return True, "sem lista"'
  mutant unit judgeblobs "qualquer arquivo de mbp-proof/ vale, não só o desta rodada" '    allowed = {f"mbp-proof/{run}.txt", *CLONE_ROOT_BLOBS}' '    allowed = {*CLONE_ROOT_BLOBS, *[x for b in blobs for x in b["paths"] if x.startswith("mbp-proof/")]}'
  mutant e2e gittree "o GITSEE segue sem a árvore (ls-tree que falhou)" '    if objs is None or tree is None:' '    if objs is None:'
  mutant e2e blobdata,blobstray "o (d) volta a contar blobs (<= 3) em vez de nomear" '        bok, bwhy = judge_blobs(g.get("blob_names"), self.run)' '        bok, bwhy = (g["blobs"] in (0, 1, 2, 3)), "contagem"'
  mutant unit cleanzcomp "CLEAN apaga qualquer arquivo do zdot/ que não estava antes (sem o padrão do cache)" '        if not re.fullmatch(C["zcomp_rx"], n) or "zdot/" + n in pz:' '        if "zdot/" + n in pz:'
  mutant unit cleanzcomp "CLEAN apaga o cache do zsh que JÁ estava antes" '        if not re.fullmatch(C["zcomp_rx"], n) or "zdot/" + n in pz:' '        if not re.fullmatch(C["zcomp_rx"], n):'
  mutant unit,e2e cleanzcomp,zlink "CLEAN apaga link/pasta com nome de cache" '        if os.path.islink(zp) or not os.path.isfile(zp):' '        if False:'
  mutant unit cleanzcomp "CLEAN sem a lista do antes apaga tudo que parece cache" 'pz = C.get("pre_zcomp")' 'pz = C.get("pre_zcomp") or []'
  mutant unit prezcomp "pre_zcomp lê varredura truncada como \"o que havia\"" '    if not isinstance(b, dict) or b.get("truncated") or not isinstance(b.get("files"), dict):' '    if not isinstance(b, dict) or not isinstance(b.get("files"), dict):'
  mutant e2e ok "a limpeza da prova não recebe o que havia antes (o cache do zsh fica no bundle)" '"zcomp_rx": ZCOMP_RX, "pre_zcomp": pre_zcomp(self.pre), ' '"zcomp_rx": ZCOMP_RX, '
  mutant e2e ok,zlink "a remoção do cache do zsh no bundle sai calada (sem a linha própria)" '            if zr or ze:  # linha própria' '            if False:  # linha própria'
  mutant e2e zextra,zbundle "a varredura final não compara o bundle" '        for k in ("bundle", "shimbin"):' '        for k in ("shimbin",):'
  mutant e2e gitblobs,gitstatus "git que falha vira saída vazia (status limpo, 0 blobs)" 'return r.stdout.strip() if r.returncode == 0 else None' 'return r.stdout.strip()'
  mutant e2e gitblobs "o clone lê git que falhou como 0 blobs" ' if objs.returncode == 0 else None,' ','
  mutant e2e githead "git rev-parse que falha deixa a prova começar" 'ok=head.returncode == 0 and len(head.stdout.strip()) == 40,' 'ok=True,'
  mutant e2e psnice "nice ilegível da sessão vira 0" 'rows.append(dict(row, ni=int(row["ni"]), pri=int(row["pri"])))' 'rows.append(dict(row, ni=0, pri=0))'
  mutant e2e snapwalk "os.walk engole o erro de listagem" 'os.walk(root, followlinks=False, onerror=lambda e: sys.exit("não consegui listar " + str(e.filename)))' 'os.walk(root, followlinks=False)'
  mutant unit hostblock "o bloco do host perde o session_env" ' "session_env": {"path": SESSION_PATH, "claude": CLAUDE_BIN},' ''
  mutant unit startreq "o prompt perde o passo 1 de medição" '1. (a measurement: copy this command exactly) {measure}' '1. true'
  mutant unit verdict-bad "veredito aceita medição sem linhas" 'if set(cmdv) != want or rc is None or pathv is None:' 'if False:'
  mutant unit verdict-bad "veredito aceita saída que não é texto" 'if not isinstance(out, str):' 'if False:'
  mutant unit verdict-bad "veredito não exige o marcador de fim" 'lines.index(f"MEASEND-{run}")' 'len(lines)'
  mutant unit verdict-tool "veredito não confere bd, gc e gate-done" 'if cmdv[t] != f"{shimbin}/{t}" or typea.get(t) != f"{t} is {shimbin}/{t}"]' 'if False]'
  mutant unit verdict-tool "veredito só olha o command -v (função/alias passam)" ' or typea.get(t) != f"{t} is {shimbin}/{t}"]' ']'
  mutant unit verdict-tool "veredito olha a última linha do type -a em vez da primeira" 'typea.setdefault(w[1], l.split(None, 1)[1].strip())' 'typea[w[1]] = l.split(None, 1)[1].strip()'
  mutant unit verdict-dolt "veredito aceita dolt alcançável" 'if not (refused or (cmdv["dolt"] == "" and rc == 127)):' 'if False:'
  mutant unit verdict-dolt "veredito aceita link do dolt que não recusa" '== f"dolt is {shimbin}/dolt" and rc == 77' '== f"dolt is {shimbin}/dolt"'
  mutant unit verdict-path "veredito não olha onde o atalho está no PATH" 'if dirs[0] != shimbin or {home + "/.local/bin", home + "/go/bin"} & set(dirs):' 'if {home + "/.local/bin", home + "/go/bin"} & set(dirs):'
  mutant unit verdict-path "veredito aceita ~/.local/bin e ~/go/bin no PATH" 'if dirs[0] != shimbin or {home + "/.local/bin", home + "/go/bin"} & set(dirs):' 'if dirs[0] != shimbin:'
  mutant e2e userbd-start "um bd do usuário volta a barrar o início" 'if n == "gc" and p and' 'if p and'
  mutant e2e noclaude "o claude fora do caminho absoluto passa" 'if not s["claude_ok"]:' 'if False:'
  mutant e2e nozdot "o bundle sem o ambiente limpo passa" 'if s["session_path"] != SESSION_PATH:' 'if False:'
  mutant e2e meas-userbd,meas-fnbd,meas-realdolt,meas-pathhome,meas-pathfirst,meas-none "a medição de dentro da sessão não decide" 'ok, why = resolution_verdict(out, self.run, SHIMBIN, MHOME)' 'ok, why = True, "x"'
  mutant e2e meas-altered "o comando alterado pelo modelo vale" 'if x["cmd"].strip() == want and ' 'if '
  mutant e2e startdiag "start recusado sem o texto da recusa no log" '        if not ok:
            self.refusal("start pelo provider", p)
' '        if not ok:
            pass
'
  mutant e2e startdiag "recusa cortada em 300 caracteres (o diag some)" 'for ln in (txt[:REFUSAL_MAX].splitlines()' 'for ln in (txt[:300].splitlines()'
  mutant e2e startdiag "recusa sem redação de segredo" 'txt = redact(self.out(p))' 'txt = self.out(p)'
  mutant e2e startdiag "redação sem os padrões de token" '    for rx in SECRET_RX:
        text = re.sub(rx, "<REDIGIDO>", text)
    return text' '    return text'
  mutant e2e multi-startdiag2 "(g) recusado sem o texto da recusa no log" '                    self.refusal(f"(g) start da sessão leve {n}", p)
' '                    pass
'
  mutant e2e meas-cutout "a saída cortada vale" ' and f"MEASEND-{self.run}" in x["out"]]' ']'
  mutant e2e meas-contentlist "resultado que não é texto vale" 'isinstance(x["out"], str) and ' ''
  mutant e2e meas-none "sem medição vira texto vazio" 'out = calls[-1]["out"] if calls else None' 'out = calls[-1]["out"] if calls else ""'
  mutant e2e ok "a leitura da transcrição aceita linhas que não são da conversa" 'if o.get("type") in ("assistant", "user") else None' 'if True else None'
  mutant install inst-ok "o install esquece o --session-path" '"--session-path", ":".join(SESSION_PATH),' ''
  mutant install inst-ok "o install esquece o --refuse-dolt" ' --refuse-dolt --apply' ' --apply'
  echo "== final: $((n-fails))/$n ok, $skipped sem rodar =="
}
[ "$fails" = 0 ]
