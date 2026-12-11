#!/bin/bash
# gate-9jcejbv-latch-reminder-octal-owner-stuck-prune-mutants.selftest.sh — ga-9jcejbv: mutantes do conserto dos 5 achados RARO do gate em ga-h2zlh7x (trinco de reserva: aviso, zero à esquerda, nome do dono, trinco preso, placar).
#
# Contents
#   O que prova · Como · O que NÃO prova
#
# O QUE PROVA: cada decisão nova do dispatcher, trocada por uma versão quebrada, derruba o caso da reprodução travada (gate-9jcejbv-latch-reminder-octal-owner-stuck-prune-repro) que a guarda: a coluna «esperado» é o id do caso.
#   A reprodução travada é o oráculo; os mutantes ficam AQUI, fora do arquivo travado, porque a âncora de cada um só existe depois do conserto.
# COMO: python3 troca o trecho (que tem de aparecer UMA vez) numa cópia do dispatcher; a reprodução roda só o grupo do caso esperado (ONLY=<letra>) com DISPATCHER=<cópia>. O mutante morre se ela reprova e o id esperado está entre os vermelhos.
#   O dispatcher sem troca tem de passar a reprodução inteira (controle do próprio teste).
# O QUE NÃO PROVA: (1) o temporário do placar sem o prefixo «@» (gate_claim_latch_rc2_note grava @tmp.<id>.<pid> para o prune não o apagar no meio de outra admissão): só dá diferença numa corrida de microssegundos entre duas admissões, e nenhum caso a reproduz de forma
#   determinística; (2) o bash da Apple (roda no bash da máquina e, quando o chamador o põe à frente, no 3.2.57).
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"
DISP="${DISPATCHER:-$HERE/quality-gate-dispatcher.sh}"
REPRO="$HERE/gate-9jcejbv-latch-reminder-octal-owner-stuck-prune-repro.selftest.sh"
T=$(mktemp -d "${TMPDIR:-/tmp}/9jcejbv-mut.XXXXXX") || { echo "FATAL: mktemp falhou" >&2; exit 2; }
trap 'chmod -R u+w "$T" 2>/dev/null; rm -rf "$T"' EXIT
pass=0; fail=0
cat > "$T/mut.py" <<'PY'
import sys
src, outdir = sys.argv[1:]
s = open(src, encoding="utf-8").read()
# (nome, id esperado, trecho, troca)
M = [
 ("ttl-sem-10hash", "T1", r'''GATE_CLAIM_LATCH_TTL=$((10#$GATE_CLAIM_LATCH_TTL))''', ''':'''),
 ("page-every-zero-vale", "T7", r'''case "$GATE_CLAIM_LATCH_RC2_PAGE_EVERY" in *[!0]*) ;; *) GATE_CLAIM_LATCH_RC2_PAGE_EVERY=21600 ;; esac''', ''':'''),
 ("dono-sem-validar", "O1", r'''gate_claim_latch_owner_name "$GATE_CLAIM_LATCH_ME" || GATE_CLAIM_LATCH_ME="own.$$.0.0"''', ''':'''),
 ("dono-sempre-de-reserva", "O4", r'''gate_claim_latch_owner_name "$GATE_CLAIM_LATCH_ME" || GATE_CLAIM_LATCH_ME="own.$$.0.0"''', '''GATE_CLAIM_LATCH_ME="own.$$.0.0"'''),
 ("dono-de-reserva-invalido", "O1", r'''gate_claim_latch_owner_name "$GATE_CLAIM_LATCH_ME" || GATE_CLAIM_LATCH_ME="own.$$.0.0"''', '''gate_claim_latch_owner_name "$GATE_CLAIM_LATCH_ME" || GATE_CLAIM_LATCH_ME="own.$$..0"'''),
 ("preso-sem-zerar", "S6", '''  local id="$1" d mt now seen f left stuck rc\n  GATE_CLAIM_LATCH_STUCK=""\n''', '''  local id="$1" d mt now seen f left stuck rc\n'''),
 ("preso-nunca-marcado", "S1", r'''GATE_CLAIM_LATCH_STUCK="$stuck"''', ''':'''),
 ("todo-rc1-conta", "S4", r'''if [ "$_gcl_rc" = 1 ] && [ -n "${GATE_CLAIM_LATCH_STUCK:-}" ]; then''', '''if [ "$_gcl_rc" = 1 ]; then'''),
 ("rc1-nao-zera-o-placar", "S7", '''    elif [ "$_gcl_rc" != 2 ]; then\n      gate_claim_latch_rc2_clear "$_gcl_id"''', '''    elif [ "$_gcl_rc" = 0 ]; then\n      gate_claim_latch_rc2_clear "$_gcl_id"'''),
 ("preso-sem-aviso", "S8", r'''[ "$_gcl_act" != skip-new ] || _gcl_poisoned="$_gcl_poisoned $_gcl_id" ;;''', ''': ;;'''),
 ("placar-sem-10hash", "T4", r'''cur=$((10#$cur))''', ''':'''),
 ("prune-nunca", "G1", r'''  gate_claim_latch_rc2_prune "$MARKER_ORDER_JSON"''', '''  :'''),
 ("prune-ordem-sem-id-apaga-tudo", "G4", r'''  [ -n "$ids" ] || return 0
  ids=" $(printf '%s' "$ids" | tr '\n' ' ') "''', r'''  ids=" $(printf '%s' "$ids" | tr '\n' ' ') "'''),
 ("prune-apaga-o-selo", "G3", '''    case "$id" in (@*) continue ;; esac\n''', ''''''),
 ("prune-apaga-quem-segue-na-ordem", "G3", r'''    case "$ids" in (*" $id "*) ;; (*) rm -f "$f" 2>/dev/null || true ;; esac''', '''    rm -f "$f" 2>/dev/null || true'''),
 ("prune-sem-guarda-do-jq", "G5", r'''ids=$(printf '%s\n' "${1:-}" | jq -r '.[].id // empty' 2>/dev/null) || return 0''', r'''ids=$(printf '%s\n' "${1:-}" | jq -r '.[].id // empty' 2>/dev/null) || true'''),
 ("aviso-so-do-novo-na-chamada", "R1", '''gate_claim_latch_page "$_gcl_poisoned" "$_gcl_rc2skipped"\nif [ -z "$MARKER" ]''', '''gate_claim_latch_page "$_gcl_poisoned" "$_gcl_poisoned"\nif [ -z "$MARKER" ]'''),
 ("aviso-so-do-novo-na-funcao", "R1", r'''local new="${1:-}" ids="${2:-}" stamp''', r'''local new="${1:-}" ids="${1:-}" stamp'''),
 ("lembrete-sem-janela", "R2", '''    return 0\n  fi\n  if [ "$now" -gt 0 ] && { mkdir -p''', '''    :\n  fi\n  if [ "$now" -gt 0 ] && { mkdir -p'''),
 ("selo-no-futuro-cala", "R4", r''' && [ "$last" -le "$now" ]''', ''''''),
 ("selo-sem-10hash", "T6", r'''last=$((10#$last))''', '''last=$((last))'''),
 ("lembrete-sem-selo-gravado", "R3", r'''[ -n "$new" ] || [ "$stamped" = 1 ] || return 0''', ''':'''),
 ("selo-sem-relogio", "R5", r'''if [ "$now" -gt 0 ] && { mkdir -p "$GATE_CLAIM_LATCH_RC2_DIR" 2>/dev/null && printf '%s\n' "$now" > "$stamp" 2>/dev/null; }; then stamped=1; fi''', r'''if { mkdir -p "$GATE_CLAIM_LATCH_RC2_DIR" 2>/dev/null && printf '%s\n' "$now" > "$stamp" 2>/dev/null; }; then stamped=1; fi'''),
 ("notify-que-falha-calado", "N1", r'''2>/dev/null || prc=$?''', r'''2>/dev/null || true'''),
 ("aviso-sem-ids", "S4", '''  [ -n "$ids" ] || return 0\n  stamp="$GATE_CLAIM_LATCH_RC2_DIR/@paged-at"''', '''  stamp="$GATE_CLAIM_LATCH_RC2_DIR/@paged-at"'''),
 ("selo-lixo-sem-filtro", "R6", r'''case "$last" in ''|*[!0-9]*|???????????*) last=0 ;; esac''', ''':'''),
 ("placar-lixo-sem-filtro", "T8", r'''case "$cur" in ''|*[!0-9]*|??????????*) cur=0 ;; esac''', ''':'''),
 ("prune-casa-por-pedaco-do-nome", "G1", r'''    case "$ids" in (*" $id "*) ;; (*) rm -f "$f" 2>/dev/null || true ;; esac''', r'''    case "$ids" in (*"$id"*) ;; (*) rm -f "$f" 2>/dev/null || true ;; esac'''),
 ("aviso-fala-na-janela-sempre", "R2", r'''[ -z "$new" ] || warn "ga-h2zlh7x:''', r'''warn "ga-h2zlh7x:'''),
]
for name, ident, a, b in M:
    assert s.count(a) == 1, "%s: trecho %d vezes (esperado 1)" % (name, s.count(a))
    open("%s/mut-%s.sh" % (outdir, name), "w", encoding="utf-8").write(s.replace(a, b))
    print("%s\t%s" % (name, ident))
PY
# controle: o dispatcher sem troca passa a reprodução inteira
line=$(DISPATCHER="$DISP" "${BASH:-bash}" "$REPRO" 2>&1 | grep -E '^RESULTADO' | tail -n 1)
case "$line" in "RESULTADO falhas=0 de "*) pass=$((pass+1)); echo "ok   controle: o dispatcher sem troca passa a reprodução inteira ($line)" ;; *) fail=$((fail+1)); echo "FAIL controle: o dispatcher sem troca não passou a reprodução: [${line:-sem RESULTADO}]" ;; esac
if ! manifest=$(python3 -I "$T/mut.py" "$DISP" "$T" 2>&1); then fail=$((fail+1)); echo "FAIL âncora: $(printf '%s' "$manifest" | tail -n 1 | cut -c1-200)"; echo "gate-9jcejbv-latch-reminder-octal-owner-stuck-prune-mutants selftest: PASS=$pass FAIL=$fail"; exit 1; fi
while IFS="	" read -r name id; do
  [ -n "$name" ] || continue
  grp="${id%%[0-9]*}"
  # vazio (a reprodução não chegou ao resumo) conta como falha do mutante, nunca como «zero falhas»
  line=$(ONLY="$grp" DISPATCHER="$T/mut-$name.sh" "${BASH:-bash}" "$REPRO" 2>&1 | grep -E '^RESULTADO' | tail -n 1)
  case "$line" in
    "RESULTADO falhas=0 de "*) fail=$((fail+1)); echo "FAIL mutante $name SOBREVIVEU (o grupo $grp passou inteiro)" ;;
    RESULTADO*) case "$line" in *" $id"|*" $id "*) pass=$((pass+1)); echo "ok   mutante $name morto por $id ($line)" ;; *) fail=$((fail+1)); echo "FAIL mutante $name: morreu, mas não pelo caso $id ($line)" ;; esac ;;
    *) fail=$((fail+1)); echo "FAIL mutante $name: a reprodução não rodou até o resumo" ;;
  esac
done <<EOF
$manifest
EOF
echo "gate-9jcejbv-latch-reminder-octal-owner-stuck-prune-mutants selftest: PASS=$pass FAIL=$fail"
[ "$fail" = 0 ]
