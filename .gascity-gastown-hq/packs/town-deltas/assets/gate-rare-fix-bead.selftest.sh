#!/bin/bash
# gate-rare-fix-bead.selftest.sh — ga-5taq701 (Athos 09/12): achado RARO do PASS vira UMA bead de conserto; leitura que falha não cria.
#
# Contents
#   O que prova · Como · Mutantes
#
# O QUE PROVA (a função REAL do guard, extraída pelos sentinelas):
#   sem linha RARO → nenhuma escrita · com RARO → 1 bug P2 com exec:auto + story:approved, e a fonte ganha gate:raro-fix-run:<run> ·
#   2ª chamada do mesmo run → não cria de novo · fonte ilegível → não cria (rc 1) · create que falha → rc 1 · o texto do revisor
#   (gate-review-task.lib.sh) traz a exceção RARO e as áreas que nunca entram nela, nas 2 formas.
# COMO: bd falso que grava as chamadas num log e responde conforme variáveis de ambiente.
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"
GUARD="${GUARD:-$HERE/quality-gate-guard.sh}"; TASK="${TASK_LIB:-$HERE/gate-review-task.lib.sh}"
T=$(mktemp -d "${TMPDIR:-/tmp}/rarefix.XXXXXX"); trap 'rm -rf "$T"' EXIT
mkdir -p "$T/bin"
cat > "$T/bin/bd" <<'EOF'
#!/bin/bash
echo "$*" >> "$BDLOG"
case " $* " in
  *" show "*) [ "${FAKE_SHOW_FAIL:-}" = 1 ] && exit 1; printf '[{"id":"wa-x1","labels":[%s]}]\n' "${FAKE_LABELS:-\"story:approved\"}" ;;
  *" create "*) [ "${FAKE_CREATE_FAIL:-}" = 1 ] && exit 1; echo '{"id":"wa-new9"}' ;;
  *) : ;;
esac
EOF
chmod +x "$T/bin/bd"
pass=0; fail=0
chk() { if [ "$1" = 0 ]; then pass=$((pass+1)); [ -n "${QUIET:-}" ] || echo "ok   $2"; else fail=$((fail+1)); [ -n "${QUIET:-}" ] || echo "FAIL $2"; fi; }

suite() {  # suite <guard> → falhas
  local G="$1" F="$T/fn.sh" f0=$fail
  sed -n '/# SELFTEST-EXTRACT gate-rare-fix-bead-fn: BEGIN/,/# SELFTEST-EXTRACT gate-rare-fix-bead-fn: END/p' "$G" > "$F"
  [ -s "$F" ]; chk $? "a função existe entre os sentinelas"
  call() { : > "$T/bd.log"; ( export PATH="$T/bin:$PATH" BDLOG="$T/bd.log"; log(){ :; }; source "$F"; gate_rare_fix_bead "$@" ) ; }
  call wa-x1 /store ga-run1 $'Non-blocking findings carried...\nlow: comentário diz always'; rc=$?
  chk $([ $rc = 0 ] && ! grep -q create "$T/bd.log"; echo $?) "sem linha RARO → nenhuma escrita"
  call wa-x1 /store ga-run1 $'- RARO: API devolve fs null → crash; tratar None\nlow: estilo'; rc=$?
  chk $([ $rc = 0 ] && grep -q -- '-C /store create -t bug -p 2' "$T/bd.log"; echo $?) "com RARO → cria bug P2 na loja da fonte"
  chk $(grep -q 'exec:auto' "$T/bd.log" && grep -q 'story:approved' "$T/bd.log"; echo $?) "a bead nasce despachável (exec:auto + story:approved)"
  chk $(grep -q 'label add wa-x1 gate:raro-fix-run:ga-run1' "$T/bd.log"; echo $?) "a fonte ganha gate:raro-fix-run:<run>"
  chk $(grep -q 'add-label raro-de:wa-x1' "$T/bd.log" && ! grep -qE 'add-label gate:raro' "$T/bd.log"; echo $?) "a bead de conserto leva raro-de:<fonte>, nunca gate:* (o Pilot exclui gate:*)"
  FAKE_LABELS='"gate:raro-fix-run:ga-run1"' call wa-x1 /store ga-run1 $'RARO: x'; rc=$?
  chk $([ $rc = 0 ] && ! grep -q create "$T/bd.log"; echo $?) "mesmo run de novo → não cria outra"
  FAKE_SHOW_FAIL=1 call wa-x1 /store ga-run1 $'RARO: x'; rc=$?
  chk $([ $rc = 1 ] && ! grep -q create "$T/bd.log"; echo $?) "fonte ilegível → não cria e devolve 1"
  FAKE_CREATE_FAIL=1 call wa-x1 /store ga-run1 $'RARO: x'; rc=$?
  chk $([ $rc = 1 ] && ! grep -q 'label add wa-x1' "$T/bd.log"; echo $?) "create que falha → rc 1 e a fonte NÃO é marcada"
  echo $((fail - f0))
}

echo "== ga-5taq701: achado RARO vira bead de conserto =="
suite "$GUARD" > "$T/main.out"; grep -vE '^[0-9]+$' "$T/main.out"
pass=$((pass + $(grep -c '^ok ' "$T/main.out"))); fail=$((fail + $(grep -c '^FAIL ' "$T/main.out")))
for form in 'EXCEPTION, RARE TODAY (decision of the owner, 2026-12-09)' 'EXCEPTION, RARE TODAY (owner, 2026-12-09)'; do
  grep -qF "$form" "$TASK"; chk $? "texto do revisor tem a exceção: $form"
done
chk $([ "$(grep -c 'NEVER applies when' "$TASK")" -ge 1 ] && [ "$(grep -c 'NEVER for money or billing' "$TASK")" -ge 1 ]; echo $?) "as 2 formas excluem dinheiro, mensagem a cliente/lead, dado pessoal e segredo"

echo "== mutantes =="
mut() {
  local M="$T/mut.sh"
  python3 -I - "$GUARD" "$M" "$2" "$3" <<'EOF' || { echo "FAIL mutante $1: trecho ausente"; fail=$((fail+1)); return; }
import sys
s=open(sys.argv[1]).read(); a,b=sys.argv[3],sys.argv[4]; assert s.count(a)==1; open(sys.argv[2],"w").write(s.replace(a,b))
EOF
  local n; n=$(QUIET=1 suite "$M" | tail -1)
  if [ "${n:-0}" -gt 0 ]; then pass=$((pass+1)); echo "ok   mutante $1 morto"; else fail=$((fail+1)); echo "FAIL mutante $1 SOBREVIVEU"; fi
}
mut sem-idempotencia 'printf '"'"',%s,'"'"' "$labels" | grep -qF ",gate:raro-fix-run:$run,"' 'false'
mut ilegivel-cria-mesmo-assim 'log "RARO: bead-fonte $src ilegível — NÃO abri a bead de conserto (não sei se já existe); o achado segue no comentário do PASS"
    return 1' ':'
mut rotulo-gate-volta '--add-label "raro-de:$src"' '--add-label "gate:raro-de:$src"'
mut qualquer-achado-vira-bead "grep -E 'RARO:'" "grep -E '.'"
echo "gate-rare-fix-bead selftest: PASS=$pass FAIL=$fail"
[ "$fail" = 0 ]
