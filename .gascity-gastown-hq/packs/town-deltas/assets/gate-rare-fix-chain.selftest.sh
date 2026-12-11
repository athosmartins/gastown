#!/bin/bash
# gate-rare-fix-chain.selftest.sh — ga-dnap4dj (decisão do Athos, 11/12): conserto de achado raro NÃO abre outro conserto (corta a cadeia)
# e a bead de conserto nasce P3, atrás das features.
#
# Contents
#   O que prova · Como
#
# O QUE PROVA (a função REAL do guard, extraída pelos sentinelas, contra um bd falso que grava as chamadas):
#   c1  fonte SEM rótulo raro-de:* + linha RARO  → cria UMA bead de conserto, e ela nasce -p 3 (nunca -p 2)
#   c2  fonte COM rótulo raro-de:<outra>        → NÃO cria bead nenhuma (a cadeia para)
#   c3  ...e o achado fica registrado NA PRÓPRIA FONTE (um comentário nela com a linha RARO), dentro de <conteudo_externo>
#   c4  o mesmo run repetido numa fonte raro-de:* → não comenta de novo (a marca do run vale também neste ramo)
#   c5  comentário que falha na fonte raro-de:* → rc 1, a marca do run é DESFEITA (a repetição do PASS pode tentar) e nada é criado
#   c6  rótulo parecido (xraro-de:..., gate:raro-de:...) NÃO conta como raro-de:* → cria (só o prefixo exato corta a cadeia)
#   c7  fonte ilegível → não cria e não comenta (rc 1): "não consegui ler" nunca vira "não é conserto raro"
#   c8  raro-de:* na fonte SEM linha RARO → nenhuma escrita (nada a registrar, nada a criar)
# COMO: bd falso; as asserções olham o que foi escrito (create/comment/label), por isso este arquivo é o teste TRAVADO do bug (repro-lock).
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"
GUARD="${GUARD:-$HERE/quality-gate-guard.sh}"
T=$(mktemp -d "${TMPDIR:-/tmp}/rarefix-chain.XXXXXX"); trap 'rm -rf "$T"' EXIT
mkdir -p "$T/bin"
cat > "$T/bin/bd" <<'EOF'
#!/bin/bash
echo "$*" >> "$BDLOG"
case " $* " in
  *" show "*) [ "${FAKE_SHOW_FAIL:-}" = 1 ] && exit 1; printf '[{"id":"wa-x1","labels":[%s]}]\n' "${FAKE_LABELS:-\"story:approved\"}" ;;
  *" create "*) [ "${FAKE_CREATE_FAIL:-}" = 1 ] && exit 1; echo '{"id":"wa-new9"}' ;;
  *" comment "*) [ "${FAKE_COMMENT_FAIL:-}" = 1 ] && exit 1; : ;;
  *" label add "*) [ "${FAKE_MARK_FAIL:-}" = 1 ] && exit 1; : ;;
  *" label remove "*) [ "${FAKE_UNDO_FAIL:-}" = 1 ] && exit 1; : ;;
  *) : ;;
esac
EOF
chmod +x "$T/bin/bd"
pass=0; fail=0
chk() { if [ "$1" = 0 ]; then pass=$((pass+1)); echo "ok   $2"; else fail=$((fail+1)); echo "FAIL $2"; fi; }

F="$T/fn.sh"
sed -n '/# SELFTEST-EXTRACT gate-rare-fix-bead-fn: BEGIN/,/# SELFTEST-EXTRACT gate-rare-fix-bead-fn: END/p' "$GUARD" > "$F"
[ -s "$F" ]; chk $? "a função existe entre os sentinelas"
call() { : > "$T/bd.log"; : > "$T/log"; ( export PATH="$T/bin:$PATH" BDLOG="$T/bd.log"; log(){ echo "$*" >> "$T/log"; }; source "$F"; gate_rare_fix_bead "$@" ); }
n_create() { grep -c ' create ' "$T/bd.log"; }

RARO=$'- RARO: API devolve fs null → crash; tratar None\nlow: estilo'

call wa-x1 /store ga-run1 "$RARO"; rc=$?
chk $([ $rc = 0 ] && [ "$(n_create)" = 1 ] && grep -q -- ' create -t bug -p 3 ' "$T/bd.log" && ! grep -q -- ' -p 2 ' "$T/bd.log"; echo $?) "c1 fonte comum → 1 bead de conserto, nascida -p 3 (nunca -p 2)"

FAKE_LABELS='"story:approved","raro-de:wa-old"' call wa-x1 /store ga-run1 "$RARO"; rc=$?
chk $([ $rc = 0 ] && [ "$(n_create)" = 0 ]; echo $?) "c2 fonte com raro-de:* → nenhuma bead de conserto (a cadeia para)"
chk $(grep -qE ' comment wa-x1 .*RARO' "$T/bd.log" && grep -q 'conteudo_externo' "$T/bd.log"; echo $?) "c3 o achado fica na PRÓPRIA FONTE (comentário com a linha RARO, dentro de <conteudo_externo>)"

FAKE_LABELS='"raro-de:wa-old","gate:raro-fix-run:ga-run1"' call wa-x1 /store ga-run1 "$RARO"; rc=$?
chk $([ $rc = 0 ] && [ "$(n_create)" = 0 ] && ! grep -q ' comment ' "$T/bd.log"; echo $?) "c4 mesmo run de novo numa fonte raro-de:* → não comenta de novo"

FAKE_LABELS='"raro-de:wa-old"' FAKE_COMMENT_FAIL=1 call wa-x1 /store ga-run1 "$RARO"; rc=$?
a=$(grep -n 'label add wa-x1 gate:raro-fix-run:ga-run1' "$T/bd.log" | head -1 | cut -d: -f1); r=$(grep -n 'label remove wa-x1 gate:raro-fix-run:ga-run1' "$T/bd.log" | head -1 | cut -d: -f1)
chk $([ $rc = 1 ] && [ "$(n_create)" = 0 ] && [ -n "$a" ] && [ -n "$r" ] && [ "$a" -lt "$r" ]; echo $?) "c5 comentário que falha → rc 1, marca do run desfeita, nada criado"

FAKE_LABELS='"xraro-de:wa-old","gate:raro-de:wa-old"' call wa-x1 /store ga-run1 "$RARO"; rc=$?
chk $([ $rc = 0 ] && [ "$(n_create)" = 1 ]; echo $?) "c6 xraro-de:* e gate:raro-de:* não cortam a cadeia (só o prefixo exato raro-de:)"

FAKE_SHOW_FAIL=1 call wa-x1 /store ga-run1 "$RARO"; rc=$?
chk $([ $rc = 1 ] && [ "$(n_create)" = 0 ] && ! grep -q ' comment ' "$T/bd.log"; echo $?) "c7 fonte ilegível → não cria, não comenta, rc 1"

FAKE_LABELS='"raro-de:wa-old"' call wa-x1 /store ga-run1 $'low: so estilo'; rc=$?
chk $([ $rc = 0 ] && [ "$(n_create)" = 0 ] && ! grep -qE ' (comment|label) ' "$T/bd.log"; echo $?) "c8 raro-de:* sem linha RARO → nenhuma escrita"

echo "gate-rare-fix-chain selftest: PASS=$pass FAIL=$fail"
[ "$fail" = 0 ]
