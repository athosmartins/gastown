#!/usr/bin/env bash
# gc-session-ssh.down-probe.mutants.selftest.sh — o controle negativo (gc-session-ssh.down-probe.mutants.sh) também tem de falhar quando deve (ga-iup6ppx).
#
# Contents
#   O que prova
#
# O QUE PROVA  Com uma bateria FALSA no lugar da de verdade (MUT_SELFTEST): (1) se a bateria já reprova no provider de verdade, o script sai 1, diz
#   por quê e NÃO emite veredito de mutante nenhum; (2) bateria que passa em tudo deixa todo mutante SOBREVIVER → saída 1, nunca 0; (3) filtro que não
#   casa mutante nenhum sai 1 ("0/0" não é verde); (4) controle positivo: bateria que reprova só quando o provider foi mutado mata os mutantes → saída 0.
#   Rápido (a bateria falsa sai na hora); roda em segundos.
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"
M="$HERE/gc-session-ssh.down-probe.mutants.sh"
T="$(mktemp -d "${TMPDIR:-/tmp}/gcssh-mutst.XXXXXX")" || exit 1
trap 'chmod -R u+rwX "$T" 2>/dev/null; rm -rf "$T"' EXIT
trap 'exit 143' TERM; trap 'exit 130' INT; trap 'exit 129' HUP
fails=0; n=0
ok() { n=$((n+1)); if [ "$1" = 0 ]; then echo "ok   $2"; else echo "FAIL $2"; fails=$((fails+1)); fi; }
has() { grep -qF -- "$2" "$1" 2>/dev/null; }

# bateria falsa 1: sempre reprova
printf '#!/bin/sh\necho "FAIL falso"\nexit 1\n' > "$T/always-fail.sh"
# bateria falsa 2: sempre passa
printf '#!/bin/sh\necho "34/34 ok"\nexit 0\n' > "$T/always-pass.sh"
# bateria falsa 3: passa no provider de verdade e reprova quando o provider testado foi mutado (GCSSH_UNDER_TEST aponta uma cópia com sed aplicado)
cat > "$T/kills-mutants.sh" <<EOF
#!/bin/sh
[ -z "\${GCSSH_UNDER_TEST:-}" ] && { echo "34/34 ok"; exit 0; }
cmp -s "\${GCSSH_UNDER_TEST}" "$HERE/gc-session-ssh" && { echo "ok"; exit 0; }
echo "FAIL mutante pego"; exit 1
EOF
chmod +x "$T"/*.sh

run() { MUT_SELFTEST="$1" MUT_JOBS=4 bash "$M" > "$T/out" 2>&1; RC=$?; }

MUT_FILTER='prazo curto nunca usado' ; export MUT_FILTER
run "$T/always-fail.sh"
[ $RC = 1 ] && has "$T/out" 'a bateria já reprova' && ! has "$T/out" 'mutante morto' && ! has "$T/out" 'SURVIVED'; ok $? "bateria que já reprova no provider de verdade: saída 1, motivo dito, nenhum veredito de mutante (rc=$RC)"

run "$T/always-pass.sh"
[ $RC = 1 ] && has "$T/out" 'mutante SURVIVED' && ! has "$T/out" 'mutante morto'; ok $? "bateria que passa em tudo deixa o mutante sobreviver: saída 1, nunca 0 (rc=$RC)"

MUT_FILTER='nome-que-nao-existe-em-mutante-nenhum'; export MUT_FILTER
run "$T/kills-mutants.sh"
[ $RC = 1 ] && has "$T/out" 'nenhum mutante rodou'; ok $? "filtro que não casa mutante nenhum: saída 1, '0/0' não é verde (rc=$RC)"

MUT_FILTER='prazo curto nunca usado|teto de 5 min'; export MUT_FILTER
run "$T/kills-mutants.sh"
[ $RC = 0 ] && [ "$(grep -c 'mutante morto' "$T/out")" = 2 ] && has "$T/out" '2/2 mortos'; ok $? "controle positivo: bateria que reprova o provider mutado mata os 2 mutantes filtrados: saída 0 (rc=$RC, mortos=$(grep -c 'mutante morto' "$T/out"))"
unset MUT_FILTER

echo "gc-session-ssh.down-probe.mutants.selftest: $((n - fails))/$n ok, $fails falha(s)"
[ "$fails" = 0 ]
