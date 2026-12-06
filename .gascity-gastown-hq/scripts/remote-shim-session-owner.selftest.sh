#!/usr/bin/env bash
# remote-shim-session-owner.selftest.sh — ga-m7swpln: o revisor do gate no mini 16 nunca conseguiu entregar o veredito, porque o atalho recusava `bd comment` e `bd close` na PRÓPRIA
# bead de veredito (rc 77 "não repita"). Hermético: cidade, rig e bd FALSOS em mktemp (a harness do remote-shim.selftest.lib.sh); roda o remote-shim-wrapper.py de verdade.
#
# O que reproduz (medido nos beads de 06/12, `bd show ga-wisp-dr39j6`, `bd show ga-76mmt8o`): a sessão do 16 se chama gate-reviewer-remote-mini16-gawispdr39j6 e o alias dela
# (GC_ALIAS e GC_AGENT, que o atalho declara) é o nome do TEMPLATE, gate-reviewer-remote-mini16 — os revisores do Hetzner e os locais nascem `-adhoc-<hex>`, onde alias e nome são o
# mesmo texto, e por isso a trava de dono (assignee == alias) nunca apareceu lá. O despachante atribui a bead de veredito ao NOME da sessão. A identity_pattern é a de produção
# (mini16-install.py), não uma de brinquedo: se a identidade fosse recusada o caso do controle já reprovaria.
#
# Contents
#   Controle (a sessão lê) · O limite (a bead de OUTRA sessão do mesmo template continua recusada) · O reparo (a PRÓPRIA bead de veredito)
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"
. "$HERE/remote-shim.selftest.lib.sh"

# vazio → sem a identity_pattern o teste não prova nada: sai 1; falhou/ilegível → o mesmo (nunca cai num padrão inventado aqui)
PAT=$(python3 -I -c 'import importlib.util, sys
s = importlib.util.spec_from_file_location("m16", sys.argv[1]); m = importlib.util.module_from_spec(s); s.loader.exec_module(m)
print(m.IDENTITY_PATTERN, end="")' "$HERE/mini16-install.py") && [ -n "$PAT" ] || { echo "FAIL não li a IDENTITY_PATTERN de mini16-install.py"; exit 1; }
CONF16="$T/conf-mini16.json"
python3 -I -c 'import json, sys
c = json.load(open(sys.argv[1])); c["identity_pattern"] = sys.argv[3]; json.dump(c, open(sys.argv[2], "w"))' "$CONF" "$CONF16" "$PAT" || { echo "FAIL não montei a config do mini 16"; exit 1; }

M16A=gate-reviewer-remote-mini16                      # o alias do template: o que o bead da sessão guarda em `alias` e o atalho declara
M16S=gate-reviewer-remote-mini16-gawispdr39j6         # o nome da sessão = o assignee da bead de veredito (bd show ga-76mmt8o)
M16O=gate-reviewer-remote-mini16-gawispv0cvfn         # a 2ª revisão real do 16 (ga-ozk0syd): outra sessão, MESMO alias
M16ID="{\"GC_ALIAS\":\"$M16A\",\"GC_AGENT\":\"$M16A\",\"GC_SESSION_NAME\":\"$M16S\",\"GC_TEMPLATE\":\"$M16A\"}"
M16OTHER="{\"GC_ALIAS\":\"$M16A\",\"GC_AGENT\":\"$M16A\",\"GC_SESSION_NAME\":\"$M16O\",\"GC_TEMPLATE\":\"$M16A\"}"
m16() { CONF_OVERRIDE="$CONF16" wrap "$(rq "$1" "${M16ENV:-$M16ID}" "${@:2}")" "${STDIN_FILE:-}"; }   # m16 TOOL ARG... → RC, $T/out, $T/err (o ambiente da sessão do 16)
m16ok() {  # m16ok "descrição" TOOL ARG... → sai 0 e UMA chamada nova ao falso; se recusou, diz a recusa numa linha curta (o repro-lock só guarda 12 linhas de 200 caracteres)
  local d=$1 b; b=$(calls); shift; m16 "$@"; [ "$RC" = 0 ] && [ "$(calls)" = $((b+1)) ]; ok $? "$d"
  [ "$RC" = 0 ] || echo "     recusa: $(grep -o 'RECUSADO: .*' "$T/err" | head -n 1 | cut -c1-170)"
}
m16no() {  # m16no "descrição" "trecho do motivo" TOOL ARG... → 77, o motivo, e o falso NÃO foi chamado
  local d=$1 why=$2 b; b=$(calls); shift 2; m16 "$@"
  [ "$RC" = 77 ] && [ "$(calls)" = "$b" ] && has "$T/err" "RECUSADO" && has "$T/err" "$why"; ok $? "$d  [$why]"
}
bead() { printf '%s\n' "$2" > "$FB/beads/$1.json"; }   # bead ID 'JSON': o que o `bd show <id> --json` do falso responde
VL='"labels":["area:infra","gate-run:ga-42xev1o","reviewer-index:1","type:quality-gate-verdict"]'
bead ga-vm1 "[{\"id\":\"ga-vm1\",\"status\":\"in_progress\",\"assignee\":\"$M16S\",$VL}]"

echo "== controle: a sessão do 16 é aceita pela identity_pattern e LÊ (o primeiro passo do prompt do revisor)"
m16ok "revisor do 16: bd list --assignee <nome da sessão> --label type:quality-gate-verdict" bd list --assignee "$M16S" --label type:quality-gate-verdict --json --limit 5

echo "== o limite: outra sessão do MESMO template (mesmo alias, outro nome) não escreve na bead de veredito desta"
M16ENV="$M16OTHER"
m16no "outra sessão do 16 (mesmo alias): bd comment na bead de veredito de $M16S" "ga-vm1 é bead de veredito" bd comment ga-vm1 'VERDICT: PASS'
m16no "outra sessão do 16 (mesmo alias): bd close na bead de veredito de $M16S" "ga-vm1 é bead de veredito" bd close ga-vm1 --reason x
M16ENV=""

echo "== o reparo: a PRÓPRIA bead de veredito (assignee = nome da sessão, alias = template) aceita o veredito"
m16ok "revisor do 16 (alias = template): bd comment na PRÓPRIA bead de veredito" bd comment ga-vm1 'VERDICT: PASS'
if [ "$RC" = 0 ]; then  # (se foi recusado, o que vem abaixo só repetiria a mesma reprovação)
  lastis "argv=[comment][ga-vm1][VERDICT: PASS]"; ok $? "  o COMANDO que o bd recebe é o argv canônico do cliente"
  lastis "actor=$M16S"; ok $? "  e o autor do comentário é a SESSÃO (o despachante compara o autor do VERDICT com o gc.session_name da bead e acusa 'identity-unlinked' se não bater)"
fi
m16ok "revisor do 16 (alias = template): bd close na PRÓPRIA bead de veredito" bd close ga-vm1 --reason 'veredito entregue'
if [ "$RC" = 0 ]; then
  lastis "actor=$M16S"; ok $? "  e o close também sai em nome da sessão"
fi

echo
echo "$((n-fails))/$n ok, $fails falharam"
exit $((fails > 0))
