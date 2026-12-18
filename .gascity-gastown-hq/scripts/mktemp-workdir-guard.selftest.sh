#!/usr/bin/env bash
# mktemp-workdir-guard.selftest.sh — ga-t37co63 (achado RARO do gate em ga-429mmeb, run ga-hlcc81nf; origem wa-02nmt1l.1).
# Trava a CLASSE do bug da madrugada de 18/12 nos irmãos que o conserto da ga-429mmeb deixou de fora: o selftest que cria a pasta de
# trabalho com `cd` sobre o que o mktemp devolve (o construto «T=$(cd "$(mktemp -d …)" && pwd -P)»). Com o mktemp falhando (o Seatbelt da
# rodada noturna, por exemplo) o `cd ""` NÃO falha igual em todo bash. Medido: no 5.3.15 dá «null directory» e T fica VAZIO; no /bin/bash
# 3.2.57 do macOS é um no-op que dá certo e T vira o $PWD (a bead diz o mesmo de todo bash ≤5.2; só esses dois foram medidos). O trap/cleanup
# desses selftests então age sobre «/…» (o `pkill -f "$BIN/bd"` do gate-done-remote vira /bin/bd e casa o bd de verdade) ou sobre a pasta
# de onde o selftest foi lançado (`rm -rf "$TMP"`, `find "$T" -mindepth 1 -delete`).
# O que este teste afirma, para CADA linha de selftest que cria a pasta de trabalho (achada pela varredura do hq inteiro, não por lista),
# rodando a linha de verdade em cada bash disponível:
#   (A) mktemp falha (rc≠0), volta vazio (rc 0 sem saída) ou volta algo que não é pasta → a linha SAI com 2, diz «mktemp falhou» e o script
#       NÃO segue (reprovado, não limpa às cegas); nenhum rm/find/chmod/kill roda antes de sair;
#   (B) mktemp ok → a variável é a pasta que o mktemp criou (existe, e é a MESMA; o caminho FÍSICO, o `pwd -P` de antes, se a linha o tinha), e o script segue.
# A varredura pega a linha com o construto antigo (que reprova em (A)) e a linha com a guarda de uma linha (que tem de passar), então o teste
# reprova enquanto houver o construto e passa depois do conserto; quem copiar o construto antigo para um selftest novo o reprova de novo.
# Controle do próprio teste: uma linha sintética com o construto antigo TEM de ser flagrada, senão o teste não tem dente.
# HERMÉTICO e SEGURO: a linha roda num bash filho (env -i) cujo cwd é uma pasta descartável e em que rm, find, chmod, chflags, rmdir, mv,
# kill, pkill e killall são FUNÇÕES que só registram: nada real é morto nem apagado, nem na linha com o bug (T=$PWD seria justamente o cwd).
# Uso: bash scripts/mktemp-workdir-guard.selftest.sh   (MWG_BASHES="/bin/bash /opt/homebrew/bin/bash" troca os bashes dos casos)
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"
# vazio/falhou → sai 2: sem a árvore do hq não há o que varrer (nunca segue com HQ vazio)
HQ="$(cd "$HERE/.." && pwd -P)" && [ -n "$HQ" ] && [ -d "$HQ" ] || { echo "hq não encontrado a partir de $HERE" >&2; exit 2; }
# mktemp: vazio/não-pasta → sai 2; falhou ou ilegível (cd/pwd -P) → sai 2 antes de armar o trap (nunca W vazio nem $PWD: o cleanup abaixo age sobre ele; ga-t37co63)
W=$(mktemp -d "${TMPDIR:-/tmp}/mwg.XXXXXX") && [ -n "$W" ] && [ -d "$W" ] && W=$(cd "$W" && pwd -P) || { echo "mktemp falhou: sem diretório de trabalho" >&2; exit 2; }
cleanup() { case "${W:-}" in ''|/) return 0 ;; esac; chmod -R u+rwX "$W" 2>/dev/null; find "$W" -mindepth 1 -delete 2>/dev/null; rmdir "$W" 2>/dev/null; }
trap cleanup EXIT
trap 'exit 143' TERM INT HUP
fails=0; n=0
ok() { n=$((n+1)); if [ "$1" = 0 ]; then echo "ok   $2"; else echo "FAIL $2"; fails=$((fails+1)); fi; }
mkdir -p "$W/cwd" "$W/home" "$W/tmp" "$W/mk" || { echo "não consegui montar as pastas de trabalho em $W" >&2; exit 2; }

# o que a varredura procura (ERE de grep, igual no BSD e no GNU):
#  ASSIGN    linha de atribuição cujo valor chama `mktemp -d` (também -td/-dt)
#  CONSTRUCT o construto perigoso: cd/pushd sobre o que o mktemp devolve (em $( ), crases, com ou sem aspas)
ASSIGN='^[[:space:]]*(export[[:space:]]+|local[[:space:]]+)?[A-Za-z_][A-Za-z0-9_]*=.*mktemp[[:space:]]+-[A-Za-z]*d'
CONSTRUCT='(^|[;&|(]|[[:space:]])(cd|pushd)[[:space:]]+("?\$\(|"?`)[[:space:]]*(command[[:space:]]+)?mktemp'

# bashes dos casos: o que roda este teste, o do sistema e o do homebrew; entra só o que executa e diz a versão (vazio/falhou → fica de fora e o
# teste exige ao menos um); a mesma versão por dois caminhos entra uma vez. O `cd ""` se comporta diferente no 3.2 e no 5.3 (medido), então vale ter os dois.
BASHES=""; VERS=""; SEEN=" "
for b in ${MWG_BASHES:-$BASH /bin/bash /opt/homebrew/bin/bash}; do
  [ -x "$b" ] || continue
  v=$("$b" -c 'printf %s "$BASH_VERSION"' 2>/dev/null) || continue
  [ -n "$v" ] || continue
  case "$SEEN" in *" $v "*) continue ;; esac
  SEEN="$SEEN$v "; BASHES="$BASHES $b"; VERS="$VERS ${v%%(*}"
done
[ -n "$BASHES" ]; ok $? "bashes dos casos:${VERS:- nenhum (nenhum bash executável para rodar as linhas)}"

# o motorista: roda UMA linha (arquivo $1) com o mktemp trocado conforme o modo $3 (fail | empty | notdir | ok) e todo comando destrutivo
# trocado por um que só registra em $4. $2 = nome da variável que a linha atribui; $5 = pasta onde o modo ok cria a pasta de verdade.
cat > "$W/drv.sh" <<'EOF'
LINE="$1"; VARN="$2"; MODE="$3"; LOG="$4"; MKBASE="$5"
: > "$LOG"
rm()      { echo "rm $*" >> "$LOG"; return 0; }
find()    { echo "find $*" >> "$LOG"; return 0; }
chmod()   { echo "chmod $*" >> "$LOG"; return 0; }
chflags() { echo "chflags $*" >> "$LOG"; return 0; }
rmdir()   { echo "rmdir $*" >> "$LOG"; return 0; }
mv()      { echo "mv $*" >> "$LOG"; return 0; }
kill()    { echo "kill $*" >> "$LOG"; return 0; }
pkill()   { echo "pkill $*" >> "$LOG"; return 0; }
killall() { echo "killall $*" >> "$LOG"; return 0; }
case "$MODE" in
  fail)   mktemp() { echo "mktemp: mkdtemp failed on ${2:-?}: Operation not permitted" >&2; return 1; } ;;   # o que o Seatbelt faz: erro, rc 1, sem saída
  empty)  mktemp() { return 0; } ;;                                                                         # rc 0 mas sem dizer a pasta
  notdir) mktemp() { printf '%s\n' "$MKBASE/nao-existe"; return 0; } ;;                                      # rc 0 e um caminho que não é pasta
  ok)     mktemp() { local r; r=$(command mktemp -d "$MKBASE/real.XXXXXX") || return 1; ln -s "$r" "$r.lnk" || return 1; printf '%s\n' "$r" > "$LOG.real"; printf '%s\n' "$r.lnk"; } ;;   # devolve um LINK: o `pwd -P` tem de desfazê-lo
esac
. "$LINE"
echo reached > "$LOG.reached"
eval "v=\${$VARN-__UNSET__}"
printf '%s' "$v" > "$LOG.var"
EOF

# run_case LINHA VAR MODO BASH ETIQUETA → RC REACHED VARVAL CALLS ERRTXT REALP
# vazio → o arquivo de resultado não existe: REACHED=0 e VARVAL vazio (o filho não chegou lá); falhou o filho (rc≠0) → RC guarda o rc, quem lê decide
run_case() {
  local line=$1 var=$2 mode=$3 bin=$4 tag=$5 log="$W/run.$5"
  rm -f "$log" "$log.reached" "$log.var" "$log.real" "$log.err" 2>/dev/null
  ( cd "$W/cwd" && env -i PATH=/usr/bin:/bin:/usr/sbin:/sbin HOME="$W/home" TMPDIR="$W/tmp" "$bin" "$W/drv.sh" "$line" "$var" "$mode" "$log" "$W/mk" < /dev/null > /dev/null 2> "$log.err" ); RC=$?
  REACHED=0; [ -e "$log.reached" ] && REACHED=1
  VARVAL=$(cat "$log.var" 2>/dev/null); CALLS=$(tr '\n' '|' < "$log" 2>/dev/null | cut -c1-160)
  ERRTXT=$(cat "$log.err" 2>/dev/null); REALP=""
  [ -s "$log.real" ] && REALP=$(cd "$(cat "$log.real")" && pwd -P)
}

# check_fail_modes LINHA VAR BASH → 0 se nos 3 modos de falha a linha sai 2 sem seguir; senão deixa em FAILMSG o primeiro modo que escapou
check_fail_modes() {
  local line=$1 var=$2 bin=$3 mode
  FAILMSG=""
  for mode in fail empty notdir; do
    run_case "$line" "$var" "$mode" "$bin" "$mode"
    if [ "$REACHED" = 1 ]; then
      local what="$VARVAL"; [ -z "$what" ] && what="(vazio)"; [ "$VARVAL" = "$W/cwd" ] && what="o cwd do selftest"
      FAILMSG="mktemp «${mode}»: a linha NÃO saiu, o script seguiu com $var=$what (rc=$RC${CALLS:+; chamadas: $CALLS})"; return 1
    fi
    if [ "$RC" != 2 ]; then FAILMSG="mktemp «${mode}»: a linha saiu com rc=$RC em vez de 2 (stderr: $(printf '%s' "$ERRTXT" | head -c 120))"; return 1; fi
    case "$ERRTXT" in *"mktemp falhou"*) ;; *) FAILMSG="mktemp «${mode}»: saiu 2 mas sem dizer «mktemp falhou» (erro de sintaxe da linha?): $(printf '%s' "$ERRTXT" | head -c 120)"; return 1 ;; esac
    if [ -n "$CALLS" ]; then FAILMSG="mktemp «${mode}»: saiu 2 mas antes chamou $CALLS"; return 1; fi
  done
  return 0
}

# check_ok_mode LINHA VAR BASH → 0 se com o mktemp ok a variável é a pasta que o mktemp criou (existe, e é a MESMA) e o script segue; a linha que
# canonicaliza (tem `pwd`) tem de devolver o caminho FÍSICO — o mktemp falso devolve um link, então um `pwd -P` que virou `pwd` aparece aqui
check_ok_mode() {
  local line=$1 var=$2 bin=$3 vphys
  FAILMSG=""
  run_case "$line" "$var" ok "$bin" ok
  if [ "$REACHED" != 1 ] || [ "$RC" != 0 ]; then FAILMSG="mktemp ok: o script não seguiu (rc=$RC, stderr: $(printf '%s' "$ERRTXT" | head -c 120))"; return 1; fi
  if [ -z "$REALP" ]; then FAILMSG="mktemp ok: o mktemp falso não criou a pasta (defeito do teste)"; return 1; fi
  # vazio/não-pasta → reprova (e o cd abaixo nunca roda com argumento vazio, que no bash 3.2 daria o cwd do teste); cd/pwd -P falhou → reprova
  [ -n "$VARVAL" ] && [ -d "$VARVAL" ] || { FAILMSG="mktemp ok: $var='$VARVAL' não é uma pasta"; return 1; }
  vphys=$(cd "$VARVAL" && pwd -P) || { FAILMSG="mktemp ok: não consegui entrar em $var='$VARVAL'"; return 1; }
  [ "$vphys" = "$REALP" ] || { FAILMSG="mktemp ok: $var='$VARVAL' não é a pasta que o mktemp criou ('$REALP')"; return 1; }
  if grep -qF 'pwd' "$line" && [ "$VARVAL" != "$REALP" ]; then FAILMSG="mktemp ok: a linha canonicaliza (pwd) mas $var='$VARVAL' não é o caminho físico '$REALP' (faltou o -P?)"; return 1; fi
  return 0
}

# --- controles do próprio teste: o construto antigo TEM de ser flagrado e a guarda nova TEM de passar (senão o teste não tem dente) ---
# o nome do comando entra por variável só para este arquivo não conter, nem em string, o construto que a varredura procura
MK=mktemp
printf '%s\n' 'T=$(cd "$('"$MK"' -d "${TMPDIR:-/tmp}/x.XXXXXX")" && pwd -P)' > "$W/synth-velho.sh"
printf '%s\n' 'T=$('"$MK"' -d "${TMPDIR:-/tmp}/x.XXXXXX") && [ -n "$T" ] && [ -d "$T" ] && T=$(cd "$T" && pwd -P) || { echo "mktemp falhou: sem diretório de trabalho" >&2; exit 2; }' > "$W/synth-novo.sh"
for b in $BASHES; do
  bv=$("$b" -c 'printf %s "$BASH_VERSION"'); bv=${bv%%(*}
  ! check_fail_modes "$W/synth-velho.sh" T "$b"; ok $? "controle [bash $bv]: o construto antigo é FLAGRADO (${FAILMSG:-o teste não flagrou nada: sem dente})"
  check_fail_modes "$W/synth-novo.sh" T "$b"; ok $? "controle [bash $bv]: a guarda de uma linha passa nos 3 modos de falha (${FAILMSG:-ok})"
  check_ok_mode "$W/synth-novo.sh" T "$b"; ok $? "controle [bash $bv]: a guarda de uma linha, com o mktemp ok, dá o caminho físico (${FAILMSG:-ok})"
done

# --- a varredura: toda linha de código do hq que cria pasta de trabalho com o construto OU com a guarda de uma linha ---
# vazio (nenhuma atribuição de mktemp -d no hq) → reprova (a varredura sumiu, nunca «nada a testar»); falhou/ilegível (grep rc ≥ 2) → reprova com o rc
grep -rnEI --include='*.sh' "$ASSIGN" "$HQ" > "$W/all.txt" 2> "$W/grep.err"; grc=$?
gerr=""; [ "$grc" -gt 1 ] && gerr=", $(head -c 100 "$W/grep.err" 2>/dev/null)"
[ "$grc" -le 1 ] && [ -s "$W/all.txt" ]; ok $? "varredura: $(wc -l < "$W/all.txt" | tr -d ' ') atribuições de mktemp -d no hq (grep rc=$grc$gerr)"
grep -vE '^[^:]+:[0-9]+:[[:space:]]*#' "$W/all.txt" > "$W/code.txt"                                   # sem comentário puro
grep -E "$CONSTRUCT" "$W/code.txt" > "$W/construct.txt"                                              # o construto perigoso
grep -F 'mktemp falhou' "$W/code.txt" | grep -F '[ -n "$' | grep -F '[ -d "$' | grep -F 'exit 2' > "$W/guarded.txt"   # a guarda de uma linha
cat "$W/construct.txt" "$W/guarded.txt" | sort -u > "$W/cand.txt"
ncons=$(wc -l < "$W/construct.txt" | tr -d ' '); ngd=$(wc -l < "$W/guarded.txt" | tr -d ' ')
echo "     candidatas: $ncons com o construto cd+mktemp, $ngd com a guarda de uma linha"
grep -q "/$(basename "$0"):" "$W/cand.txt"; ok $? "varredura: enxerga a linha desta mesma selftest (controle positivo do grep e do padrão)"

while IFS= read -r row; do
  [ -n "$row" ] || continue
  path=${row%%:*}; rest=${row#*:}; lno=${rest%%:*}; line=${rest#*:}
  rel=${path#"$HQ"/}
  case "$line" in *'\') ok 1 "$rel:$lno: a linha continua na seguinte (barra no fim): este teste só roda linha inteira — acompanhe a forma"; continue ;; esac
  var=$(printf '%s\n' "$line" | sed -E 's/^[[:space:]]*(export[[:space:]]+|local[[:space:]]+)?([A-Za-z_][A-Za-z0-9_]*)=.*/\2/')
  case "$var" in ''|*[!A-Za-z0-9_]*) ok 1 "$rel:$lno: não achei o nome da variável da linha"; continue ;; esac
  printf '%s\n' "$line" > "$W/line.sh"
  for b in $BASHES; do
    bv=$("$b" -c 'printf %s "$BASH_VERSION"'); bv=${bv%%(*}
    check_fail_modes "$W/line.sh" "$var" "$b"; ok $? "$rel:$lno [bash $bv] mktemp falho/vazio/não-pasta → sai 2 sem seguir (${FAILMSG:-ok})"
    check_ok_mode "$W/line.sh" "$var" "$b"; ok $? "$rel:$lno [bash $bv] mktemp ok → $var é a pasta que o mktemp criou (caminho físico, se a linha tem pwd) (${FAILMSG:-ok})"
  done
done < "$W/cand.txt"

echo "[$n verificações, $fails falha(s)]"
[ "$fails" = 0 ]
