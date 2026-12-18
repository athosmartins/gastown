#!/usr/bin/env bash
# gc-session-ssh-snap.selftest.sh (ga-9m8pn3b.1) — o snapshot de ATIVIDADE (lr/act.json) do get-last-activity: as guardas que o grupo `snap` de gc-session-ssh.selftest.sh
# não pega sozinho (aquele arquivo está travado pelo repro-lock; casos novos moram aqui). Hermético: ssh falso que roda o comando aqui, tmux num TMUX_TMPDIR de mktemp, config de fixture.
#
# Contents
#   Casos · Mutantes · Variáveis
#
# CASOS  start e stop APAGAM o act.json (o arquivo some, não só "a geração mudou") · act.json de OUTRA geração, de forma errada (act não-objeto, valor não inteiro, sem ts) ou do futuro
#   não é servido: pergunta ao host · resposta lida ANTES de um start, que só chega depois dele, não é guardada · tmux sem acesso não deixa act.json (erro nunca é guardado como "vazio").
# MUTANTES  (GCSNAP_MUTANTS=1 roda os mutantes de cópia do provider; cada um tem que reprovar este arquivo) — o provider em teste é o irmão deste arquivo (GCSSH_UNDER_TEST troca).
# VARIÁVEIS  GCSSH_UNDER_TEST (provider a testar) · GCSNAP_MUTANT (interna: rodada de mutante, imprime só RESULT)
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"
P="${GCSSH_UNDER_TEST:-$HERE/gc-session-ssh}"
for v in $(env | sed -n 's/^\(GC_[A-Za-z0-9_]*\)=.*/\1/p') TMUX TMUX_PANE; do unset "$v"; done
T=$(mktemp -d /tmp/gcsn.XXXXXX) && [ -n "$T" ] && [ -d "$T" ] && T=$(cd "$T" && pwd -P) || { echo "mktemp falhou: sem diretório de trabalho" >&2; exit 2; }; SOCK="gcn$$"
export TMUX_TMPDIR="$T/tmux"; mkdir -p "$TMUX_TMPDIR" "$T/bin" "$T/home" "$T/remote/home" "$T/state"
cleanup() { trap '' TERM INT HUP; tmux -L "$SOCK" kill-server 2>/dev/null; chmod -R u+rwX "$T" 2>/dev/null; find "$T" -mindepth 1 -delete 2>/dev/null; rmdir "$T" 2>/dev/null; }
trap cleanup EXIT; trap 'exit 143' TERM; trap 'exit 130' INT; trap 'exit 129' HUP
n=0; fails=0
ok() { n=$((n+1)); if [ "$1" = 0 ]; then echo "ok   $2"; else echo "FAIL $2"; fails=$((fails+1)); fi; }
RR="$T/remote/gt-remote/bundle"; RH="$T/remote/home"; CITY=/Users/test/gt/.city; LR="$T/state/a/lr"; A="$LR/act.json"
cat > "$T/bin/ssh" <<'XEOF'
#!/bin/sh
[ -z "${FAKE_SSH_LOG:-}" ] || printf '%s\n' "ssh $*" >> "$FAKE_SSH_LOG"
while [ $# -gt 0 ]; do case "$1" in -o) shift 2;; -*) shift;; *) break;; esac; done
shift
sh -c "$*"; rc=$?
[ -z "${FAKE_SSH_AFTER_MARK:-}" ] || : > "$FAKE_SSH_AFTER_MARK"
[ -z "${FAKE_SSH_DELAY_AFTER:-}" ] || sleep "$FAKE_SSH_DELAY_AFTER"
exit $rc
XEOF
chmod +x "$T/bin/ssh"
jq -n --arg rr "$RR" --arg rh "$RH" --arg s "$SOCK" '{default_host:"a", hosts:{a:{ssh:"fakehost",cap:6,remote_root:$rr,remote_home:$rh,socket:$s,mini_home:"/Users/test",timeout:25,start_timeout:25,real_sessions_released_by:"selftest",worktree_prepare:false,list_cache_s:30}}}' > "$T/cfg.json"
pv() { env HOME="$T/home" GC_SSH_HOST=a GC_SSH_CONFIG="$T/cfg.json" GC_SSH_BIN="$T/bin/ssh" GC_EXEC_STATE_DIR="$T/state" FAKE_SSH_LOG="$T/ssh.log" "$P" "$@" >"$T/out" 2>"$T/err"; RC=$?; }
req() { jq -n --arg c cat --arg w "$CITY/.gc/agents/dog" '{work_dir:$w, command:$c, env:{GC_CITY:"'"$CITY"'", GC_AGENT:"dog-1", GC_DIR:($w)}}'; }
calls() { wc -l < "$T/ssh.log" | tr -d ' '; }
fresh() { : > "$T/ssh.log"; }
has() { grep -qF -- "$2" "$1" 2>/dev/null; }
iso() { [ -s "$T/out" ] && grep -qE '^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9:]{8}Z$' "$T/out"; }
warm() { rm -f "$A"; pv get-last-activity remote-test-sn1 </dev/null; [ $RC = 0 ] && [ -s "$A" ]; }  # uma resposta do host guardada em act.json
tamper() { jq "$1" "$A" > "$A.x" && mv "$A.x" "$A"; }
: > "$T/ssh.log"

pv start remote-test-sn1 < <(req); ok $RC "snap2: (preparo) uma sessão aberta (rc=$RC $(head -c 120 "$T/err"))"
warm; ok $? "snap2: a resposta do host fica guardada em lr/act.json"
fresh; pv get-last-activity remote-test-sn1 </dev/null; iso && [ "$(calls)" = 0 ]; ok $? "snap2: a 2ª pergunta vem do arquivo, sem ssh e com carimbo ISO"
# --- start e stop apagam o ARQUIVO (a geração sozinha esconderia o snapshot velho, mas ele não pode ficar lá para ser lido se a geração falhar) ---
pv start remote-test-sn2 < <(req); [ $RC = 0 ] && [ ! -e "$A" ]; ok $? "snap2: o start apaga o act.json (rc=$RC)"
warm; pv stop remote-test-sn2 </dev/null; [ $RC = 0 ] && [ ! -e "$A" ]; ok $? "snap2: o stop apaga o act.json (rc=$RC)"
# --- o que está no arquivo tem que valer: geração, forma e relógio ---
warm; tamper '.gen="outra"'; fresh; pv get-last-activity remote-test-sn1 </dev/null; iso && [ "$(calls)" = 1 ]; ok $? "snap2: act.json de OUTRA geração não é servido: pergunta ao host (1 ssh)"
for bad in '.act="x"' '.act=[1]' '.act=null' '.act["remote-test-sn1"]="agora"' '.act["remote-test-sn1"]=1.5' '.act["remote-test-sn1"]=true' 'del(.ts)' '.ts="agora"' 'del(.act)'; do
  warm; tamper "$bad" 2>/dev/null; fresh; pv get-last-activity remote-test-sn1 </dev/null; iso && [ "$(calls)" = 1 ]; ok $? "snap2: act.json com forma errada ($bad) pergunta ao host em vez de servir (rc=$RC)"
done
warm; tamper '.ts += 100000'; fresh; pv get-last-activity remote-test-sn1 </dev/null; iso && [ "$(calls)" = 1 ]; ok $? "snap2: carimbo no FUTURO (relógio que voltou) não prova frescor: pergunta ao host"
warm; tamper '.ts -= 100'; fresh; pv get-last-activity remote-test-sn1 </dev/null; iso && [ "$(calls)" = 1 ]; ok $? "snap2: act.json vencido (list_cache_s=30) pergunta ao host"
# --- corrida: resposta lida ANTES de um start, que só chega depois dele, não é guardada ---
rm -f "$A" "$T/mark" "$T/bg.out" "$T/bg.err"
( FAKE_SSH_AFTER_MARK="$T/mark" FAKE_SSH_DELAY_AFTER=3 env HOME="$T/home" GC_SSH_HOST=a GC_SSH_CONFIG="$T/cfg.json" GC_SSH_BIN="$T/bin/ssh" GC_EXEC_STATE_DIR="$T/state" FAKE_SSH_LOG="$T/bg.log" "$P" get-last-activity remote-test-sn1 </dev/null >"$T/bg.out" 2>"$T/bg.err"; echo $? > "$T/bg.rc" ) & pid=$!
i=0; while [ ! -e "$T/mark" ] && [ $i -lt 100 ]; do sleep 0.1; i=$((i+1)); done
pv start remote-test-sn3 < <(req); x=$RC; wait $pid
[ -e "$T/mark" ] && [ $x = 0 ] && [ "$(cat "$T/bg.rc" 2>/dev/null)" = 0 ] && [ ! -e "$A" ]; ok $? "snap2: resposta de atividade lida ANTES de um start que só chega depois dele não é guardada (start rc=$x, ativ. rc=$(cat "$T/bg.rc" 2>/dev/null))"
# --- erro nunca é guardado ---
if [ "$(id -u)" != 0 ]; then
  sd="$TMUX_TMPDIR/tmux-$(id -u)"; rm -f "$A"; chmod 000 "$sd"; pv get-last-activity remote-test-sn1 </dev/null; r1=$RC; chmod 700 "$sd"
  [ $r1 = 1 ] && [ ! -s "$T/out" ] && has "$T/err" 'Permission denied' && [ ! -e "$A" ]; ok $? "snap2: tmux sem acesso é ERRO e não deixa act.json (rc=$r1)"
else echo "skip snap2: root ignora chmod"; fi
for s in remote-test-sn1 remote-test-sn3; do pv stop $s </dev/null; done
echo "== $((n-fails))/$n ok =="
[ -z "${GCSNAP_MUTANT:-}" ] || echo "RESULT $fails/$n"
[ "$n" -gt 0 ] && [ "$fails" = 0 ]
