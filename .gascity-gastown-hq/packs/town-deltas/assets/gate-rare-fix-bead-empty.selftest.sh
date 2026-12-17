#!/bin/bash
# gate-rare-fix-bead-empty.selftest.sh — ga-mmw9npr: "RARO: none" é o revisor dizendo que NÃO há achado; o gate não abre bead para isso.
#
# Contents
#   O que prova · Como
#
# O QUE PROVA (a função REAL do guard, extraída pelos sentinelas):
#   bloco só com linhas RARO vazias (vazio, none, nenhum, nenhuma, n/a, nada, "-", qualquer caixa, com/sem ponto, parênteses,
#   negrito, rótulo de severidade) → rc 0, nenhuma escrita na loja ·
#   texto que NÃO é claramente vazio → abre (na dúvida, abre): frase que só COMEÇA com "none"/"no", achado antes de "RARO: none" ·
#   bloco misto → UMA bead, título e corpo só com as linhas que sobraram ·
#   filtro que falha (grep com erro) → abre com o texto inteiro, nunca engole o achado.
# COMO: bd falso que grava as chamadas; grep falso (só no último caso) que falha quando chamado com -v.
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"
GUARD="${GUARD:-$HERE/quality-gate-guard.sh}"
T=$(mktemp -d "${TMPDIR:-/tmp}/rarefix-empty.XXXXXX"); trap 'rm -rf "$T"' EXIT
mkdir -p "$T/bin" "$T/badgrep"
cat > "$T/bin/bd" <<'EOF'
#!/bin/bash
printf '%s\n' "$*" >> "$BDLOG"
case " $* " in
  *" show "*) echo '[{"id":"wa-x1","labels":["story:approved"]}]' ;;
  *" create "*) echo '{"id":"wa-new9"}' ;;
esac
EOF
REAL_GREP=$(command -v grep)
cat > "$T/badgrep/grep" <<EOF
#!/bin/bash
case "\${1:-}" in -*v*) exit 2 ;; esac
exec "$REAL_GREP" "\$@"
EOF
chmod +x "$T/bin/bd" "$T/badgrep/grep"

F="$T/fn.sh"
sed -n '/# SELFTEST-EXTRACT gate-rare-fix-bead-fn: BEGIN/,/# SELFTEST-EXTRACT gate-rare-fix-bead-fn: END/p' "$GUARD" > "$F"
pass=0; fail=0
chk() { if [ "$1" = 0 ]; then pass=$((pass+1)); echo "ok   $2"; else fail=$((fail+1)); echo "FAIL $2"; fi; }
call() {  # call <bloco> [dir extra no PATH]
  : > "$T/bd.log"; : > "$T/log"
  ( export PATH="${2:+$2:}$T/bin:$PATH" BDLOG="$T/bd.log"; log(){ echo "$*" >> "$T/log"; }; source "$F"; gate_rare_fix_bead wa-x1 /store ga-run1 "$1" )
}
silent() { call "$1"; rc=$?; chk $([ $rc = 0 ] && ! grep -qE ' create | label add ' "$T/bd.log"; echo $?) "achado vazio não abre bead: $(printf '%s' "$1" | tr '\n' '|')"; }
opens() { call "$1"; rc=$?; chk $([ $rc = 0 ] && grep -q -- '-C /store create -t bug' "$T/bd.log"; echo $?) "na dúvida abre: $1"; }

echo "== ga-mmw9npr: achado vazio não vira bead =="
[ -s "$F" ]; chk $? "a função existe entre os sentinelas"
for v in 'RARO: none' 'RARO: none.' 'RARO: None' 'RARO: NONE.' 'RARO:' 'RARO:   ' 'RARO: nenhum' 'RARO: nenhuma.' 'RARO: n/a' 'RARO: N/A.' \
         'RARO: nada' 'RARO: -' 'RARO: (none)' 'RARO: (none).' '- RARO: none' 'low: RARO: none.' 'LOW (nit): RARO: none' '**RARO:** none.' 'RARO: `none`'; do
  silent "$v"
done
silent $'RARO: none\nlow: RARO: nenhum.'
opens 'RARO: none of the above applies, but X is wrong'
opens 'RARO: no watchdog on the background thread'
opens 'RARO: nada impede a escrita dupla'
opens 'RARO: nenhum teste cobre a ordem'
opens 'RARO: -1 vira índice válido'
opens 'RARO: n/a é gravado como número quando o campo falta'
opens 'low: o read-back não confere o pid. RARO: none'
opens 'low: docstring diz que nunca levanta. RARO: trigger = valor não-str; fix = tratar'

call $'RARO: none.\nRARO: API devolve fs null e cai\nlow: RARO: nenhum'; rc=$?
chk $([ $rc = 0 ] && [ "$(grep -c -- '-C /store create' "$T/bd.log")" = 1 ]; echo $?) "bloco misto → UMA bead"
chk $(grep -q -- '--title Conserto de achado raro do gate em wa-x1: API devolve fs null e cai ' "$T/bd.log"; echo $?) "o título vem da primeira linha que SOBROU, não de «none»"
chk $(! grep -qiE '^(low: )?RARO: (none|nenhum)' "$T/bd.log"; echo $?) "o corpo da bead não leva as linhas vazias"
chk $(grep -q '(1 achado' "$T/log"; echo $?) "o log conta só o achado que sobrou"

call 'RARO: API devolve fs null e cai' "$T/badgrep"; rc=$?
chk $([ $rc = 0 ] && grep -q ' create ' "$T/bd.log" && grep -q 'fs null' "$T/bd.log"; echo $?) "filtro que falha não engole o achado: abre com o texto inteiro"

echo "gate-rare-fix-bead-empty selftest: PASS=$pass FAIL=$fail"
[ "$fail" = 0 ]
