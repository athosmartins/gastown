#!/usr/bin/env bash
# machine-health-hourly.selftest.sh — hermético: ssh, claude, secret, bd, notify e o gate do MBP são stubs; o checador e o provider (gc-session-ssh) são os REAIS (ga-3gh8dx7.3)
#
# Contents
#   Casos · Controle negativo · Como rodar
#
# CASOS: host saudável sem alarme · login expirado / cota / conta sem chave / cofre fechado · versão fora e dentro da tolerância, linha que não é versão (tripla no caminho do erro, aviso do node) · última tentativa de sessão (morreu na largada, recusa de preparo, recusa de política, janela, falha já tratada, arquivo ilegível ou só com lixo, .exit ilegível/vazio/limpo) ·
#   host que dorme com o gate recusando (nem ssh; o contador de recusa seguida) · host mudo (unknown; 3 rodadas avisam; também com o provider sem veredito) · notify que falha e comentário de recuperação recusado (pendentes, repetidos) · hetzner doente (bead, notify e veto) · bead (1 por host, dedupe, lista que falha não cria, bd fora → pendente → repete) · veto (grava, continua sem medida, apaga ao curar, estado perdido) ·
#   provider (gate e start recusam `saúde:`; vencido, ilegível e futuro; sessão de teste passa; o dry-run diz o veto à parte) · a chave só vai pela entrada padrão · rodada cega avisa 1× · defeito do job vira rodada cega · state.json torto · --dry-run não escreve · instância única.
# LIMITES E CORTES (ga-bdha3f3): janela de largada (mínimo de 60 s) · prazo de 30 s do notify · padrão do vcheck · comentário na bead cortado em 600 · aviso da rodada cega aos 21601 s · events.jsonl 1 byte acima e no tamanho exato da janela de 256 KiB · largada aos 0 s, 300 s e 301 s · motivo do .exit cortado em 60, erro do ssh em 100, aviso do notify em 220 · versão de outra série ("muito atrás") · assinatura da doença (mudou o quadro, a bead é comentada de novo) · state.json com as chaves em ordem
# CONTROLE NEGATIVO: cada mutante troca UMA linha do checador ou do provider numa cópia (que tem de compilar) e o caso designado tem de reprovar; mutante vivo reprova esta bateria. Dois CONTROLES (mutação só de comentário) têm de SOBREVIVER: provam que a cópia funciona.
# COMO RODAR: bash scripts/machine-health-hourly.selftest.sh   (bash 3.2 e 5, medido no nó Linux; precisa de python3 e perl; não toca rede, home nem o claude de verdade)
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"; SUT="$HERE/machine-health-hourly.py"; PROV="$HERE/gc-session-ssh"
T=$(mktemp -d "${TMPDIR:-/tmp}/mhh.XXXXXX"); export T
trap 'find "$T" -mindepth 1 -delete 2>/dev/null; rmdir "$T" 2>/dev/null' EXIT
fails=0; n=0
ok()  { n=$((n+1)); echo "ok   $1"; }
bad() { n=$((n+1)); echo "FAIL $1"; fails=$((fails+1)); }
command -v perl >/dev/null 2>&1 && command -v python3 >/dev/null 2>&1 || { echo "perl e python3 são necessários"; exit 2; }
KEY="sk-ant-oat01-FAKEFAKEFAKEFAKEFAKE"; echo "$KEY" > "$T/key"; echo '{"current":"a@b.co"}' > "$T/pool.json"; mkdir -p "$T/bin"
OKR='{"type":"result","subtype":"success","is_error":false,"result":"OK"}'
EXPIRED='{"type":"result","subtype":"success","is_error":true,"result":"Invalid API key · Please run /login"}'
QUOTA='{"type":"result","subtype":"success","is_error":true,"result":"You'"'"'ve hit your weekly limit · resets Dec 10, 4pm (UTC)"}'
stub() { cat > "$T/bin/$1"; chmod +x "$T/bin/$1"; }
stub ssh <<'EOF'
#!/bin/bash
args=("$@"); n=${#args[@]}; dest=${args[$((n-2))]}; cmd=${args[$((n-1))]}
printf '%s\n' "$*" >> "$T/ssh.argv"; echo "$dest" >> "$T/ssh.calls"
[ "$(cat "$T/$dest.down" 2>/dev/null)" = 1 ] && { echo "ssh: connect to host $dest port 22: Connection refused$(cat "$T/$dest.downpad" 2>/dev/null)" >&2; exit 255; }
PATH="$T/$dest/bin:$PATH"; export PATH
eval "$cmd"
EOF
stub claude <<'EOF'
#!/bin/sh
d="$(cd "$(dirname "$0")/.." && pwd)"
case "$1" in --version) cat "$d/version"; exit 0;; esac
if [ "$CLAUDE_CODE_OAUTH_TOKEN" = "$(cat "$T/key")" ]; then echo match >> "$d/calls"; else echo nomatch >> "$d/calls"; fi
printf '%s\n' "$*" >> "$d/argv"; cat "$d/reply"; exit "$(cat "$d/rc")"
EOF
stub secret <<'EOF'
#!/bin/sh
case "$(cat "$T/secret.mode")" in ok) cat "$T/key";; notfound) echo "Not found" >&2; exit 4;; *) echo boom >&2; exit 1;; esac
EOF
stub bd <<'EOF'
#!/bin/sh
[ "$3" = comment ] && [ "$(cat "$T/bd.commentdown")" = 1 ] && { echo "Error: x" >&2; exit 1; }   # comentário que falha NÃO entra no log: o log só conta o que valeu
{ echo "$*" | tr '\n' ' '; echo; } >> "$T/bd.log"
[ "$(cat "$T/bd.down")" = 1 ] && { echo "Error: invalid connection" >&2; exit 1; }
case "$3" in list) [ "$(cat "$T/bd.listdown")" = 1 ] && { echo "Error: timeout" >&2; exit 1; }; cat "$T/bd.list";; create) echo ga-new1;; esac
EOF
stub notify <<'EOF'
#!/bin/sh
[ "$(cat "$T/notify.fail")" = 1 ] && { echo "$*" >> "$T/notify.failed"; exit 1; }   # notify que falha vai para outro arquivo: notify.log só conta o que saiu
echo "$*" >> "$T/notify.log"
EOF
stub mbp-gate <<'EOF'
#!/bin/sh
echo x >> "$T/mbp.gatecalls"
case "$(cat "$T/mbp.mode")" in
  free) printf 'presence=livre\npresence_why=bloqueada\npaused=0\npaused_local=0\noffload_flag=on\nslot_cap=2\nmem_free_pct=60\n';;
  busy) printf 'presence=uso\npresence_why=input_recente\npaused=0\npaused_local=0\noffload_flag=on\nslot_cap=2\n';;
  paused) exit 99;;
  *) exit 3;;
esac
EOF
for d in hetz mbp m16 mini; do mkdir -p "$T/$d/bin"; cp "$T/bin/claude" "$T/$d/bin/claude"; done
python3 - "$T" <<'EOF'
import json, sys
t = sys.argv[1]
acct = {"current_file": t + "/pool.json", "secret": t + "/bin/secret"}
def host(n, **kw):   # todo host leva o claude ABSOLUTO do stub: o claude de verdade do nó (~/.local/bin) iria na frente do stub, pelo PATH de produção
    d = {"ssh": n, "cap": 3, "remote_root": f"{t}/{n}/root", "remote_home": f"{t}/{n}/home", "claude_account": acct, "session_env": {"path": [f"{t}/{n}/bin", "/usr/bin"], "claude": f"{t}/{n}/bin/claude"}}
    d.update(kw)
    return d
cfg = {"default_host": "hetzner", "hosts": {
    "hetzner": host("hetz", real_sessions_released_by="selftest"), "mini16": host("m16"),
    "mbp": host("mbp", presence_gate=True, sleeps=True, gui_agent=True, gate_cmd=[t + "/bin/mbp-gate"], path_extra=[t + "/mbp/bin"])}}
json.dump(cfg, open(t + "/cfg.json", "w"))
EOF

reset() {
  find "$T/health" "$T/state" -mindepth 1 -delete 2>/dev/null; mkdir -p "$T/health" "$T/state/hetzner" "$T/state/mbp" "$T/state/mini16"
  rm -f "$T"/bd.log "$T"/notify.log "$T"/notify.failed "$T"/ssh.argv "$T"/ssh.calls "$T"/mbp.gatecalls "$T"/*.down "$T"/*.downpad
  echo ok > "$T/secret.mode"; echo free > "$T/mbp.mode"; echo '[]' > "$T/bd.list"; echo 0 > "$T/bd.down"; echo 0 > "$T/bd.listdown"; echo 0 > "$T/bd.commentdown"; echo 0 > "$T/notify.fail"
  for d in hetz mbp m16 mini; do printf '2.1.339 (Claude Code)\n' > "$T/$d/version"; echo "$OKR" > "$T/$d/reply"; echo 0 > "$T/$d/rc"; : > "$T/$d/calls"; : > "$T/$d/argv"; done
  printf '{"current":"a@b.co"}\n' > "$T/pool.json"
}
reply() { echo "$2" > "$T/$1/reply"; echo "${3:-0}" > "$T/$1/rc"; }   # reply <máquina> <json> [rc]
go() { OUT=$(env HOME="$T/home" MHH_CLAUDE="$T/mini/bin/claude" GC_HEALTH_DIR="$T/health" GC_SSH_CONFIG="$T/cfg.json" GC_SSH_BIN="$T/bin/ssh" GC_EXEC_STATE_DIR="$T/state" GC_CITY_PATH="$T/city" MHH_BD="$T/bin/bd" MHH_NOTIFY="$T/bin/notify" PATH="$T/mini/bin:$PATH" python3 -I "$SUT" "$@" 2>"$T/err"); RC=$?; }
prov() { env HOME="$T/home" GC_HEALTH_DIR="$T/health" GC_SSH_CONFIG="$T/cfg.json" GC_SSH_BIN="$T/bin/ssh" GC_EXEC_STATE_DIR="$T/state" python3 -I "$PROV" "$@" 2>"$T/perr"; }
gopatch() { OUT=$(env HOME="$T/home" MHH_CLAUDE="$T/mini/bin/claude" GC_HEALTH_DIR="$T/health" GC_SSH_CONFIG="$T/cfg.json" GC_SSH_BIN="$T/bin/ssh" GC_EXEC_STATE_DIR="$T/state" GC_CITY_PATH="$T/city" MHH_BD="$T/bin/bd" MHH_NOTIFY="$T/bin/notify" PATH="$T/mini/bin:$PATH" python3 -I -c '
import importlib.machinery as m, importlib.util as u, sys
l = m.SourceFileLoader("mhh", sys.argv[1]); mod = u.module_from_spec(u.spec_from_loader("mhh", l)); l.exec_module(mod)
exec(sys.argv[2])
sys.exit(mod.main([]))' "$SUT" "$1" 2>"$T/err"); RC=$?; }   # gopatch '<python>': como go, depois de aplicar o trecho ao módulo (`mod`): defeito injetado numa função do checador
goblind() { OUT=$(env HOME="$T/home" GC_HEALTH_DIR="$T/health" GC_SSH_CONFIG=/nao/existe MHH_NOTIFY="$T/bin/notify" python3 -I "$SUT" 2>"$T/err"); RC=$?; }   # config do provider que não existe: rodada cega
st() { python3 -c 'import json,sys;d=json.load(open(sys.argv[1]))["hosts"][sys.argv[2]];print(d[sys.argv[3] if len(sys.argv)>3 else "state"])' "$T/health/state.json" "$1" ${2:-} 2>/dev/null; }
cnt() { if [ -f "$T/$1" ]; then grep -c -- "$2" "$T/$1"; else echo 0; fi; }   # cnt <arquivo> <padrão>: linhas que casam (arquivo ausente = 0)
vj() { python3 -c 'import json,sys;print(json.load(open(sys.argv[1]))[sys.argv[2]])' "$T/health/veto-$1.json" "$2" 2>/dev/null; }   # vj <host> <campo>: um campo do veto
ago() { python3 -c "import time,sys;print(time.strftime('%Y-%m-%dT%H:%M:%SZ', time.gmtime(time.time()-int(sys.argv[1]))))" "$1"; }
ev() { printf '{"ts":"%s","host":"%s","session":"%s","event":"%s"%s}\n' "$(ago "$2")" "$1" "$3" "$4" "${5:+,$5}" >> "$T/state/$1/events.jsonl"; }   # ev <host> <seg atrás> <sessão> <evento> [json extra]
evpair() { python3 -c 'import json,sys,time
p,h,s,a,d,x=sys.argv[1:7]; now=int(time.time()); fm=lambda t: time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime(t))
with open(p,"a") as o:
    o.write(json.dumps({"ts":fm(now-int(a)),"host":h,"session":s,"event":"started"})+"\n")
    o.write(json.dumps({"ts":fm(now-int(a)+int(d)),"host":h,"session":s,"event":"stopped","exit":x})+"\n")' "$T/state/$1/events.jsonl" "$1" "$2" "$3" "$4" "$5"; }   # evpair <host> <sessão> <seg atrás do started> <seg entre started e stopped> <exit>: o par sai de UM só relógio (dois ev() seguidos podem cair em segundos vizinhos e mexer num limite)
evbig() { python3 -c 'import json,os,sys,time
p,size,pre=sys.argv[1],int(sys.argv[2]),sys.argv[3]; now=int(time.time()); fm=lambda t: time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime(t))
l0=pre+json.dumps({"ts":fm(now-1800),"host":"mbp","session":"a","event":"started"})+"\n"
o={"ts":fm(now-1780),"host":"mbp","session":"a","event":"stopped","exit":"saiu com 1","pad":""}
o["pad"]="p"*(size-len(l0)-len(json.dumps(o))-1)
open(p,"w").write(l0+json.dumps(o)+"\n"); assert os.path.getsize(p)==size, os.path.getsize(p)' "$T/state/mbp/events.jsonl" "$1" "$2"; }   # evbig <bytes> <prefixo>: events.jsonl do mbp com EXATAMENTE <bytes> bytes: [prefixo]started(a, há 30 min) e stopped(a, «saiu com 1», 20 s depois), o enchimento no stopped
unit() { local code=$1; shift; UOUT=$(env HOME="$T/home" GC_HEALTH_DIR="$T/health" GC_CITY_PATH="$T/city" MHH_BD="$T/bin/bd" MHH_NOTIFY="$T/bin/notify" "$@" python3 -I -c 'import importlib.machinery as m, importlib.util as u, sys
l = m.SourceFileLoader("mhh", sys.argv[1]); mod = u.module_from_spec(u.spec_from_loader("mhh", l)); l.exec_module(mod)
exec(sys.argv[2])' "$SUT" "$code" 2>"$T/uerr"); }   # unit '<python>' [VAR=valor…]: carrega o módulo (sem rodar main) e executa o trecho; o que ele imprimir fica em $UOUT
nch() { python3 -c 'import re,sys;m=re.search(sys.argv[2], open(sys.argv[1], encoding="utf-8").read(), re.M);print(len(m.group(1)) if m else -1)' "$T/$1" "$2"; }   # nch <arquivo> <regex com 1 grupo>: quantos CARACTERES o grupo pegou (-1 = não casou); grep conta bytes no locale C, e o texto tem acento
fail=""; f() { fail="$fail | $*"; }
t() { fail=""; "$2"; if [ -z "$fail" ]; then ok "$1"; else bad "$1 ::$fail"; fi; }
want() { [ "$2" = "$3" ] || f "$1: veio '$2', esperado '$3'"; }   # want <rótulo> <veio> <esperado>

c_healthy() { reset; go; want rc "$RC" 0
  for h in mini hetzner mbp mini16; do want "$h" "$(st $h)" healthy; done
  want "sem alarme" "$(cnt bd.log .)$(cnt notify.log .)" 00; ls "$T"/health/veto-* >/dev/null 2>&1 && f "veto sem doença"
  for d in hetz mbp m16 mini; do want "$d: a chave chegou ao claude (env)" "$(cnt $d/calls '^match$')" 1; done; }
c_expired() { reset; reply mbp "$EXPIRED" 1; go; want mbp "$(st mbp)" sick; want hetzner "$(st hetzner)" healthy
  want "veto do mbp" "$(grep -c login "$T/health/veto-mbp.json")" 1; want "1 bead P0" "$(cnt bd.log ' create .*--priority 0 .*machine-health:mbp')" 1; want "1 notify P4" "$(cnt notify.log ' -p 4 ')" 1
  G=$(prov gate mbp); want "o provider recusa o gate (rc)" "$?" 1; want "...com o motivo" "$(printf '%s' "$G" | grep -c 'saúde: ')" 1; want "...sem rodar a checagem do MBP" "$(cnt mbp.gatecalls x)" 1; }
c_noleak() { reset; reply mbp "$EXPIRED" 1; go; go --json; prov gate mbp >/dev/null
  want "a chave não aparece em nada (estado, vetos, bd, notify, saída, ssh argv)" "$(grep -rl "$KEY" "$T/health" "$T/bd.log" "$T/notify.log" "$T/ssh.argv" "$T/err" 2>/dev/null | wc -l | tr -d ' ')$(printf '%s' "$OUT" | grep -c "$KEY")" 00
  want "ssh sempre com o comando em argv, a chave só na entrada" "$(cnt ssh.argv 'read -r CLAUDE_CODE_OAUTH_TOKEN')" "$(cnt ssh.calls .)"; }
c_quota() { reset; reply hetz "$QUOTA" 1; go; want hetzner "$(st hetzner)" sick; want "sem notify por cota" "$(cnt notify.log .)" 0; want "sem bead por cota" "$(cnt bd.log ' create ')" 0; }
c_nokey() { reset; echo notfound > "$T/secret.mode"; go; want mbp "$(st mbp)" sick; want mini "$(st mini)" sick; want "o motivo está nas 4 linhas" "$(printf '%s\n' "$OUT" | grep -c 'sem chave cadastrada')" 4
  reset; echo boom > "$T/secret.mode"; go; want "cofre fechado = não sei, não doente" "$(st mbp)$(st mini)" unknownunknown; want "sem bead" "$(cnt bd.log .)" 0; }
c_version() { reset; printf '2.1.143 (Claude Code)\n' > "$T/mbp/version"; go; want mbp "$(st mbp)" sick; want "versão" "$(printf '%s' "$OUT" | grep -c '2.1.143 está 196 atrás')" 1; want "veto com o motivo" "$(vj mbp reason | grep -c '2.1.143 está 196 atrás')" 1
  reset; printf '2.1.330 (Claude Code)\n' > "$T/hetz/version"; go; want "dentro da tolerância: saudável, com aviso" "$(st hetzner)" healthy; want aviso "$(printf '%s' "$OUT" | grep -c 'version=warn')" 1
  reset; printf 'sh: 1: claude: not found\n' > "$T/m16/version"; reply m16 "sh: 1: claude: not found" 127; go; want "claude que não roda (nem a versão nem a chamada de modelo)" "$(st mini16)" sick
  reset; printf '/Users/athos/.nvm/versions/node/v20.11.0/bin/claude: bad interpreter\n' > "$T/mbp/version"; reply mbp "bad interpreter" 126; go   # a repro do gate: a tripla do CAMINHO virava «a maior versão vista»
  want "tripla no meio do erro não é versão: só o MBP doente, os outros medem entre si" "$(st mbp)$(st mini)$(st hetzner)$(st mini16)" sickhealthyhealthyhealthy
  want "...motivo = claude que não roda; veto só no MBP" "$(vj mbp reason | grep -c 'claude não roda no host')$(ls "$T"/health/veto-* 2>/dev/null | wc -l | tr -d ' ')" 11
  reset; printf 'Warning: node 20.11.0 está obsoleto\n' > "$T/mbp/version"; go   # a chamada de modelo RESPONDEU: o claude roda, só a versão não se leu
  want "1ª linha que não é versão com o claude respondendo = não sei: sem veto, sem bead, os outros saudáveis" "$(st mbp)$(st mini)$(st hetzner)$(ls "$T"/health/veto-* 2>/dev/null | wc -l | tr -d ' ')$(cnt bd.log .)" unknownhealthyhealthy00; }

t "host saudável não alarma, não veta, e a chave chega ao claude pelo ambiente" c_healthy
t "login expirado no MBP: doente, veto, 1 bead P0, 1 notify P4; o provider recusa o gate sem rodar a checagem" c_expired
t "a chave nunca sai da entrada padrão (estado, vetos, bd, notify, saída, argv do ssh)" c_noleak
t "cota: doente (veta) mas sem notify e sem bead (regra da cidade)" c_quota
t "conta sem chave no cofre = doente; cofre fechado = não sei (nem bead)" c_nokey
t "versão: 2.1.143 contra 2.1.339 = doente com veto; 2.1.330 = aviso; claude que não roda = doente" c_version

c_starts() { reset; ev mbp 1800 dog-remote-mbp-1 started; ev mbp 1780 dog-remote-mbp-1 stopped '"exit":"saiu com 1"'; go; want "morreu na largada" "$(st mbp)" sick; want "motivo" "$(vj mbp reason | grep -c 'dog-remote-mbp-1 morreu na largada')" 1
  go; want "falha já tratada não pesa duas vezes: o host prova que voltou" "$(st mbp)" healthy; want "...e o veto some" "$(ls "$T"/health/veto-mbp.json 2>/dev/null | wc -l | tr -d ' ')" 0
  reset; ev mbp 3000 a started; ev mbp 2990 a stopped '"exit":"saiu com 1"'; ev mbp 600 b started; go; want "a última tentativa abriu e ficou de pé" "$(st mbp)" healthy
  reset; ev mbp 900 a refused '"reason":"preparo do worktree: wt-add falhou"'; go; want "recusa de preparo = falha do host" "$(st mbp)" sick
  reset; ev mbp 900 a refused '"reason":"Athos esta no MBP (presença=uso)"'; ev mbp 800 b refused '"reason":"saúde: login expirado"'; go; want "recusa de política e de saúde não são falha do host" "$(st mbp)" healthy
  reset; ev mbp 9000 a started; ev mbp 8990 a stopped '"exit":"saiu com 1"'; go; want "fora da janela de 2 h" "$(st mbp)" healthy
  reset; ev mbp 1800 a started; ev mbp 1000 a stopped '"exit":"saiu com 1"'; go; want "morreu depois de 5 min: não é largada" "$(st mbp)" healthy
  reset; mkdir "$T/state/mbp/events.jsonl"; go; want "events.jsonl ilegível = não sei" "$(st mbp)" unknown
  reset; printf 'lixo\n{"ts":"x"}\n' > "$T/state/mbp/events.jsonl"; go; want "arquivo só com linhas ilegíveis = não sei, nunca «sem tentativa»" "$(st mbp)" unknown
  reset; ev mbp 1800 a started; ev mbp 1780 a stopped '"exit":"ilegível (o host não devolveu a leitura)"'; go; want "parou em 5 min e o .exit não foi lido = não sei, nunca «ficou de pé»" "$(st mbp)" unknown
  reset; ev mbp 1800 a started; ev mbp 1780 a stopped '"exit":"arquivo .exit vazio"'; go; want ".exit vazio (o lançador nunca grava vazio) = não sei" "$(st mbp)" unknown
  reset; ev mbp 1800 a started; ev mbp 1780 a stopped '"exit":"sem arquivo .exit"'; go; want "sem .exit = nenhuma falha registrada: saudável" "$(st mbp)" healthy; }
c_idle() { reset; echo busy > "$T/mbp.mode"; go; want "Athos no MBP: idle" "$(st mbp)" idle; want "nem ssh nem alarme" "$(cnt ssh.calls '^mbp$')$(cnt notify.log .)" 00
  echo paused > "$T/mbp.mode"; go; want "pausa do Athos: idle" "$(st mbp)" idle; echo broken > "$T/mbp.mode"; go; want "gate com rc 3 (MBP sem saúde ou fora do ar) é recusa do provider: idle, nem ssh" "$(st mbp)$(cnt ssh.calls '^mbp$')$(printf '%s' "$OUT" | grep -c 'sem saúde ou fora do ar')" idle01
  want "recusado 3 rodadas seguidas (inclusive «fora do ar»): o contador aparece no estado e na linha da rodada" "$(st mbp idle_streak)$(printf '%s' "$OUT" | grep -c 'idle há 3 rodadas')" 31
  echo free > "$T/mbp.mode"; go; want "voltou a medir: o contador zera" "$(st mbp)$(st mbp idle_streak)" healthy0; }
c_sticky() { reset; reply mbp "$EXPIRED" 1; go; U1=$(vj mbp until); echo busy > "$T/mbp.mode"; sleep 1; go; want "sem medida nova o MBP segue doente" "$(st mbp)" sick; [ "$(vj mbp until)" -gt "$U1" ] || f "o veto não renovou"
  echo free > "$T/mbp.mode"; reply mbp "$OKR" 0; go; want "medida saudável cura" "$(st mbp)" healthy; want "veto some" "$(ls "$T"/health/veto-mbp.json 2>/dev/null | wc -l | tr -d ' ')" 0; want "comentário de recuperação, bead segue aberta" "$(cnt bd.log ' comment ga-new1 .*voltou')$(cnt bd.log ' close ')" 10; }
c_down() { reset; echo 1 > "$T/mbp.down"; go; want "host mudo: unknown, sem veto, sem bead" "$(st mbp)$(cnt bd.log .)" unknown0; go; want "2ª rodada: ainda sem aviso" "$(cnt notify.log .)" 0; go; want "3ª rodada: avisa que está cego" "$(cnt notify.log 'sem leitura há 3 h')" 1; }
c_hetz() { reset; printf '2.1.100 (Claude Code)\n' > "$T/hetz/version"; go; want hetzner "$(st hetzner)" sick; want "bead e notify" "$(cnt bd.log ' create ')$(cnt notify.log 'hetzner:')" 11; want "veto no hetzner também (o hetzner-claude.py o lê)" "$(vj hetzner reason | grep -c '2.1.100')" 1; }
c_bead() { reset; reply mbp "$EXPIRED" 1; go; go; want "2ª rodada igual: nada novo (a 1ª fez list+create e 1 notify)" "$(cnt bd.log .)$(cnt notify.log .)" 21
  reset; reply mbp "$EXPIRED" 1; echo '[{"id":"ga-old9"}]' > "$T/bd.list"; go; want "bead já aberta do host: comenta, não cria" "$(cnt bd.log ' comment ga-old9 ')$(cnt bd.log ' create ')" 10 ; want "...e a bead segue ligada ao host, sem pendência (comentário que o bd aceitou)" "$(st mbp bead)$(st mbp bead_pending)" ga-old9
  reset; reply mbp "$EXPIRED" 1; echo 1 > "$T/bd.listdown"; go; want "lista que falhou = não sei: NÃO cria" "$(cnt bd.log ' create ')" 0; want "fica pendente e o job avisa" "$(st mbp bead_pending)$(cnt notify.log 'bd não deixou')" 11
  echo 0 > "$T/bd.listdown"; go; want "bd de volta: cria" "$(cnt bd.log ' create ')" 1; want "pendência limpa" "$(st mbp bead_pending)" ""
  reset; reply mbp "$EXPIRED" 1; echo 1 > "$T/bd.down"; go; want "bd fora: a rodada termina (rc 0), veto e notify valem" "$RC$(vj mbp reason | grep -c login)$(cnt notify.log ' -p 4 ')" 011; }
c_provider() { reset; printf '{"until":%s,"reason":"login expirado"}' "$(( $(date +%s) + 600 ))" > "$T/health/veto-mbp.json"
  G=$(prov gate mbp); want "veto vivo: gate recusa (rc)" "$?" 1; want "...com o motivo" "$(printf '%s' "$G" | grep -c 'saúde: login expirado')" 1
  printf '{"until":%s,"reason":"velho"}' "$(( $(date +%s) - 5 ))" > "$T/health/veto-mbp.json"; G=$(prov gate mbp); want "veto vencido: o gate decide (libera)" "$?" 0
  printf 'não é json' > "$T/health/veto-mbp.json"; G=$(prov gate mbp); want "veto ilegível: recusa (o lado inerte)" "$?$(printf '%s' "$G" | grep -c 'ilegível')" 11
  printf '{"until":%s,"reason":"x"}' "$(( $(date +%s) + 999999 ))" > "$T/health/veto-mbp.json"; G=$(prov gate mbp); want "until a mais de 24 h: forma inesperada, recusa" "$?$(printf '%s' "$G" | grep -c 'forma inesperada')" 11
  rm -f "$T/health/veto-mbp.json"; G=$(prov gate mbp); want "sem veto: o gate decide" "$?" 0; }
c_start() { reset; printf '{"until":%s,"reason":"login expirado"}' "$(( $(date +%s) + 600 ))" > "$T/health/veto-hetzner.json"
  printf '{"command":"claude --version"}' | prov start dog-remote-hetzner-1 >/dev/null; want "start de sessão real vetado: rc 1" "$?" 1; want "...diz saúde" "$(grep -c 'saúde: login expirado' "$T/perr")" 1
  want "...sem ssh" "$(cnt ssh.calls .)" 0; want "...e registra a recusa" "$(cnt state/hetzner/events.jsonl '"event": "refused".*saúde')" 1
  D=$(printf '{"command":"claude --version"}' | prov --dry-run start dog-remote-hetzner-1); want "dry-run de sessão real: o veto vivo vai num campo à parte, would_refuse segue só da política (o instalador não trava)" "$(printf '%s' "$D" | python3 -c 'import json,sys;d=json.load(sys.stdin);print(d["health_veto"],d["would_refuse"])' 2>/dev/null)" "login expirado None"
  D=$(printf '{"command":"claude --version"}' | prov --dry-run start remote-test-1); want "dry-run de sessão de teste: o veto não vale" "$(printf '%s' "$D" | python3 -c 'import json,sys;print(json.load(sys.stdin)["health_veto"])' 2>/dev/null)" None
  echo 1 > "$T/hetz.down"; printf '{"command":"claude --version"}' | prov start remote-test-1 >/dev/null; want "sessão de teste passa pelo veto (chega ao ssh)" "$(cnt ssh.calls '^hetz$')" 1; }
c_blind() { reset; go --dry-run; want "dry-run: nada escrito (só o lock e a pasta da sonda)" "$(ls "$T/health" | grep -Evc '^(lock|probe)$')$(cnt notify.log .)" 00
  goblind; want "config ilegível: rodada cega (rc 1)" "$RC" 1; want "avisa" "$(cnt notify.log 'CEGA')" 1
  goblind; want "2ª rodada cega em 6 h: calada" "$(cnt notify.log 'CEGA')" 1; }
c_crash() { reset; reply mbp "$EXPIRED" 1; go; echo busy > "$T/mbp.mode"; go; echo free > "$T/mbp.mode"; ls "$T"/health/veto-mbp.json >/dev/null 2>&1 || f "sem veto de partida"; reply mbp "$OKR" 0; rm -f "$T/health/state.json"; go
  want "estado perdido + host medido saudável: o veto some" "$(st mbp)$(ls "$T"/health/veto-mbp.json 2>/dev/null | wc -l | tr -d ' ')" healthy0
  reset; printf 'não é json' > "$T/health/state.json"; go; want "state.json ilegível: diz e recomeça" "$RC$(grep -c 'state.json ilegível' "$T/err")" 01
  reset; printf '[1,2]' > "$T/health/state.json"; go; want "state.json de forma errada: também diz" "$RC$(grep -c 'state.json ilegível' "$T/err")" 01
  reset; python3 -c 'import json;json.dump({"hosts":{"mbp":{"state":"sick","reason":"x","sig":"login:fail","since":1,"bead":"ga-old1"}}},open("'"$T"'/health/state.json","w"))'; go; want "mbp estava doente no estado e mediu saudável" "$(st mbp)" healthy; want "recuperação comenta a bead" "$(cnt bd.log ' comment ga-old1 .*voltou')" 1
  reset; gopatch 'mod.probe_host = lambda *a: 1 / 0'; want "defeito do job: rodada cega (rc 1), avisa" "$RC$(cnt notify.log 'CEGA')$(grep -c 'defeito do job' "$T/err")" 111; }
c_lock() { reset; python3 -c 'import fcntl,sys,time;f=open(sys.argv[1],"a");fcntl.flock(f,fcntl.LOCK_EX);time.sleep(6)' "$T/health/lock" & P=$!; sleep 1; go; want "outra rodada em andamento: sai 0 sem medir" "$RC$(printf '%s' "$OUT" | grep -c 'outra rodada')$(cnt ssh.calls .)" 010; wait $P; }
c_noverdict() { reset; for i in 1 2 3; do gopatch 'mod.gate_verdict = lambda *a: (None, "o provider não respondeu o gate (stub)")'; done
  want "provider sem veredito: o MBP (que dorme) não é sondado, fica unknown" "$(st mbp)$(cnt ssh.calls '^mbp$')" unknown0
  want "3 rodadas sem leitura num host que talvez devesse produzir (producing=None): avisa, não cala" "$(cnt notify.log 'mbp: sem leitura há 3 h')" 1; }
c_notifyfail() { reset; echo 1 > "$T/notify.fail"; reply mbp "$EXPIRED" 1; go
  want "notify que falhou: diz no stderr e guarda o aviso (nenhum saiu)" "$(grep -c 'notify falhou' "$T/err")$(cnt notify.log .)$(python3 -c 'import json,sys;print(len(json.load(open(sys.argv[1]))["notify_pending"]))' "$T/health/state.json" 2>/dev/null)" 101
  echo 0 > "$T/notify.fail"; go; want "próxima rodada reenvia o aviso que ficou" "$(cnt notify.log 'mbp:')" 1
  go; want "...e só uma vez" "$(cnt notify.log 'mbp:')" 1
  reset; echo 1 > "$T/notify.fail"; goblind; goblind; want "rodada cega com notify que falha: tenta de novo na hora seguinte (não grava blind_at)" "$(cnt notify.failed 'CEGA')" 2
  echo 0 > "$T/notify.fail"; goblind; goblind; want "...e depois de enviado, cala por 6 h" "$(cnt notify.log 'CEGA')" 1; }
c_recover() { reset; python3 -c 'import json;json.dump({"hosts":{"mbp":{"state":"sick","reason":"x","sig":"login:fail","since":1,"bead":"ga-old1"}}},open("'"$T"'/health/state.json","w"))'; echo 1 > "$T/bd.commentdown"; go
  want "curou, mas o bd não deixou comentar: diz e guarda a pendência" "$(st mbp)$(st mbp recover_pending)$(grep -c 'comentar a recuperação' "$T/err")" healthy11
  echo 0 > "$T/bd.commentdown"; go; want "bd de volta: o comentário de recuperação sai e a pendência some" "$(cnt bd.log ' comment ga-old1 .*voltou')$(st mbp recover_pending)" 1
  go; want "...uma vez só" "$(cnt bd.log ' comment ga-old1 .*voltou')" 1; }

t "última tentativa de sessão: morreu na largada vale falha UMA vez (ack); recusa de preparo é falha, de política não; janela de 2 h; arquivo ilegível = não sei" c_starts
t "host que dorme com o gate recusando (Athos, pausa) ou mudo não é sondado; gate sem resposta = não sei" c_idle
t "doente que não se mediu de novo continua doente e vetado (renova o prazo); curou: veto apagado e comentário (a bead não fecha sozinha)" c_sticky
t "host mudo: unknown sem veto nem bead; na 3ª rodada seguida avisa" c_down
t "hetzner doente: bead, notify e veto (o hetzner-claude.py o lê)" c_hetz
t "bead: 1 por episódio, dedupe pelo rótulo, lista que falha não cria, bd fora não derruba a rodada e repete depois" c_bead
t "provider: veto vivo recusa o gate; vencido libera; ilegível e futuro recusam" c_provider
t "provider: start vetado recusa sem ssh e registra; a sessão de teste passa" c_start
t "rodada cega avisa uma vez; --dry-run não escreve nada" c_blind
t "estado perdido não deixa host saudável vetado; state.json ilegível ou torto diz e recomeça; defeito do job vira rodada cega com aviso" c_crash
t "instância única: a 2ª rodada sai sem medir" c_lock
t "provider sem veredito do gate (producing=None): 3 rodadas sem leitura avisam, não calam" c_noverdict
t "notify que falha não some: o aviso fica pendente e sai na rodada seguinte; a rodada cega tenta de novo" c_notifyfail
t "comentário de recuperação que o bd recusou fica pendente e repete" c_recover
c_unit() { reset
  unit 'print(mod.WINDOW_S)' MHH_STARTS_WINDOW_S=60; want "janela de largada: 60 s é o mínimo e vale" "$UOUT" 60
  unit 'print(mod.WINDOW_S)' MHH_STARTS_WINDOW_S=59; want "...59 s cai no padrão de 2 h" "$UOUT" 7200
  unit 'rec = []
mod.sh = lambda argv, timeout=90, data=None: (rec.append(timeout), (0, "", ""))[1]
mod.notify("t", "b"); print(rec[0])'; want "o notify roda com prazo de 30 s" "$UOUT" 30
  unit 'print(mod.vcheck("lixo", None)[0])'; want "vcheck sem o 3º argumento: linha que não é versão é falha (ran padrão = falso)" "$UOUT" fail
  unit 'rec = []
mod.bead_find = lambda h: "ga-x"
mod.sh = lambda argv, timeout=90, data=None: (rec.append(argv[-1]), (0, "", ""))[1]
mod.bead_raise("mbp", "y" * 700); print(len(rec[0]) - len("machine-health-hourly: "))'; want "comentário na bead: o motivo vai cortado em 600" "$UOUT" 600
  unit 'rec = []
mod.notify = lambda t, b: (rec.append(1), False)[1]
mod.blind("x", {}, 21601, False); mod.blind("x", {"blind_at": 1}, 21601, False); print(len(rec))'; want "rodada cega: sem aviso anterior (blind_at ausente = 0) avisa aos 21601 s; com blind_at=1 a conta dá 21600 e cala" "$UOUT" 1; }
c_tail() { reset; evbig 262145 X; go; want "events.jsonl 1 byte acima da janela de 256 KiB: a 1ª linha (cortada pelo tail) não conta" "$(st mbp)" healthy
  reset; evbig 262144 ""; go; want "events.jsonl do tamanho exato da janela: nada foi cortado, a 1ª linha conta" "$(st mbp)" sick; }
c_early() { reset; evpair mbp a 1800 300 "saiu com 1"; go; want "parou aos 300 s exatos: ainda é largada" "$(st mbp)" sick
  reset; evpair mbp a 1800 0 "saiu com 1"; go; want "parou no mesmo segundo em que abriu: é largada" "$(st mbp)" sick
  reset; evpair mbp a 1800 301 "saiu com 1"; go; want "parou aos 301 s: já não é largada" "$(st mbp)" healthy
  reset; evpair mbp a 1800 20 "saiu com 1$(printf 'x%.0s' $(seq 100))"; go; want "o texto do .exit entra no motivo cortado em 60 caracteres" "$(st mbp reason | grep -c -E 'morreu na largada \(saiu com 1x{50}\)')" 1; }
c_downlong() { reset; echo 1 > "$T/mbp.down"; python3 -c 'print("Z" * 300)' > "$T/mbp.downpad"; go
  want "host mudo: o texto do erro do ssh entra no motivo cortado em 100 caracteres" "$(st mbp reason | python3 -c 'import re,sys;m=re.search(r"sem resposta do host \((.*?)\)", sys.stdin.read());print(len(m.group(1)) if m else -1)')" 100; }
c_far() { reset; printf '1.9.9 (Claude Code)\n' > "$T/mbp/version"; go
  want "outra série (major.minor) = «muito atrás»: doente, e o motivo diz isso" "$(st mbp)$(st mbp reason | grep -c 'está muito atrás')" sick1; }
c_sig() { reset; reply mbp "$EXPIRED" 1; go; want "assinatura da doença = o estado de cada checagem que falhou, não o texto" "$(st mbp sig)" login:fail
  echo '[{"id":"ga-new1"}]' > "$T/bd.list"; printf '2.1.100 (Claude Code)\n' > "$T/mbp/version"; go
  want "o quadro mudou (login:fail → login:fail,version:fail): comenta na bead aberta" "$(st mbp sig)$(cnt bd.log ' comment ga-new1 ')" login:fail,version:fail1
  go; want "...e só uma vez por mudança" "$(cnt bd.log ' comment ga-new1 ')" 1; }
c_longmsg() { reset; LONGW=$(python3 -c 'print("w" * 400)'); reply mbp '{"type":"result","subtype":"success","is_error":true,"result":"Invalid API key · Please run /login '"$LONGW"'"}' 1
  printf '2.1.100 (Claude Code)\n' > "$T/mbp/version"; evpair mbp a 1800 20 "saiu com 1"; go
  want "o aviso do notify leva o motivo cortado em 220 caracteres" "$(nch notify.log 'mbp: (.*)$')" 220; }
c_sorted() { reset; reply mbp "$EXPIRED" 1; go
  want "state.json sai com as chaves em ordem (diff estável entre rodadas), em todos os níveis" "$(python3 -c 'import json,sys
def srt(o):
    if isinstance(o, list): return all(srt(x) for x in o)
    if isinstance(o, dict): return list(o) == sorted(o) and all(srt(v) for v in o.values())
    return True
print(srt(json.load(open(sys.argv[1]))))' "$T/health/state.json")" True; }
t "unidades: janela de largada, prazo do notify, padrão do vcheck, corte do comentário na bead, 21600 s da rodada cega" c_unit
t "events.jsonl: a 1ª linha só é descartada quando o tail a cortou (1 byte acima da janela), nunca no tamanho exato" c_tail
t "largada: 300 s e 0 s são limites que valem; o texto do .exit entra no motivo cortado em 60" c_early
t "host mudo: o texto do erro do ssh entra no motivo cortado em 100" c_downlong
t "versão de outra série é «muito atrás»" c_far
t "assinatura da doença: mudou o quadro, a bead é comentada de novo, uma vez" c_sig
t "o aviso do notify leva o motivo cortado em 220" c_longmsg
t "state.json sai com as chaves ordenadas" c_sorted

# ---- mutantes do lastro do nó (ga-o1239um): cada caso abaixo prende um número, um corte ou uma troca que a bateria deixava passar
# EQUIVALENT 3e296ba626: `old.get(n, {}).get("starts_ack", 0)` -> `, 1)` em run(): o ack só é comparado como `ts > ack` DEPOIS de `now - WINDOW_S <= ts`, e um ts <= 1 (1970) nunca cai na janela de 2 h de um now real; sem state anterior os dois padrões leem o mesmo events.jsonl
c_lastro_unit() { reset
  unit 'print(mod.vcheck("2.1.309 (Claude Code)", (2, 1, 339))[0], mod.vcheck("2.1.308 (Claude Code)", (2, 1, 339))[0])'; want "versão 30 atrás é aviso e 31 atrás é falha (LAG_MAX = 30 de fábrica)" "$UOUT" "warn fail"
  unit 'print(len(mod.one("x" * 500)))'; want "one(): o corte de fábrica é 160" "$UOUT" 160
  unit 'r = mod.sh(["/nao/existe/" + "a" * 300]); print(len(r[2]) - len("FileNotFoundError: "), r[0])'; want "sh(): binário ausente = rc None e o erro vem cortado em 80" "$UOUT" "80 None"
  unit 'import io, contextlib
mod.sh = lambda argv, timeout=90, data=None: (1, "", "")
b = io.StringIO()
with contextlib.redirect_stderr(b):
    mod.notify("t", "w" * 400)
print(len(b.getvalue().split("): ", 1)[1].rstrip()))'; want "notify que falha: o aviso no stderr vem cortado em 140" "$UOUT" 140
  unit 'e = mod.judge_login({})[1]; print(mod.judge_login({"rc": "0"})[1] == e, mod.judge_login({"out": "x"})[1] == e)'; want "judge_login: faltar só o rc OU só o out é «o host não devolveu o resultado» (nunca segue adiante)" "$UOUT" "True True"
  unit 'print(len(mod.vcheck("A" * 300, None)[1].split(": ", 1)[1]), len(mod.vcheck("A" * 300, None, True)[1].split(": ", 1)[1]))'; want "vcheck: o texto que não é versão vai cortado em 80, com e sem a chamada de modelo" "$UOUT" "80 80"
  unit 'print(mod.vcheck("   ", None)[1]); print(mod.vcheck("lixo qualquer", None)[1])'; want "vcheck: linha em branco = «sem saída»; linha com texto mostra o texto (nunca troca um pelo outro)" "$UOUT" $'claude não roda no host: sem saída\nclaude não roda no host: lixo qualquer'
  unit 'mod.OUT = "/nao/existe/mhh"; print(mod.veto_set("h", "r", 0))'; want "veto_set: pasta que não grava devolve False (o chamador conta o erro)" "$UOUT" False
  unit 'rec = []
mod.bead_find = lambda h: ""
mod.sh = lambda argv, timeout=90, data=None: (rec.append(argv), (0, "ga-novo\n", ""))[1]
print(mod.bead_raise("mbp", "ç" * 1000)); d = rec[0][rec[0].index("--description") + 1]; print(d.count("ç"))'; want "bead nova: devolve o id e a descrição leva o motivo cortado em 800" "$UOUT" $'ga-novo\n800'
  unit 'mod.bead_find = lambda h: ""
mod.sh = lambda argv, timeout=90, data=None: (1, "ga-xyz\n", "")
print(mod.bead_raise("mbp", "r"))'; want "bead nova: create com rc 1 não vira id, mesmo que a saída pareça um" "$UOUT" None
  unit 'import types
def boom(c): raise ValueError("ç" * 300)
m = types.SimpleNamespace(gate_check=boom, admission_check=boom)
ok, why = mod.gate_verdict(m, types.SimpleNamespace(gate=True, admission=None))
print(ok, why.count("ç"))'; want "gate_verdict: provider que estoura = não sei (None), com o texto do erro cortado em 100" "$UOUT" "None 100"
  unit 'row = lambda st: {"host": "h", "state": st, "reason": "r", "bad_ts": 0, "veto_ok": False, "producing": False, "checks": {"login": ("fail" if st == "sick" else "ok", "x"), "version": ("ok", ""), "starts": ("ok", "")}}
s1 = mod.apply([row("sick")], {"hosts": {"h": {"state": "sick", "since": 100}}}, 200.0, True)[0]["hosts"]["h"]
s2 = mod.apply([row("sick")], {"hosts": {"h": {"state": "healthy", "since": 100}}}, 200.0, True)[0]["hosts"]["h"]
s3 = mod.apply([row("healthy")], {"hosts": {"h": {"state": "sick"}}}, 200.0, True)[0]["hosts"]["h"]
print(s1["since"], s2["since"], s1["unknown_streak"], s3["unknown_streak"], s3["starts_ack"])'; want "apply: since fica enquanto o estado é o mesmo e vira o now quando muda; unknown_streak e starts_ack partem de 0" "$UOUT" "100 200.0 0 0 0"; }
t "unidades: LAG_MAX, cortes de texto, judge_login, vcheck, veto_set, bead nova, gate_verdict e a conta do apply" c_lastro_unit

c_lastro_state() { reset; go
  want "mini produz (produzir=True no quadro)" "$(printf '%s\n' "$OUT" | grep -c '^mini .*produzir=True')" 1
  want "1ª rodada saudável: starts_ack 0 no mini (nunca sondado em eventos) e no mbp, unknown_streak 0" "$(st mini starts_ack)$(st mbp starts_ack)$(st mbp unknown_streak)" 000
  reset; reply mini "$EXPIRED" 1; go; want "mini doente: avisa e abre a bead (produz sempre), sem veto" "$(st mini)$(cnt notify.log ' -p 4 ')$(cnt bd.log ' create .*machine-health:mini')$(ls "$T"/health/veto-mini.json 2>/dev/null | wc -l | tr -d ' ')" sick110
  reset; ev mbp 90000 a started; go; want "tentativa fora da janela: sem tentativa, starts_ack 0" "$(st mbp)$(st mbp starts_ack)" healthy0
  reset; evpair mbp a 5000 400 "saiu com 1"; go; want "sessão que parou depois de 400 s abriu e ficou de pé: ok, starts_ack 0" "$(st mbp)$(st mbp starts_ack)" healthy0
  reset; evpair mbp a 6000 20 "ilegível$(printf 'x%.0s' $(seq 100))"; go
  want ".exit ilegível na largada = não sei, sem ack (starts_ack 0)" "$(st mbp)$(st mbp starts_ack)" unknown0
  want "…o motivo diz «parou em até 5 min» (EARLY_S 300 s ÷ 60)" "$(st mbp reason | grep -c 'parou em até 5 min e o .exit não disse por quê')" 1
  want "…o texto do .exit entra no motivo cortado em 60 caracteres" "$(st mbp reason | python3 -c 'import re,sys;m=re.search(r"não disse por quê \((.*?)\)", sys.stdin.read());print(len(m.group(1)) if m else -1)')" 60
  want "…e «N min atrás» é a divisão por 60 (6000 s = 100 min; 101 se a rodada demorar até 1 min)" "$(st mbp reason | python3 -c 'import re,sys;m=re.search(r"\((\d+) min atrás\)", sys.stdin.read());print("ok" if m and m.group(1) in ("100", "101") else (m.group(1) if m else -1))')" ok
  reset; go; s1=$(st mbp since); reply mbp "$EXPIRED" 1; go; s2=$(st mbp since); go; s3=$(st mbp since)
  want "since: saudável → doente é um since NOVO; na rodada seguinte, ainda doente, o since fica" "$([ "$s2" != "$s1" ] && echo novo || echo igual)$([ "$s3" = "$s2" ] && echo fica || echo mudou)" novofica; }
t "estado: mini produz e avisa, starts_ack e unknown_streak de partida, tentativa fora da janela, ok, unknown e since" c_lastro_state

c_lastro_quotaver() { reset; reply hetz "$QUOTA" 1; printf '2.1.100 (Claude Code)\n' > "$T/hetz/version"; go
  want "cota + versão fora da tolerância: a máquina também está doente, então avisa e abre bead" "$(st hetzner)$(cnt notify.log ' -p 4 ')$(cnt bd.log ' create ')" sick11; }
t "cota junto de uma falha de verdade (versão) avisa e abre bead" c_lastro_quotaver

c_lastro_idlefirst() { reset; echo busy > "$T/mbp.mode"; go
  want "1ª rodada recusada: ainda sem «idle há N rodadas» (só a partir da 2ª)" "$(printf '%s' "$OUT" | grep -c 'idle há')" 0
  go; want "2ª rodada seguida: «idle há 2 rodadas»" "$(printf '%s' "$OUT" | grep -c 'idle há 2 rodadas')" 1; }
t "o contador de recusa só aparece no quadro a partir da 2ª rodada" c_lastro_idlefirst

c_lastro_json() { reset; printf '2.1.143 (Claude Code)\n' > "$T/mbp/version"; go --json
  want "--json: UTF-8 de verdade, sem escapes \\uXXXX (ensure_ascii=False)" "$(printf '%s' "$OUT" | grep -c 'está')$(printf '%s' "$OUT" | grep -c '\\u00')" 10
  want "--json: chaves em ordem em todos os níveis, bad_ts fora, host dentro, 4 linhas" "$(printf '%s' "$OUT" | python3 -c 'import json,sys
d = json.load(sys.stdin)
def srt(o):
    if isinstance(o, list): return all(srt(x) for x in o)
    if isinstance(o, dict): return list(o) == sorted(o) and all(srt(v) for v in o.values())
    return True
print(srt(d), all("bad_ts" not in r and "host" in r for r in d["rows"]), len(d["rows"]))')" "True True 4"; }
t "--json: ensure_ascii desligado, chaves ordenadas e sem bad_ts" c_lastro_json

# ---- mutantes do lastro do nó, 2ª leva (ga-o0osa0q): cada caso abaixo prende um número, um corte ou uma troca que a bateria ainda deixava passar
# EQUIVALENT ae10c8a5cb: vcheck `v >= ref` -> `v > ref`: com v == ref o `>` cai no ramo do `else`, onde v[:2] == ref[:2] e a conta dá ref[2] - v[2] = 0, o mesmo 0 do ramo de cima (v mais novo que ref não chega aqui: ref é o max das versões vistas)
# EQUIVALENT 814a91f650: run `... if msgs or errs else True` com `True` -> `False`: o `else` só vale com msgs e errs vazios, e aí `notify_pending` é `[] if sent else msgs[-10:]`, que dá [] dos dois jeitos
c_lastro2_const() { reset
  unit 'print(mod.CITY)' GC_CITY_PATH=/x/cidade; want "CITY: GC_CITY_PATH vale quando existe" "$UOUT" /x/cidade
  unit 'import os; print(mod.CITY == os.path.dirname(mod.HERE))' GC_CITY_PATH=; want "CITY: GC_CITY_PATH vazio cai na pasta-mãe do script" "$UOUT" True
  unit 'print(mod.LAG_MAX, mod.PROBE_S)' MHH_VERSION_LAG_MAX=0 MHH_PROBE_S=5; want "env_int: 0 é um LAG_MAX válido e 5 s é o mínimo do prazo da sonda (valem os dois)" "$UOUT" "0 5"
  unit 'print(mod.LAG_MAX, mod.PROBE_S)' MHH_PROBE_S=4; want "env_int: 4 s fica abaixo do mínimo e cai no padrão de 150 s; LAG_MAX de fábrica é 30" "$UOUT" "30 150"
  unit 'import subprocess
seen = {}
class R: returncode = 0; stdout = b""; stderr = b""
def fake(argv, **kw): seen.update(kw); return R()
subprocess.run = fake
mod.sh(["x"]); print(seen["timeout"])'; want "sh(): o prazo de fábrica é 90 s" "$UOUT" 90
  unit 'import json; mod.veto_set("h", "r" * 500, 1000.0); v = json.load(open(mod.veto_path("h"))); print(v["until"], len(v["reason"]))'; want "veto_set: o veto vale 3 h (10800 s) e o motivo vai cortado em 200" "$UOUT" "11800 200"
  unit 'import os; os.makedirs(mod.veto_path("pasta")); print(mod.veto_clear("zz"), mod.veto_clear("pasta"))'; want "veto_clear: arquivo ausente é True; o que não se apaga (OSError que não é «não existe») é False" "$UOUT" "True False"; }
c_lastro2_probe() { reset
  unit 'import types
mod.HC = None
a = mod.judge_login({"rc": "0", "out": "x"})[0]
mod.HC = types.SimpleNamespace(classify_probe=lambda rc, out: ("ok", ""))
b = mod.judge_login({"rc": "abc", "out": "x"})[0]
print(a, b, mod.judge_login({"rc": "-1", "out": "x"})[0])'; want "judge_login: sem classificador OU com rc que não é inteiro = unknown (nunca ok); rc negativo é inteiro" "$UOUT" "unknown unknown ok"
  unit 'import types
class NoKey(Exception): pass
class Fail(Exception): pass
m = types.SimpleNamespace(NoKey=NoKey, Fail=Fail, acct_email=lambda c: "mail-" + c.acct, acct_key=lambda c, e: "key-" + e)
print(mod.pool_key(m, [None, types.SimpleNamespace(acct=None), types.SimpleNamespace(acct="A"), types.SimpleNamespace(acct="B")]))'; want "pool_key: pula host ausente e host sem claude_account; usa o 1º que segue o pool" "$UOUT" "('key-mail-A', None)"
  unit 'import types
cmds = []
mod.sh = lambda argv, timeout=90, data=None: (cmds.append(argv[-1]), (0, "", ""))[1]
pm = types.SimpleNamespace(ssh_argv=lambda cfg: ["ssh", "h"])
mod.last_attempt = lambda *a: ("none", "", 0)
mod.gate_verdict = lambda m, c: (True, "")
cfg = lambda b: types.SimpleNamespace(sleeps=False, path_extra=[], claude_bin=b, home="/home/h", state="/nao/existe")
mod.probe_host(pm, "h", cfg("/opt/x/claude"), None, "k", None, 0, 0)
mod.probe_host(pm, "h", cfg(None), None, "k", None, 0, 0)
print("C=/opt/x/claude;" in cmds[0], "C=claude;" in cmds[1])'; want "probe_host: o claude do host é o claude_bin da config; sem ele, «claude»" "$UOUT" "True True"
  unit 'import os
cmds = []
mod.sh = lambda argv, timeout=90, data=None: (cmds.append(argv[-1]), (255, "@@MHH@@ ver=2.1.339 (Claude Code)\n@@MHH@@ rc=0\n@@MHH@@ out=x\n", ""))[1]
os.environ["MHH_CLAUDE"] = "/opt/m/claude"
r = mod.probe_mini("k", None)
os.environ["MHH_CLAUDE"] = ""
mod.probe_mini("k", None)
print("C=/opt/m/claude;" in cmds[0], "C=claude;" in cmds[1], r["ver"], r["checks"]["login"][1][:5])'; want "probe_mini: MHH_CLAUDE vale quando existe, vazio cai em «claude»; rc 255 no mini é rc do claude (não é «o ssh caiu»): a leitura vale" "$UOUT" "True True 2.1.339 (Claude Code) resul"
  unit 'print(mod.vcheck("2.1.339 (Claude Code)", None)[0], mod.vcheck("2.1.340 (Claude Code)", (2, 1, 339))[0])'; want "vcheck: sem referência (ref None) e versão mais nova que a referência são ok" "$UOUT" "ok ok"
  unit 'import json, os
d = os.environ["GC_HEALTH_DIR"] + "/st"; os.makedirs(d + "/dir/events.jsonl"); os.makedirs(d + "/lixo")
open(d + "/lixo/events.jsonl", "w").write("lixo\n" + json.dumps({"ts": "x"}) + "\n")
r1 = mod.last_attempt(d + "/dir", 1000.0, 0); r2 = mod.last_attempt(d + "/lixo", 1000.0, 0)
print(r1[0], r1[2], r2[0], r2[2])'; want "last_attempt: arquivo que não abre e arquivo só de lixo são «não sei» e NÃO deixam ack (o ts devolvido é 0)" "$UOUT" "unknown 0 unknown 0"
  unit 'import calendar, json, os, time
d = os.environ["GC_HEALTH_DIR"] + "/st/borda"; os.makedirs(d)
base = calendar.timegm((2026, 12, 10, 10, 0, 0))
open(d + "/events.jsonl", "w").write(json.dumps({"ts": time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime(base)), "host": "h", "session": "a", "event": "refused", "reason": "preparo do worktree: " + "x" * 300}) + "\n")
r1 = mod.last_attempt(d, base + mod.WINDOW_S, 0); r2 = mod.last_attempt(d, base + mod.WINDOW_S + 1, 0)
print(r1[0], len(r1[1].split("recusa: ", 1)[1]), r2[0])'; want "last_attempt: a recusa no instante exato now - janela ainda conta (o texto vai cortado em 100); 1 s depois já saiu da janela" "$UOUT" "fail 100 none"; }
c_lastro2_bead() { reset
  unit 'mod.sh = lambda argv, timeout=90, data=None: (0, "[3, {\"id\": 5}, {\"id\": \"ga-ok\"}]", "")
a = mod.bead_find("h")
mod.sh = lambda argv, timeout=90, data=None: (0, "[{\"id\": 5}]", "")
print(a, mod.bead_find("h"))'; want "bead_find: só conta item objeto com id TEXTO; lista que só tem item torto = não sei (None), não «sem bead»" "$UOUT" "ga-ok None"
  unit 'rec = []
mod.bead_find = lambda h: ""
mod.sh = lambda argv, timeout=90, data=None: (rec.append(argv), (0, "aviso: algo\nga-novo9\n", ""))[1]
r = mod.bead_raise("mbp", "ç" * 500); t = rec[0][rec[0].index("--title") + 1]
print(r, len(t) - len("Máquina mbp doente: "))'; want "bead nova: o id é a ÚLTIMA linha da saída do create, e o título leva o motivo cortado em 90" "$UOUT" "ga-novo9 90"; }
c_lastro2_apply() { reset
  unit 'row = lambda st, reason="r": {"host": "h", "state": st, "reason": reason, "bad_ts": 0, "veto_ok": True, "producing": True, "checks": {"login": ("ok", ""), "version": ("ok", ""), "starts": ("ok", "")}}
prev = lambda **kw: {"hosts": {"h": dict(kw)}}
mod.veto_set = lambda h, r, n: True
e1 = mod.apply([row("unknown")], prev(state="sick", reason="x"), 1000.0, False)[2]
mod.veto_set = lambda h, r, n: False
e2 = mod.apply([row("unknown")], prev(state="sick", reason="x"), 1000.0, False)[2]
print(e1, len(e2), "renovar o veto" in e2[0])'; want "apply: veto renovado sem erro; veto que não grava na renovação conta 1 erro" "$UOUT" "[] 1 True"
  unit 'row = lambda st, reason="r": {"host": "h", "state": st, "reason": reason, "bad_ts": 0, "veto_ok": True, "producing": True, "checks": {"login": ("ok", ""), "version": ("ok", ""), "starts": ("ok", "")}}
mod.veto_clear = lambda h: False
print(mod.apply([row("healthy")], {}, 1000.0, False)[2])'; want "apply: veto que não apaga avisa o prazo certo (10800 s = 3 h)" "$UOUT" "['h: não consegui apagar o veto (vence sozinho em 3 h)']"
  unit 'row = lambda st, reason="r": {"host": "h", "state": st, "reason": reason, "bad_ts": 0, "veto_ok": True, "producing": True, "checks": {"login": ("ok", ""), "version": ("ok", ""), "starts": ("ok", "")}}
m = mod.apply([row("unknown", "q" * 400)], {"hosts": {"h": {"state": "unknown", "unknown_streak": 2}}}, 1000.0, False)[1]
print(len(m[0]) - len("h: sem leitura há 3 h ()"))'; want "apply: o aviso de 3 rodadas sem leitura leva o motivo cortado em 150" "$UOUT" 150
  unit 'row = {"host": "h", "state": "sick", "reason": "", "producing": True, "checks": {"login": ("fail", ""), "version": ("ok", ""), "starts": ("ok", ""), "gate": ("ok", "")}}
a = mod.render([row], {"hosts": {"h": {"bead": "ga-x9", "idle_streak": 0}}})
b = mod.render([row], {"hosts": {"h": {"bead": None, "idle_streak": 0}}})
print(a.split("bead=")[1], b.split("bead=")[1])'; want "render: bead=<id> quando há, «-» quando não há" "$UOUT" "ga-x9 -"; }
c_lastro2_run() { reset
  unit 'import io, contextlib
rec = []
mod.notify = lambda t, b: (rec.append(b), False)[1]
err = io.StringIO()
with contextlib.redirect_stderr(err):
    mod.blind("x" * 500, {}, 21601, False)
print(len(err.getvalue().split("RODADA CEGA: ", 1)[1].strip()), rec[0].count("x"))'; want "rodada cega: a linha no stderr leva o motivo cortado em 300 e o aviso do notify em 250" "$UOUT" "300 250"
  : > "$T/afile"; unit 'print(mod.main([]))' GC_HEALTH_DIR="$T/afile/sub"; want "main: sem pasta de estado = rc 1 (nunca 0)" "$UOUT" 1
  gopatch 'mod.probe_host = lambda *a: (_ for _ in ()).throw(RuntimeError("x" * 500))'; want "defeito do job: o texto do erro vai cortado em 200 caracteres" "$(nch err 'defeito do job: RuntimeError: (x+)')" 200
  unit 'import argparse, io, contextlib
rec = []
mod.sh = lambda argv, timeout=90, data=None: (None, "", "stub")
mod.notify = lambda t, b: (rec.append(b), True)[1]
mod.apply = lambda rows, prev, now, dry: ({"hosts": {"mini": {"bead": None, "idle_streak": 0}}}, ["m" * 700], [])
with contextlib.redirect_stdout(io.StringIO()):
    rc = mod.run(argparse.Namespace(json=False, dry_run=False), 1000.0, {}, None, {"hosts": {}})
print(rc, len(rec[0]))'; want "run: config sem nenhum host mede só o mini (rc 0), e o notify do job leva os avisos cortados em 480" "$UOUT" "0 480"; }
t "lastro 2ª leva: CITY, env_int, prazo do sh, tempo e motivo do veto, veto_clear" c_lastro2_const
t "lastro 2ª leva: judge_login, pool_key, claude do host e do mini, vcheck sem referência, last_attempt (ack e borda da janela)" c_lastro2_probe
t "lastro 2ª leva: bead_find só com id texto; bead nova leva o id da última linha e o título cortado em 90" c_lastro2_bead
t "lastro 2ª leva: apply (renovar veto, prazo do veto, aviso das 3 rodadas) e render (bead)" c_lastro2_apply
t "lastro 2ª leva: rodada cega (300 e 250), pasta de estado ilegível, defeito do job (200), run sem hosts e o aviso do job (480)" c_lastro2_run


# ---- controle negativo: um mutante = UMA linha trocada numa cópia; o caso designado tem de reprovar
mut() {   # mut <nome> <checador|provider> <expressão sed> <caso>
  find "$T/mut" -mindepth 1 -delete 2>/dev/null; mkdir -p "$T/mut"; for x in gc-session-ssh hetzner-claude.py machine-health-hourly.py remote-clone-guard.py; do ln -s "$HERE/$x" "$T/mut/$x"; done
  local file=machine-health-hourly.py; [ "$2" = provider ] && file=gc-session-ssh
  rm -f "$T/mut/$file"; sed -e "$3" "$HERE/$file" > "$T/mut/$file"; chmod +x "$T/mut/$file"
  cmp -s "$HERE/$file" "$T/mut/$file" && { bad "mutante $1: o sed não mudou nada"; return; }
  python3 -I -c 'import sys;compile(open(sys.argv[1]).read(), sys.argv[1], "exec")' "$T/mut/$file" 2>/dev/null || { bad "mutante $1 não compila (a morte seria vácua)"; return; }
  local s0="$SUT" p0="$PROV"; SUT="$T/mut/machine-health-hourly.py"; PROV="$T/mut/gc-session-ssh"
  fail=""; "$4" >/dev/null 2>&1; local r="$fail"; SUT="$s0"; PROV="$p0"
  if [ "${5:-morre}" = vive ]; then { [ -z "$r" ] && ok "controle $1: a cópia funciona (sobrevive)"; } || bad "controle $1: a cópia sem mutação reprovou ::$r"; return; fi
  if [ -n "$r" ]; then ok "mutante $1 morto"; else bad "mutante $1 SOBREVIVEU (o caso $4 não o pegou)"; fi
}
mut "controle do checador (só o texto de um comentário)" checador 's/pasta e nome do arquivo (veto-<host>.json)/pasta e nome (veto-<host>.json)/' c_expired vive
mut "controle do provider (só o texto de um comentário)" provider 's/sem ssh, e quem lê este veredito/sem ssh; quem lê este veredito/' c_provider vive
mut "cota notifica" checador 's/ and r\["producing"\] is True and not quota_only:/ and r["producing"] is True:/' c_quota
mut "cota abre bead" checador 's/ and not dry and not quota_only:/ and not dry:/' c_quota
mut "host que dorme é sondado mesmo com o Athos nele" checador 's/if cfg.sleeps and ok is not True:/if False:/' c_idle
mut "tolerância de versão nunca falha" checador 's/("fail" if behind > LAG_MAX else "warn")/"warn"/' c_version
mut "falha já tratada pesa de novo (sem ack)" checador 's/ and ts > ack):/):/' c_starts
mut "doente sem medida nova vira saudável" checador 's/if st in ("idle", "unknown") and was_sick:/if False:/' c_sticky
mut "veto só em host com gate/admission (o hetzner fica sem)" checador 's/r\["producing"\], r\["veto_ok"\] = ok, True/r["producing"], r["veto_ok"] = ok, bool(cfg.gate or cfg.admission is not None)/' c_hetz
mut "conta sem chave vira unknown" checador 's/return None, ("fail", one(e))/return None, ("unknown", one(e))/' c_nokey
mut "login expirado vira ok" checador 's/"expired": ("fail", one(why))/"expired": ("ok", "")/' c_expired
mut "lista de bead que falhou cria mesmo assim" checador 's/    if bid is None:$/    if False:/' c_bead
mut "veto de host saudável só some se o estado dizia doente" checador 's/if r\["veto_ok"\] and not veto_clear(h):  # sempre/if r["veto_ok"] and was_sick and not veto_clear(h):  # sempre/' c_crash
mut "arquivo de eventos só com lixo vira sem tentativa" checador 's/    if lines and not good:/    if False:/' c_starts
mut "unknown nunca avisa" checador 's/e\["unknown_streak"\] == 3/e["unknown_streak"] == 99/' c_down
mut "recuperação não apaga o veto" checador 's/if r\["veto_ok"\] and not veto_clear(h):/if False:/' c_sticky
mut "veto vencido ainda recusa" provider 's/if until > time.time() else ""/if True else ""/' c_provider
mut "veto ilegível libera" provider 's/        return f"veto de saúde ilegível/        return ""; f"veto de saúde ilegível/' c_provider
mut "start de teste também é vetado" provider 's/if not dry and not TEST_RE.fullmatch(name):  # veto de saúde/if not dry:  # veto de saúde/' c_start
mut "veto não vale no gate" provider 's/^    if why:$/    if False:/' c_expired
mut "versão garimpada do meio do texto" checador 's/VER_RE.fullmatch(/VER_RE.search(/' c_version
mut "texto que não é versão vira ok" checador 's/ else ("fail", f"claude n/ else ("ok", f"claude n/' c_version
mut "versão ilegível com o claude respondendo vira falha" checador 's/ck\["login"\]\[0\] in ("ok", "quota")/False/' c_version
mut ".exit ilegível ou vazio vira «ficou de pé»" checador 's/        elif early and sp\[1\].startswith(/        elif False and sp[1].startswith(/' c_starts
mut ".exit vazio vira «ficou de pé»" checador 's/startswith(("ilegível", "arquivo .exit vazio"))/startswith(("ilegível",))/' c_starts
mut "recusa seguida não é contada" checador 's/"idle_streak": p.get("idle_streak", 0) + 1 if st == "idle" else 0/"idle_streak": 0/' c_idle
mut "host sem veredito do provider nunca avisa" checador 's/e\["unknown_streak"\] == 3 and r\["producing"\] is not False:/e["unknown_streak"] == 3 and r["producing"] is True:/' c_noverdict
mut "notify que falhou é esquecido" checador 's/state\["notify_pending"\] = \[\] if sent else msgs\[-10:\]/state["notify_pending"] = []/' c_notifyfail
mut "notify entregue é reenviado para sempre" checador 's/state\["notify_pending"\] = \[\] if sent else msgs\[-10:\]/state["notify_pending"] = msgs[-10:]/' c_notifyfail
mut "rodada cega dá o aviso por enviado mesmo com o notify falho" checador 's/"):  # o prazo de 6 h/") or True:  # o prazo de 6 h/' c_notifyfail
mut "comentário de recuperação recusado não repete" checador 's/e\["recover_pending"\] = "" if cok else "1"/e["recover_pending"] = ""/' c_recover
mut "dry-run não diz o veto" provider 's/health_veto=None if TEST_RE.fullmatch(name) else health_veto(cfg) or None,/health_veto=None,/' c_start
mut "dry-run diz o veto até na sessão de teste" provider 's/health_veto=None if TEST_RE.fullmatch(name) else health_veto(cfg) or None,/health_veto=health_veto(cfg) or None,/' c_start
mut "janela de largada: o mínimo de 60 s sobe para 61" checador 's/env_int("MHH_STARTS_WINDOW_S", 7200, 60)/env_int("MHH_STARTS_WINDOW_S", 7200, 61)/' c_unit
mut "prazo do notify 30 -> 31 s" checador 's/"-p", "4", body\], 30)/"-p", "4", body], 31)/' c_unit
mut "vcheck: ran padrão vira verdadeiro" checador 's/def vcheck(ver, ref, ran=False):/def vcheck(ver, ref, ran=True):/' c_unit
mut "comentário na bead cortado em 601" checador 's/one(reason, 600)/one(reason, 601)/' c_unit
mut "rodada cega: sem blind_at conta desde 1" checador 's/prev.get("blind_at", 0) > 21600/prev.get("blind_at", 1) > 21600/' c_unit
mut "events.jsonl: a janela do tail sobe 1 byte no descarte da 1ª linha" checador 's/size > 262144/size > 262145/' c_tail
mut "events.jsonl: a 1ª linha nunca é descartada" checador 's/\[1 if size > 262144 else 0:\]/[0 if size > 262144 else 0:]/' c_tail
mut "largada: 0 s deixa de valer" checador 's/0 <= sp\[0\] - ts <= EARLY_S/0 < sp[0] - ts <= EARLY_S/' c_early
mut "largada: 300 s deixa de valer" checador 's/0 <= sp\[0\] - ts <= EARLY_S/0 <= sp[0] - ts < EARLY_S/' c_early
mut "motivo do .exit cortado em 61" checador 's/morreu na largada ({one(sp\[1\], 60)})/morreu na largada ({one(sp[1], 61)})/' c_early
mut "erro do ssh cortado em 101" checador 's/sem resposta do host ({one(err, 100)})/sem resposta do host ({one(err, 101)})/' c_downlong
mut "outra série vale 1000 em vez de 999" checador 's/ else 999 if v\[:2\] != ref\[:2\]/ else 1000 if v[:2] != ref[:2]/' c_far
mut "comentário aceito pelo bd conta como recusado (== 1)" checador 's/one(reason, 600)\])\[0\] == 0 else None/one(reason, 600)])[0] == 1 else None/' c_bead
mut "assinatura leva o texto da checagem, não o estado" checador 's/f"{k}:{ck\[k\]\[0\]}" for k in/f"{k}:{ck[k][1]}" for k in/' c_sig
mut "assinatura só junta checagem com texto igual a fail/quota" checador 's/if ck\[k\]\[0\] in ("fail", "quota"))  # a assinatura/if ck[k][1] in ("fail", "quota"))  # a assinatura/' c_sig
mut "motivo do notify cortado em 221" checador "s/one(r\['reason'\], 220)/one(r['reason'], 221)/" c_longmsg
mut "state.json sem chaves ordenadas" checador 's/json.dump(state, f, sort_keys=True)/json.dump(state, f, sort_keys=False)/' c_sorted

echo; echo "$n casos, $fails falhas"; [ "$fails" = 0 ]
