#!/usr/bin/env bash
# gc-session-ssh.down-probe.selftest.sh — hermético (ga-iup6ppx): o custo de um host que não responde.
#
# Contents
#   O que mede · Casos · Variáveis
#
# O QUE MEDE  Em 12/12 o ciclo do reconciliador do supervisor (onde as sessões novas realmente abrem) foi de ~150 s para 400-650 s e o
#   revisor do gate passou de 2-3 min para 6-13 min entre o spawn e o processo. Um dos dois pesos medidos: com o nó Hetzner fora, cada ssh
#   REAL que falha custa o prazo inteiro (25 s) e o fato "o host não respondeu" (down.json) só vale 30 s — uma pergunta real por janela,
#   em série dentro do ciclo (o ciclo das 19:45Z: 26 falhas reais × 25 s = ~650 s dos 656 s). Além disso peek e process-alive nem liam
#   o fato: cada um pagava os 25 s inteiros (o supervisor ficou em `peek` de 12-25 s, um atrás do outro).
#   Este arquivo prova duas regras:
#     (1) `down_probe_timeout` (padrão 10 s, 0 desliga): a pergunta que RE-TESTA um host que falhou há pouco (fato vencido há menos de
#         5 min) usa esse prazo curto em vez do `timeout` inteiro; o primeiro contato e o host fora há mais de 5 min seguem com o prazo
#         de sempre. Falha ainda vale o fato "fora" (renovado); resposta boa apaga o fato.
#     (2) peek e process-alive leem o fato guardado (erro rápido, sem ssh), gravam o fato quando o ssh não responde e o apagam quando o
#         host responde — as mesmas regras de list-running/is-running. Só "não respondeu" vira fato; erro do host (Fail) nunca.
#
# CASOS (prefixo): dp — prazo curto do re-teste · pk — peek/process-alive e o fato · cf — validação da chave · off — chaves que desligam.
#
# VARIÁVEIS  GCSSH_UNDER_TEST — o script do provider a testar (padrão: gc-session-ssh ao lado deste arquivo; o arquivo de mutantes usa).
#   Só roda o "ssh" falso e um tmux de teste (TMUX_TMPDIR de mktemp): nada conecta em servidor, nada toca o tmux de verdade.
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"
P="${GCSSH_UNDER_TEST:-$HERE/gc-session-ssh}"
[ -e "$P" ] || { echo "FAIL: provider ausente ($P)"; exit 1; }
T="$(mktemp -d "${TMPDIR:-/tmp}/gcssh-dp.XXXXXX")" || exit 1
SOCK="gcdp$$"
export TMUX_TMPDIR="$T/tmux"
cleanup() { tmux -L "$SOCK" kill-server 2>/dev/null; chmod -R u+rwX "$T" 2>/dev/null; rm -rf "$T"; }
trap cleanup EXIT
trap 'exit 143' TERM; trap 'exit 130' INT; trap 'exit 129' HUP
mkdir -p "$T/bin" "$T/home" "$T/state" "$T/tmux" "$T/remote/gt-remote/bundle" "$T/remote/home"
fails=0; n=0
ok() { n=$((n+1)); if [ "$1" = 0 ]; then echo "ok   $2"; else echo "FAIL $2"; fails=$((fails+1)); fi; }
has() { grep -qF -- "$2" "$1" 2>/dev/null; }

cat > "$T/bin/ssh" <<'EOF'
#!/bin/sh
# ssh falso: registra a chamada, falha (FAKE_SSH_FAIL), fica mudo (FAKE_SSH_HANG) ou roda o comando remoto aqui mesmo
printf '%s\n' "ssh $*" >> "$FAKE_SSH_LOG"
[ -z "${FAKE_SSH_FAIL:-}" ] || { echo "ssh: connect to host fakehost port 22: Connection timed out" >&2; exit 255; }
[ -z "${FAKE_SSH_HANG:-}" ] || exec sleep 30
while [ $# -gt 0 ]; do case "$1" in -o) shift 2;; -*) shift;; *) break;; esac; done
shift
sh -c "$*"
EOF
chmod +x "$T/bin/ssh"

# cfg [TIMEOUT] [EXTRA-JSON do host a]  → $T/cfg.json (um host só; listas guardadas por 30 s, fato "fora" por 30 s)
cfg() {  # cfg [TIMEOUT: 10 s, para o prazo curto (1 s) e o inteiro se distinguirem mesmo com o mini a load 100]
  jq -n --argjson to "${1:-10}" --argjson extra "${2:-{\}}" --arg rr "$T/remote/gt-remote/bundle" --arg rh "$T/remote/home" --arg s "$SOCK" \
    '{default_host:"a", hosts:{a:({ssh:"fakehost",cap:3,remote_root:$rr,remote_home:$rh,socket:$s,mini_home:"/Users/test",timeout:$to,start_timeout:$to,
      list_cache_s:30,list_down_cache_s:30,worktree_prepare:false}+$extra)}}' > "$T/cfg.json"
}
pv() {  # pv ARGS... < entrada → RC, $T/out, $T/err (um host só: cada linha de ssh.log é uma pergunta ao host)
  env HOME="$T/home" GC_SSH_CONFIG="$T/cfg.json" GC_SSH_BIN="$T/bin/ssh" GC_EXEC_STATE_DIR="$T/state" FAKE_SSH_LOG="$T/ssh.log" GC_SSH_HOST=a \
    "$P" "$@" >"$T/out" 2>"$T/err"; RC=$?
}
fresh() { : > "$T/ssh.log"; }
calls() { wc -l < "$T/ssh.log" | tr -d ' '; }
LR="$T/state/a/lr"; D="$LR/down.json"
age() { jq ".ts -= $2" "$1" > "$1.x" && mv "$1.x" "$1"; }   # envelhece o fato em $2 s
reset() { rm -rf "$LR"; fresh; }
seed_down() { reset; FAKE_SSH_FAIL=1 pv list-running ""; }   # o host visto fora uma vez: down.json guardado (carimbo de agora)

# ---------- dp: o re-teste de um host que falhou há pouco usa o prazo curto ----------
cfg 10 '{"down_probe_timeout":1}'
seed_down; [ -s "$D" ]; ok $? "dp: ponto de partida: o fato 'fora' está guardado"
age "$D" 60; fresh
start=$SECONDS; FAKE_SSH_HANG=1 pv list-running ""; el=$((SECONDS - start))
[ $RC = 1 ] && [ "$el" -le 5 ] && has "$T/err" 'não respondeu em 1s'; ok $? "dp: fato vencido há 60 s (recente) + host mudo → o re-teste espera 1 s, não 10 (levou ${el}s, rc=$RC)"
jq -e '.ts > (now - 20)' "$D" >/dev/null 2>&1; ok $? "dp: ...e a falha do re-teste renova o fato 'fora' (carimbo de agora)"

seed_down; age "$D" 400; start=$SECONDS; FAKE_SSH_HANG=1 pv list-running ""; el=$((SECONDS - start))
[ $RC = 1 ] && [ "$el" -ge 9 ] && has "$T/err" 'não respondeu em 10s'; ok $? "dp: fato com mais de 5 min = host fora há muito: prazo inteiro de sempre (levou ${el}s, rc=$RC)"

reset; start=$SECONDS; FAKE_SSH_HANG=1 pv list-running ""; el=$((SECONDS - start))
[ $RC = 1 ] && [ "$el" -ge 9 ]; ok $? "dp: primeiro contato (nenhum fato) usa o prazo inteiro (levou ${el}s, rc=$RC)"
seed_down; age "$D" -1000; start=$SECONDS; FAKE_SSH_HANG=1 pv list-running ""; el=$((SECONDS - start))
[ $RC = 1 ] && [ "$el" -ge 9 ]; ok $? "dp: carimbo do fato no FUTURO (relógio que voltou) não prova nada: prazo inteiro (levou ${el}s, rc=$RC)"

# o host RESPONDE: prazo curto folgado (8 s), porque o comando remoto de verdade (ps/awk, tmux) leva mais de 1 s com o mini a load 100 — o que se mede aqui é "a resposta boa apaga o fato", não o prazo
cfg 10 '{"down_probe_timeout":8}'
seed_down; age "$D" 60; fresh; pv list-running ""
[ $RC = 0 ] && [ "$(calls)" = 1 ] && [ ! -e "$D" ] && [ -s "$LR/cache.json" ]; ok $? "dp: host de volta no re-teste: resposta de verdade, fato apagado, lista guardada (rc=$RC)"
cfg 10 '{"down_probe_timeout":1}'

seed_down; age "$D" 60; start=$SECONDS; FAKE_SSH_HANG=1 pv get-last-activity nome-qualquer; el=$((SECONDS - start))
[ "$el" -le 5 ]; ok $? "dp: o snapshot de atividade (get-last-activity) também re-testa com o prazo curto (levou ${el}s)"

seed_down; age "$D" 60; start=$SECONDS; FAKE_SSH_HANG=1 pv is-running nome-qualquer; el=$((SECONDS - start))
[ "$el" -le 5 ]; ok $? "dp: is-running (que lê o snapshot da lista) re-testa com o prazo curto (levou ${el}s)"

# ---------- pk: peek e process-alive leem, gravam e apagam o fato ----------
cfg 10 '{"down_probe_timeout":1}'
seed_down; fresh; pv peek nome-qualquer 120
[ $RC = 1 ] && has "$T/err" 'guardado' && [ "$(calls)" = 0 ]; ok $? "pk: peek com o fato 'fora' fresco → erro rápido, sem ssh (rc=$RC, ssh=$(calls))"
fresh; pv process-alive nome-qualquer <<< nome-qualquer
[ $RC = 1 ] && has "$T/err" 'guardado' && [ "$(calls)" = 0 ]; ok $? "pk: process-alive com o fato 'fora' fresco → erro rápido, sem ssh (rc=$RC, ssh=$(calls))"

reset; FAKE_SSH_FAIL=1 pv peek nome-qualquer 120; x=$RC; FAKE_SSH_FAIL=1 pv peek nome-qualquer 120
[ $x = 1 ] && [ $RC = 1 ] && [ "$(calls)" = 1 ] && [ -s "$D" ]; ok $? "pk: peek que não teve resposta grava o fato: a 2ª chamada não faz ssh (rc=$x/$RC, ssh=$(calls))"
reset; FAKE_SSH_FAIL=1 pv process-alive nome-qualquer <<< n; x=$RC; FAKE_SSH_FAIL=1 pv process-alive nome-qualquer <<< n
[ $x = 1 ] && [ $RC = 1 ] && [ "$(calls)" = 1 ] && [ -s "$D" ]; ok $? "pk: process-alive que não teve resposta grava o fato: a 2ª chamada não faz ssh (rc=$x/$RC, ssh=$(calls))"

seed_down; age "$D" 60; start=$SECONDS; FAKE_SSH_HANG=1 pv peek nome-qualquer 120; el=$((SECONDS - start))
[ $RC = 1 ] && [ "$el" -le 5 ]; ok $? "pk: peek também re-testa com o prazo curto (levou ${el}s, rc=$RC)"

# erro do host (o tmux respondeu e a sessão não existe) NÃO é "host fora": nada é gravado
reset; pv peek sessao-que-nao-existe 120; [ $RC = 1 ] && [ ! -e "$D" ]; ok $? "pk: peek de sessão que não existe (o host respondeu) é erro do host, não vira fato 'fora' (rc=$RC)"

# host de volta: a sessão existe, o peek responde e o fato velho morre
tmux -L "$SOCK" new-session -d -s dpvivo 'sleep 120' 2>/dev/null
cfg 10 '{"down_probe_timeout":8}'   # o host responde: prazo curto folgado (ver o caso de list-running acima)
seed_down; age "$D" 60; fresh; pv peek dpvivo 20
[ $RC = 0 ] && [ ! -e "$D" ] && [ "$(calls)" = 1 ]; ok $? "pk: peek que o host responde apaga o fato 'fora' de antes (rc=$RC, ssh=$(calls))"
seed_down; age "$D" 60; fresh; pv process-alive dpvivo <<< sleep
[ $RC = 0 ] && [ ! -e "$D" ] && [ "$(calls)" = 1 ]; ok $? "pk: process-alive que o host responde apaga o fato 'fora' de antes (rc=$RC, ssh=$(calls))"
tmux -L "$SOCK" kill-server 2>/dev/null
cfg 10 '{"down_probe_timeout":1}'

seed_down; fresh; pv --dry-run peek nome-qualquer 5
[ $RC = 0 ] && has "$T/out" '"script"' && [ "$(calls)" = 0 ]; ok $? "pk: dry-run de peek continua mostrando o que rodaria, sem ssh e sem ler o fato (rc=$RC)"

# ---------- cf: validação da chave ----------
for bad in '"10"' true false -1 1.5 null '[]' '{}' 121; do
  cfg 10 "{\"down_probe_timeout\":$bad}"; fresh; pv list-running ""
  [ $RC = 1 ] && has "$T/err" "'down_probe_timeout'" && [ "$(calls)" = 0 ]; ok $? "cf: down_probe_timeout=$bad recusa a config nomeando a chave, sem ssh (rc=$RC)"
done
for good in 0 1 120; do
  cfg 10 "{\"down_probe_timeout\":$good}"; reset; pv list-running ""; [ $RC = 0 ]; ok $? "cf: down_probe_timeout=$good é aceito (rc=$RC)"
done
cfg 10; reset; pv list-running ""; [ $RC = 0 ]; ok $? "cf: sem a chave vale o padrão (10 s) e a config é aceita (rc=$RC)"

# o prazo curto nunca passa do `timeout` do host: timeout 3 e down_probe_timeout 30 → o re-teste espera 3 s, não 30
cfg 3 '{"down_probe_timeout":30}'
seed_down; age "$D" 60; start=$SECONDS; FAKE_SSH_HANG=1 pv list-running ""; el=$((SECONDS - start))
[ $RC = 1 ] && [ "$el" -le 8 ] && has "$T/err" 'não respondeu em 3s'; ok $? "dp: down_probe_timeout (30) maior que o timeout (3): o re-teste espera o timeout, não o prazo curto (levou ${el}s, rc=$RC)"
cfg 10 '{"down_probe_timeout":1}'

# ---------- off: o que desliga ----------
cfg 10 '{"down_probe_timeout":0}'
seed_down; age "$D" 60; start=$SECONDS; FAKE_SSH_HANG=1 pv list-running ""; el=$((SECONDS - start))
[ $RC = 1 ] && [ "$el" -ge 9 ]; ok $? "off: down_probe_timeout 0 desliga o prazo curto: o re-teste espera o prazo inteiro (levou ${el}s)"
# fato desligado (list_down_cache_s 0) = um down.json velho, de antes de desligar, não encurta nada
cfg 10 '{"down_probe_timeout":1}'; seed_down; age "$D" 60
cfg 10 '{"down_probe_timeout":1,"list_down_cache_s":0}'
start=$SECONDS; FAKE_SSH_HANG=1 pv list-running ""; el=$((SECONDS - start))
[ $RC = 1 ] && [ "$el" -ge 9 ]; ok $? "off: list_down_cache_s 0 com um down.json velho no disco: prazo inteiro, o fato desligado não encurta o re-teste (levou ${el}s)"
cfg 10 '{"down_probe_timeout":1,"list_down_cache_s":0}'
reset; FAKE_SSH_FAIL=1 pv peek nome-qualquer 120; FAKE_SSH_FAIL=1 pv peek nome-qualquer 120
[ "$(calls)" = 2 ] && [ ! -e "$D" ]; ok $? "off: list_down_cache_s 0 desliga o fato também no peek: 2 chamadas, 2 ssh, nada guardado (ssh=$(calls))"
cfg 10 '{"down_probe_timeout":1,"list_cache_s":0}'
reset; FAKE_SSH_FAIL=1 pv peek nome-qualquer 120; FAKE_SSH_FAIL=1 pv peek nome-qualquer 120
[ "$(calls)" = 2 ] && [ ! -e "$D" ]; ok $? "off: list_cache_s 0 desliga o cache INTEIRO, o fato também: 2 chamadas, 2 ssh, nada guardado (ssh=$(calls))"

echo "gc-session-ssh.down-probe.selftest: $((n - fails))/$n ok, $fails falha(s)"
[ "$fails" = 0 ]
