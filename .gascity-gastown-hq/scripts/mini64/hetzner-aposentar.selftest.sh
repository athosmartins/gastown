#!/usr/bin/env bash
# hetzner-aposentar.selftest.sh — hetzner-aposentar.sh e hetzner-casa-nova.tsv (ga-ke5w2ie.9, Mini64 fatia 9). NADA aqui toca o launchctl, o bd, o gc, o HOME ou a cidade reais: cada cenário
# roda num mundo falso (HOME temporário com plists de mentira; launchctl, bd e gc de mentira, o launchctl COM ESTADO e uma linha por chamada em calls.log; um «launchctl» canário no PATH que
# acusa qualquer chamada ao de verdade). Blocos: P plano e tabela · G portões (3 estados cada) · A aplicar (inclui o launchctl que MENTE: rc 0 sem efeito) · C conferir · D desfazer ·
# T a tabela REAL contra o repo (cada peça do nó tem casa nova e cada linha existe) · K compatibilidade com o bash 3.2 do macOS (o gate roda selftest no mini).
# HETZNER_APOSENTAR_SH = o script e APOSENTAR_BASH = o bash que o roda (a bateria de mutantes e o nó, com um 3.2.57, usam isto).
set -uo pipefail
export LC_ALL=C
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"; CITY_ROOT="$(cd "$HERE/../.." && pwd)"
SCRIPT="${HETZNER_APOSENTAR_SH:-$HERE/hetzner-aposentar.sh}"; TSV_REAL="$HERE/hetzner-casa-nova.tsv"; DOC="$CITY_ROOT/docs/runbooks/mini64/09-hetzner.md"
PASS=0; FAIL=0; ok() { PASS=$((PASS+1)); printf '  ok: %s\n' "$1"; }; bad() { FAIL=$((FAIL+1)); printf '  BAD: %s\n     %s\n' "$1" "${2:-}"; }
TMP="$(mktemp -d)"; trap 'chmod -R u+rwx "$TMP" 2>/dev/null; rm -rf "$TMP"' EXIT
TAB="$(printf '\t')"

# launchctl de mentira COM ESTADO (loaded/disabled/enabled .txt) e uma linha por chamada em calls.log. lk.log: o log da citação já existia quando o launchctl MUDOU estado?
# Falhas por ambiente (rótulo ou *): STUB_FAIL_{DISABLE,ENABLE,BOOTOUT,BOOTSTRAP} (erro) · STUB_{DISABLE,ENABLE,BOOTOUT,BOOTSTRAP}_NOOP (rc 0 SEM efeito: o launchctl que mente) ·
# STUB_LIST_{GARBAGE,FAIL} · STUB_PD_{FAIL,GARBAGE} · STUB_PRINT_{FAIL,NOENV} (o `print` do Pilot).
cat > "$TMP/stub" <<'STUB'
#!/bin/bash
S="${STUB_STATE:?}"; printf '%s\n' "$*" >> "$S/calls.log"; v="${1:-}"; [ $# -gt 0 ] && shift; l="${1##*/}"
has() { grep -qxF -- "$2" "$S/$1" 2>/dev/null; }; drop() { grep -vxF -- "$2" "$S/$1" > "$S/$1.t"; mv "$S/$1.t" "$S/$1"; }
hit() { [ "$1" = "$2" ] || [ "$1" = "*" ]; }; pd() { while IFS= read -r x; do [ -n "$x" ] && printf '\t"%s" => %s\n' "$x" "$2"; done < "$S/$1"; }
case "$v" in disable|enable|bootout|bootstrap) if [ -s "${STUB_LOGFILE:-/n}" ]; then echo "log-presente $v" >> "$S/lk.log"; else echo "log-ausente $v" >> "$S/lk.log"; fi ;; esac
case "$v" in
  list) hit "${STUB_LIST_GARBAGE:-}" "$1" && { echo banana; exit 0; }; hit "${STUB_LIST_FAIL:-}" "$1" && { echo "erro de XPC" >&2; exit 1; }
        has loaded.txt "$1" && { printf '{\n\t"Label" = "%s";\n};\n' "$1"; exit 0; }; echo "Could not find service \"$1\" in domain" >&2; exit 113 ;;
  disable) hit "${STUB_FAIL_DISABLE:-}" "$l" && exit 1; hit "${STUB_DISABLE_NOOP:-}" "$l" && exit 0; drop enabled.txt "$l"; has disabled.txt "$l" || echo "$l" >> "$S/disabled.txt" ;;
  enable) hit "${STUB_FAIL_ENABLE:-}" "$l" && exit 1; hit "${STUB_ENABLE_NOOP:-}" "$l" && exit 0; drop disabled.txt "$l"; has enabled.txt "$l" || echo "$l" >> "$S/enabled.txt" ;;
  bootout) hit "${STUB_FAIL_BOOTOUT:-}" "$l" && exit 5; hit "${STUB_BOOTOUT_NOOP:-}" "$l" && exit 0; has loaded.txt "$l" && { drop loaded.txt "$l"; exit 0; }; exit 3 ;;
  bootstrap) l="$(basename "$2" .plist)"; hit "${STUB_FAIL_BOOTSTRAP:-}" "$l" && exit 5; has loaded.txt "$l" && exit 5; hit "${STUB_BOOTSTRAP_NOOP:-}" "$l" && exit 0; echo "$l" >> "$S/loaded.txt" ;;
  print-disabled)
    [ -n "${STUB_PD_FAIL:-}" ] && exit 1; [ -n "${STUB_PD_GARBAGE:-}" ] && { echo banana; exit 0; }
    echo "disabled services = {"; pd disabled.txt disabled; pd enabled.txt enabled; echo "}" ;;
  print) [ -n "${STUB_PRINT_FAIL:-}" ] && { echo 'Could not find service "com.gascity.pilot" in domain' >&2; exit 113; }
         [ -n "${STUB_PRINT_NOENV:-}" ] && { echo "gui/4242/com.gascity.pilot = {"; echo "	state = running"; echo "}"; exit 0; }
         echo "gui/4242/com.gascity.pilot = {"; echo "	state = running"; echo "	environment = {"; cat "$S/pilot-env.txt"; echo "	}"; echo "}" ;;
  *) exit 64 ;;
esac
STUB
# gc e bd de mentira: lojas e beads em arquivos. gc rig list --json → rigs.json · bd -C <loja> list --status in_progress --limit 0 --json → <basename da loja>.json
cat > "$TMP/gcstub" <<'STUB'
#!/bin/bash
[ -n "${STUB_GC_FAIL:-}" ] && exit 1
[ "${1:-}:${2:-}" = "rig:list" ] || exit 64
[ -n "${STUB_GC_GARBAGE:-}" ] && { echo banana; exit 0; }
cat "${STUB_BEADS:?}/rigs.json"
STUB
cat > "$TMP/bdstub" <<'STUB'
#!/bin/bash
[ "${1:-}" = "-C" ] || exit 64; b="$(basename "$2")"; shift 2
[ "${1:-}:${2:-}:${3:-}:${4:-}:${5:-}:${6:-}" = "list:--status:in_progress:--limit:0:--json" ] || { echo "bd stub: argumentos inesperados: $*" >&2; exit 64; }
[ "${STUB_BD_FAIL:-}" = "$b" ] && exit 1
[ "${STUB_BD_GARBAGE:-}" = "$b" ] && { echo banana; exit 0; }
cat "${STUB_BEADS:?}/$b.json"
STUB
chmod +x "$TMP/stub" "$TMP/gcstub" "$TMP/bdstub"

row() { printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\n' "$@"; }
PLISTS="com.fake.vigia-a com.fake.vigia-b com.fake.fw com.fake.mirror-sync com.fake.tunnel com.fake.ghost com.fake.nada"
new_world() {   # <nome>: HOME, LaunchAgents, cidade, lojas, stubs e canário próprios; a tabela de teste: 2 vigias, firewall, espelho, túnel, ghost (vigias, por último) e uma linha acao=nada
  W="$TMP/$1"; mkdir -p "$W/home/Library/LaunchAgents" "$W/state" "$W/canary" "$W/city/.gc" "$W/rigs/whatsapp_automation" "$W/rigs/property_scrapers" "$W/beads"; AGENTS="$W/home/Library/LaunchAgents"; TSV="$W/casa-nova.tsv"
  (cd "$W/state" && : > calls.log && : > loaded.txt && : > disabled.txt && : > enabled.txt && : > lk.log && printf '\t\tPILOT_NODE_FIRST => off\n\t\tPILOT_WA_NODE_ROUTE => shadow\n\t\tPILOT_PS_NODE_ROUTE => shadow\n' > pilot-env.txt)
  cp "$TMP/stub" "$W/launchctl"; cp "$TMP/gcstub" "$W/gc"; cp "$TMP/bdstub" "$W/bd"
  printf '#!/bin/sh\necho "launchctl REAL: $*" >> "%s/canary.log"\nexit 99\n' "$W" > "$W/canary/launchctl"; chmod +x "$W/canary/launchctl"
  printf '{"rigs":[{"name":"hq","path":"%s","hq":true},{"name":"whatsapp_automation","path":"%s"},{"name":"property_scrapers","path":"%s"}]}\n' "$W/city" "$W/rigs/whatsapp_automation" "$W/rigs/property_scrapers" > "$W/beads/rigs.json"
  echo '[]' > "$W/beads/city.json"; echo '[]' > "$W/beads/whatsapp_automation.json"; echo '[]' > "$W/beads/property_scrapers.json"
  { row launchd com.fake.vigia-a nenhuma vigias cancelar aposentar - - x; row launchd com.fake.vigia-b nenhuma vigias cancelar aposentar - - x
    row launchd com.fake.fw nenhuma firewall cancelar aposentar - - x; row launchd com.fake.mirror-sync nenhuma espelho cancelar aposentar - - x
    row launchd com.fake.tunnel nenhuma tunel cancelar aposentar - - x; row launchd com.fake.ghost nenhuma vigias cancelar aposentar - - x
    row launchd com.fake.nada nenhuma vigias cancelar nada - - x; row trabalho algo 64 - antes nada nao - x; } > "$TSV"
}
mkplists() { local l; for l in $PLISTS; do : > "$AGENTS/$l.plist"; done; }
load_all() { local l; for l in $PLISTS; do echo "$l" >> "$W/state/loaded.txt"; done; }   # simula «tudo rodando»
std() { new_world "$1"; mkplists; load_all; }
X1=""; run_ap() {   # <args>: RC, OUT, ERR da rodada contra o mundo W; X1 = uma atribuição de ambiente extra
  OUT="$(env PATH="$W/canary:$PATH" HOME="$W/home" GC_CITY_PATH="$W/city" TMPDIR="$TMP" MINI64_LAUNCHCTL="$W/launchctl" HETZNER_APOSENTAR_BD="$W/bd" HETZNER_APOSENTAR_GC="$W/gc" \
    HETZNER_APOSENTAR_TSV="$TSV" HETZNER_APOSENTAR_UID=4242 STUB_STATE="$W/state" STUB_BEADS="$W/beads" STUB_LOGFILE="$W/city/.gc/logs/hetzner-aposentar.log" ${X1:+"$X1"} \
    "${APOSENTAR_BASH:-/bin/bash}" "$SCRIPT" "$@" 2>"$W/err")"; RC=$?; ERR="$(cat "$W/err")"; }
CONF="--confirmo cancelar-hetzner"; DEC="ga-ke5w2ie.9 comentario do Athos de 16/12/2026 15:30 autorizou"
chk() { local d="$1" want="$2" a w=""; shift 2; [ "$RC" = "$want" ] || w="rc=$RC (queria $want)"
  for a in "$@"; do case "$a" in +*) case "$OUT$ERR" in *"${a#+}"*) ;; *) w="$w; falta «${a#+}»" ;; esac ;; -*) case "$OUT$ERR" in *"${a#-}"*) w="$w; sobrou «${a#-}»" ;; esac ;; esac; done
  if [ -z "$w" ]; then ok "$d"; else bad "$d: $w" "$(printf '%s' "$OUT$ERR" | head -c 500)"; fi; }
eq() { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1" "obtido «$2», esperado «$3»"; fi; }
muta() { grep -c -E '^(disable|enable|bootout|bootstrap) ' "$W/state/calls.log" | tr -d ' '; }   # chamadas que MUDAM estado
nl() { printf '%s\n' "$1" | awk 'NF { n++ } END { print n + 0 }'; }
canario() { [ -e "$W/canary.log" ] && echo acusou || echo limpo; }
# a posição (linha) de um texto na saída, para provar ORDEM
pos() { printf '%s\n' "$OUT" | grep -n -F -- "$1" | head -1 | cut -d: -f1; }

echo "== P: plano e tabela =="
std p1; run_ap plano
chk "P1 plano (padrão): rc 0, só leitura, os 5 rótulos dos grupos padrão, PRONTO sim" 0 "+PLANO - só leitura" "+com.fake.vigia-a" "+com.fake.vigia-b" "+com.fake.fw" "+com.fake.tunnel" "+com.fake.ghost" "+PRONTO PARA APLICAR: sim" "+(5 rótulo(s) nos grupos tunel,firewall,vigias)"
eq "P1 plano: nenhuma chamada que muda estado, nenhum canário, nenhum log gravado" "$(muta):$(canario):$([ -e "$W/city/.gc/logs" ] && echo gravou || echo nada)" "0:limpo:nada"
chk "P1 plano: NÃO lista o espelho nem a linha acao=nada" 0 "-com.fake.mirror-sync" "-com.fake.nada"
eq "P1 plano: ordem da tabela (vigia-a < vigia-b < fw < tunnel < ghost)" "$([ "$(pos 'com.fake.vigia-a')" -lt "$(pos 'com.fake.vigia-b')" ] && [ "$(pos 'com.fake.vigia-b')" -lt "$(pos 'com.fake.fw')" ] && [ "$(pos 'com.fake.fw')" -lt "$(pos 'com.fake.tunnel')" ] && [ "$(pos 'com.fake.tunnel')" -lt "$(pos 'com.fake.ghost')" ] && echo ordem)" "ordem"
run_ap plano --grupos tunel,firewall,vigias,espelho
chk "P2 plano com --grupos ...,espelho: o espelho entra (6 rótulos)" 0 "+com.fake.mirror-sync" "+(6 rótulo(s)"
run_ap plano --grupos tunel
chk "P2b --grupos tunel: só o túnel (1 rótulo)" 0 "+com.fake.tunnel" "+(1 rótulo(s)" "-com.fake.vigia-a" "-com.fake.fw"
std p4; : > "$W/city/.gc/hetzner-node.on"; run_ap plano
chk "P3 plano com um portão fechado continua rc 0 e diz PRONTO: NAO" 0 "+[BLOQUEIA]" "+PRONTO PARA APLICAR: NAO"
std p5; { row launchd com.fake.x nenhuma vigias cancelar aposentar - - x; printf 'launchd\tcom.fake.curta\tnenhuma\tvigias\tcancelar\taposentar\n'; } > "$TSV"; run_ap plano
chk "P4 linha com 6 campos: tabela recusada (rc 2), com o número da linha" 2 "+esperava 9 campos" ":2:"
std p5b; { printf 'launchd\tcom.fake.oito\tnenhuma\tvigias\tcancelar\taposentar\t-\t-\n'; } > "$TSV"; run_ap plano
chk "P4b linha com 8 campos (falta só a nota): recusada, a tabela é de 9 campos exatos" 2 "+esperava 9 campos separados por TAB, achei 8"
std p6; { row launchd com.fake.x lua vigias cancelar aposentar - - x; } > "$TSV"; run_ap plano; chk "P5 casa_nova fora do vocabulário («lua»): rc 2" 2 "+casa_nova inválida: lua"
std p7; { row launchd com.fake.x nenhuma vigias cancelar aposentar - - x; row launchd com.fake.x nenhuma vigias cancelar aposentar - - y; } > "$TSV"; run_ap plano; chk "P6 id repetido: rc 2" 2 "+id repetido"
std p8; { row launchd 'com.fake x' nenhuma vigias cancelar aposentar - - x; } > "$TSV"; run_ap plano; chk "P7 rótulo com espaço (viraria dois argumentos do launchctl): rc 2" 2 "+id vazio ou com espaço"
std p9; { row launchd 'com.fake;rm' nenhuma vigias cancelar aposentar - - x; } > "$TSV"; run_ap plano; chk "P8 rótulo com ';' (fora de [A-Za-z0-9._-]): rc 2" 2 "+caractere fora de"
std p10; { row launchd com.fake.x nenhuma depois cancelar aposentar - - x; } > "$TSV"; run_ap plano; chk "P9 launchd com grupo inválido: rc 2" 2 "+launchd precisa de grupo"
std p11; { row trabalho a 64 - antes nada sim - x; } > "$TSV"; run_ap plano; chk "P10 tabela sem nenhuma linha launchd: rc 2 (nunca «nada a retirar»)" 2 "+sem linha de dados ou sem launchd"
std p12; { row launchd com.fake.x nenhuma espelho cancelar aposentar - - x; } > "$TSV"; run_ap plano; chk "P11 grupos padrão não casam com nenhuma linha: rc 2, e diz quais grupos" 2 "+nenhuma linha launchd com acao=aposentar nos grupos tunel,firewall,vigias"
std p13; run_ap plano --grupos "tunel, firewall"; chk "P12 --grupos com espaço (o index() não casaria o segundo em silêncio): rc 2" 2 "+sem espaço"
run_ap plano --grupos tunel,foo; chk "P13 grupo que não existe: rc 2" 2 "+grupo desconhecido: foo"
run_ap plano --grupos ""; chk "P14 --grupos vazio: rc 2" 2 "+--grupos vazio"
run_ap plano --coisa; chk "P15 opção desconhecida: rc 2" 2 "+opção desconhecida"
run_ap banana; chk "P16 modo desconhecido: rc 2" 2 "+modo desconhecido"
std p17; X1="HETZNER_APOSENTAR_TSV=$W/nao-existe.tsv"; run_ap plano; X1=""; chk "P17 tabela que não abre: rc 2" 2 "+tabela ilegível"
run_ap plano --confirmo cancelar-hetzner; chk "P18 --confirmo no plano: rc 2 (a chave só vale para aplicar e desfazer)" 2 "+só vale para aplicar e desfazer"

echo "== G: os portões do aplicar (cada um com os três estados) =="
std g1; run_ap aplicar
chk "G1 aplicar sem --confirmo: RECUSADO (rc 2) antes de ler qualquer coisa" 2 "+aplicar RECUSADO" "+--confirmo cancelar-hetzner"
eq "G1 sem chave: nenhuma chamada ao launchctl, canário limpo, nada gravado" "$(wc -l < "$W/state/calls.log" | tr -d ' '):$(canario):$([ -e "$W/city/.gc/logs" ] && echo gravou || echo nada)" "0:limpo:nada"
run_ap aplicar --confirmo errado --decisao "$DEC"; chk "G2 chave errada: rc 2" 2 "+aplicar RECUSADO"
run_ap aplicar --confirmo cancelar-hetzner; chk "G3 sem --decisao: RECUSADO (autorização sem citação não vale)" 2 "+falta --decisao"
run_ap aplicar --confirmo cancelar-hetzner --decisao "curta demais"; chk "G4 --decisao com menos de 20 caracteres: RECUSADO" 2 "+falta --decisao"
eq "G3-4 nenhuma chamada que muda estado" "$(muta)" "0"
std g5; : > "$W/city/.gc/hetzner-node.on"; run_ap aplicar $CONF --decisao "$DEC"
chk "G5 bandeira do nó ligada: [BLOQUEIA], RECUSADO rc 3, nada alterado" 3 "+[BLOQUEIA]" "+hetzner-node.on existe" "+RECUSADO (rc 3)"
eq "G5 nenhuma chamada que muda estado e nada gravado" "$(muta):$([ -e "$W/city/.gc/logs" ] && echo gravou || echo nada)" "0:nada"
std g6; rmdir "$W/city/.gc"; run_ap aplicar $CONF --decisao "$DEC"; chk "G6 pasta .gc que não existe: [NAO SEI] (não vira «bandeira apagada»), rc 3" 3 "+[NAO SEI]" "+.gc não abre" "+RECUSADO (rc 3)"
# o ambiente vivo do Pilot (o que o launchctl print mostra): <NODE_FIRST> <WA_NODE_ROUTE> <PS_NODE_ROUTE>. Sem sed: o do macOS não entende \t
pilot_env() { printf '\t\tPILOT_NODE_FIRST => %s\n\t\tPILOT_WA_NODE_ROUTE => %s\n\t\tPILOT_PS_NODE_ROUTE => %s\n' "$1" "$2" "$3" > "$W/state/pilot-env.txt"; }
g7() { std g7; pilot_env "$3" "$4" "$5"; run_ap aplicar $CONF --decisao "$DEC"; chk "G7 Pilot com $1=$2: [BLOQUEIA] e rc 3" 3 "+[BLOQUEIA]" "+o Pilot carregado ainda manda trabalho ao nó" "+$1=$2"; }
g7 PILOT_NODE_FIRST on on off off; g7 PILOT_WA_NODE_ROUTE auto off auto off; g7 PILOT_WA_NODE_ROUTE label off label off; g7 PILOT_PS_NODE_ROUTE auto off off auto; g7 PILOT_PS_NODE_ROUTE label off off label
g8() { std g8; pilot_env "$3" "$4" "$5"; run_ap plano; chk "G8 Pilot com $1=$2 (não leva ao nó; valor desconhecido o Pilot trata como off): portão ok" 0 "+[ok] o Pilot carregado não manda trabalho ao nó"; }
g8 PILOT_NODE_FIRST shadow shadow off off; g8 PILOT_NODE_FIRST off off off off; g8 PILOT_WA_NODE_ROUTE shadow off shadow off; g8 PILOT_PS_NODE_ROUTE shadow off off shadow; g8 PILOT_WA_NODE_ROUTE banana off banana off
std g9; : > "$W/state/pilot-env.txt"; run_ap plano; chk "G9 Pilot sem nenhuma das chaves no ambiente vivo (= off): portão ok" 0 "+[ok] o Pilot carregado não manda"
std g10; X1="STUB_PRINT_FAIL=1"; run_ap aplicar $CONF --decisao "$DEC"; X1=""; chk "G10 launchctl print do Pilot falha: [NAO SEI], rc 3 (não vira «Pilot desligado»)" 3 "+[NAO SEI]" "+launchctl print do Pilot saiu rc=113"
std g11; X1="STUB_PRINT_NOENV=1"; run_ap aplicar $CONF --decisao "$DEC"; X1=""; chk "G11 print sem o bloco environment: [NAO SEI], rc 3" 3 "+[NAO SEI]" "+sem o bloco environment"
std g12; printf '[{"id":"wa-abc","assignee":"wa-worker-remote-3","status":"in_progress"}]\n' > "$W/beads/whatsapp_automation.json"; run_ap aplicar $CONF --decisao "$DEC"
chk "G12 bead do WA em andamento com dono wa-worker-remote-3: [BLOQUEIA] com o id, rc 3" 3 "+[BLOQUEIA]" "+wa-abc (wa-worker-remote-3)" "+RECUSADO (rc 3)"
std g13; printf '[{"id":"ga-xyz","assignee":"dog-remote-2"}]\n' > "$W/beads/city.json"; run_ap aplicar $CONF --decisao "$DEC"; chk "G13 bead do HQ com dono dog-remote-2: [BLOQUEIA]" 3 "+ga-xyz (dog-remote-2)"
std g14; printf '[{"id":"ga-1","assignee":"dog-gajwslm8"},{"id":"ga-2","assignee":"noremote-x"},{"id":"ga-3"},{"id":"ga-4","assignee":null},{"id":"ga-5","assignee":"mayor"}]\n' > "$W/beads/city.json"; run_ap plano
chk "G14 donos locais, «noremote-x» (não é alias do nó), sem dono e dono null: portão ok" 0 "+[ok] 3 loja(s) lida(s), nenhuma bead em andamento com dono do no"
std g15; X1="STUB_BD_FAIL=whatsapp_automation"; run_ap aplicar $CONF --decisao "$DEC"; X1=""; chk "G15 o bd falha numa loja: [NAO SEI] (loja ilegível não é «nenhuma bead»), rc 3" 3 "+[NAO SEI]" "+whatsapp_automation"
std g16; X1="STUB_BD_GARBAGE=property_scrapers"; run_ap aplicar $CONF --decisao "$DEC"; X1=""; chk "G16 JSON ilegível numa loja: [NAO SEI], rc 3" 3 "+[NAO SEI]" "+property_scrapers"
std g17; X1="STUB_GC_FAIL=1"; run_ap aplicar $CONF --decisao "$DEC"; X1=""; chk "G17 gc rig list falha: [NAO SEI] (não sei quais lojas existem), rc 3" 3 "+[NAO SEI]" "+gc rig list"
std g18; X1="STUB_GC_GARBAGE=1"; run_ap aplicar $CONF --decisao "$DEC"; X1=""; chk "G18 gc rig list ilegível: [NAO SEI], rc 3" 3 "+[NAO SEI]"
std g19; echo '{"banana":1}' > "$W/beads/city.json"; run_ap aplicar $CONF --decisao "$DEC"; chk "G19 JSON que não é lista: [NAO SEI]" 3 "+[NAO SEI]"
std g20; X1="HETZNER_APOSENTAR_PYTHON=$W/nao-existe"; run_ap aplicar $CONF --decisao "$DEC"; X1=""; chk "G20 sem python: [NAO SEI] (o leitor de beads não rodou), rc 3" 3 "+[NAO SEI]" "+rc=127"
eq "G5-G20 nenhum portão fechado mudou estado" "$(muta)" "0"

echo "== A: aplicar =="
std a1; run_ap aplicar $CONF --decisao "$DEC"
chk "A1 aplicar com os 3 portões ok: rc 0, 5 rótulos conferidos" 0 "+APLICAR (uid 4242, grupos tunel,firewall,vigias)" "+RESULTADO: rc 0 - os 5 rótulo(s) conferidos: aposentado." "-[FALHA]" "-[NAO SEI]"
eq "A1 chamadas que mudam estado, em ordem: disable→bootout de cada rótulo, na ordem da tabela, só dos 5" \
  "$(grep -E '^(disable|bootout) ' "$W/state/calls.log" | sed 's#gui/4242/##' | tr '\n' ',')" \
  "disable com.fake.vigia-a,bootout com.fake.vigia-a,disable com.fake.vigia-b,bootout com.fake.vigia-b,disable com.fake.fw,bootout com.fake.fw,disable com.fake.tunnel,bootout com.fake.tunnel,disable com.fake.ghost,bootout com.fake.ghost,"
eq "A1 o espelho e a linha acao=nada seguem carregados e habilitados (ninguém os tocou)" "$(grep -c -E 'mirror-sync|nada' "$W/state/calls.log" | tr -d ' '):$(grep -c -E 'mirror-sync|nada' "$W/state/loaded.txt" | tr -d ' ')" "0:2"
eq "A1 o launchctl de verdade nunca foi chamado" "$(canario)" "limpo"
eq "A2 a citação estava no log ANTES do 1º disable/bootout (10 chamadas, nenhuma sem log)" "$(grep -c '^log-presente' "$W/state/lk.log" | tr -d ' '):$(grep -c '^log-ausente' "$W/state/lk.log" | tr -d ' ')" "10:0"
eq "A2 o log tem a decisão e o resultado rc=0" "$(grep -c -F -e "decisao=$DEC" -e 'aplicar-resultado rc=0' "$W/city/.gc/logs/hetzner-aposentar.log" | tr -d ' ')" "2"
std a3; X1="STUB_BOOTOUT_NOOP=com.fake.tunnel"; run_ap aplicar $CONF --decisao "$DEC"; X1=""
chk "A3 launchctl que MENTE no bootout do túnel (rc 0, segue carregado): [FALHA] ainda CARREGADO, rc 4" 4 "+[FALHA] [tunel] com.fake.tunnel" "+ainda CARREGADO" "+RESULTADO: rc 4" "-RESULTADO: rc 0"
std a4; X1="STUB_DISABLE_NOOP=com.fake.fw"; run_ap aplicar $CONF --decisao "$DEC"; X1=""
chk "A4 launchctl que MENTE no disable do firewall (descarregou, mas volta no login): [FALHA] NAO desabilitado, rc 4" 4 "+[FALHA] [firewall] com.fake.fw" "+NAO desabilitado" "+RESULTADO: rc 4"
std a5; X1="STUB_PD_FAIL=1"; run_ap aplicar $CONF --decisao "$DEC"; X1=""
chk "A5 print-disabled falha: [NAO SEI] em todos, rc 4 (agiu, mas não está provado)" 4 "+[NAO SEI]" "+RESULTADO: rc 4" "-RESULTADO: rc 0"
std a6; X1="STUB_LIST_GARBAGE=com.fake.vigia-a"; run_ap aplicar $CONF --decisao "$DEC"; X1=""; chk "A6 list que devolve lixo para um rótulo: [NAO SEI] só nele, rc 4" 4 "+[NAO SEI] [vigias] com.fake.vigia-a" "+RESULTADO: rc 4"
std a6b; X1="STUB_LIST_FAIL=com.fake.vigia-a"; run_ap aplicar $CONF --decisao "$DEC"; X1=""; chk "A6b list que FALHA (rc 1, erro de XPC) para um rótulo: [NAO SEI] só nele, nunca «descarregado» (rc 4)" 4 "+[NAO SEI] [vigias] com.fake.vigia-a" "+RESULTADO: rc 4"
std a7; run_ap aplicar $CONF --decisao "$DEC" >/dev/null; run_ap aplicar $CONF --decisao "$DEC"
chk "A7 idempotente: a segunda rodada (tudo já retirado, bootout rc 3) fecha em rc 0" 0 "+RESULTADO: rc 0 - os 5 rótulo(s) conferidos"
std a8; mkdir -p "$W/city/.gc"; : > "$W/city/.gc/logs"; run_ap aplicar $CONF --decisao "$DEC"
chk "A8 não consigo gravar a citação (logs é um arquivo): rc 2 ANTES de tocar no launchd" 2 "+não consegui gravar a citação"
eq "A8 nenhuma chamada que muda estado" "$(muta)" "0"
std a9; run_ap aplicar $CONF --decisao "$(printf 'linha um da decisao\nlinha\tdois da decisao')"
eq "A9 decisão com quebra de linha e TAB vira UMA linha no log" "$(grep -c '^20.*aplicar grupos=' "$W/city/.gc/logs/hetzner-aposentar.log" | tr -d ' '):$(grep -c 'linha um da decisao linha dois da decisao' "$W/city/.gc/logs/hetzner-aposentar.log" | tr -d ' ')" "1:1"
std a10; run_ap aplicar $CONF --decisao "$DEC" --grupos tunel,firewall,vigias,espelho
chk "A10 com --grupos ...,espelho o espelho também sai (6 rótulos), e SÓ então" 0 "+RESULTADO: rc 0 - os 6 rótulo(s) conferidos"
eq "A10 o espelho foi desabilitado e descarregado" "$(grep -c 'com.fake.mirror-sync' "$W/state/disabled.txt" | tr -d ' '):$(grep -c 'com.fake.mirror-sync' "$W/state/loaded.txt" | tr -d ' ')" "1:0"
std a11; X1="MINI64_LAUNCHCTL=$W/nao-existe"; run_ap aplicar $CONF --decisao "$DEC"; X1=""; chk "A11 launchctl ausente: rc 2, nada gravado" 2 "+launchctl não encontrado"

echo "== C: conferir =="
std c1; run_ap aplicar $CONF --decisao "$DEC" >/dev/null; N0="$(muta)"; run_ap conferir
chk "C1 conferir depois do aplicar: rc 0, só leitura" 0 "+CONFERIR (só leitura" "+RESULTADO: rc 0"
eq "C1 conferir não mudou nada" "$(muta)" "$N0"
echo com.fake.tunnel >> "$W/state/loaded.txt"; grep -vxF com.fake.fw "$W/state/disabled.txt" > "$W/state/d.t"; mv "$W/state/d.t" "$W/state/disabled.txt"; run_ap conferir
chk "C2 depois de um «reboot» que religou o túnel e reabilitou o firewall: [FALHA] nos dois, rc 4" 4 "+[FALHA] [tunel] com.fake.tunnel" "+ainda CARREGADO" "+[FALHA] [firewall] com.fake.fw" "+RESULTADO: rc 4"
std c3; run_ap conferir; chk "C3 conferir SEM ter aplicado (tudo carregado): [FALHA] em todos, rc 4" 4 "+ainda CARREGADO" "+RESULTADO: rc 4"
std c4; X1="MINI64_LAUNCHCTL=$W/nao-existe"; run_ap conferir; X1=""; chk "C4 conferir sem launchctl: rc 2 (não conferir não é «está tudo certo»)" 2 "+launchctl não encontrado"

echo "== D: desfazer =="
std d1; run_ap aplicar $CONF --decisao "$DEC" >/dev/null; run_ap desfazer
chk "D1 desfazer sem --confirmo: RECUSADO rc 2" 2 "+desfazer RECUSADO" "+--confirmo religar-hetzner"
run_ap desfazer --confirmo religar-hetzner
chk "D2 desfazer com a chave: rc 0, os 5 rótulos religados e conferidos" 0 "+DESFAZER" "+RESULTADO: rc 0 - os 5 rótulo(s) conferidos: religado."
eq "D2 enable de todos, depois bootstrap na ordem INVERSA da tabela (ghost, tunnel, fw, vigia-b, vigia-a)" \
  "$(grep -E '^bootstrap ' "$W/state/calls.log" | sed -E 's#^bootstrap gui/4242 .*/##; s#\.plist$##' | tr '\n' ',')" "com.fake.ghost,com.fake.tunnel,com.fake.fw,com.fake.vigia-b,com.fake.vigia-a,"
eq "D2 o estado final: os 5 carregados e nenhum desabilitado" "$(grep -c -E 'vigia|fw|tunnel|ghost' "$W/state/loaded.txt" | tr -d ' '):$(grep -c . "$W/state/disabled.txt" | tr -d ' ')" "5:0"
std d3; run_ap aplicar $CONF --decisao "$DEC" >/dev/null; N1="$(grep -c '^bootstrap ' "$W/state/calls.log" | tr -d ' ')"; X1="STUB_FAIL_ENABLE=com.fake.fw"; run_ap desfazer --confirmo religar-hetzner; X1=""
chk "D3 um enable falha: rc 4 e NADA foi religado (estado inerte)" 4 "+com.fake.fw  enable FALHOU" "+NADA foi religado"
eq "D3 nenhum bootstrap novo" "$(grep -c '^bootstrap ' "$W/state/calls.log" | tr -d ' ')" "$N1"
std d4; run_ap aplicar $CONF --decisao "$DEC" >/dev/null; rm -f "$AGENTS/com.fake.vigia-a.plist"; run_ap desfazer --confirmo religar-hetzner
chk "D4 rótulo sem plist no disco: enable ok, nada a carregar, não conta como falha (rc 0)" 0 "+RESULTADO: rc 0"
eq "D4 nenhum bootstrap para o rótulo sem plist" "$(grep -c 'bootstrap.*vigia-a' "$W/state/calls.log" | tr -d ' ')" "0"
std d5; run_ap aplicar $CONF --decisao "$DEC" >/dev/null; X1="STUB_BOOTSTRAP_NOOP=com.fake.tunnel"; run_ap desfazer --confirmo religar-hetzner; X1=""
chk "D5 bootstrap que MENTE (rc 0, não carregou): [FALHA] habilitado mas NAO carregou, rc 4" 4 "+[FALHA] [tunel] com.fake.tunnel" "+NAO carregou" "+RESULTADO: rc 4"

echo "== T: a tabela REAL contra o repo =="
[ -f "$TSV_REAL" ] || bad "T0 a tabela real existe" "$TSV_REAL"
dados() { grep -v -E '^[[:space:]]*(#|$)' "$TSV_REAL"; }
ids() { dados | awk -F'\t' -v t="$1" '$1 == t { print $2 }'; }
env_real() { env PATH="$TMP/nada:$PATH" HOME="$TMP/h-real" GC_CITY_PATH="$TMP/c-real" MINI64_LAUNCHCTL="$TMP/launchctl-ausente" HETZNER_APOSENTAR_TSV="$TSV_REAL" "$@"; }
mkdir -p "$TMP/h-real" "$TMP/c-real"
OUT="$(env_real /bin/bash "$SCRIPT" plano 2>&1)"; RC=$?
chk "T1 o plano contra a tabela REAL: rc 0, 9 rótulos nos grupos padrão (7 vigias + firewall + túnel)" 0 "+(9 rótulo(s) nos grupos tunel,firewall,vigias)"
OUT="$(env_real /bin/bash "$SCRIPT" plano --grupos tunel,firewall,vigias,espelho 2>&1)"; RC=$?
chk "T1b com espelho: 12 rótulos" 0 "+(12 rótulo(s)"
PLIST_DIRS="$CITY_ROOT/scripts $CITY_ROOT/packs/town-deltas/assets"
# o Label de cada plist: tira os comentários XML (vários plists citam «<key>Label</key>» dentro de um comentário) e pega o primeiro <key>Label</key><string>…</string>
labels_do_repo() { python3 -I - $PLIST_DIRS <<'PYL' | sort -u
import glob, os, re, sys
for d in sys.argv[1:]:
    for f in sorted(glob.glob(os.path.join(d, "*.plist"))):
        t = re.sub(r"<!--.*?-->", "", open(f, encoding="utf-8", errors="replace").read(), flags=re.S)
        m = re.search(r"<key>Label</key>\s*<string>([^<]+)</string>", t)
        if m:
            print(m.group(1).strip())
PYL
}
LABELS_REPO="$(labels_do_repo)"
w=""; for l in $(ids launchd); do printf '%s\n' "$LABELS_REPO" | grep -qxF "$l" || w="$w $l"; done
if [ -z "$w" ]; then ok "T2 cada launchd da tabela é o Label de um plist do repo (nenhuma linha morta)"; else bad "T2 launchd da tabela sem plist no repo:$w" ""; fi
w=""; for l in $(printf '%s\n' "$LABELS_REPO" | grep -i hetzner); do ids launchd | grep -qxF "$l" || w="$w $l"; done
if [ -z "$w" ]; then ok "T3 todo plist do repo com «hetzner» no Label tem linha na tabela (peça nova do nó sem casa nova reprova)"; else bad "T3 plist do nó sem linha na tabela:$w" "acrescente a linha em hetzner-casa-nova.tsv"; fi
w=""; for l in com.gascity.node-ghost-release com.gascity.wa-schema-dbs; do ids launchd | grep -qxF "$l" || w="$w $l"; done
if [ -z "$w" ]; then ok "T3b node-ghost-release e wa-schema-dbs (sem «hetzner» no nome) também têm linha"; else bad "T3b faltam:$w" ""; fi
w=""; for f in "$CITY_ROOT"/packs/town-deltas/orders/hetzner-*.toml; do o="$(basename "$f" .toml)"; ids order | grep -qxF "$o" || w="$w $o"; done
if [ -z "$w" ]; then ok "T4 toda order hetzner-*.toml do repo tem linha na tabela"; else bad "T4 order sem linha:$w" ""; fi
w=""; for o in $(ids order); do [ -f "$CITY_ROOT/packs/town-deltas/orders/$o.toml" ] || w="$w $o"; done
if [ -z "$w" ]; then ok "T4b cada order da tabela existe em packs/town-deltas/orders/"; else bad "T4b order da tabela que não existe:$w" ""; fi
ITENS="$(grep -v -E '^[[:space:]]*(#|$)' "$CITY_ROOT/scripts/hetzner-ballast.items.txt" | cut -f1)"
w=""; for i in $ITENS; do ids lastro | grep -qxF "$i" || w="$w $i"; done; for i in $(ids lastro); do printf '%s\n' "$ITENS" | grep -qxF "$i" || w="$w (morta:$i)"; done
if [ -z "$w" ]; then ok "T5 os itens do lastro e as linhas lastro da tabela são os mesmos"; else bad "T5 lastro fora de sincronia:$w" ""; fi
w=""; for k in $(ids chave); do case "$k" in PILOT_*) grep -q "<key>$k</key>" "$CITY_ROOT/scripts/com.gascity.pilot.plist" || w="$w $k" ;; hetzner-node.on) grep -q "hetzner-node.on" "$CITY_ROOT/scripts/mbp-offload.sh" || w="$w $k" ;; *) w="$w (chave desconhecida:$k)" ;; esac; done
if [ -z "$w" ]; then ok "T6 cada chave da tabela existe (variável do plist do Pilot, ou a bandeira em mbp-offload.sh)"; else bad "T6 chave sem lastro no repo:$w" ""; fi
w="$(dados | awk -F'\t' '$3 == "a-decidir" && $7 != "sim" { print $2 }')"
if [ -z "$w" ]; then ok "T7 trabalho a-decidir sempre bloqueia o cancelamento (decisão que ninguém tomou não pode virar «pode cancelar»)"; else bad "T7 a-decidir sem bloqueia=sim: $w" ""; fi
ULT_PADRAO="$(dados | awk -F'\t' '$1 == "launchd" && $6 == "aposentar" && $4 != "espelho" { print $2 }' | tail -1)"; PEN="$(dados | awk -F'\t' '$1 == "launchd" && $6 == "aposentar" && $4 != "espelho" { print $2 }' | tail -2 | head -1)"
eq "T8 a ordem de retirada: o vigia de beads soltas é o ÚLTIMO e o túnel vem logo antes (o túnel é o último caminho do nó, e o ghost devolve o que sobrar)" "$ULT_PADRAO:$PEN" "com.gascity.node-ghost-release:com.gascity.hetzner-mirror-tunnel"
eq "T8b nenhum launchd do grupo espelho vem depois do túnel (sshd e sync caem antes dele)" "$(dados | awk -F'\t' '$1 == "launchd" { n++; if ($4 == "tunel") t = n; if ($4 == "espelho") e[n] = 1 } END { for (i in e) if (i + 0 > t + 0) bad = 1; print bad ? "depois" : "antes" }')" "antes"
w=""; for j in testes-noturnos mutacao espelho-git passo-espacial-spe gc-full; do ids trabalho | grep -qxF "$j" || w="$w $j"; done
if [ -z "$w" ]; then ok "T9 os 5 jobs que a bead nomeia têm linha em trabalho"; else bad "T9 faltam em trabalho:$w" ""; fi
if [ -f "$DOC" ]; then
  w=""; for t in trabalho launchd order lastro chave; do for i in $(ids $t); do grep -q -F "\`$i\`" "$DOC" || w="$w $t:$i"; done; done
  if [ -z "$w" ]; then ok "T10 o runbook 09-hetzner.md cita, entre crases, cada trabalho, launchd, order, lastro e chave da tabela"; else bad "T10 o runbook não cita:$w" "acrescente ao 09-hetzner.md ou apague a linha da tabela"; fi
  eq "T11 o runbook abre com ## Contents (regra de docs do Athos, doc > 300 caracteres)" "$(grep -c '^## Contents' "$DOC" | tr -d ' ')" "1"
else bad "T10 o runbook existe" "$DOC"; fi

echo "== K: o bash 3.2 do macOS =="
PROIB='declare[[:space:]]+-A|mapfile|readarray|\$\{[A-Za-z_0-9]+(,,|\^\^|@[QPAEKa])|&>>|\|&|\[\[[[:space:]]+-v|coproc|local[[:space:]]+-n|declare[[:space:]]+-g|printf[[:space:]]+-v[[:space:]]|;&|;;&|read[[:space:]]+-N|wait[[:space:]]+-n|date[[:space:]]+-d|date[[:space:]]+--date|sed[[:space:]]+-i[[:space:]]'
if grep -v -E '^[[:space:]]*#' "$SCRIPT" | grep -E -n "$PROIB" >/dev/null 2>&1; then bad "K1 o script usa construto de bash 4+ ou de GNU" "$(grep -v -E '^[[:space:]]*#' "$SCRIPT" | grep -E -n "$PROIB" | head -3)"; else ok "K1 nenhum construto de bash 4+ nem de GNU (declare -A, mapfile, \${x,,}, &>>, |&, date -d, sed -i...)"; fi
if grep -v -E '^[[:space:]]*#' "$SCRIPT" | grep -E -n '\$\{[A-Za-z_0-9]+\[@\]\}|\$\{[A-Za-z_0-9]+\[\*\]\}|=\(' >/dev/null 2>&1; then bad "K2 array no script (vazio sob set -u é erro no 3.2)" "$(grep -n -E '\[@\]|=\(' "$SCRIPT" | grep -v '^[0-9]*:[[:space:]]*#' | head -3)"; else ok "K2 o script não usa array"; fi
[ -x "$SCRIPT" ] && ok "K3 o script é executável" || bad "K3 o script é executável" "$SCRIPT"

echo; echo "hetzner-aposentar.selftest: $PASS ok, $FAIL BAD"
[ "$FAIL" -eq 0 ]
