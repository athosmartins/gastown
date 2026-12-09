#!/usr/bin/env bash
# machine-health-hourly.selftest.sh — hermético: ssh, claude, secret, bd, notify e o gate do MBP são stubs; o checador e o provider (gc-session-ssh) são os REAIS (ga-3gh8dx7.3)
#
# Contents
#   Casos · Controle negativo · Como rodar
#
# CASOS: host saudável sem alarme · login expirado / cota / conta sem chave / cofre fechado · versão fora e dentro da tolerância · última tentativa de sessão (morreu na largada, recusa de preparo, recusa de política, janela, falha já tratada, arquivo ilegível ou só com lixo) ·
#   host que dorme com o gate recusando (nem ssh) · host mudo (unknown; 3 rodadas avisam) · hetzner doente (bead, notify e veto) · bead (1 por host, dedupe, lista que falha não cria, bd fora → pendente → repete) · veto (grava, continua sem medida, apaga ao curar, estado perdido) ·
#   provider (gate e start recusam `saúde:`; vencido, ilegível e futuro; sessão de teste passa) · a chave só vai pela entrada padrão · rodada cega avisa 1× · defeito do job vira rodada cega · state.json torto · --dry-run não escreve · instância única.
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
[ "$(cat "$T/$dest.down" 2>/dev/null)" = 1 ] && { echo "ssh: connect to host $dest port 22: Connection refused" >&2; exit 255; }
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
{ echo "$*" | tr '\n' ' '; echo; } >> "$T/bd.log"
[ "$(cat "$T/bd.down")" = 1 ] && { echo "Error: invalid connection" >&2; exit 1; }
case "$3" in list) [ "$(cat "$T/bd.listdown")" = 1 ] && { echo "Error: timeout" >&2; exit 1; }; cat "$T/bd.list";; create) echo ga-new1;; esac
EOF
stub notify <<'EOF'
#!/bin/sh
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
  rm -f "$T"/bd.log "$T"/notify.log "$T"/ssh.argv "$T"/ssh.calls "$T"/mbp.gatecalls "$T"/*.down
  echo ok > "$T/secret.mode"; echo free > "$T/mbp.mode"; echo '[]' > "$T/bd.list"; echo 0 > "$T/bd.down"; echo 0 > "$T/bd.listdown"
  for d in hetz mbp m16 mini; do printf '2.1.339 (Claude Code)\n' > "$T/$d/version"; echo "$OKR" > "$T/$d/reply"; echo 0 > "$T/$d/rc"; : > "$T/$d/calls"; : > "$T/$d/argv"; done
  printf '{"current":"a@b.co"}\n' > "$T/pool.json"
}
reply() { echo "$2" > "$T/$1/reply"; echo "${3:-0}" > "$T/$1/rc"; }   # reply <máquina> <json> [rc]
go() { OUT=$(env HOME="$T/home" MHH_CLAUDE="$T/mini/bin/claude" GC_HEALTH_DIR="$T/health" GC_SSH_CONFIG="$T/cfg.json" GC_SSH_BIN="$T/bin/ssh" GC_EXEC_STATE_DIR="$T/state" GC_CITY_PATH="$T/city" MHH_BD="$T/bin/bd" MHH_NOTIFY="$T/bin/notify" PATH="$T/mini/bin:$PATH" python3 -I "$SUT" "$@" 2>"$T/err"); RC=$?; }
prov() { env HOME="$T/home" GC_HEALTH_DIR="$T/health" GC_SSH_CONFIG="$T/cfg.json" GC_SSH_BIN="$T/bin/ssh" GC_EXEC_STATE_DIR="$T/state" python3 -I "$PROV" "$@" 2>"$T/perr"; }
st() { python3 -c 'import json,sys;d=json.load(open(sys.argv[1]))["hosts"][sys.argv[2]];print(d[sys.argv[3] if len(sys.argv)>3 else "state"])' "$T/health/state.json" "$1" ${2:-} 2>/dev/null; }
cnt() { if [ -f "$T/$1" ]; then grep -c -- "$2" "$T/$1"; else echo 0; fi; }   # cnt <arquivo> <padrão>: linhas que casam (arquivo ausente = 0)
vj() { python3 -c 'import json,sys;print(json.load(open(sys.argv[1]))[sys.argv[2]])' "$T/health/veto-$1.json" "$2" 2>/dev/null; }   # vj <host> <campo>: um campo do veto
ago() { python3 -c "import time,sys;print(time.strftime('%Y-%m-%dT%H:%M:%SZ', time.gmtime(time.time()-int(sys.argv[1]))))" "$1"; }
ev() { printf '{"ts":"%s","host":"%s","session":"%s","event":"%s"%s}\n' "$(ago "$2")" "$1" "$3" "$4" "${5:+,$5}" >> "$T/state/$1/events.jsonl"; }   # ev <host> <seg atrás> <sessão> <evento> [json extra]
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
  reset; printf 'sh: 1: claude: not found\n' > "$T/m16/version"; go; want "claude que não roda" "$(st mini16)" sick; }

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
  reset; printf 'lixo\n{"ts":"x"}\n' > "$T/state/mbp/events.jsonl"; go; want "arquivo só com linhas ilegíveis = não sei, nunca «sem tentativa»" "$(st mbp)" unknown; }
c_idle() { reset; echo busy > "$T/mbp.mode"; go; want "Athos no MBP: idle" "$(st mbp)" idle; want "nem ssh nem alarme" "$(cnt ssh.calls '^mbp$')$(cnt notify.log .)" 00
  echo paused > "$T/mbp.mode"; go; want "pausa do Athos: idle" "$(st mbp)" idle; echo broken > "$T/mbp.mode"; go; want "gate com rc 3 (MBP sem saúde ou fora do ar) é recusa do provider: idle, nem ssh" "$(st mbp)$(cnt ssh.calls '^mbp$')$(printf '%s' "$OUT" | grep -c 'sem saúde ou fora do ar')" idle01; }
c_sticky() { reset; reply mbp "$EXPIRED" 1; go; U1=$(vj mbp until); echo busy > "$T/mbp.mode"; sleep 1; go; want "sem medida nova o MBP segue doente" "$(st mbp)" sick; [ "$(vj mbp until)" -gt "$U1" ] || f "o veto não renovou"
  echo free > "$T/mbp.mode"; reply mbp "$OKR" 0; go; want "medida saudável cura" "$(st mbp)" healthy; want "veto some" "$(ls "$T"/health/veto-mbp.json 2>/dev/null | wc -l | tr -d ' ')" 0; want "comentário de recuperação, bead segue aberta" "$(cnt bd.log ' comment ga-new1 .*voltou')$(cnt bd.log ' close ')" 10; }
c_down() { reset; echo 1 > "$T/mbp.down"; go; want "host mudo: unknown, sem veto, sem bead" "$(st mbp)$(cnt bd.log .)" unknown0; go; want "2ª rodada: ainda sem aviso" "$(cnt notify.log .)" 0; go; want "3ª rodada: avisa que está cego" "$(cnt notify.log 'sem leitura há 3 h')" 1; }
c_hetz() { reset; printf '2.1.100 (Claude Code)\n' > "$T/hetz/version"; go; want hetzner "$(st hetzner)" sick; want "bead e notify" "$(cnt bd.log ' create ')$(cnt notify.log 'hetzner:')" 11; want "veto no hetzner também (o hetzner-claude.py o lê)" "$(vj hetzner reason | grep -c '2.1.100')" 1; }
c_bead() { reset; reply mbp "$EXPIRED" 1; go; go; want "2ª rodada igual: nada novo (a 1ª fez list+create e 1 notify)" "$(cnt bd.log .)$(cnt notify.log .)" 21
  reset; reply mbp "$EXPIRED" 1; echo '[{"id":"ga-old9"}]' > "$T/bd.list"; go; want "bead já aberta do host: comenta, não cria" "$(cnt bd.log ' comment ga-old9 ')$(cnt bd.log ' create ')" 10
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
  echo 1 > "$T/hetz.down"; printf '{"command":"claude --version"}' | prov start remote-test-1 >/dev/null; want "sessão de teste passa pelo veto (chega ao ssh)" "$(cnt ssh.calls '^hetz$')" 1; }
c_blind() { reset; go --dry-run; want "dry-run: nada escrito (só o lock e a pasta da sonda)" "$(ls "$T/health" | grep -Evc '^(lock|probe)$')$(cnt notify.log .)" 00
  OUT=$(env HOME="$T/home" GC_HEALTH_DIR="$T/health" GC_SSH_CONFIG=/nao/existe MHH_NOTIFY="$T/bin/notify" python3 -I "$SUT" 2>"$T/err"); RC=$?
  want "config ilegível: rodada cega (rc 1)" "$RC" 1; want "avisa" "$(cnt notify.log 'CEGA')" 1
  env HOME="$T/home" GC_HEALTH_DIR="$T/health" GC_SSH_CONFIG=/nao/existe MHH_NOTIFY="$T/bin/notify" python3 -I "$SUT" 2>/dev/null; want "2ª rodada cega em 6 h: calada" "$(cnt notify.log 'CEGA')" 1; }
c_crash() { reset; reply mbp "$EXPIRED" 1; go; echo busy > "$T/mbp.mode"; go; echo free > "$T/mbp.mode"; ls "$T"/health/veto-mbp.json >/dev/null 2>&1 || f "sem veto de partida"; reply mbp "$OKR" 0; rm -f "$T/health/state.json"; go
  want "estado perdido + host medido saudável: o veto some" "$(st mbp)$(ls "$T"/health/veto-mbp.json 2>/dev/null | wc -l | tr -d ' ')" healthy0
  reset; printf 'não é json' > "$T/health/state.json"; go; want "state.json ilegível: diz e recomeça" "$RC$(grep -c 'state.json ilegível' "$T/err")" 01
  reset; printf '[1,2]' > "$T/health/state.json"; go; want "state.json de forma errada: também diz" "$RC$(grep -c 'state.json ilegível' "$T/err")" 01
  reset; python3 -c 'import json;json.dump({"hosts":{"mbp":{"state":"sick","reason":"x","sig":"login:fail","since":1,"bead":"ga-old1"}}},open("'"$T"'/health/state.json","w"))'; go; want "mbp estava doente no estado e mediu saudável" "$(st mbp)" healthy; want "recuperação comenta a bead" "$(cnt bd.log ' comment ga-old1 .*voltou')" 1
  reset; OUT=$(env HOME="$T/home" GC_HEALTH_DIR="$T/health" GC_SSH_CONFIG="$T/cfg.json" GC_SSH_BIN="$T/bin/ssh" GC_EXEC_STATE_DIR="$T/state" GC_CITY_PATH="$T/city" MHH_BD="$T/bin/bd" MHH_NOTIFY="$T/bin/notify" MHH_CLAUDE="$T/mini/bin/claude" PATH="$T/mini/bin:$PATH" python3 -I -c '
import importlib.machinery as m, importlib.util as u, sys
l = m.SourceFileLoader("mhh", sys.argv[1]); mod = u.module_from_spec(u.spec_from_loader("mhh", l)); l.exec_module(mod)
mod.probe_host = lambda *a: 1 / 0
sys.exit(mod.main([]))' "$SUT" 2>"$T/err"); RC=$?; want "defeito do job: rodada cega (rc 1), avisa" "$RC$(cnt notify.log 'CEGA')$(grep -c 'defeito do job' "$T/err")" 111; }
c_lock() { reset; python3 -c 'import fcntl,sys,time;f=open(sys.argv[1],"a");fcntl.flock(f,fcntl.LOCK_EX);time.sleep(6)' "$T/health/lock" & P=$!; sleep 1; go; want "outra rodada em andamento: sai 0 sem medir" "$RC$(printf '%s' "$OUT" | grep -c 'outra rodada')$(cnt ssh.calls .)" 010; wait $P; }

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

echo; echo "$n casos, $fails falhas"; [ "$fails" = 0 ]
