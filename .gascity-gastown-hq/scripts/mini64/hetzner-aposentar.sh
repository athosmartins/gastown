#!/bin/bash
# hetzner-aposentar.sh — tira do mini 64 o que só existe por causa do nó Hetzner: o túnel -R 2293, o vigia do firewall e os vigias do nó (ga-ke5w2ie.9, Mini64 fatia 9).
# Runbook: docs/runbooks/mini64/09-hetzner.md. Lista e ordem: hetzner-casa-nova.tsv (linhas launchd com acao=aposentar; a ordem do arquivo é a ordem em que age).
#
# Contents: modos · portões · rc · ENV
#
# MODOS
#   plano     (padrão) só lê: lista os rótulos com o estado de cada um e os 3 portões. Não desliga nada (o launchctl só é consultado).
#   aplicar   --confirmo cancelar-hetzner --decisao "<citação>": com os 3 portões em ok, `launchctl disable` + `bootout` de cada rótulo e CONFERE o efeito. A citação (>= 20 caracteres:
#             bead + comentário + data da decisão do Athos) vai para $CITY/.gc/logs/hetzner-aposentar.log ANTES de mexer em qualquer coisa; sem ela, ou sem poder gravá-la, nada roda.
#   conferir  só lê: depois de um reboot, nada voltou?
#   desfazer  --confirmo religar-hetzner: o inverso (enable + bootstrap). Só faz sentido enquanto o servidor ainda existe.
#   --grupos  quais grupos da tabela agem. Padrão: tunel,firewall,vigias (o que a bead nomeia). `espelho` (sshd, sync e manutenção do espelho git) só entra se pedido: se o 16 for usar o
#             espelho como ponte, esses três ficam (papeis-das-maquinas.md, «Em aberto» 2).
# PORTÕES do aplicar (cada um tem TRÊS estados, e só «ok» deixa passar; BLOQUEIA e NAO SEI recusam com rc 3 e nada alterado):
#   1 a bandeira $CITY/.gc/hetzner-node.on apagada (mbp-offload.sh node off): com ela ligada o nó ainda recebe baterias e revisores do gate
#   2 o Pilot CARREGADO não manda mais trabalho ao nó (launchctl print: PILOT_NODE_FIRST != on, PILOT_WA_NODE_ROUTE e PILOT_PS_NODE_ROUTE != label|auto; o Pilot trata valor desconhecido como off)
#   3 nenhuma bead em andamento, em nenhuma loja da cidade, com dono do nó (alias com «-remote»): cortar o túnel com bead lá dentro a deixaria presa
# RC  0 ok · 2 uso errado, tabela inválida ou sem citação (nada alterado) · 3 portão fechado (nada alterado) · 4 pendência depois de agir ([FALHA] ou [NAO SEI]: não está provado)
# ENV (só os testes) MINI64_LAUNCHCTL HETZNER_APOSENTAR_{TSV,PYTHON,BD,GC,UID} GC_CITY_PATH. Roda no bash 3.2 do macOS: sem array, mapfile, ${x,,} nem GNU date/sed.
set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
TAB="$(printf '\t')"
LAUNCHCTL="${MINI64_LAUNCHCTL:-launchctl}"
PY="${HETZNER_APOSENTAR_PYTHON:-python3}"; BD="${HETZNER_APOSENTAR_BD:-bd}"; GC="${HETZNER_APOSENTAR_GC:-gc}"
TSV="${HETZNER_APOSENTAR_TSV:-$HERE/hetzner-casa-nova.tsv}"
PD_OK=0; PD_OUT=""
say() { printf '%s\n' "$*"; }
die() { printf 'hetzner-aposentar: %s\n' "$*" >&2; exit 2; }
usage() { echo "uso: hetzner-aposentar.sh [plano | aplicar --confirmo cancelar-hetzner --decisao \"<citação>\" | conferir | desfazer --confirmo religar-hetzner] [--grupos tunel,firewall,vigias]" >&2; }

MODO=plano; CONFIRMO=""; DECISAO=""; GRUPOS="tunel,firewall,vigias"
case "${1:-}" in plano|aplicar|conferir|desfazer) MODO="$1"; shift ;; -h|--help) usage; exit 0 ;; ""|-*) ;; *) usage; die "modo desconhecido: $1" ;; esac
while [ $# -gt 0 ]; do
  case "$1" in
    --confirmo) [ $# -ge 2 ] || die "--confirmo precisa de um valor"; CONFIRMO="$2"; shift 2 ;;
    --decisao) [ $# -ge 2 ] || die "--decisao precisa de um texto"; DECISAO="$2"; shift 2 ;;
    --grupos) [ $# -ge 2 ] || die "--grupos precisa de uma lista separada por vírgula"; GRUPOS="$2"; shift 2 ;;
    -h|--help) usage; exit 0 ;;
    *) usage; die "opção desconhecida: $1" ;;
  esac
done

# a recusa de confirmação vem ANTES de ler qualquer coisa: sem a chave nada é lido nem tocado
[ "$MODO" = aplicar ] && [ "$CONFIRMO" != "cancelar-hetzner" ] && die "aplicar RECUSADO: tirar o túnel e os vigias corta o nó do mini. Se o ritmo segurou e o Athos autorizou (citável), rode com --confirmo cancelar-hetzner --decisao \"<bead, comentário e data>\""
[ "$MODO" = desfazer ] && [ "$CONFIRMO" != "religar-hetzner" ] && die "desfazer RECUSADO: rode com --confirmo religar-hetzner (religa o túnel, o firewall e os vigias do nó)"
[ "$MODO" = aplicar ] && [ "${#DECISAO}" -lt 20 ] && die "aplicar RECUSADO: falta --decisao com a citação da autorização (>= 20 caracteres: bead, comentário e data da decisão do Athos). Autorização sem citação não vale"
[ -z "$CONFIRMO" ] || [ "$MODO" = aplicar ] || [ "$MODO" = desfazer ] || die "--confirmo só vale para aplicar e desfazer"
[ -n "$GRUPOS" ] || die "--grupos vazio"
case "$GRUPOS" in *[!a-z,]*|,*|*,|*,,*) die "--grupos: nomes em minúsculas separados por vírgula, sem espaço (tunel,firewall,vigias,espelho): $GRUPOS" ;; esac
for g in $(printf '%s' "$GRUPOS" | tr ',' ' '); do
  case "$g" in tunel|firewall|vigias|espelho) ;; *) die "grupo desconhecido: $g (tunel, firewall, vigias, espelho)" ;; esac
done
case "${HOME:-}" in ""|"/") die "HOME ausente ou '/': não sei onde ficam os LaunchAgents" ;; esac
AGENTS="$HOME/Library/LaunchAgents"
UID_="${HETZNER_APOSENTAR_UID:-$(id -u)}"
CITY="${GC_CITY_PATH:-$HOME/gt/.gascity-gastown-hq}"
LOG="$CITY/.gc/logs/hetzner-aposentar.log"

# ── a tabela: lida INTEIRA; linha fora do formato recusa tudo (rc 2), nunca é pulada ───────────────────────────────────────────────────────────────
tabela_ok() {
  # vazio → tabela sem linha de dados ou sem launchd: rc 2; falhou/ilegível (não abre) → rc 2 também, nunca «nada a retirar»
  [ -f "$TSV" ] && [ -r "$TSV" ] || { echo "hetzner-aposentar: tabela ilegível: $TSV" >&2; return 2; }
  awk -F'\t' '
    function ruim(m) { print "hetzner-aposentar: " FILENAME ":" FNR ": " m > "/dev/stderr"; erro = 1 }
    function em(v, lista) { return index("," lista ",", "," v ",") > 0 }
    /^[[:space:]]*(#|$)/ { next }
    { n++
      if (NF != 9) { ruim("esperava 9 campos separados por TAB, achei " NF); next }
      if (!em($1, "trabalho,launchd,order,lastro,chave,no")) ruim("tipo inválido: " $1)
      if ($2 == "" || $2 ~ /[[:space:]]/) ruim("id vazio ou com espaço")
      if (!em($3, "64,16,mbp,nenhuma,a-decidir")) ruim("casa_nova inválida: " $3)
      if ($1 == "launchd") { if (!em($4, "tunel,firewall,vigias,espelho")) ruim("launchd precisa de grupo tunel|firewall|vigias|espelho: " $4) } else if ($4 != "-") ruim("grupo só vale em launchd (use -): " $4)
      if (!em($5, "antes,cancelar,depois")) ruim("quando inválido: " $5)
      if (!em($6, "aposentar,desligar,construir,apagar,nada")) ruim("acao inválida: " $6)
      if ($1 == "trabalho") { if (!em($7, "sim,nao")) ruim("trabalho precisa de bloqueia sim|nao: " $7) } else if ($7 != "-") ruim("bloqueia só vale em trabalho (use -): " $7)
      if ($1 == "launchd" && $2 !~ /^[A-Za-z0-9._-]+$/) ruim("label com caractere fora de [A-Za-z0-9._-] (viraria argumento do launchctl): " $2)
      k = $1 SUBSEP $2; if (k in vis) ruim("id repetido: " $1 " " $2); vis[k] = 1
      if ($1 == "launchd") nl++
    }
    END { if (n == 0 || nl == 0) { print "hetzner-aposentar: tabela sem linha de dados ou sem launchd" > "/dev/stderr"; erro = 1 }; exit erro }
  ' "$TSV"
}
# "grupo<TAB>label", na ordem da tabela
selecionados() { awk -F'\t' -v g=",$GRUPOS," '/^[[:space:]]*(#|$)/ { next } $1 == "launchd" && $6 == "aposentar" && index(g, "," $4 ",") { print $4 "\t" $2 }' "$TSV"; }
tabela_ok || exit 2
SEL="$(selecionados)"
[ -n "$SEL" ] || die "nenhuma linha launchd com acao=aposentar nos grupos $GRUPOS em $TSV"
N_SEL="$(printf '%s\n' "$SEL" | awk 'NF { n++ } END { print n + 0 }')"

# ── o que o launchctl diz: TRÊS estados, nunca dois (como em aposentar-servidor.sh) ───────────────────────────────────────────────────────────────
# só «Could not find service» prova «descarregado» e só um dicionário com "Label" prova «carregado»; o resto (erro de XPC, rc 0 sem dicionário) é não-sei
estado_carga() {
  local out rc; out="$("$LAUNCHCTL" list "$1" 2>&1)"; rc=$?
  if [ "$rc" -ne 0 ]; then case "$out" in *"Could not find service"*) echo descarregado ;; *) echo "nao-sei: list saiu rc=$rc" ;; esac; return 0; fi
  case "$out" in *'"Label"'*) echo carregado ;; *) echo "nao-sei: list saiu rc 0 sem o dicionario do job" ;; esac
}
# uma chamada de print-disabled por rodada. vazio (a lista não tem o rótulo) → «sem-override» (o disable não pegou); falhou/ilegível → nao-sei para TODOS
ler_desabilitados() {
  PD_OUT="$("$LAUNCHCTL" print-disabled "gui/$UID_" 2>&1)" && case "$PD_OUT" in *"disabled services"*) PD_OK=1 ;; *) PD_OK=0 ;; esac || PD_OK=0
}
estado_desabilitado() {   # <rótulo>: desabilitado | habilitado | sem-override | nao-sei
  [ "$PD_OK" = 1 ] || { echo nao-sei; return 0; }
  case "$(printf '%s\n' "$PD_OUT" | grep -F "\"$1\" =>" | head -1)" in
    *"=> disabled"*|*"=> true"*) echo desabilitado ;; *"=> enabled"*|*"=> false"*) echo habilitado ;; "") echo sem-override ;; *) echo nao-sei ;;
  esac
}
# <retirado|religado> <rótulo> → «ok|FALHA|NAO SEI<TAB>detalhe». Prova de FALHA vale mesmo com o resto não-sei.
veredito() {
  local c d tem_plist=0; c="$(estado_carga "$2")"; d="$(estado_desabilitado "$2")"; [ -f "$AGENTS/$2.plist" ] && tem_plist=1
  if [ "$1" = retirado ]; then
    [ "$c" = carregado ] && { printf 'FALHA\tainda CARREGADO (o bootout não o descarregou)\n'; return 0; }
    case "$d" in habilitado|sem-override) printf 'FALHA\tdescarregado, mas NAO desabilitado (%s): volta no próximo login ou reboot\n' "$d"; return 0 ;; esac
    [ "$c" = descarregado ] && [ "$d" = desabilitado ] && { printf 'ok\tdescarregado e desabilitado\n'; return 0; }
  else
    [ "$d" = desabilitado ] && { printf 'FALHA\tainda DESABILITADO (o enable não pegou)\n'; return 0; }
    [ "$c" = descarregado ] && [ "$tem_plist" = 1 ] && { printf 'FALHA\thabilitado mas NAO carregou (o bootstrap falhou?): rode o desfazer de novo\n'; return 0; }
    case "$c:$d" in carregado:habilitado|carregado:sem-override|descarregado:habilitado|descarregado:sem-override) printf 'ok\thabilitado (e carregado, ou sem plist para carregar)\n'; return 0 ;; esac
  fi
  printf 'NAO SEI\tlist: %s; print-disabled: %s\n' "${c#nao-sei: }" "$d"
}

# ── os 3 portões: «estado<TAB>texto», estado ∈ ok | BLOQUEIA | NAO SEI ──────────────────────────────────────────────────────────────────────────────
gate_bandeira() {
  local f="$CITY/.gc/hetzner-node.on"
  # vazio (bandeira ausente com .gc legível) → ok; falhou/ilegível (.gc ausente ou sem acesso) → NAO SEI, nunca ok
  if [ -e "$f" ] || [ -L "$f" ]; then printf 'BLOQUEIA\t%s existe: o nó ainda recebe baterias, revisores do gate e REA (mbp-offload.sh node off)\n' "$f"
  elif [ -d "$CITY/.gc" ] && [ -r "$CITY/.gc" ] && [ -x "$CITY/.gc" ]; then printf 'ok\tbandeira do nó apagada\n'
  else printf 'NAO SEI\t%s/.gc não abre: não consigo ver a bandeira\n' "$CITY"; fi
}
gate_pilot() {
  local out rc k v bloqueios=""
  # vazio (a chave não aparece no ambiente vivo do Pilot) → fora = off; falhou/ilegível (print com rc != 0, ou sem o bloco environment) → NAO SEI, nunca ok
  out="$("$LAUNCHCTL" print "gui/$UID_/com.gascity.pilot" 2>&1)"; rc=$?
  [ "$rc" -eq 0 ] || { printf 'NAO SEI\tlaunchctl print do Pilot saiu rc=%s: o Pilot está carregado? (vale o ambiente VIVO, não o arquivo)\n' "$rc"; return 0; }
  case "$out" in *"environment = {"*) ;; *) printf 'NAO SEI\tlaunchctl print do Pilot sem o bloco environment: formato que não conheço\n'; return 0 ;; esac
  for k in PILOT_NODE_FIRST PILOT_WA_NODE_ROUTE PILOT_PS_NODE_ROUTE; do
    v="$(printf '%s\n' "$out" | sed -n "s/^[[:space:]]*$k => //p" | head -1)"; v="${v%"${v##*[![:space:]]}"}"
    case "$k:$v" in PILOT_NODE_FIRST:on|PILOT_WA_NODE_ROUTE:label|PILOT_WA_NODE_ROUTE:auto|PILOT_PS_NODE_ROUTE:label|PILOT_PS_NODE_ROUTE:auto) bloqueios="$bloqueios $k=$v" ;; esac
  done
  if [ -n "$bloqueios" ]; then printf 'BLOQUEIA\to Pilot carregado ainda manda trabalho ao nó:%s (tire do plist, reinstale e rode launchctl bootout + bootstrap)\n' "$bloqueios"
  else printf 'ok\to Pilot carregado não manda trabalho ao nó (NODE_FIRST, WA e PS fora de on, label e auto)\n'; fi
}
# o leitor de beads é Python (JSON): lojas pelo `gc rig list`, em andamento por `bd -C <loja> list --status in_progress --limit 0` (como node-ghost-release.py). rc 0 limpo · 10 achou · 3 não sei
PYSNIP='
import json, os, re, subprocess, sys
GC, BD, CITY = os.environ["HA_GC"], os.environ["HA_BD"], os.environ["HA_CITY"]
def run(args):
    try:
        p = subprocess.run(args, capture_output=True, text=True, timeout=90)
    except Exception:
        return None
    return p.stdout if p.returncode == 0 else None
def loads(s):
    if not s or not s.strip():
        return None
    try:
        return json.loads(s)
    except ValueError as e:
        pos = getattr(e, "pos", 0)
        try:
            return json.loads(s[:pos]) if "Extra data" in str(e) and pos else None
        except ValueError:
            return None
d = loads(run([GC, "rig", "list", "--json"]))
rigs = d.get("rigs") if isinstance(d, dict) else d
if not isinstance(rigs, list):
    print("NAOSEI gc rig list falhou ou veio ilegivel: nao sei quais lojas existem"); sys.exit(3)
lojas = [CITY]
for r in rigs:
    p = r.get("path") if isinstance(r, dict) and r.get("hq") is not True else None
    if isinstance(p, str) and p and p not in lojas:
        lojas.append(p)
achadas = []
for path in lojas:
    lst = loads(run([BD, "-C", path, "list", "--status", "in_progress", "--limit", "0", "--json"]))
    if not isinstance(lst, list):
        print("NAOSEI bd list falhou ou veio ilegivel na loja " + os.path.basename(path)); sys.exit(3)
    for b in lst:
        a = b.get("assignee") if isinstance(b, dict) else None
        if isinstance(a, str) and re.search(r"(^|-)remote(-|$)", a):
            achadas.append("%s (%s)" % (b.get("id", "?"), a))
if achadas:
    print("BLOQUEIA " + ", ".join(achadas[:10]) + (" ... e mais %d" % (len(achadas) - 10) if len(achadas) > 10 else "")); sys.exit(10)
print("OK %d loja(s) lida(s), nenhuma bead em andamento com dono do no" % len(lojas)); sys.exit(0)
'
gate_beads() {
  local out rc
  # vazio ([] em todas as lojas) → ok; falhou/ilegível (gc, bd ou JSON) → NAO SEI, nunca «nenhuma bead»
  out="$(HA_GC="$GC" HA_BD="$BD" HA_CITY="$CITY" "$PY" -I -c "$PYSNIP" 2>&1)"; rc=$?
  case "$rc" in
    0) printf 'ok\t%s\n' "${out#OK }" ;;
    10) printf 'BLOQUEIA\tbead(s) em andamento com dono do nó: %s\n' "${out#BLOQUEIA }" ;;
    3) printf 'NAO SEI\t%s\n' "${out#NAOSEI }" ;;
    *) printf 'NAO SEI\to leitor de beads saiu rc=%s (%s)\n' "$rc" "$(printf '%s' "$out" | head -c 160 | tr '\n' ' ')" ;;
  esac
}
# roda os 3 e deixa GATES_OK=1 só se todos ok; imprime uma linha por portão
portoes() {
  local g v est; GATES_OK=1
  for g in bandeira pilot beads; do
    v="$(gate_$g)"; est="${v%%"$TAB"*}"; say "  [$est] ${v#*"$TAB"}"
    [ "$est" = ok ] || GATES_OK=0
  done
}

# ── conferência: «retirado» = o que o aplicar deixa; «religado» = o que o desfazer deixa ─────────────────────────────────────────────────────────────
conferencia() {
  local m="$1" gr rot v; CONF_RUIM=0
  say "== CONFERENCIA =="
  ler_desabilitados
  while IFS="$TAB" read -r gr rot; do
    [ -n "$rot" ] || continue
    v="$(veredito "$m" "$rot")"; say "  [${v%%"$TAB"*}] [$gr] $rot  ${v#*"$TAB"}"
    [ "${v%%"$TAB"*}" = ok ] || CONF_RUIM=$((CONF_RUIM + 1))
  done <<EOF
$SEL
EOF
}
fim() {   # <aposentado|religado>
  if [ "$CONF_RUIM" -gt 0 ]; then say "RESULTADO: rc 4 - $CONF_RUIM pendência(s) acima ([FALHA] ou [NAO SEI]); não está provado que o nó ficou $1."; return 4; fi
  say "RESULTADO: rc 0 - os $N_SEL rótulo(s) conferidos: $1."; return 0
}

cmd_plano() {
  command -v "$LAUNCHCTL" >/dev/null 2>&1 || [ -x "$LAUNCHCTL" ] || say "  AVISO: launchctl não encontrado ($LAUNCHCTL): este script é do macOS; o plano abaixo mostra só a tabela"
  say "hetzner-aposentar: PLANO - só leitura (o launchctl só é consultado; nada é desligado)."
  say "  tabela ........ $TSV ($N_SEL rótulo(s) nos grupos $GRUPOS)"
  say "  LaunchAgents .. $AGENTS · uid $UID_ · cidade $CITY"
  ler_desabilitados
  say "== ROTULOS (ordem em que o aplicar age) =="
  local gr rot c d p
  while IFS="$TAB" read -r gr rot; do
    [ -n "$rot" ] || continue
    c="$(estado_carga "$rot")"; d="$(estado_desabilitado "$rot")"; if [ -f "$AGENTS/$rot.plist" ]; then p="plist sim"; else p="sem plist"; fi
    say "  [$gr] $rot  ($p · carga: ${c%%:*} · override: $d)"
  done <<EOF
$SEL
EOF
  say "== PORTOES (o aplicar só roda com os três em ok) =="
  portoes
  say "== O QUE O APLICAR FARIA =="
  say "  1. gravar a citação da decisão em $LOG (antes de mexer no launchd)"
  say "  2. para cada rótulo acima: launchctl disable gui/$UID_/<rótulo> ; launchctl bootout gui/$UID_/<rótulo>"
  say "  3. conferir o efeito (list + print-disabled): carregado, habilitado ou não-sei = FALHA, rc 4"
  if [ "$GATES_OK" = 1 ]; then say "PRONTO PARA APLICAR: sim (falta só a chave --confirmo e a citação)."; else say "PRONTO PARA APLICAR: NAO - algum portão não está em ok."; fi
  return 0
}
cmd_aplicar() {
  command -v "$LAUNCHCTL" >/dev/null 2>&1 || [ -x "$LAUNCHCTL" ] || die "launchctl não encontrado ($LAUNCHCTL): este script é do macOS; nada foi alterado"
  say "hetzner-aposentar: APLICAR (uid $UID_, grupos $GRUPOS) - portões primeiro."
  portoes
  if [ "$GATES_OK" != 1 ]; then say "RECUSADO (rc 3): algum portão não está em ok; nada foi alterado. Feche o que está BLOQUEIA e esclareça o que está NAO SEI."; return 3; fi
  # a citação vai ao log ANTES de agir: aposentar sem rastro de quem autorizou é pior que não aposentar. vazio → n/a; falhou (sem pasta ou sem escrita) → rc 2 antes de tocar no launchd
  mkdir -p "$(dirname "$LOG")" 2>/dev/null
  printf '%s aplicar grupos=%s uid=%s decisao=%s\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$GRUPOS" "$UID_" "$(printf '%s' "$DECISAO" | tr '\n\t' '  ')" >> "$LOG" 2>/dev/null \
    || die "não consegui gravar a citação em $LOG: nada foi alterado"
  local gr rot r1 r2
  while IFS="$TAB" read -r gr rot; do
    [ -n "$rot" ] || continue
    # disable PRIMEIRO: é ele que persiste no reboot. Um erro não para o laço (parar o processo vale por si): quem decide é a conferência
    "$LAUNCHCTL" disable "gui/$UID_/$rot" >/dev/null 2>&1; r1=$?
    "$LAUNCHCTL" bootout "gui/$UID_/$rot" >/dev/null 2>&1; r2=$?
    say "  [$gr] $rot  disable rc=$r1 bootout rc=$r2"
  done <<EOF
$SEL
EOF
  conferencia retirado; fim aposentado; local rc=$?
  printf '%s aplicar-resultado rc=%s\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$rc" >> "$LOG" 2>/dev/null
  return "$rc"
}
cmd_conferir() {
  command -v "$LAUNCHCTL" >/dev/null 2>&1 || [ -x "$LAUNCHCTL" ] || die "launchctl não encontrado ($LAUNCHCTL): este script é do macOS"
  say "hetzner-aposentar: CONFERIR (só leitura; uid $UID_)"; conferencia retirado; fim aposentado
}
# desfazer: reabilita TUDO primeiro (reabilitar não carrega nada); só então carrega, na ordem inversa da tabela (o vigia de beads soltas primeiro, o túnel antes do firewall e dos vigias)
cmd_desfazer() {
  command -v "$LAUNCHCTL" >/dev/null 2>&1 || [ -x "$LAUNCHCTL" ] || die "launchctl não encontrado ($LAUNCHCTL): este script é do macOS; nada foi alterado"
  say "hetzner-aposentar: DESFAZER (uid $UID_): religando o que o aplicar tirou."
  local gr rot falhas=0 inversa
  while IFS="$TAB" read -r gr rot; do
    [ -n "$rot" ] || continue
    "$LAUNCHCTL" enable "gui/$UID_/$rot" >/dev/null 2>&1 || { falhas=$((falhas + 1)); say "  [$gr] $rot  enable FALHOU"; }
  done <<EOF
$SEL
EOF
  [ "$falhas" -eq 0 ] || { say "RESULTADO: rc 4 - $falhas enable falharam e NADA foi religado (estado inerte). Corrija e rode o desfazer de novo."; return 4; }
  inversa="$(printf '%s\n' "$SEL" | awk '{a[NR] = $0} END {for (i = NR; i > 0; i--) print a[i]}')"
  while IFS="$TAB" read -r gr rot; do
    [ -n "$rot" ] && [ -f "$AGENTS/$rot.plist" ] || continue
    # o rc do bootstrap não decide (serviço já carregado devolve erro): a conferência abaixo diz se carregou
    "$LAUNCHCTL" bootstrap "gui/$UID_" "$AGENTS/$rot.plist" >/dev/null 2>&1; say "  [$gr] $rot  bootstrap rc=$?"
  done <<EOF
$inversa
EOF
  conferencia religado; fim religado
}

case "$MODO" in
  plano) cmd_plano ;;
  aplicar) cmd_aplicar ;;
  conferir) cmd_conferir ;;
  desfazer) cmd_desfazer ;;
esac
