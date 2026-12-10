#!/usr/bin/env bash
# mini16-node-dispatch.sh — manda UMA bead WA que roda no nó ao wa-worker-remote-mini16 (o mini 16), ou a solta depois da entrega (ga-svly3kb.2.2.2).
#
# Contents
#   Uso · O que é · O que esta casca garante · Saída
#
# USO:  mini16-node-dispatch.sh check   <bead>                          classifica (nada é escrito)
#       mini16-node-dispatch.sh apply   <bead> [--basis label|any] [--dry-run]
#       mini16-node-dispatch.sh release <bead>                          depois da entrega: solta o dono e a marca
#       --store DIR  pasta do store da bead (default: o que routes.jsonl diz para o prefixo `wa`)
# O QUE É: o MESMO despachante do WA (scripts/wa-node-dispatch.sh: comparação atômica, slots, três estados, desfazer com releitura) apontado para o mini 16 por variável de ambiente, como o mbp-node-dispatch.sh o aponta
#   para o MBP: não há segunda cópia da lógica de escrita. Sempre no modo pilot (dono + marca pilot.wa_node_alias, SEM gc.routed_to): nenhuma bead é roteada ao pool do 16, que pede ZERO sessões por construção. Quem o
#   chama é o gancho do Pilot (_pilot_mini16_node_try, dentro de _pilot_wa_node_decide, com a bandeira .gc/pilot-remote-mini16.on); sem a bandeira o gancho nem o executa. A cadeia é 16 → Hetzner → mini:
#   rc 10/11/12 daqui = "o 16 não ficou com a bead" e o gancho segue para o Hetzner. Cadeia e decisões: docs/runbooks/gc-session-ssh.md, «O mini 16 como host», «Os construtores no 16».
# O QUE ESTA CASCA GARANTE (e o selftest cobra):
#   1. alias `wa-worker-remote-mini16-1..3`, template, classificador, log (.gc/mini16-node-route.jsonl), modo pilot, slots e, acima de tudo, O ORÁCULO (mini16-node-capacity.py: freio do provider + teto do host + teto do
#      template) são FIXADOS aqui e vencem qualquer WA_NODE_* do ambiente: um WA_NODE_CAPACITY herdado do Hetzner deixaria um "node" dele autorizar sessão no 16, e um WA_NODE_ALIAS herdado mandaria a bead ao nó errado;
#   2. só bead `wa-*`: id de outro prefixo sai 11 sem rodar nada;
#   3. nada a decidir sozinha: o código do despachante real chega ao chamador; ausente ou não executável = 11. Em dúvida o código é 10-13, nunca 0;
#   4. slots: 3 (o teto do agente e o cap do host); MINI16_NODE_SLOTS=1..3 baixa (1 = canário); qualquer outro valor definido (vazio, 0, 4, texto) vale 1: erro de digitação nunca vira mais sessões. O número é o TETO
#      ESTÁTICO: quantas sessões cabem AGORA o oráculo decide (cap do host dividido com o revisor do gate, teto do template e o freio de disco/memória/navegador), a cada chamada.
#   5. rota (ga-egqjt2x): a bead aprovada já nasce com gc.routed_to=wa-worker (o pool padrão); essa rota, e só ela, NÃO ocupa a bead (WA_NODE_FREE_ROUTE=wa-worker, fixo aqui): apply e release a aceitam e a deixam intacta,
#      porque o modo pilot nunca escreve gc.routed_to. Rota de qualquer outro destino segue recusada (12), e o veto, o bloqueio, o classificador e o oráculo valem como antes.
# SAÍDA: a do wa-node-dispatch.sh (0 feito · 10 fica no mini · 11 não consegui decidir · 12 não elegível/sem vaga · 13 escrita não confirmada · 14 bead bloqueada ou vetada (ga-0qcsdce) · 2 uso). Env de teste:
#   MINI16_NODE_{BD,GC,PY,TIMEOUT,SESSION_TIMEOUT} (repassados como WA_NODE_*), MINI16_NODE_{CAPACITY,CLASSIFY,LOG,DISPATCH,SLOTS}.
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"
CITY="${GC_CITY:-$(cd "$HERE/.." && pwd)}"
REAL="${MINI16_NODE_DISPATCH:-$HERE/wa-node-dispatch.sh}"

say() { echo "mini16-node-dispatch: $*" >&2; }

# a bead é o 2º argumento (check|apply|release <bead>); sem ele o despachante real devolve o uso (2)
if [ $# -ge 2 ]; then
  case "$2" in wa-*) ;; *) say "$2 não é uma bead do WA (prefixo wa-): não decido — fica onde está"; exit 11 ;; esac
fi
[ -x "$REAL" ] || { say "despachante $REAL ausente ou não executável — a cadeia segue"; exit 11; }

# repasse dos nomes de teste (MINI16_NODE_X -> WA_NODE_X) só quando definidos; os de identidade abaixo NÃO passam por aqui
[ -z "${MINI16_NODE_BD:-}" ] || export WA_NODE_BD="$MINI16_NODE_BD"
[ -z "${MINI16_NODE_GC:-}" ] || export WA_NODE_GC="$MINI16_NODE_GC"
[ -z "${MINI16_NODE_PY:-}" ] || export WA_NODE_PY="$MINI16_NODE_PY"
[ -z "${MINI16_NODE_TIMEOUT:-}" ] || export WA_NODE_TIMEOUT="$MINI16_NODE_TIMEOUT"
[ -z "${MINI16_NODE_SESSION_TIMEOUT:-}" ] || export WA_NODE_SESSION_TIMEOUT="$MINI16_NODE_SESSION_TIMEOUT"

# slots: nada definido -> 3 (o teto do agente); definido -> só 1, 2 ou 3 valem; o resto é 1 (vazio, 0, 4+, texto, decimal: o inerte)
# O número de slots é só o TETO ESTÁTICO (quantos aliases -mini16-1..N podem ter bead); quantas sessões o 16 aguenta AGORA (freio, cap do host, teto do template) é o oráculo (mini16-node-capacity.py), a cada chamada.
SLOTS=3
if [ "${MINI16_NODE_SLOTS+set}" = set ]; then
  case "$MINI16_NODE_SLOTS" in 1|2|3) SLOTS="$MINI16_NODE_SLOTS" ;; *) SLOTS=1; say "MINI16_NODE_SLOTS='$MINI16_NODE_SLOTS' não é 1..3 — uso 1 slot" ;; esac
fi

export GC_CITY="$CITY"
unset WA_NODE_ALIAS   # alias único herdado ganharia de SLOTS e do prefixo: um alias do Hetzner mandaria a bead para o nó errado
export WA_NODE_ALIAS_PREFIX="wa-worker-remote-mini16-"
export WA_NODE_ROUTE_TEMPLATE="wa-worker-remote-mini16"
export WA_NODE_CLASSIFY="${MINI16_NODE_CLASSIFY:-$HERE/wa-node-classify.py}"
export WA_NODE_LOG="${MINI16_NODE_LOG:-$CITY/.gc/mini16-node-route.jsonl}"
export WA_NODE_CAPACITY="${MINI16_NODE_CAPACITY:-$HERE/mini16-node-capacity.py}"
# modo pilot (a sessão do alias é aberta pelo Pilot, só com o veredito do oráculo) e 1..3 slots
export WA_NODE_SPAWN="pilot"
# ga-egqjt2x: a rota do pool padrão (wa-worker) não ocupa a bead para o 16: o modo pilot só escreve dono + marca e deixa gc.routed_to como está. Fixo AQUI (o ambiente não muda): qualquer outra rota segue recusada
export WA_NODE_FREE_ROUTE="wa-worker"
export WA_NODE_SLOTS="$SLOTS"
# só o TEXTO das mensagens e dos comentários da bead (o despachante do WA os lê desde o ga-2hd02v.3)
export WA_NODE_SELF="mini16-node-dispatch.sh" WA_NODE_STORY="ga-svly3kb.2.2.2"
exec "$REAL" "$@"
