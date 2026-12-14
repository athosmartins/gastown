#!/usr/bin/env bash
# pilot-dispatcher.raro-cap-active.mutants.selftest.sh — ga-u69jmnr: controle negativo dos casos R7-R9 de pilot-dispatcher.raro-cap-active.selftest.sh
#
# O veredito do gate da ga-dnap4dj.3 (ga-5qsdmht) deu por perdida a cobertura de quatro guardas do denominador do teto (as sessões ATIVAS) quando a seção (B) do raro-cap-node saiu: a pasta do nó que não
# se lê, o 0 ativa, o cache da varredura. Os casos voltaram como R7-R9; esta bancada prova que eles pegam a guarda desligada. Cada guarda desligada numa cópia do dispatcher tem que reprovar aquele teste, e na
# célula projetada (o último campo da tabela): mutante que cai noutra célula é sinal de teste sobrando ou de cenário errado. Antes dos mutantes roda o CONTROLE DE VIDA: o dispatcher sem mutação passa o
# teste (senão «reprovou» não provaria nada).
#
# Contents
#   Como roda · A tabela
#
# COMO RODA: o python (-I) monta cada cópia (o trecho tem de aparecer EXATAMENTE 1 vez e a cópia tem de passar `bash -n`) e roda o teste com ACT_MUTANT=1 (para no 1º ✗) e PILOT_DISPATCHER_PATH=<cópia>. A linha
#   impressa é o ✗ que matou o mutante. Linha FATAL = a âncora mudou (não aparece exatamente 1 vez) ou o mutante não parseia: conta como falha. Variáveis: PILOT_DISPATCHER_PATH
set -uo pipefail
SELF_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
DISPATCHER="${PILOT_DISPATCHER_PATH:-$SELF_DIR/pilot-dispatcher.sh}"
TEST="$SELF_DIR/pilot-dispatcher.raro-cap-active.selftest.sh"
PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); echo "  ✓ $*"; }
bad() { FAIL=$((FAIL+1)); echo "  ✗ $*"; }
[ -f "$DISPATCHER" ] || { echo "FATAL: dispatcher not found at $DISPATCHER" >&2; exit 2; }
[ -f "$TEST" ] || { echo "FATAL: $TEST not found" >&2; exit 2; }
WORK="$(mktemp -d "${TMPDIR:-/tmp}/pilot-raro-active-mut.XXXXXX")"
trap 'chmod -R u+rwX "$WORK" 2>/dev/null; rm -rf "$WORK"' EXIT

echo "── controle de vida: o dispatcher sem mutação passa o teste"
live=$(PILOT_DISPATCHER_PATH="$DISPATCHER" bash "$TEST" 2>&1); live_rc=$?
if [ "$live_rc" = 0 ] && grep -q '^RESULT 0 falhas ' <<<"$live"; then ok "teste verde contra o dispatcher de verdade"; else bad "o teste NÃO passa contra o dispatcher sem mutação (rc=$live_rc): sem isto os mutantes não provam nada"; echo "RESULT $FAIL/$((PASS+FAIL))"; exit 1; fi

echo "── controle negativo: cada guarda do denominador desligada tem que reprovar o teste na célula projetada"
# O python vai num arquivo, não em `< <(python3 - <<'PY' … )`: o bash 3.2 do mini (o guarda do gate roda `bash -n` nele) lê o corpo do heredoc de um `<( )` como shell, e o `\'` do python (aspas escapadas) desbalanceia as aspas: sozinho dá «unexpected EOF» (medido no 3.2.57 com `print('it\'s')`); com o `)` de um padrão de `case` dentro da string vira «syntax error near unexpected token `if'», o erro da linha do mutante do cache. Heredoc de nível superior o 3.2 parseia.
cat > "$WORK/mutantes.py" <<'PY'
import os, subprocess, sys
dispatcher, test, work, bash = sys.argv[1:5]
# (nome, trecho exato do dispatcher, troca, célula do teste que tem de matá-lo)
M = [
    ("elo-quebrado-vira-so-o-mini", 'if [ -L "$_f" ] || { [ -L "$_d" ] && [ ! -e "$_d" ]; }; then return 1; fi', 'if false; then return 1; fi', "R7"),
    ("agent-toml-que-nao-se-le-vira-so-o-mini", '[ -f "$_f" ] && [ -r "$_f" ] || return 1\n    printf \'%s\\n\' "${_d##*/}"', '[ -f "$_f" ] && [ -r "$_f" ] || continue\n    printf \'%s\\n\' "${_d##*/}"', "R7"),
    ("zero-ativa-vira-nao-sei", 'if [ "$_active" = 0 ]; then\n    _teto=1', 'if false; then\n    _teto=1', "R8"),
    ("cache-da-varredura-nunca-lido", 'case "$_n" in \'\'|*[!0-9]*) ;; *) if [ "$_k" = "$_key" ]; then _PRARO_ACTIVE="$_n"; return 0; fi ;; esac', 'case "$_n" in \'\'|*[!0-9]*) ;; *) ;; esac', "R9"),
    ("cache-ignora-a-chave-da-varredura", 'if [ "$_k" = "$_key" ]; then _PRARO_ACTIVE="$_n"; return 0; fi', 'if true; then _PRARO_ACTIVE="$_n"; return 0; fi', "R9"),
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
    r = subprocess.run([bash, test], capture_output=True, text=True, timeout=600, env=dict(os.environ, ACT_MUTANT="1", PILOT_DISPATCHER_PATH=copy))
    killer = next((l.strip() for l in r.stdout.splitlines() if "✗" in l), "")
    good = r.returncode == 1 and killer.startswith("✗ %s " % cell)
    if good:
        print("OK|%s|%s" % (name, killer[:150]))
    elif r.returncode == 1 and killer:
        print("BAD|%s|reprovou, mas em outra celula (esperada %s): %s" % (name, cell, killer[:130]))
    else:
        print("BAD|%s|rc=%d sem nenhum ✗ (0 = o teste passou com a guarda desligada)" % (name, r.returncode))
print("FIM|%d|" % len(M))
PY
# vazio → sem a linha FIM: o python caiu antes de terminar (timeout, $BASH que não executa, FATAL) e conta como falha, nunca como «0 mutantes ruins»; falhou/ilegível → o mesmo (o traceback fica no stderr)
FIM=0
while IFS='|' read -r verdict name why; do
  if [ "$verdict" = FIM ]; then FIM=1
  elif [ "$verdict" = OK ]; then ok "mutante '$name' reprovado por: $why"
  else bad "mutante '$name': $verdict $why"; fi
done < <(python3 -I "$WORK/mutantes.py" "$DISPATCHER" "$TEST" "$WORK" "$BASH")
[ "$FIM" = 1 ] || bad "o python dos mutantes não chegou ao fim (sem a linha FIM): a bancada não provou nada"
echo
echo "RESULT $FAIL/$((PASS+FAIL)) falhas"
[ "$FAIL" = 0 ] || { echo "FALHOU"; exit 1; }
echo "OK"
