#!/usr/bin/env bash
# gc-session-ssh.claude-trust.selftest.sh — ga-oonv3sa: a TRAVA DE TESTE do bug «o revisor do gate no MBP morre na largada com rc 1». Hermético: ssh falso que roda aqui, tmux de mktemp, host e clone são fixtures.
#
# Contents
#   O bug · Casos · Variáveis
#
# O BUG (MEDIDO com o claude REAL 2.1.302, o argv do start real do provider, HOME isolado, token falso, API numa porta morta): numa pasta cuja confiança não está gravada em ~/.claude.json o claude abre no diálogo
#   «Quick safety check», com «No, exit» PRÉ-SELECIONADO; um Enter (o que o motor manda ao «dispensar os diálogos de startup», gascity #5796) sai com rc 1 e o servidor tmux some («no server running», o texto do log
#   do supervisor). O Hetzner nunca vê o diálogo porque o preparo do start grava a confiança; o MBP (`presence_gate`) tem o preparo DESLIGADO de propósito (nada pessoal do Athos é tocado), então toda sessão real
#   nasce no diálogo. Um worktree LINKADO herda a confiança da chave do common dir do clone (<home>/gt-remote/git/<rig>/repo.git): UMA chave por clone, a mesma que o claude grava quando um humano aceita o diálogo.
# O QUE O PROVIDER PASSA A FAZER (host SEM preparo, sessão de worktree gerenciado cujo comando roda o claude), chave `claude_trust` do host: "check" (PADRÃO) recusa o start dizendo o motivo se nem o worktree nem o clone
#   estão confiados; "seed" grava a chave do clone (troca atômica, resto do arquivo e modo mantidos) e abre; "off" é o de antes. Host COM preparo (o servidor) não muda.
# CASOS: 2 controles que passam hoje (premissa: sem confiança o Enter do motor mata a sessão; com confiança ela sobrevive) e os que falham hoje (padrão recusa e não deixa nada; seed grava a chave do clone, a sessão
#   sobrevive ao Enter e a 2ª sessão não ganha chave nova).
# VARIÁVEIS: GCSSH_UNDER_TEST (o gc-session-ssh a testar; padrão o irmão deste arquivo).
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"
P="${GCSSH_UNDER_TEST:-$HERE/gc-session-ssh}"
for v in $(env | sed -n 's/^\(GC_[A-Za-z0-9_]*\)=.*/\1/p') TMUX TMUX_PANE GIT_AUTHOR_NAME GIT_AUTHOR_EMAIL GIT_COMMITTER_NAME GIT_COMMITTER_EMAIL ANTHROPIC_API_KEY ANTHROPIC_BASE_URL CLAUDE_CODE_OAUTH_TOKEN; do unset "$v"; done
T=$(mktemp -d /tmp/gcs.XXXXXX) && [ -n "$T" ] && [ -d "$T" ] && T=$(cd "$T" && pwd -P) || { echo "mktemp falhou: sem diretório de trabalho" >&2; exit 2; }  # curto: o caminho do socket do tmux tem limite de ~100 caracteres
SOCK="gct$$"; export TMUX_TMPDIR="$T/tmux"; mkdir -p "$TMUX_TMPDIR" "$T/bin" "$T/home" "$T/state"
RR="$T/remote/bundle"; RH="$T/remote/home"; CITY=/Users/test/gt/.city; GR="$RH/gt-remote/git"; REPO="$GR/gascity/repo.git"; CJ="$RH/.claude.json"; mkdir -p "$RR" "$RH"
cleanup() { trap '' TERM INT HUP; tmux -L "$SOCK" kill-server 2>/dev/null; chmod -R u+rwX "$T" 2>/dev/null; find "$T" -mindepth 1 -delete 2>/dev/null; rmdir "$T" 2>/dev/null; }
trap cleanup EXIT; trap 'exit 143' TERM; trap 'exit 130' INT; trap 'exit 129' HUP
fails=0; n=0
ok() { n=$((n+1)); [ "$1" = 0 ] || { fails=$((fails+1)); echo "FAIL claude-trust: $2"; }; }

cat > "$T/bin/ssh" <<'EOF'
#!/bin/sh
while [ $# -gt 0 ]; do case "$1" in -o) shift 2;; -*) shift;; *) break;; esac; done
shift; sh -c "$*"
EOF
# o claude falso com a regra MEDIDA: sem confiança gravada (worktree ou common dir do clone) → tela do diálogo, Enter sai com 1; com confiança → segue de pé
cat > "$T/bin/claude" <<'EOF'
#!/bin/sh
w=$(pwd -P); c=$(cd "$(git rev-parse --git-common-dir)" && pwd -P)
if python3 -I -c 'import json,sys
p=json.load(open(sys.argv[1])).get("projects") or {}
sys.exit(0 if any(isinstance(p.get(k),dict) and p[k].get("hasTrustDialogAccepted") is True for k in sys.argv[2:]) else 1)' "$GC_FAKE_CLAUDE_JSON" "$w" "$c"; then exec sleep 600; fi
printf 'Quick safety check: Is this a project you created or one you trust?\n> No, exit\n  Yes, I trust this folder\n'
read -r _enter; exit 1
EOF
cat > "$T/bin/hetzner-remote-git.sh" <<'EOF'
#!/bin/sh
[ "${1:-}" = wt-add ] || exit 2
git -C "$GT_REMOTE_GIT/$2/repo.git" worktree add -q -b "worker/$3" "$GT_REMOTE_GIT/$2/wt/$3" refs/remotes/origin/main >&2 || exit 3
echo "{\"bead\":\"$3\",\"pull\":\"ok\"}"
EOF
chmod +x "$T/bin/ssh" "$T/bin/claude" "$T/bin/hetzner-remote-git.sh"; mkdir -p "$RH/gt-remote/bin"; cp "$T/bin/hetzner-remote-git.sh" "$RH/gt-remote/bin/"

mkclone() {  # o clone BARE do servidor com 1 commit e a ref de onde o wt-add parte; ~/.claude.json do host com a conta e um projeto alheio; sem worktree nenhum
  tmux -L "$SOCK" kill-server 2>/dev/null; find "$GR" -mindepth 1 -delete 2>/dev/null; mkdir -p "$GR/gascity" "$T/seed"; find "$T/seed" -mindepth 1 -delete 2>/dev/null
  git init -q "$T/seed/s" && git -C "$T/seed/s" -c user.name=seed -c user.email=seed@x commit -q --allow-empty -m seed && git clone -q --bare "$T/seed/s" "$REPO"
  git -C "$REPO" update-ref refs/remotes/origin/main "$(git -C "$REPO" rev-parse HEAD)"
  printf '{"userID":"u-123","projects":{"/alheio":{"hasTrustDialogAccepted":false,"keep":1}}}' > "$CJ"; chmod 600 "$CJ"
}
cfg() {  # cfg [EXTRA-JSON-do-host] → host a: servidor SEM preparo (o caso do MBP), papel dog → rig gascity, sessão real liberada
  jq -n --argjson x "${1:-{\}}" --arg rr "$RR" --arg rh "$RH" --arg s "$SOCK" '{default_host:"a",hosts:{a:({ssh:"fakehost",cap:4,remote_root:$rr,remote_home:$rh,socket:$s,mini_home:"/Users/test",timeout:60,start_timeout:60,
    real_sessions_released_by:"selftest",worktree_prepare:false,worktree_rigs:{dog:"gascity"},list_cache_s:0}+$x)}}' > "$T/cfg.json"
}
pv() { env HOME="$T/home" PATH="$T/bin:$PATH" GC_SSH_CONFIG="$T/cfg.json" GC_SSH_BIN="$T/bin/ssh" GC_EXEC_STATE_DIR="$T/state" "$P" "$@" >"$T/out" 2>"$T/err"; RC=$?; }
req() { jq -n --arg c "$CITY/.gc/agents/dog" --arg j "$CJ" '{work_dir:$c, command:"claude --dangerously-skip-permissions", env:{GC_CITY:"'"$CITY"'", GC_AGENT:"dog-1", GC_FAKE_CLAUDE_JSON:$j}}'; }
alive() { pv is-running "$1" </dev/null; [ "$RC" = 0 ] && [ "$(cat "$T/out")" = true ]; }
dead() { pv is-running "$1" </dev/null; [ "$RC" = 0 ] && [ "$(cat "$T/out")" = false ]; }  # «morreu» só vale com o host RESPONDENDO false: erro do is-running não é sessão morta
engine_enter() { pv send-keys "$1" Enter </dev/null; sleep 2; }  # o que o motor faz ao «dispensar os diálogos de startup»: um Enter
mkdir -p "$RH/.claude/hooks"; cp "$HERE/remote-clone-guard.py" "$RH/.claude/hooks/remote-clone-guard.py"  # o guarda de clone que a sessão REAL exige no host (camada home)
jq -n --arg c "python3 -I $RH/.claude/hooks/remote-clone-guard.py || exit 2" '{hooks:{PreToolUse:[{matcher:"Bash",hooks:[{type:"command",command:$c}]},{matcher:"Edit|Write|MultiEdit|NotebookEdit",hooks:[{type:"command",command:$c}]}]}}' > "$RH/.claude/settings.json"

# controle 1 (a premissa do bug): confiança de fora, host `off`: a sessão abre e o Enter do motor a mata
mkclone; cfg '{"claude_trust":"off"}'; pv start dog-remote-c1 < <(req); rc=$RC; r=1
[ "$rc" = 0 ] && { engine_enter dog-remote-c1; dead dog-remote-c1 && r=0; }; ok $r "controle: sem confiança gravada o Enter do motor mata a sessão (start rc=$rc)"
# controle 2: clone já confiado à mão: a sessão sobrevive ao Enter
mkclone; jq --arg k "$REPO" '.projects[$k]={"hasTrustDialogAccepted":true}' "$CJ" > "$T/cj" && cat "$T/cj" > "$CJ"; cfg; pv start dog-remote-c2 < <(req); rc=$RC
[ "$rc" = 0 ] && engine_enter dog-remote-c2; alive dog-remote-c2; ok $? "controle: com o clone confiado a sessão sobrevive ao Enter (start rc=$rc)"
# padrão (sem a chave): clone sem confiança → recusa, e não deixa nada
mkclone; cfg; cp "$CJ" "$T/cj.before"; pv start dog-remote-d1 < <(req); rc=$RC
[ "$rc" = 1 ] && grep -qF claude_trust "$T/err"; ok $? "padrão: clone sem confiança recusa o start dizendo claude_trust (rc=$rc)"
[ "$(tmux -L "$SOCK" list-sessions 2>/dev/null | grep -c dog-remote-d1)" = 0 ] && [ ! -e "$RR/run/dog-remote-d1.sh" ] && [ ! -e "$GR/gascity/wt/dog-remote-d1" ]; ok $? "padrão: ...e nada fica (sem sessão, sem lançador, sem worktree)"
# seed: grava a chave do clone, a sessão sobrevive, e a 2ª sessão não ganha chave
mkclone; cfg '{"claude_trust":"seed"}'; pv start dog-remote-s1 < <(req); rc=$RC
jq -e --arg k "$REPO" '.projects[$k].hasTrustDialogAccepted == true and .userID == "u-123"' "$CJ" >/dev/null 2>&1; ok $? "seed: grava a chave do common dir do clone e preserva o resto do arquivo (start rc=$rc)"
[ "$rc" = 0 ] && engine_enter dog-remote-s1; alive dog-remote-s1; ok $? "seed: ...e a sessão sobrevive ao Enter do motor"
pv start dog-remote-s2 < <(req); rc=$RC; [ "$rc" = 0 ] && engine_enter dog-remote-s2
[ "$(jq '.projects | length' "$CJ" 2>/dev/null)" = 2 ] && alive dog-remote-s2; ok $? "seed: ...a 2ª sessão do mesmo clone não ganha chave nova (uma por clone, não uma por sessão) e também sobrevive (rc=$rc)"
echo "claude-trust: $n casos, $fails falharam"
[ "$fails" = 0 ]
