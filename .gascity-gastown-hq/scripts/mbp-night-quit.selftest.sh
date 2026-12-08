#!/usr/bin/env bash
# mbp-night-quit.selftest.sh — hermético: mbp-run.sh, ssh, ps, plutil, osascript, kill e a biblioteca de presença são dublês ESTRITOS
# (argv que o dublê não conhece falha alto, nunca passa em silêncio); nada toca o MBP, o notify nem o live. O relógio é injetado por epoch.
#
# Contents
#   Casos · Controles negativos
#
# CASOS
#   A  a decisão de NÃO agir: fora da janela (bordas 21:59/22:00/06:59/07:00), chave do offload, pausa, kill switch, lock, MBP fora (98 sem
#      preflight ≠ 97/127), presença uso / ilegível / pausa no MBP
#   B  o que fecha, mantém e recusa, e por quê: a lista do Athos, o Chrome de automação (o MESMO .app do pessoal), agentes, id e Info.plist
#      ilegíveis, app que pede para salvar, permissão negada, osascript que trava, o Athos voltando no meio, prazo, ps que falha ≠ nenhum app,
#      lista de manter corrompida (nada é tocado), recusa lembrada na noite, ensaio (--dry-run), raízes padrão; bundle que só tem processo de extensão
#      (.appex/.xpc: o Weather, o Home e o Stocks do ps de verdade) não é app em execução; o macOS dizendo «não está em execução» (nq_idle) ≠ evento
#      aceito ≠ resposta que não conheço (vazia inclusive); automação por porta, por perfil E por pipe
#   C  o log: antes/depois, nulo quando ilegível; ssh que cai; saída truncada; host resolvido uma vez só
# CONTROLES NEGATIVOS: mutantes do script que os casos têm de reprovar (M1..): cada um tira UMA guarda.
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"
SUT="$HERE/mbp-night-quit.sh"; REM="$HERE/mbp-night-quit-remote.sh"
T=$(mktemp -d "${TMPDIR:-/tmp}/mbp-nq-selftest.XXXXXX") || exit 1
trap 'chmod -R u+rwx "$T" 2>/dev/null; find "$T" -mindepth 1 -delete 2>/dev/null; rmdir "$T" 2>/dev/null' EXIT
CITY=$T/city; W=$T/w; JSONL=$CITY/.gc/logs/mbp-night-quit.jsonl; STATE=$CITY/.gc/mbp-night-quit; LOCK=$CITY/.gc/mbp-night-quit.lock
D0=1796612400   # 2026-12-07 00:00 -03, em epoch
mkdir -p "$T/fakebin"; cp "$HERE/mbp-host.sh" "$T/"   # o mutante do SUT roda de $T: HERE aponta para cá
export T W FAKE_BASH="$BASH" MBP_CITY="$CITY" MBP_HOST=athos@fake-mbp MBP_NQ_TZOFF=-10800 MBP_NQ_SETTLE_S=0 MBP_NQ_APP_TIMEOUT_S=2 MBP_NQ_WAIT_S=1 MBP_NQ_ROOTS="$W/Apps"
export MBP_NQ_RUN="$T/fake-run.sh" MBP_NQ_SSH="$T/fake-ssh.sh" MBP_NQ_PRESENCE_LIB="$T/fake-presence.sh"

# ---- dublês ---------------------------------------------------------------------------------------------------------------------------
cat > "$T/fake-run.sh" <<'EOF'
#!/usr/bin/env bash
# mbp-run.sh: só entende --check; devolve $W/check.<N> (N = nº da chamada) e o rc de $W/check.<N>.rc
[ "${1:-}" = "--check" ] || { echo "dublê mbp-run: argv inesperado: $*" >&2; exit 64; }
c=$(cat "$W/check.count" 2>/dev/null || echo 0); c=$((c + 1)); echo "$c" > "$W/check.count"
echo "MBP_HOST=${MBP_HOST:-}" >> "$W/run.log"
[ -f "$W/check.$c" ] && cat "$W/check.$c"
exit "$(cat "$W/check.$c.rc" 2>/dev/null || echo 0)"
EOF
cat > "$T/fake-ssh.sh" <<'EOF'
#!/usr/bin/env bash
# ssh: guarda o argv e o script; roda o script LOCAL com os dublês do MBP no PATH, como o `bash -s` do outro lado
echo "$*" >> "$W/ssh.log"; cat > "$W/ssh.script"
[ -z "${FAKE_SSH_STEAL:-}" ] || echo 4242424 > "$MBP_CITY/.gc/mbp-night-quit.lock/pid"   # outro tomou o lock enquanto este rodava
[ "${FAKE_SSH_RC:-0}" = 0 ] || exit "$FAKE_SSH_RC"
PATH="$T/fakebin:$PATH" BASH_ENV="$T/kill-shim.sh" "$FAKE_BASH" -s < "$W/ssh.script" 2> "$W/ssh.err" | cat > "$W/ssh.out"; r=${PIPESTATUS[0]}   # pipe: quem segurar o stdout prende o ssh, como no canal de verdade
if [ -n "${FAKE_SSH_DROP_END:-}" ]; then grep -v '^nq:end|' "$W/ssh.out"; exit 255; fi
cat "$W/ssh.out"; exit $r
EOF
cat > "$T/fake-presence.sh" <<'EOF'
presence_eval() { echo "${PRESENCE_AWAY_S:-}" >> "$W/away.log"; read -r PR_MODE PR_WHY < "$W/presence"; PR_LOCKED=; PR_IDLE=; PR_HOLD=; if [ -e "$W/paused" ]; then PR_PAUSED=1; else PR_PAUSED=0; fi; }
EOF
# KILL_LINGER=N: depois do kill o chamador (o vigia do prazo, em subshell) segue vivo N s, como o vigia de verdade nos instantes depois de matar: é a janela em que
# «o vigia ainda vive?» dava a resposta errada (gate ga-niwhqu6). Sem ele o teste da corrida só pegaria por sorte (11 de 40 em bash 5.3).
cat > "$T/kill-shim.sh" <<'EOF2'
kill() { local r; printf "%s\n" "$*" >> "$W/kill.log"; builtin kill "$@"; r=$?; [ -z "${KILL_LINGER:-}" ] || sleep "$KILL_LINGER"; return $r; }
EOF2
# duplos só para os casos do lock (entram no PATH do SUT só ali): find e mv iguais aos de verdade, menos quando o caso manda falhar NO LOCK
mkdir -p "$T/lockbin"
REAL_FIND=$(command -p -v find); REAL_MV=$(command -p -v mv); [ -x "$REAL_FIND" ] && [ -x "$REAL_MV" ] || { echo "selftest: find/mv reais não achados"; exit 1; }
cat > "$T/lockbin/find" <<EOF2
#!/bin/sh
case "\$*" in *"mbp-night-quit.lock -maxdepth 0 -mmin -1"*) [ "\${FAKE_FIND_FAIL:-}" != new ] || exit 1 ;; esac
exec "$REAL_FIND" "\$@"
EOF2
cat > "$T/lockbin/mv" <<EOF2
#!/bin/sh
case "\$1" in */mbp-night-quit.lock) [ -z "\${FAKE_MV_FAIL:-}" ] || exit 1 ;; esac
exec "$REAL_MV" "\$@"
EOF2
chmod +x "$T/lockbin/find" "$T/lockbin/mv"
for f in pkill killall; do printf '#!/bin/sh\necho "FORBIDDEN %s $*" >> "$W/kill.log"; exit 99\n' "$f" > "$T/fakebin/$f"; done
cat > "$T/fakebin/ps" <<'EOF'
#!/usr/bin/env bash
[ "$*" = "-axwwo pid=,rss=,command=" ] || { echo "dublê ps: argv inesperado: $*" >&2; exit 64; }
{ [ -z "${FAKE_PS_FAIL:-}" ] && [ ! -e "$W/ps.fail" ]; } || { echo "ps: Operation not permitted" >&2; exit 1; }
now=$(date +%s)
if [ -f "$W/vanish" ]; then while read -r b t; do   # app lento: some quando a hora marcada passa
  if [ "$now" -ge "$t" ]; then awk -F'\t' -v b="$b" '$4 != b' "$W/world.tsv" > "$W/world.new"; mv "$W/world.new" "$W/world.tsv"; fi
done < "$W/vanish"; fi
awk -F'\t' '{ printf "%6s %9s %s\n", $1, $2, $3 }' "$W/world.tsv"
EOF
cat > "$T/fakebin/plutil" <<'EOF'
#!/usr/bin/env bash
[ "${1:-}" = -extract ] && [ "${3:-}" = raw ] && [ "${4:-}" = -o ] && [ "${5:-}" = - ] && [ $# -eq 6 ] || { echo "dublê plutil: argv inesperado: $*" >&2; exit 64; }
[ -r "$6" ] || { echo "$6: file does not exist or is not readable or is not a regular file" >&2; exit 1; }
if grep -q '^FLAKY=1$' "$6"; then   # E/S que falha depois da 1ª leitura (não é «chave ausente»)
  k=$(printf '%s' "$6" | cksum | cut -d' ' -f1); echo x >> "$W/pl.$k"; [ "$(wc -l < "$W/pl.$k")" -le 1 ] || { echo "$6: Operation timed out" >&2; exit 1; }
fi
v=$(sed -n "s/^$2=//p" "$6" | head -n 1)
[ -n "$v" ] || { echo "$6: Could not extract value, error: No value at that key path or invalid key path: $2" >&2; exit 1; }
printf '%s\n' "$v"
EOF
cat > "$T/fakebin/osascript" <<'EOF'
#!/usr/bin/env bash
# o comportamento vem de $W/osa.rules (linhas `id|modo`): ok (padrão) · save (o evento volta 0 e o app FICA) · denied (-1743) · hang · flip (sai e o Athos volta) · psdie (volta 0 e o ps passa a falhar) · slow (sai 1 s depois) · gone (já tinha saído)
# · idle (o macOS diz que NÃO está em execução, embora o ps ainda liste um processo dele) · silent (rc 0 sem resposta nenhuma) · garbled (rc 0 e uma resposta que o script não conhece)
# O AppleScript de verdade responde nq_ran (evento entregue) ou nq_idle (não estava em execução): o dublê imita as duas respostas.
all="$*"; bid=${!#}
case "$all" in *"to quit"*) verb=quit ;; *"to get name"*) verb=probe ;; *) echo "dublê osascript: script inesperado: $all" >&2; exit 64 ;; esac
echo "$verb|$bid" >> "$W/osa.log"
mode=$(sed -n "s/^$bid|//p" "$W/osa.rules" 2>/dev/null | head -n 1); mode=${mode:-ok}
[ "$mode" != gone ] || { awk -F'\t' -v b="$bid" '$4 != b' "$W/world.tsv" > "$W/world.new"; mv "$W/world.new" "$W/world.tsv"; }   # o app saiu um instante antes de o evento chegar
if ! awk -F'\t' -v b="$bid" '$4 == b { f = 1 } END { exit !f }' "$W/world.tsv"; then   # não está em execução
  case "$all" in *"is running"*) echo nq_idle; exit 0 ;; esac                           # com a guarda do script nada acontece e ele responde nq_idle
  echo "launched|$bid" >> "$W/osa.log"; exit 0                                          # sem ela o AppleScript LANÇARIA o app só para lhe dar o evento
fi
case "$mode" in
  denied) echo "execution error: Not authorized to send Apple events to $bid. (-1743)" >&2; exit 1 ;;
  hang) exec sleep 30 ;;
  idle) echo nq_idle; exit 0 ;;
  silent) exit 0 ;;
  garbled) echo "banana"; exit 0 ;;
esac
echo nq_ran                                                                             # o evento foi entregue
[ "$verb" = probe ] && exit 0
[ "$mode" = save ] && exit 0
[ "$mode" = slow ] && { echo "$bid $(( $(date +%s) + 2 ))" >> "$W/vanish"; exit 0; }   # sai em ~2 s: o ps dublê o tira da lista quando a hora passa (sem processo de fundo para vazar)
[ "$mode" = psdie ] && { touch "$W/ps.fail"; exit 0; }
[ "$mode" = flip ] && echo "uso input_recente" > "$W/presence"
awk -F'\t' -v b="$bid" '$4 != b' "$W/world.tsv" > "$W/world.new"; mv "$W/world.new" "$W/world.tsv"
EOF
chmod +x "$T"/fake-*.sh "$T"/fakebin/*
command -v gawk >/dev/null 2>&1 && printf '#!/bin/sh\nexec gawk --posix "$@"\n' > "$T/fakebin/awk" && chmod +x "$T/fakebin/awk"   # o awk do mini é o BWK: o gawk estrito pega o que ele não aceita

# ---- harness --------------------------------------------------------------------------------------------------------------------------
n=0; fails=0; PID=800000000
ok() { n=$((n+1)); echo "ok   $1"; }
bad() { n=$((n+1)); fails=$((fails+1)); echo "FAIL $1"; }
eq() { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1: esperado '$2', veio '$3'"; fi; }
has() { if grep -qE -- "$3" "$2" 2>/dev/null; then ok "$1"; else bad "$1: '$3' ausente em $2"; fi; }
hasnt() { if grep -qE -- "$3" "$2" 2>/dev/null; then bad "$1: '$3' presente em $2"; else ok "$1"; fi; }
lines() { if [ -f "$1" ]; then wc -l < "$1" | tr -d ' '; else echo 0; fi; }
ncheck() { cat "$W/check.count" 2>/dev/null || echo 0; }
jl() { tail -n 1 "$JSONL" 2>/dev/null | jq -r ".${1#.}" 2>/dev/null; }          # campo ou expressão, com ou sem o ponto inicial
at() { export MBP_NQ_NOW=$(( D0 + $1 * 3600 + $2 * 60 )); }                          # hora local (-03) do dia 07/12/2026
dia() { export MBP_NQ_NOW=$(( D0 + $1 * 86400 + $2 * 3600 + $3 * 60 )); }            # idem, com N dias depois
run() { "$BASH" "${SUT_UNDER_TEST:-$SUT}" "$@" >"$T/out" 2>"$T/err"; echo $?; }
verdict() { eq "VEREDITO $1 (stdout)" "VEREDITO: $1" "$(tail -n 1 "$T/out" | sed 's/^[^ ]* mbp-night-quit: //')"; [ "${2:-}" = nolog ] || eq "VEREDITO $1 (jsonl)" "$1" "$(jl verdict)"; }
# preflight que o mbp-run.sh --check imprime (a forma inteira, com as linhas que o SUT não lê): N avail presença porquê pausado [rc]
mkcheck() {
  { echo "avail_mb=$2"; echo "compressed_mb=5920"; echo "pressure=2"; echo "mem_free_pct=18"; echo "power=ac"; echo "batt=100"; echo "load=16.4"; echo "ncpu=12"
    echo "presence=$3"; echo "presence_why=$4"; echo "locked=1"; echo "idle_s=900"; echo "display_hold=0"; echo "paused=$5"; echo "pause_info="
    echo "task=1|athos:123:1796677000|wa-worker|1796677000"; echo "swap_mb=6200"; echo "swap_delta_mb=0"
    echo "offload_flag=on"; echo "paused_local=0"; echo "pause_local_info="; echo "slot_cap=1"; } > "$W/check.$1"
  echo "${6:-0}" > "$W/check.$1.rc"; }
reset() {
  chmod -R u+rwx "$CITY" "$W" 2>/dev/null; find "$CITY" "$W" -mindepth 1 -delete 2>/dev/null
  mkdir -p "$CITY/.gc/logs" "$W/Apps"; : > "$CITY/.gc/mbp-offload.on"
  : > "$W/world.tsv"; : > "$W/ssh.log"; : > "$W/pids.all"; echo "livre bloqueada" > "$W/presence"
  mkcheck 1 2921 livre bloqueada 0 98; mkcheck 2 4650 livre bloqueada 0 0   # 98 = recusa por RAM (o caso vivo de 07/12): o preflight veio inteiro
  unset FAKE_SSH_RC FAKE_SSH_DROP_END FAKE_PS_FAIL FAKE_SSH_STEAL FAKE_FIND_FAIL FAKE_MV_FAIL KILL_LINGER; proc "/sbin/launchd" 4000 ""; at 22 30; }   # o mundo real sempre tem o launchd: ps vazio = ps quebrado
again() { rm -f "$W/check.count"; mkcheck 1 2921 livre bloqueada 0 98; mkcheck 2 4650 livre bloqueada 0 0; }   # nova rodada na mesma bancada
proc() { PID=$((PID + 1)); printf '%s\t%s\t%s\t%s\n' "$PID" "$2" "$1" "$3" >> "$W/world.tsv"; echo "$PID" >> "$W/pids.all"; }   # comando rss_kb bid
mkapp() { # Nome id rss_kb [linha extra do Info.plist] [argumentos do processo]
  local d="$W/Apps/$1.app/Contents"; mkdir -p "$d/MacOS"; { echo "CFBundleIdentifier=$2"; [ -z "${4:-}" ] || echo "$4"; } > "$d/Info.plist"
  proc "$d/MacOS/$1${5:-}" "$3" "$2"; }
mkappex() { # Nome id rss_kb: bundle cujos ÚNICOS processos são extensões (widget .appex, serviço .xpc), como o Weather/Home/Stocks no ps de um Mac de verdade
  local d="$W/Apps/$1.app/Contents"; mkdir -p "$d/MacOS"; echo "CFBundleIdentifier=$2" > "$d/Info.plist"
  proc "$d/PlugIns/$1Widget.appex/Contents/MacOS/$1Widget" "$3" "$2"; proc "$d/XPCServices/$1Svc.xpc/Contents/MacOS/$1Svc" "$3" "$2"; }
world_basic() {
  mkapp Zen app.zen-browser.zen 1800000
  proc "$W/Apps/Zen.app/Contents/Frameworks/Zen Helper.app/Contents/MacOS/Zen Helper --type=renderer" 900000 app.zen-browser.zen
  proc "$W/Apps/Zen.app/Contents/Frameworks/Zen Helper.app/Contents/MacOS/Zen Helper --type=gpu" 700000 app.zen-browser.zen
  mkapp Claude com.anthropic.claudefordesktop 1200000; mkapp WhatsApp net.whatsapp.WhatsApp 600000
  mkapp Raycast com.raycast.macos 300000 LSUIElement=true; mkapp Tailscale io.tailscale.ipn.macos 100000 LSUIElement=true
  mkapp Terminal com.apple.Terminal 80000
  mkapp "Google Chrome" com.google.Chrome 700000 "" " --remote-debugging-port=9222 --user-data-dir=/Users/athos/.chrome-cdp --no-first-run"
  proc "$W/Apps/Google Chrome.app/Contents/MacOS/Google Chrome" 900000 com.google.Chrome        # o Chrome pessoal: o MESMO .app
  mkapp "Brave Browser" com.brave.Browser 100000 "" " --remote-debugging-port=9333"; mkapp Arc company.thebrowser.arc 100000 "" " --user-data-dir=/Users/athos/.chrome-cdp"   # só a porta / só o perfil
  mkapp "Microsoft Edge" com.microsoft.edgemac 100000 "" " --remote-debugging-pipe"; mkappex Weather com.apple.weather 50000                    # automação por pipe / só extensão (não é app em execução)
  mkapp Shell com.googlecode.iterm2 50000; mkapp Ghostty com.example.ghostty-fork 50000                                              # na lista embutida só pelo id / só pelo nome
  proc "/usr/sbin/sshd -i" 5000 ""; proc "/Users/athos/Downloads/Foo.app/Contents/MacOS/Foo" 400000 ""   # fora de qualquer app / app fora das raízes
  proc "/usr/bin/python3 $W/Apps/WhatsApp.app/Contents/MacOS/x.py" 700000 ""                # argumento que cita um app não é o app (nem com o caminho do executável: a exigência de `Contents/MacOS/` sozinha não o barra, a de COMEÇAR numa raiz sim)
}
# nenhum kill mirou processo de app, nenhum foi forçado, nenhum pkill/killall (o shim do kill e os dois externos gravam em kill.log)
nokill() { local bad=0 p; grep -qE 'FORBIDDEN| -9|-KILL|-SIGKILL|-s KILL' "$W/kill.log" 2>/dev/null && bad=1
  for p in $(cat "$W/pids.all"); do grep -qw "$p" "$W/kill.log" 2>/dev/null && bad=1; done; eq "$1: nunca kill/força em app" 0 "$bad"; }
osalog() { cat "$W/osa.log" 2>/dev/null; }

# ================================================================================================================================
# A — a decisão de NÃO agir
# ================================================================================================================================
# janela 22:00-07:00 (relógio injetado). «dentro» = chegou a perguntar ao MBP (--check); «fora» = nem olhou
for t in "14 0 0" "21 59 0" "22 0 1" "23 59 1" "0 0 1" "6 59 1" "7 0 0"; do
  set -- $t; reset; at "$1" "$2"; rc=$(run); eq "janela $1:$2 rc" 0 "$rc"; eq "janela $1:$2 chegou ao MBP" "$3" "$(ncheck)"
done
reset; at 14 0; rc=$(run); verdict PULADO nolog; eq "fora da janela não grava jsonl" 0 "$(lines "$JSONL")"
reset; at 14 0; rc=$(MBP_NQ_FROM_H=abc MBP_NQ_TO_H= run); eq "limites ilegíveis voltam ao padrão 22/7 (14:00 fora)" 0 "$(ncheck)"
reset; at 22 30; rc=$(MBP_NQ_FROM_H=abc MBP_NQ_TO_H= run); eq "limites ilegíveis voltam ao padrão (22:30 dentro)" 1 "$(ncheck)"
reset; at 20 30; rc=$(MBP_NQ_FROM_H=20 MBP_NQ_TO_H=6 run); eq "MBP_NQ_FROM_H=20 vale (20:30 dentro)" 1 "$(ncheck)"
reset; at 6 30; rc=$(MBP_NQ_FROM_H=20 MBP_NQ_TO_H=6 run); eq "MBP_NQ_TO_H=6 vale (06:30 fora)" 0 "$(ncheck)"
reset; at 8 30; rc=$(MBP_NQ_FROM_H=08 MBP_NQ_TO_H=09 run); eq "limites com zero à esquerda (08/09) valem, não são octal" 1 "$(ncheck)"
# o fuso de PRODUÇÃO (sem MBP_NQ_TZOFF: sai do `date +%z`): o sinal e os minutos importam
tzrun() { env -u MBP_NQ_TZOFF TZ="$1" "$BASH" "${SUT_UNDER_TEST:-$SUT}" >"$T/out" 2>"$T/err"; echo $?; }
reset; at 19 30; rc=$(tzrun Etc/GMT+3); eq "UTC-3 às 19:30 locais: fora da janela" 0 "$(ncheck)"
reset; at 19 30; rc=$(tzrun Etc/GMT-3); eq "UTC+3: o MESMO instante são 01:30 locais, dentro" 1 "$(ncheck)"
reset; export MBP_NQ_NOW=1796607900; rc=$(tzrun Asia/Kolkata); eq "UTC+5:30 às 07:15 locais: fora (os 30 min contam)" 0 "$(ncheck)"; at 22 30
reset; rc=$(MBP_NQ_TZOFF=abc run); eq "fuso ilegível: FALHOU, não chuta a janela" 1 "$rc"; eq "fuso ilegível: nem olha o MBP" 0 "$(ncheck)"
# MBP_AWAY_IDLE_S chega à presença lida no MBP (a regra do Athos: ociosa >= 600 s)
reset; rc=$(run); eq "AWAY padrão 600 s" 600 "$(head -n 1 "$W/away.log")"
reset; rc=$(MBP_AWAY_IDLE_S=120 run); eq "MBP_AWAY_IDLE_S=120 chega ao MBP" 120 "$(head -n 1 "$W/away.log")"
reset; rc=$(MBP_AWAY_IDLE_S=abc run); eq "AWAY ilegível volta a 600 (nunca alarga)" 600 "$(head -n 1 "$W/away.log")"
# chaves
reset; rm -f "$CITY/.gc/mbp-offload.on"; rc=$(run); eq "offload desligado rc" 0 "$rc"; verdict PULADO; eq "offload desligado: nem olha o MBP" 0 "$(ncheck)"; has "offload desligado: motivo" "$JSONL" 'offload_desligado'
reset; echo "origem=painel" > "$CITY/.gc/mbp-offload.pause"; rc=$(run); verdict PULADO; eq "pausa do Athos: nem olha o MBP" 0 "$(ncheck)"; has "pausa do Athos: motivo" "$JSONL" 'pausado_local'
reset; : > "$CITY/.gc/mbp-night-quit.off"; rc=$(run); verdict PULADO; eq "kill switch .off: nem olha o MBP" 0 "$(ncheck)"; has "kill switch: motivo" "$JSONL" 'desligado_off'
if [ "$(id -u)" -ne 0 ]; then   # chave que não se consegue olhar não é «desligada»: FALHOU
  reset; chmod 000 "$CITY/.gc"; rc=$(run); chmod 755 "$CITY/.gc"; eq "chave ilegível rc" 1 "$rc"; eq "chave ilegível: última linha" "VEREDITO: FALHOU" "$(tail -n 1 "$T/out" | sed 's/^[^ ]* mbp-night-quit: //')"; eq "chave ilegível: nem olha o MBP" 0 "$(ncheck)"
fi
# lock de instância única
reset; sleep 30 & holder=$!; mkdir "$LOCK"; echo "$holder" > "$LOCK/pid"; rc=$(run); verdict PULADO; eq "lock de dono vivo: nem olha o MBP" 0 "$(ncheck)"; has "lock vivo: motivo" "$JSONL" 'outro_em_andamento'
[ -d "$LOCK" ] && ok "lock do outro não foi apagado" || bad "lock do outro sumiu"; kill "$holder" 2>/dev/null; wait "$holder" 2>/dev/null
reset; mkdir "$LOCK"; echo 999999 > "$LOCK/pid"; rc=$(run); eq "lock de dono morto: toma e segue" 1 "$(ncheck)"; [ ! -d "$LOCK" ] && ok "lock liberado ao fim" || bad "lock ficou"
reset; mkdir "$LOCK"; rc=$(run); verdict PULADO; eq "lock sem pid recém-criado: espera" 0 "$(ncheck)"; has "lock sem pid: motivo" "$JSONL" 'outro_comecando'
reset; mkdir "$LOCK"; touch -t 202001010000 "$LOCK"; rc=$(run); eq "lock sem pid e velho: toma e segue" 1 "$(ncheck)"
reset; sleep 30 & holder=$!; mkdir "$LOCK"; echo "$holder" > "$LOCK/pid"; touch -t 202001010000 "$LOCK"; rc=$(run); eq "lock de dono VIVO mas com mais de 15 min (pid reaproveitado): toma e segue" 1 "$(ncheck)"; kill "$holder" 2>/dev/null; wait "$holder" 2>/dev/null
# o dono velho que acorda depois de o lock ter sido tomado não apaga o lock do novo dono
reset; mkapp Zen app.zen-browser.zen 3000000; rc=$(FAKE_SSH_STEAL=1 run); eq "lock tomado no meio: o 1º segue e termina" 0 "$rc"; [ -d "$LOCK" ] && [ "$(cat "$LOCK/pid" 2>/dev/null)" = 4242424 ] && ok "o lock do novo dono (pid 4242424) não foi apagado na saída" || bad "o lock do novo dono foi apagado ou alterado na saída"
# tomada do lock velho: se o rename perde a corrida, para; find que falha não vira «lock novo demais para tomar»... nem «velho o bastante»
reset; mkdir "$LOCK"; echo 999999 > "$LOCK/pid"; touch -t 202001010000 "$LOCK"; rc=$(FAKE_MV_FAIL=1 PATH="$T/lockbin:$PATH" run); verdict PULADO; has "tomada que perde o rename: motivo" "$JSONL" 'outro_tomando_o_lock'; eq "tomada que perde o rename: nem olha o MBP" 0 "$(ncheck)"; [ -d "$LOCK" ] && ok "tomada que perde o rename: o lock do outro fica" || bad "tomada que perde o rename apagou o lock"
reset; mkdir "$LOCK"; rc=$(FAKE_FIND_FAIL=new PATH="$T/lockbin:$PATH" run); verdict PULADO; has "find que falha num lock sem pid: motivo" "$JSONL" 'lock_ilegivel'; eq "find que falha: nem olha o MBP (não toma)" 0 "$(ncheck)"
# MBP fora × preflight que veio: «98 sem preflight» é MBP fora (PULADO); 97 e 127 não são
reset; rm -f "$W/check.1"; echo 98 > "$W/check.1.rc"; rc=$(run); eq "MBP fora rc" 0 "$rc"; verdict PULADO; has "MBP fora: motivo" "$JSONL" 'inalcancavel'; eq "MBP fora: sem ssh" 0 "$(lines "$W/ssh.log")"
reset; rm -f "$W/check.1"; echo 97 > "$W/check.1.rc"; rc=$(run); eq "check 97 (configuração) rc" 1 "$rc"; verdict FALHOU; hasnt "check 97 não é MBP fora" "$JSONL" 'inalcancavel'
reset; rm -f "$W/check.1"; echo 127 > "$W/check.1.rc"; rc=$(run); eq "check 127 (sem mbp-run) rc" 1 "$rc"; verdict FALHOU
# presença (a do preflight, lida no MBP pela biblioteca de verdade)
reset; mkcheck 1 2921 uso input_recente 0 98; rc=$(run); eq "presença uso rc" 0 "$rc"; verdict PULADO; has "presença uso: motivo com o porquê" "$JSONL" 'presenca_uso:input_recente'; eq "presença uso: sem ssh" 0 "$(lines "$W/ssh.log")"
reset; mkcheck 1 2921 "" "" 0 98; rc=$(run); verdict PULADO; has "presença ilegível não é livre" "$JSONL" 'presenca_ilegivel'; eq "presença ilegível: sem ssh" 0 "$(lines "$W/ssh.log")"
reset; mkcheck 1 2921 livre bloqueada 1 99; rc=$(run); verdict PULADO; has "pausa gravada no MBP: motivo" "$JSONL" 'pausado_mbp'; eq "pausa no MBP: sem ssh" 0 "$(lines "$W/ssh.log")"
reset; rc=$(run); eq "recusa por RAM (rc 98 COM preflight) não é MBP fora: chegou ao ssh" 1 "$(lines "$W/ssh.log")"

# ================================================================================================================================
# B — o que fecha, mantém e recusa
# ================================================================================================================================
reset; world_basic; rc=$(run); eq "noite normal rc" 0 "$rc"; verdict OK
eq "osascript só nos três, do mais pesado ao mais leve" "$(printf 'quit|app.zen-browser.zen\nquit|com.anthropic.claudefordesktop\nquit|net.whatsapp.WhatsApp')" "$(osalog)"
eq "fechou" "Zen,Claude,WhatsApp" "$(jl 'closed|join(",")')"
eq "manteve (agente, lista por nome e por id, automação por porta, por perfil e por pipe)" "Arc,Brave Browser,Ghostty,Google Chrome,Microsoft Edge,Raycast,Shell,Tailscale,Terminal" "$(jl '.kept|map(.app)|sort|join(",")')"
eq "bundle só com extensão (.appex/.xpc) não é app: nem mantido, nem recusado, nem fechado" 0 "$(jl '.|[.kept[].app,.refused[].app,.closed[]]|map(select(.=="Weather"))|length')"
eq "liberou (soma do RSS dos fechados, MB: 3320 + 1171 + 585)" 5076 "$(jl freed_mb)"
eq "o Chrome é mantido POR CAUSA da instância de automação" "automacao" "$(jl '.kept[]|select(.app=="Google Chrome")|.why|split(":")[0]')"
eq "nada recusado" 0 "$(jl '.refused|length')"
eq "memória antes (a do preflight 1)" 2921 "$(jl avail_before)"; eq "memória depois (a do preflight 2)" 4650 "$(jl avail_after)"
eq "o MBP_HOST resolvido segue para as duas chamadas do --check" "$(printf 'MBP_HOST=athos@fake-mbp\nMBP_HOST=athos@fake-mbp')" "$(cat "$W/run.log" 2>/dev/null)"
has "ssh sem senha, com o host" "$W/ssh.log" '-o BatchMode=yes .*athos@fake-mbp bash -s$'; eq "um ssh só" 1 "$(lines "$W/ssh.log")"
hasnt "o mundo: os três saíram" "$W/world.tsv" '(Zen|Claude|WhatsApp)\.app/Contents/MacOS/(Zen|Claude|WhatsApp)'; has "o mundo: o Chrome e o Terminal ficaram" "$W/world.tsv" 'Google Chrome.app'
nokill "noite normal"; [ ! -e "$W/ssh.err" ] || [ ! -s "$W/ssh.err" ] && ok "o lado do MBP não escreveu em stderr" || bad "stderr do MBP: $(head -c 200 "$W/ssh.err")"
# o vigia do prazo (osascript de 20 s) não pode segurar o canal do ssh depois que o app já saiu
reset; mkapp Zen app.zen-browser.zen 3000000; s0=$SECONDS; rc=$(MBP_NQ_APP_TIMEOUT_S=40 run); [ $((SECONDS - s0)) -lt 30 ] && ok "ssh não fica preso esperando o vigia do prazo" || bad "ssh preso $((SECONDS - s0))s pelo vigia do prazo"
# o app que leva 1 s para sair: a espera vale; o que já tinha saído não é «lançado» de novo (o get name lançaria)
reset; mkapp Zen app.zen-browser.zen 3000000; echo "app.zen-browser.zen|slow" > "$W/osa.rules"; rc=$(MBP_NQ_WAIT_S=3 run); eq "app lento: esperou e contou como fechado" "Zen" "$(jl 'closed|join(",")')"
reset; mkapp Zen app.zen-browser.zen 3000000; echo "app.zen-browser.zen|gone" > "$W/osa.rules"; rc=$(run); hasnt "app que sumiu antes do evento: não é lançado" "$W/osa.log" '^launched'; eq "app que sumiu entre o ps e o quit: NÃO conta como fechado (não fui eu)" 0 "$(jl '.closed|length')"; eq "app que sumiu: mantido, motivo nao_rodando" "nao_rodando" "$(jl '.kept[0].why|split(":")[0]')"; eq "app que sumiu: não é recusa" 0 "$(jl '.refused|length')"; eq "app que sumiu: liberou 0 MB" 0 "$(jl freed_mb)"
reset; mkapp Zen app.zen-browser.zen 3000000; echo "app.zen-browser.zen|gone" > "$W/osa.rules"; rc=$(run --dry-run); hasnt "ensaio: o get name não lança o app que sumiu" "$W/osa.log" '^launched'
# o gate ga-niwhqu6: bundle cujos únicos processos são extensões (.appex/.xpc) NÃO é app em execução: nem quit, nem espera, nem log, nem memória de depois
reset; mkappex Weather com.apple.weather 50000; s0=$SECONDS; rc=$(MBP_NQ_WAIT_S=20 run); eq "só extensão: rc" 0 "$rc"; verdict OK
eq "só extensão: nenhum evento chega ao osascript" 0 "$(lines "$W/osa.log")"; eq "só extensão: nada fechado, recusado nem mantido" 0 "$(jl '.|(.closed|length) + (.refused|length) + (.kept|length)')"
[ $((SECONDS - s0)) -lt 10 ] && ok "só extensão: nada foi esperado (WAIT_S=20)" || bad "só extensão: esperou $((SECONDS - s0))s"; eq "só extensão: sem memória de depois" null "$(jl avail_after)"
# o macOS diz «não está em execução» embora o ps ainda liste um processo dele: mantido, sem espera, sem memória de recusa, sem MB liberado
reset; mkapp Zen app.zen-browser.zen 3000000; echo "app.zen-browser.zen|idle" > "$W/osa.rules"; s0=$SECONDS; rc=$(MBP_NQ_WAIT_S=20 run); verdict OK
eq "nq_idle: mantido com motivo nao_rodando" "nao_rodando" "$(jl '.kept[0].why|split(":")[0]')"; eq "nq_idle: não é fechado" 0 "$(jl '.closed|length')"; eq "nq_idle: não é recusa" 0 "$(jl '.refused|length')"; eq "nq_idle: liberou 0 MB" 0 "$(jl freed_mb)"
[ $((SECONDS - s0)) -lt 10 ] && ok "nq_idle: sem espera (WAIT_S=20)" || bad "nq_idle: esperou $((SECONDS - s0))s"; [ -z "$(ls "$STATE" 2>/dev/null)" ] && ok "nq_idle: não entra na memória de recusas" || bad "nq_idle gravou a memória de recusas"
reset; mkapp Zen app.zen-browser.zen 3000000; echo "app.zen-browser.zen|idle" > "$W/osa.rules"; at 14 0; rc=$(run --dry-run); eq "ensaio com nq_idle: nao_rodando, nada em would_close" "nao_rodando|0" "$(jl '.kept[0].why|split(":")[0]'  )|$(jl '.would_close|length')"
# rc 0 com uma resposta que o script não conhece (ou sem resposta): não sei o que houve, então o app FICA, é recusa e não se espera
for m in garbled silent; do reset; mkapp Notes com.apple.Notes 500000; echo "com.apple.Notes|$m" > "$W/osa.rules"; s0=$SECONDS; rc=$(MBP_NQ_WAIT_S=20 run); verdict OK
  eq "resposta $m: recusa resposta_inesperada" "resposta_inesperada" "$(jl '.refused[0].why|split(":")[0]')"; eq "resposta $m: não é fechado nem mantido" 0 "$(jl '.|(.closed|length) + (.kept|length)')"
  [ $((SECONDS - s0)) -lt 10 ] && ok "resposta $m: sem espera (WAIT_S=20)" || bad "resposta $m: esperou $((SECONDS - s0))s"; nokill "resposta $m"; done
# a faxina da memória de recusas: some a velha, fica a de hoje
reset; mkdir -p "$STATE"; echo velho > "$STATE/refused.1"; touch -t 202001010000 "$STATE/refused.1"; echo novo > "$STATE/refused.recente"; rc=$(run); [ ! -e "$STATE/refused.1" ] && [ -e "$STATE/refused.recente" ] && ok "faxina: some a memória velha, fica a recente" || bad "faxina da memória de recusas"
# app que pede para salvar: o evento volta 0 e o app FICA; nunca matar
reset; mkapp Notes com.apple.Notes 500000; echo "com.apple.Notes|save" > "$W/osa.rules"; rc=$(run); verdict OK
eq "pediu para salvar: recusou" "Notes" "$(jl '.refused|map(.app)|join(",")')"; eq "pediu para salvar: motivo" "ficou_aberto" "$(jl '.refused[0].why|split(":")[0]')"; eq "não contou como fechado" 0 "$(jl '.closed|length')"; has "o app continua no mundo" "$W/world.tsv" 'Notes.app'; nokill "pediu para salvar"; eq "quit enviado e recusado: a memória de depois É medida (pode ter liberado)" 4650 "$(jl avail_after)"
reset; mkapp Notes com.apple.Notes 500000; echo "com.apple.Notes|denied" > "$W/osa.rules"; rc=$(run); eq "permissão negada: motivo traz o erro do macOS" "negado" "$(jl '.refused[0].why|split(":")[0]')"; has "permissão negada: -1743 no log" "$JSONL" '1743'; eq "negada não é fechada" 0 "$(jl '.closed|length')"
reset; mkapp Notes com.apple.Notes 500000; echo "com.apple.Notes|hang" > "$W/osa.rules"; rc=$(MBP_NQ_APP_TIMEOUT_S=1 run); eq "osascript que trava: motivo" "timeout" "$(jl '.refused[0].why|split(":")[0]')"; nokill "osascript que trava"
has "o kill do prazo mirou só o osascript" "$W/kill.log" '^[0-9]+$'
# a corrida do gate: o vigia ainda VIVE um instante depois do kill (KILL_LINGER), e o prazo tem de sair como timeout mesmo assim, 3 vezes seguidas
for i in 1 2 3; do reset; mkapp Notes com.apple.Notes 500000; echo "com.apple.Notes|hang" > "$W/osa.rules"; rc=$(KILL_LINGER=1 MBP_NQ_APP_TIMEOUT_S=1 run); eq "prazo com o vigia ainda vivo depois do kill ($i): timeout, não rc143" "timeout" "$(jl '.refused[0].why|split(":")[0]')"; done
reset; mkapp Zen app.zen-browser.zen 3000000; echo "app.zen-browser.zen|psdie" > "$W/osa.rules"; rc=$(run); eq "ps morreu depois do quit: não afirmo que fechou" "nao_sei" "$(jl '.refused[0].why|split(":")[0]')"; eq "ps morreu: nada contado como fechado" 0 "$(jl '.closed|length')"
# o Athos volta no meio: para na hora; e a leitura que falha não é «livre»
reset; mkapp Zen app.zen-browser.zen 3000000; mkapp Claude com.anthropic.claudefordesktop 1200000; echo "app.zen-browser.zen|flip" > "$W/osa.rules"; rc=$(run); eq "presença virou uso no meio: 1 só app tocado" "quit|app.zen-browser.zen" "$(osalog)"; eq "parou por presença" "presence_uso" "$(jl stop)"; eq "o que já fechou está no log" "Zen" "$(jl 'closed|join(",")')"
has "o stop traz o porquê do instante da parada (input_recente), não o do começo da rodada (bloqueada)" "$W/ssh.out" '^nq:stop\|presence_uso\|input_recente$'
reset; mkapp Zen app.zen-browser.zen 3000000; echo "uso input_recente" > "$W/presence"; rc=$(run); eq "Athos já voltou antes do 1º app: nada tocado" 0 "$(lines "$W/osa.log")"; eq "parou por presença (antes do 1º)" "presence_uso" "$(jl stop)"
reset; mkapp Zen app.zen-browser.zen 3000000; : > "$W/paused"; rc=$(run); eq "pausa gravada no MBP no meio: nada tocado" 0 "$(lines "$W/osa.log")"; eq "parou por pausa" "pausado" "$(jl stop)"
reset; mkapp Zen app.zen-browser.zen 3000000; mkapp Claude com.anthropic.claudefordesktop 1200000; echo "app.zen-browser.zen|hang" > "$W/osa.rules"; rc=$(MBP_NQ_APP_TIMEOUT_S=4 MBP_NQ_TOTAL_S=4 run); eq "prazo total estourado: o 2º app não é tocado" "quit|app.zen-browser.zen" "$(osalog)"; eq "parou por tempo" "tempo" "$(jl stop)"
# o que não se consegue ler nunca vira «pode fechar»
reset; mkapp Zen app.zen-browser.zen 3000000; mkapp Sem com.sem.plist 100000; rm -f "$W/Apps/Sem.app/Contents/Info.plist"; rc=$(run); eq "Info.plist sumido: só o outro é tocado" "quit|app.zen-browser.zen" "$(osalog)"; eq "Info.plist sumido: mantido, motivo ilegível" "ilegivel" "$(jl '.kept[]|select(.app=="Sem")|.why|split(":")[0]')"
reset; mkapp Zen app.zen-browser.zen 3000000; mkapp Flaky com.flaky.app 100000 FLAKY=1; rc=$(run); eq "plist que falha por E/S (não por chave ausente): só o outro é tocado" "quit|app.zen-browser.zen" "$(osalog)"; eq "plist instável: mantido como ilegível" "ilegivel" "$(jl '.kept[]|select(.app=="Flaky")|.why|split(":")[0]')"
reset; mkapp Zen app.zen-browser.zen 3000000; echo '# sem presence_eval' > "$T/lib-quebrada.sh"; rc=$(MBP_NQ_PRESENCE_LIB="$T/lib-quebrada.sh" run); eq "biblioteca de presença sem presence_eval: nada é tocado" 0 "$(lines "$W/osa.log")"; eq "biblioteca quebrada: parou por presença" "presence_uso" "$(jl stop)"
reset; mkapp Mau 'com.evil"; do shell script "x' 100000; rc=$(run); eq "id fora do alfabeto nunca chega ao osascript" 0 "$(lines "$W/osa.log")"; eq "id fora do alfabeto: mantido" "id_invalido" "$(jl '.kept[0].why|split(":")[0]')"
reset; mkapp Zen app.zen-browser.zen 3000000; rc=$(FAKE_PS_FAIL=1 run); eq "ps que falha rc" 1 "$rc"; verdict FALHOU; eq "ps que falha: nada tocado" 0 "$(lines "$W/osa.log")"; has "ps que falha: motivo" "$JSONL" 'listagem'
reset; proc "/usr/sbin/sshd -i" 5000 ""; rc=$(run); eq "ps ok e nenhum app: OK, não FALHOU" 0 "$rc"; verdict OK; eq "nenhum app: nada fechado" 0 "$(jl '.closed|length')"; eq "nada fechado: sem memória de depois (não se mede à toa)" null "$(jl avail_after)"; eq "nada fechado: liberou 0" 0 "$(jl freed_mb)"
# lista de manter do Athos (nome sem caixa ou id), lida por inteiro: linha ruim ao lado de boas = nada é tocado
reset; mkapp Zen app.zen-browser.zen 3000000; mkapp Claude com.anthropic.claudefordesktop 1200000; mkapp WhatsApp net.whatsapp.WhatsApp 600000
printf '# o que o Athos quer aberto\nWhatsApp\n\ncom.anthropic.claudefordesktop\n' > "$CITY/.gc/mbp-night-quit.keep"; rc=$(run); eq "lista de manter (nome com caixa mista, e id): só o Zen é tocado" "quit|app.zen-browser.zen" "$(osalog)"; eq "lista de manter: motivo" "lista" "$(jl '.kept[]|select(.app=="WhatsApp")|.why|split(":")[0]')"
again; printf 'whatsapp\nruim;nome\n' > "$CITY/.gc/mbp-night-quit.keep"; : > "$W/osa.log"; : > "$W/ssh.log"; rc=$(run); eq "linha ruim na lista: rc" 1 "$rc"; verdict FALHOU; eq "linha ruim: nem ssh" 0 "$(lines "$W/ssh.log")"; has "linha ruim: motivo" "$JSONL" 'lista_manter_invalida'
if [ "$(id -u)" -ne 0 ]; then again; printf 'whatsapp\n' > "$CITY/.gc/mbp-night-quit.keep"; chmod 000 "$CITY/.gc/mbp-night-quit.keep"; rc=$(run); eq "lista ilegível: rc" 1 "$rc"; has "lista ilegível: motivo" "$JSONL" 'lista_manter_ilegivel'; eq "lista ilegível: nem ssh" 0 "$(lines "$W/ssh.log")"; fi
# quem recusou não é reperguntado na mesma noite (uma noite = 22:00 até 07:00), e volta a ser na seguinte
reset; mkapp Notes com.apple.Notes 500000; echo "com.apple.Notes|save" > "$W/osa.rules"; at 22 30; rc=$(run); again; at 23 10; rc=$(run)
eq "recusou às 22:30: às 23:10 não é reperguntado" 1 "$(lines "$W/osa.log")"; eq "na 2ª rodada fica como mantido, com o porquê" "recusou_esta_noite" "$(jl '.kept[]|select(.app=="Notes")|.why|split(":")[0]')"
again; dia 1 1 10; rc=$(run); eq "01:10 do dia seguinte ainda é a MESMA noite" 1 "$(lines "$W/osa.log")"; again; dia 1 22 30; rc=$(run); eq "22:30 do dia seguinte é outra noite: pergunta de novo" 2 "$(lines "$W/osa.log")"
# ensaio: lista e testa a permissão com evento inofensivo, não fecha nada, vale a qualquer hora
reset; world_basic; echo "com.apple.Notes|denied" > "$W/osa.rules"; mkapp Notes com.apple.Notes 500000; at 14 0; echo "uso input_recente" > "$W/presence"; mkcheck 1 2921 uso input_recente 0 98; : > "$CITY/.gc/mbp-night-quit.off"; rc=$(run --dry-run); eq "ensaio rc" 0 "$rc"
eq "ensaio: só eventos inofensivos" 0 "$(grep -c '^quit|' "$W/osa.log")"; eq "ensaio: testou a permissão em todo candidato" 4 "$(grep -c '^probe|' "$W/osa.log")"; eq "ensaio: diz o que fecharia" "Zen,Claude,WhatsApp" "$(jl 'would_close|join(",")')"; eq "ensaio: marcado no log" true "$(jl dry)"
eq "ensaio: o que a permissão negaria aparece" "Notes" "$(jl '.refused|map(.app)|join(",")')"; eq "ensaio: nenhum fechado" 0 "$(jl '.closed|length')"; eq "ensaio: não pergunta nada ao mbp-run" 0 "$(ncheck)"; has "ensaio: o mundo intacto" "$W/world.tsv" 'Zen.app/Contents/MacOS'; [ ! -e "$STATE" ] || [ -z "$(ls "$STATE" 2>/dev/null)" ] && ok "ensaio não grava memória de recusa" || bad "ensaio gravou estado"
# raízes padrão: sem MBP_NQ_ROOTS vale ~/Applications do MBP; app fora delas é ignorado
reset; mkdir -p "$W/home/Applications"; d="$W/home/Applications/Meu.app/Contents"; mkdir -p "$d/MacOS"; echo "CFBundleIdentifier=com.meu.app" > "$d/Info.plist"; proc "$d/MacOS/Meu" 100000 com.meu.app
mkdir -p "$W/Outro/Foo.app/Contents"; echo "CFBundleIdentifier=com.outro.foo" > "$W/Outro/Foo.app/Contents/Info.plist"; proc "$W/Outro/Foo.app/Contents/MacOS/Foo" 900000 com.outro.foo
rc=$(env -u MBP_NQ_ROOTS HOME="$W/home" "$BASH" "$SUT" >"$T/out" 2>"$T/err"; echo $?); eq "raízes padrão: só o app do ~/Applications é tocado" "quit|com.meu.app" "$(osalog)"

# ================================================================================================================================
# C — o log, o ssh e o host
# ================================================================================================================================
reset; mkapp Zen app.zen-browser.zen 3000000; mkcheck 1 "" livre bloqueada 0 98; rm -f "$W/check.2"; rc=$(run); eq "RAM ilegível: segue e fecha" "quit|app.zen-browser.zen" "$(osalog)"; eq "RAM antes ilegível = null, não 0" null "$(jl avail_before)"; eq "RAM depois sem preflight = null" null "$(jl avail_after)"; verdict OK
reset; mkapp Zen app.zen-browser.zen 3000000; rc=$(FAKE_SSH_RC=255 run); eq "ssh que não conecta rc" 1 "$rc"; verdict FALHOU; has "ssh que cai: motivo" "$JSONL" 'ssh'; [ ! -d "$LOCK" ] && ok "lock liberado também na falha" || bad "lock ficou após a falha"
reset; mkapp Zen app.zen-browser.zen 3000000; mkapp Claude com.anthropic.claudefordesktop 1200000; rc=$(FAKE_SSH_DROP_END=1 run); eq "saída sem a linha final: rc" 1 "$rc"; verdict FALHOU; has "saída truncada: motivo" "$JSONL" 'incompleta'; eq "o que já constava como fechado não se perde" "Zen,Claude" "$(jl 'closed|join(",")')"
printf '#!/bin/sh\n[ "$1" = athoss-macbook-pro.local ]\n' > "$T/fake-probe.sh"; chmod +x "$T/fake-probe.sh"
reset; mkapp Zen app.zen-browser.zen 3000000; rc=$(MBP_HOST= MBP_HOST_PROBE="$T/fake-probe.sh" run); has "host resolvido pela sonda: o ssh usa a LAN quando só ela responde" "$W/ssh.log" 'athos@athoss-macbook-pro.local bash -s$'; eq "o mesmo host vai ao --check (sem sondar de novo)" "MBP_HOST=athos@athoss-macbook-pro.local" "$(head -n 1 "$W/run.log")"
reset; rc=$("$BASH" "$SUT" --nao-existe >"$T/out" 2>"$T/err"; echo $?); eq "opção desconhecida: rc 2" 2 "$rc"

# ================================================================================================================================
# CONTROLES NEGATIVOS — cada mutante tira UMA guarda; o caso correspondente das seções A/B/C tem de pegar o desvio. M: o código LIMPO não pode
# satisfazer a condição (controle de vivo: sem ele a «morte» seria vazia) e o mutante TEM de satisfazê-la. O trecho velho tem de aparecer em UMA linha só.
# ================================================================================================================================
mut() { # id alvo(SUT|REM) trecho-velho trecho-novo
  local src=$SUT; [ "$2" != REM ] || src=$REM
  awk -v old="$3" -v new="$4" 'i = index($0, old) { n++; $0 = substr($0, 1, i - 1) new substr($0, i + length(old)) } { print } END { exit n != 1 }' "$src" > "$T/m$1.sh" \
    || { bad "M$1: «$3» não aparece em exatamente uma linha"; return 1; }
  chmod +x "$T/m$1.sh"; }
M() { # id alvo velho novo cenário condição descrição
  local id=$1 tgt=$2 sc=$5 cond=$6; mut "$id" "$tgt" "$3" "$4" || return
  unset SUT_UNDER_TEST MBP_NQ_REMOTE; eval "$sc"; if eval "$cond"; then bad "M$id controle: o código LIMPO já satisfaz «$cond»"; return; fi
  if [ "$tgt" = SUT ]; then export SUT_UNDER_TEST="$T/m$id.sh" MBP_NQ_REMOTE="$REM"; else export MBP_NQ_REMOTE="$T/m$id.sh"; fi
  eval "$sc"; if eval "$cond"; then ok "M$id morto: $7"; else bad "M$id SOBREVIVEU: $7"; fi; unset SUT_UNDER_TEST MBP_NQ_REMOTE; }
r() { run >/dev/null; }
reached() { [ "$(lines "$W/ssh.log")" = 1 ]; }; osan() { [ "$(lines "$W/osa.log")" = "$1" ]; }; osahas() { grep -q -- "$1" "$W/osa.log" 2>/dev/null; }
sc_fora() { reset; at 14 0; r; };                          sc_noflag() { reset; rm -f "$CITY/.gc/mbp-offload.on"; r; }
sc_pausa() { reset; : > "$CITY/.gc/mbp-offload.pause"; r; }; sc_off() { reset; : > "$CITY/.gc/mbp-night-quit.off"; r; }
sc_uso() { reset; mkcheck 1 2921 uso input_recente 0 98; r; }; sc_ilegivel() { reset; mkcheck 1 2921 "" "" 0 98; r; }
sc_rc97() { reset; rm -f "$W/check.1"; echo 97 > "$W/check.1.rc"; r; };  sc_pausembp() { reset; mkcheck 1 2921 livre bloqueada 1 99; r; }
sc_keepbad() { reset; printf 'ruim;nome\n' > "$CITY/.gc/mbp-night-quit.keep"; r; }
sc_dropend() { reset; mkapp Zen app.zen-browser.zen 3000000; FAKE_SSH_DROP_END=1 r; }
sc_lockvivo() { reset; sleep 30 & local h=$!; mkdir "$LOCK"; echo "$h" > "$LOCK/pid"; r; kill "$h" 2>/dev/null; wait "$h" 2>/dev/null; }
sc_knob() { reset; at 22 30; MBP_NQ_FROM_H=abc MBP_NQ_TO_H= r; }
sc_twice() { reset; mkapp Notes com.apple.Notes 500000; echo "com.apple.Notes|save" > "$W/osa.rules"; r; again; at 23 10; r; }
sc_noite() { reset; mkapp Notes com.apple.Notes 500000; echo "com.apple.Notes|save" > "$W/osa.rules"; r; again; dia 1 1 10; r; }
sc_basic() { reset; world_basic; r; }
sc_one() { reset; mkapp "$1" "$2" 100000 "${3:-}" "${4:-}"; r; }   # um app só: nome, id, linha extra do Info.plist, argumentos do processo
sc_two() { reset; mkapp Zen app.zen-browser.zen 3000000; mkapp Claude com.anthropic.claudefordesktop 1200000; r; }
sc_pyarg() { reset; mkapp WhatsApp net.whatsapp.WhatsApp 600000; proc "/usr/bin/python3 $W/Apps/WhatsApp.app/Contents/MacOS/x.py" 700000 ""; r; }
sc_keep() { reset; mkapp WhatsApp net.whatsapp.WhatsApp 600000; mkapp Claude com.anthropic.claudefordesktop 1200000; printf 'WhatsApp\ncom.anthropic.claudefordesktop\n' > "$CITY/.gc/mbp-night-quit.keep"; r; }
sc_lockvelho() { reset; sleep 30 & local h=$!; mkdir "$LOCK"; echo "$h" > "$LOCK/pid"; touch -t 202001010000 "$LOCK"; r; kill "$h" 2>/dev/null; wait "$h" 2>/dev/null; }
sc_flaky() { reset; mkapp Flaky com.flaky.app 100000 FLAKY=1; r; }
sc_libq() { reset; mkapp Zen app.zen-browser.zen 3000000; echo '# sem presence_eval' > "$T/lib-quebrada.sh"; MBP_NQ_PRESENCE_LIB="$T/lib-quebrada.sh" r; }
sc_slow() { reset; mkapp Zen app.zen-browser.zen 3000000; echo "app.zen-browser.zen|slow" > "$W/osa.rules"; MBP_NQ_WAIT_S=3 r; }
sc_gone() { reset; mkapp Zen app.zen-browser.zen 3000000; echo "app.zen-browser.zen|gone" > "$W/osa.rules"; r; }
sc_away() { reset; r; }; sc_h08() { reset; at 8 30; MBP_NQ_FROM_H=08 MBP_NQ_TO_H=09 r; }
sc_tz() { reset; at 19 30; tzrun Etc/GMT+3 >/dev/null; }; sc_tzmin() { reset; export MBP_NQ_NOW=1796607900; tzrun Asia/Kolkata >/dev/null; at 22 30; }
sc_faxina() { reset; mkdir -p "$STATE"; echo velho > "$STATE/refused.1"; touch -t 202001010000 "$STATE/refused.1"; r; }
sc_flip() { reset; mkapp Zen app.zen-browser.zen 3000000; mkapp Claude com.anthropic.claudefordesktop 1200000; echo "app.zen-browser.zen|flip" > "$W/osa.rules"; r; }
sc_denied() { reset; mkapp Notes com.apple.Notes 500000; echo "com.apple.Notes|denied" > "$W/osa.rules"; r; }
sc_save() { reset; mkapp Notes com.apple.Notes 500000; echo "com.apple.Notes|save" > "$W/osa.rules"; r; }
sc_noplist() { reset; mkapp Sem com.sem.plist 100000; rm -f "$W/Apps/Sem.app/Contents/Info.plist"; r; }
sc_evil() { reset; mkapp Mau 'com.evil"; do shell script "x' 100000; r; };   sc_psfail() { reset; mkapp Zen app.zen-browser.zen 3000000; FAKE_PS_FAIL=1 r; }
sc_race() { reset; mkapp Notes com.apple.Notes 500000; echo "com.apple.Notes|hang" > "$W/osa.rules"; KILL_LINGER=1 MBP_NQ_APP_TIMEOUT_S=1 r; }
sc_steal() { reset; mkapp Zen app.zen-browser.zen 3000000; FAKE_SSH_STEAL=1 r; }
sc_mvfail() { reset; mkdir "$LOCK"; echo 999999 > "$LOCK/pid"; touch -t 202001010000 "$LOCK"; FAKE_MV_FAIL=1 PATH="$T/lockbin:$PATH" r; }
sc_findfail() { reset; mkdir "$LOCK"; FAKE_FIND_FAIL=new PATH="$T/lockbin:$PATH" r; }
sc_hang() { reset; mkapp Notes com.apple.Notes 500000; echo "com.apple.Notes|hang" > "$W/osa.rules"; MBP_NQ_APP_TIMEOUT_S=1 r; }
sc_total() { reset; mkapp Zen app.zen-browser.zen 3000000; mkapp Claude com.anthropic.claudefordesktop 1200000; echo "app.zen-browser.zen|hang" > "$W/osa.rules"; MBP_NQ_APP_TIMEOUT_S=4 MBP_NQ_TOTAL_S=4 r; }
sc_dry() { reset; world_basic; at 14 0; run --dry-run >/dev/null; }
sc_appex() { reset; mkappex Weather com.apple.weather 50000; r; }
sc_idle() { reset; mkapp Zen app.zen-browser.zen 3000000; echo "app.zen-browser.zen|idle" > "$W/osa.rules"; r; }
sc_garbled() { reset; mkapp Notes com.apple.Notes 500000; echo "com.apple.Notes|garbled" > "$W/osa.rules"; r; }
sc_silent() { reset; mkapp Notes com.apple.Notes 500000; echo "com.apple.Notes|silent" > "$W/osa.rules"; r; }
sc_psdie() { reset; mkapp Zen app.zen-browser.zen 3000000; echo "app.zen-browser.zen|psdie" > "$W/osa.rules"; r; }
sc_usoremoto() { reset; mkapp Zen app.zen-browser.zen 3000000; echo "uso input_recente" > "$W/presence"; r; }
sc_pausaremota() { reset; mkapp Zen app.zen-browser.zen 3000000; : > "$W/paused"; r; }
sc_roots() { reset; mkdir -p "$W/home/Applications/Meu.app/Contents"; echo "CFBundleIdentifier=com.meu.app" > "$W/home/Applications/Meu.app/Contents/Info.plist"; proc "$W/home/Applications/Meu.app/Contents/MacOS/Meu" 100000 com.meu.app
  env -u MBP_NQ_ROOTS HOME="$W/home" "$BASH" "${SUT_UNDER_TEST:-$SUT}" >/dev/null 2>&1; }
M 1 SUT 'in_window || finish PULADO fora_da_janela nolog' 'true' sc_fora '[ "$(ncheck)" = 1 ]' "sem a janela o job olha o MBP às 14:00"
M 2 SUT '[ -f "$OFFLOAD_ON" ] || finish PULADO offload_desligado' 'true' sc_noflag '[ "$(ncheck)" = 1 ]' "sem a chave do offload age com o MBP fora de uso"
M 3 SUT '[ ! -e "$PAUSEFILE" ] || finish PULADO pausado_local' 'true' sc_pausa '[ "$(ncheck)" = 1 ]' "ignora a pausa do Athos"
M 4 SUT '[ ! -e "$OFFFILE" ] || finish PULADO desligado_off' 'true' sc_off '[ "$(ncheck)" = 1 ]' "o kill switch .off não desliga"
M 5 SUT 'uso) finish PULADO "presenca_uso:${PWHY:-?}" ;;' 'uso) ;;' sc_uso reached "age com o Athos usando o MBP"
M 6 SUT '*) finish PULADO presenca_ilegivel ;; esac' '*) ;; esac' sc_ilegivel reached "presença ilegível vira livre"
M 7 SUT '98) finish PULADO inalcancavel ;;' '97|98) finish PULADO inalcancavel ;;' sc_rc97 '[ "$(jl verdict)" = PULADO ]' "erro de configuração (97) vira «MBP fora»"
M 8 SUT '[ "$(pf "$chk" paused)" != 1 ] || finish PULADO pausado_mbp' 'true' sc_pausembp reached "ignora a pausa gravada no MBP"
M 9 SUT '[ -z "$bad" ] || finish FALHOU "lista_manter_invalida (linha: $bad)"' 'true' sc_keepbad reached "lista de manter com linha ruim segue (perde a proteção)"
M 10 SUT '[ ! -r "$SKIPF" ] ||' 'true ||' sc_twice 'osan 2' "reergunta, na mesma noite, quem pediu para salvar (o mini)"
M 11 SUT 'if ! out_has end; then' 'if false; then' sc_dropend '[ "$(jl verdict)" = OK ]' "saída truncada vira OK"
M 12 SUT '|| finish PULADO "outro_em_andamento (pid $o)"' '|| true' sc_lockvivo '[ "$(ncheck)" = 1 ]' "toma o lock de um dono vivo"
M 13 SUT 'num_or "${MBP_NQ_FROM_H:-}" 22' 'num_or "${MBP_NQ_FROM_H:-}" 0' sc_knob '[ "$(ncheck)" = 0 ]' "limite ilegível não volta ao padrão"
M 14 SUT 'NIGHT=$(( (NOW + TZOFF - TO_H * 3600) / 86400 ))' 'NIGHT=$(( (NOW + TZOFF) / 86400 ))' sc_noite 'osan 2' "a noite vira à meia-noite (a recusa das 22:30 não vale às 01:10)"
M 15 REM 'nq_in_list "$keepall" "$lname" ||' 'false ||' 'sc_one Ghostty com.example.ghostty-fork' 'osahas ghostty-fork' "a lista embutida deixa de casar pelo NOME"
M 34 REM '|| nq_in_list "$keepall" "$lbid"' '|| false' 'sc_one Shell com.googlecode.iterm2' 'osahas iterm2' "a lista embutida deixa de casar pelo ID"
M 36 REM "'%s|%s' \"\$NQ_BUILTIN_KEEP\" \"\$NQ_KEEP\"" "'%s' \"\$NQ_BUILTIN_KEEP\"" sc_keep 'osahas net.whatsapp' "a lista do Athos deixa de valer (só a embutida)"
M 37 REM "\"\$NQ_KEEP\" | tr 'A-Z' 'a-z')" "\"\$NQ_KEEP\" | cat)" sc_keep 'osahas net.whatsapp' "a lista do Athos deixa de ser sem caixa («WhatsApp» não casa «whatsapp»)"
M 16 REM 'chrome-cdp|remote-debugging-port' 'remote-debugging-port' 'sc_one Arc company.thebrowser.arc "" " --user-data-dir=/Users/athos/.chrome-cdp"' 'osahas company.thebrowser.arc' "o perfil chrome-cdp deixa de proteger o app"
M 35 REM 'chrome-cdp|remote-debugging-port' 'chrome-cdp' 'sc_one "Brave Browser" com.brave.Browser "" " --remote-debugging-port=9333"' 'osahas com.brave.Browser' "a porta de depuração deixa de proteger o app"
M 17 REM 'if [ "$r" -eq 0 ]; then nq_app kept "$bid" "$name" "$mb" "agente' 'if false; then nq_app kept "$bid" "$name" "$mb" "agente' 'sc_one Raycast com.raycast.macos LSUIElement=true' '[ "$(jl ".kept[0].why|split(\":\")[0]")" != agente ]' "o agente de barra de menu perde o rótulo «agente» (segue protegido pela outra camada)"
M 18 REM 'if [ -n "$NQ_HALT" ]; then nq_emit' 'if false; then nq_emit' sc_flip 'osan 2' "não reavalia a presença entre os apps"
M 19 REM '2) nq_app refused "$bid" "$name" "$mb" "$(nq_why "$NQ_RC")"; continue ;;' '2) ;;' sc_denied '[ "$(jl ".refused[0].why|split(\":\")[0]")" = ficou_aberto ]' "rc do osascript ignorado (negado vira «ficou aberto»)"
M 20 REM 'nq_wait_gone "$b"; w=$?' 'w=0' sc_save '[ "$(jl "closed|join(\",\")")" = Notes ]' "rc 0 do quit vira «fechou» (o app que pediu para salvar fica)"
M 21 REM "'') nq_app kept - \"\$name\" \"\$mb\" \"ilegivel: Info.plist sem CFBundleIdentifier legível\"; continue ;;" "'') ;;" sc_noplist '[ "$(jl ".kept[0].why|split(\":\")[0]")" != ilegivel ]' "Info.plist ilegível perde o rótulo «ilegivel» (segue protegido pela chave vazia)"
M 22 REM '*[!A-Za-z0-9._-]*) nq_app kept - "$name" "$mb" "id_invalido: fora de [A-Za-z0-9._-]"; continue ;;' '*[!A-Za-z0-9._-]*) ;;' sc_evil 'osahas evil' "id estranho chega ao osascript"
M 23 REM 'list=$(nq_apps) || { nq_emit "fail|listagem_falhou (ps)"; return 3; }' 'list=$(nq_apps) || list=""' sc_psfail '[ "$(jl verdict)" = OK ]' "ps quebrado vira «nenhum app»"
M 24 REM 'index(b, R[k] "/") == 1' 'index(b, R[k] "/") > 0' sc_pyarg '[ "$(jl ".kept|length")" != 0 ]' "argumento que cita um app vira o app"
M 25 REM 'kill "$pid" )' 'kill -9 "$pid" )' sc_hang 'grep -q -- "-9" "$W/kill.log"' "o prazo força (-9)"
M 26 REM 'if [ $((SECONDS - NQ_T0)) -ge "$NQ_TOTAL_S" ]; then NQ_HALT=tempo;' 'if false; then NQ_HALT=tempo;' sc_total 'osan 2' "sem prazo total"
M 27 REM '[ "$NQ_DRY" != 1 ] || v=probe' 'true' sc_dry 'osahas "^quit|"' "o ensaio fecha de verdade"
M 28 REM 'sort -t "$TAB" -k1,1nr' 'sort -t "$TAB" -k1,1n' sc_two '[ "$(head -n 1 "$W/osa.log")" != "quit|app.zen-browser.zen" ]' "fecha o mais leve primeiro"
M 29 REM 'l=$(nq_apps) || return 2' 'l=$(nq_apps) || return 1' sc_psdie '[ "$(jl "closed|join(\",\")")" = Zen ]' "ps que falha depois do quit vira «saiu»"
M 30 REM 'if nq_in_list "$skipall" "$lbid"; then' 'if false; then' sc_twice 'osan 2' "reergunta quem recusou (o lado do MBP)"
M 31 REM 'elif [ "${PR_MODE:-}" != livre ]; then' 'elif false; then' sc_usoremoto 'osan 1' "age com a presença «uso» lida no MBP"
M 32 REM 'if [ "${PR_PAUSED:-0}" = 1 ]; then' 'if false; then' sc_pausaremota 'osan 1' "ignora a pausa gravada no MBP no meio da rodada"
M 33 REM ':$HOME/Applications}' '}' sc_roots 'osan 0' "as raízes padrão perdem o ~/Applications"
M 38 SUT '[ "$s" = - ] && TZOFF=$(( -TZOFF ))' 'true' sc_tz '[ "$(ncheck)" = 1 ]' "o sinal do fuso inverte (a janela anda 6 h)"
M 39 SUT 'mm=${z:3:2}' 'mm=00' sc_tzmin '[ "$(ncheck)" = 1 ]' "os minutos do fuso se perdem"
M 40 SUT 'FROM_H=$((10#$(num_or' 'FROM_H=$(($(num_or' sc_h08 '[ "$(ncheck)" != 1 ]' "o limite 08 vira octal inválido"
M 41 SUT 'AWAY_S=$(num_or "${MBP_AWAY_IDLE_S:-}" 600)' 'AWAY_S=$(num_or "${MBP_AWAY_IDLE_S:-}" 60)' sc_away '[ "$(head -n 1 "$W/away.log")" != 600 ]' "«ociosa» passa a valer 60 s"
M 42 REM 'mb=$((rss / 1024))' 'mb=$((rss / 1000))' sc_two '[ "$(jl freed_mb)" != 4100 ]' "o MB liberado sai errado (2929 + 1171)"
M 43 REM 'sleep 1; i=$((i + 1))' 'return 1' sc_slow '[ "$(jl "closed|length")" = 0 ]' "não espera o app terminar de sair"
M 44 REM "-e 'if application id bid is running then'" "-e 'if true then'" sc_gone 'osahas "^launched"' "o evento LANÇA o app que já tinha saído"
M 45 SUT 'find "$STATE" -type f -mtime +3 -delete 2>/dev/null' 'true' sc_faxina '[ -e "$STATE/refused.1" ]' "a memória de recusas nunca é faxinada"
M 46 SUT '|| [ -n "$old" ]' '' sc_lockvelho '[ "$(ncheck)" = 0 ]' "lock de pid reaproveitado desliga o job para sempre"
M 47 REM 'else nq_plist "$1" CFBundleIdentifier >/dev/null || return 2; fi' 'else :; fi' sc_flaky 'osahas com.flaky.app' "plutil que falha por E/S vira «app comum» (e fecha)"
M 48 REM 'elif [ "${PR_MODE:-}" != livre ]; then' 'elif [ "${PR_MODE:-}" = uso ]; then' sc_libq 'osan 1' "presença ilegível (lib sem presence_eval) vira «livre»"
M 49 REM 'if [ -e "$NQ_TMP.deadline" ]; then' 'if ! kill -0 "$wd" 2>/dev/null; then' sc_race '[ "$(jl ".refused[0].why|split(\":\")[0]")" != timeout ]' "«o prazo estourou» volta a ser lido pelo vigia estar vivo (a corrida do gate)"
M 50 REM '    nq_halt' '    NQ_HALT=$(nq_halt; echo "$NQ_HALT")' sc_flip '! grep -q "^nq:stop|presence_uso|input_recente$" "$W/ssh.out"' "o porquê da parada volta a vir de um subshell (o do começo da rodada)"
M 51 SUT '[ "$(cat "$LOCK/pid" 2>/dev/null)" = "$$" ] && {' 'true && {' sc_steal '[ ! -d "$LOCK" ]' "a saída apaga o lock do novo dono"
M 52 SUT 'mv "$LOCK" "$stale" 2>/dev/null || finish PULADO outro_tomando_o_lock' 'mv "$LOCK" "$stale" 2>/dev/null || true' sc_mvfail '[ "$(jl verdict)" != PULADO ]' "a tomada do lock velho segue depois de perder o rename"
M 53 SUT 'new=$(find "$LOCK" -maxdepth 0 -mmin -1 2>/dev/null) || finish PULADO "lock_ilegivel (find -1)"' 'new=$(find "$LOCK" -maxdepth 0 -mmin -1 2>/dev/null) || true' sc_findfail '[ "$(ncheck)" = 1 ]' "find que falha vira «lock não é novo» e toma o lock"
M 54 REM '|remote-debugging-pipe' '' 'sc_one "Microsoft Edge" com.microsoft.edgemac "" " --remote-debugging-pipe"' 'osahas com.microsoft.edgemac' "a automação por pipe (Playwright channel=chrome) deixa de proteger o app"
M 55 REM 'nq_idle) return 1 ;;' 'nq_idle) return 0 ;;' sc_idle '[ "$(jl ".refused|length")" != 0 ]' "«o macOS diz que não está em execução» vira evento entregue (espera e recusa um app que nunca recebeu o quit)"
M 56 REM 'nq_idle) return 1 ;; esac' 'nq_idle) return 1 ;; *) return 0 ;; esac' sc_garbled '[ "$(jl ".refused[0].why|split(\":\")[0]")" != resposta_inesperada ]' "resposta desconhecida vira evento entregue"
M 57 REM 'nq_ran) return 0 ;;' 'nq_ran|"") return 0 ;;' sc_silent '[ "$(jl ".refused[0].why|split(\":\")[0]")" != resposta_inesperada ]' "resposta vazia (rc 0 sem saída) vira evento entregue"
M 58 REM 'if (index(cmd, b "/Contents/MacOS/") == 1) exe[b] = 1' 'exe[b] = 1' sc_appex 'osahas com.apple.weather' "um bundle só com processo de extensão (.appex/.xpc) volta a ser app em execução (o gate ga-niwhqu6)"
M 59 SUT ' || [ "$(count refused)" -gt 0 ]' '' sc_save '[ "$(jl avail_after)" = null ]' "a memória de depois só é lida se algo fechou (um quit recusado pode ter liberado)"
M 60 REM '(nada enviado)"; continue ;;' '(nada enviado)" ;;' sc_idle '[ "$(jl ".refused|length")" != 0 ]' "nao_rodando segue para a espera (sem o continue)"

echo "---"; echo "$((n-fails))/$n ok"
[ $fails -eq 0 ] && echo "SELFTEST OK" || { echo "SELFTEST FALHOU ($fails)"; exit 1; }
