#!/usr/bin/env bash
# pilot-dispatcher.raro-cap-absent-vs-unread.mutants.selftest.sh — ga-0nwdkb9: controle negativo do pilot-dispatcher.raro-cap-absent-vs-unread.selftest.sh
#
# O teste de reprodução está travado (repro-lock) e a âncora de um mutante só existe DEPOIS do conserto: por isso a bancada vive aqui, à parte. Cada guarda do conserto desligada numa cópia do dispatcher tem
# que reprovar aquele teste, e na célula projetada (o último campo da tabela): mutante que cai noutra célula é sinal de teste sobrando ou de cenário errado. Antes dos mutantes roda o CONTROLE DE VIDA: o dispatcher sem
# mutação passa o teste (senão «reprovou» não provaria nada).
#
# Contents
#   Como roda · A tabela
#
# COMO RODA: o python (-I) monta cada cópia (o trecho tem de aparecer EXATAMENTE 1 vez e a cópia tem de passar `bash -n`) e roda o teste com ABS_MUTANT=1 (para no 1º ✗) e PILOT_DISPATCHER_PATH=<cópia>. A linha
#   impressa é o ✗ que matou o mutante. Linha FATAL = a âncora mudou (não aparece exatamente 1 vez) ou o mutante não parseia: conta como falha. Variáveis: PILOT_DISPATCHER_PATH
set -uo pipefail
SELF_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
DISPATCHER="${PILOT_DISPATCHER_PATH:-$SELF_DIR/pilot-dispatcher.sh}"
TEST="$SELF_DIR/pilot-dispatcher.raro-cap-absent-vs-unread.selftest.sh"
PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); echo "  ✓ $*"; }
bad() { FAIL=$((FAIL+1)); echo "  ✗ $*"; }
[ -f "$DISPATCHER" ] || { echo "FATAL: dispatcher not found at $DISPATCHER" >&2; exit 2; }
[ -f "$TEST" ] || { echo "FATAL: $TEST not found" >&2; exit 2; }
WORK="$(mktemp -d "${TMPDIR:-/tmp}/pilot-raro-absent-mut.XXXXXX")"
trap 'chmod -R u+rwX "$WORK" 2>/dev/null; rm -rf "$WORK"' EXIT

echo "── controle de vida: o dispatcher sem mutação passa o teste"
live=$(PILOT_DISPATCHER_PATH="$DISPATCHER" bash "$TEST" 2>&1); live_rc=$?
if [ "$live_rc" = 0 ] && grep -q '^RESULTADO falhas=0 ' <<<"$live"; then ok "teste verde contra o dispatcher de verdade"; else bad "o teste NÃO passa contra o dispatcher sem mutação (rc=$live_rc): sem isto os mutantes não provam nada"; echo "RESULT $FAIL/$((PASS+FAIL))"; exit 1; fi

echo "── controle negativo: cada guarda do conserto desligada tem que reprovar o teste na célula projetada"
while IFS='|' read -r verdict name why; do
  if [ "$verdict" = OK ]; then ok "mutante '$name' reprovado por: $why"; else bad "mutante '$name': $verdict $why"; fi
done < <(python3 -I - "$DISPATCHER" "$TEST" "$WORK" "$BASH" <<'PY'
import os, subprocess, sys
dispatcher, test, work, bash = sys.argv[1:5]
# (nome, trecho exato do dispatcher, troca, célula do teste que tem de matá-lo)
M = [
    ("ausente-vira-livre", 'elif $sl[$c.sling] == null then "ausente"', 'elif $sl[$c.sling] == null then "no"', "S1"),
    ("sem-all", '--id "$_sids" --all -n 0', '--id "$_sids" -n 0', "S4"),
    ("fechada-vira-viva", 'elif ($sl[$c.sling].status == "closed") or ($sl[$c.sling].status == "done") then "no"', 'elif false then "no"', "S4"),
    ("rota-propria-perde-para-ausente", 'if mine($c.routed; $c.assignee) then "yes"', 'if mine($c.routed; $c.assignee) and (($c.sling == "") or ($sl[$c.sling] != null)) then "yes"', "S5"),
    ("ids-do-motivo-sem-sanear", 'gsub("[^A-Za-z0-9._-]"; "?") | ', '', "S7"),
    ("leitor-ambiguo-rc0", 'if (bad || n > 1) exit 3;', 'if (bad) exit 3;', "C1"),
    ("awk-que-falha-calado", "' \"$_f\" 2>/dev/null) || return 1", "' \"$_f\" 2>/dev/null) || true", "C1"),
    ("arquivo-ilegivel-vira-vazio", '{ [ -f "$_f" ] && [ -r "$_f" ]; } || return 1', '{ [ -f "$_f" ] && [ -r "$_f" ]; } || return 0', "C2"),
    ("chave-do-dog-torta-calada", r'inb && /^max_active_sessions[ \t]*=/ { bk = 1; next }', 'inb && 0 { next }', "C4"),
    ("pool-max-cai-no-motor", '_d=$(_pilot_raro_dog_max_from_city) || return 1', '_d=$(_pilot_raro_dog_max_from_city) || true', "C5"),
    ("motivo-sem-o-city-toml", '[ "$_mrc" = 0 ] || _PRARO_WHY=', '[ "$_mrc" = 0 ] && _PRARO_WHY=', "C7"),
    ("rc-do-teto-perdido", '_max=$(_pilot_raro_pool_max "$_pool") || _mrc=$?', '_max=$(_pilot_raro_pool_max "$_pool") || true', "C7"),
]
src = open(dispatcher, encoding='utf-8').read()
for name, a, b, cell in M:
    if src.count(a) != 1:
        print("FATAL|%s|trecho nao encontrado exatamente 1 vez (%d)" % (name, src.count(a)))
        sys.exit(2)
    copy = os.path.join(work, "mut-%s.sh" % name)
    open(copy, 'w', encoding='utf-8').write(src.replace(a, b))
    if subprocess.run([bash, "-n", copy], capture_output=True).returncode != 0:
        print("FATAL|%s|o mutante nao parseia (reprovaria por acidente)" % name)
        sys.exit(2)
    r = subprocess.run([bash, test], capture_output=True, text=True, timeout=300, env=dict(os.environ, ABS_MUTANT="1", PILOT_DISPATCHER_PATH=copy))
    killer = next((l.strip() for l in r.stdout.splitlines() if "✗" in l), "")
    good = r.returncode == 1 and killer.startswith("✗ %s " % cell)
    if good:
        print("OK|%s|%s" % (name, killer[:150]))
    elif r.returncode == 1 and killer:
        print("BAD|%s|reprovou, mas em outra celula (esperada %s): %s" % (name, cell, killer[:130]))
    else:
        print("BAD|%s|rc=%d sem nenhum ✗ (0 = o teste passou com a guarda desligada)" % (name, r.returncode))
PY
)
echo
echo "RESULT $FAIL/$((PASS+FAIL)) falhas"
[ "$FAIL" = 0 ] || { echo "FALHOU"; exit 1; }
echo "OK"
