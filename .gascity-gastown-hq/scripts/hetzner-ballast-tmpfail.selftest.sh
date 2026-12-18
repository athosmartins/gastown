#!/usr/bin/env bash
# hetzner-ballast-tmpfail.selftest.sh — ga-429mmeb (origem wa-02nmt1l.1). Trava o bug da madrugada de 18/12:
# sob o Seatbelt da rodada noturna (`com.gascity.hq-selftests-mini64`) o `mktemp -d /tmp/hb.XXXXXX` é NEGADO, o `T=$(cd "$(mktemp …)" && pwd -P)`
# deixa T VAZIO (no bash 5.3 `cd ""` falha) e o trap EXIT dos selftests hetzner-ballast* roda `killtree "$T/"` + `pkill -f "$T/"` = `pkill -f "/"`,
# que casa ~636 dos ~807 processos do uid 501. O que este teste afirma, por selftest:
#   (A) mktemp falho → o selftest SAI com 2 antes de armar o trap e não chama kill/pkill/find/chmod/rmdir/systemctl nenhum (reprovado, não limpa às cegas);
#   (B) mktemp ok → o cleanup continua funcionando: pkill só com padrão `/…/` (nunca vazio nem `/`) e a pasta de trabalho some;
#   (C) killtree/cleanup recusam T vazio e `/` mesmo que cheguem lá por outro caminho (defesa em profundidade);
#   (D) a varredura das outras selftests do 1º nível de scripts/ (*.selftest.sh e *.selftest.lib.sh): a 1ª linha T= que é forma de risco — mktemp em /tmp FIXO, ou `cd` sobre o mktemp com QUALQUER
#       caminho, "${TMPDIR:-/tmp}/…" inclusive (ga-t37co63: essa forma era invisível aqui) — tem a guarda de mktemp falho na MESMA linha;
#   (D2) a CLASSE, sem depender de a linha ser a 1ª T=: nenhum .sh do hq tem, em linha de código, o construto cd/pushd + mktemp (qualquer variável, qualquer caminho); quem roda essas
#       linhas de verdade, em cada bash, é o mktemp-workdir-guard.selftest.sh.
# HERMÉTICO e SEGURO: o bloco `T=…` até `trap cleanup EXIT` de cada selftest é extraído e roda num bash filho em que kill, pkill, ps, find, chmod, rmdir e systemctl
# são FUNÇÕES que só registram (nada real é morto nem apagado, nem na base com o bug). Uso: bash scripts/hetzner-ballast-tmpfail.selftest.sh
# HB_TMPFAIL_BASH troca o bash dos casos (a rodada noturna usa o bash 5.3 do homebrew).
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"
# vazio/falhou → sai 2: sem a árvore do hq a varredura (D)/(D2) não tem o que olhar (nunca segue com HQ vazio)
HQ="$(cd "$HERE/.." && pwd -P)" && [ -n "$HQ" ] && [ -d "$HQ" ] || { echo "hq não encontrado a partir de $HERE" >&2; exit 2; }
BASH_BIN="${HB_TMPFAIL_BASH:-$(command -v bash)}"
# mktemp falhou ou voltou vazio → o teste NÃO roda (sem onde trabalhar não há como provar nada): sai 2, nunca segue com W vazio
W=$(mktemp -d "${TMPDIR:-/tmp}/hbtf.XXXXXX") || { echo "mktemp falhou: sem diretório de trabalho" >&2; exit 2; }
[ -n "$W" ] && [ -d "$W" ] || { echo "mktemp falhou: sem diretório de trabalho" >&2; exit 2; }
W=$(cd "$W" && pwd -P) || { echo "mktemp falhou: sem diretório de trabalho" >&2; exit 2; }
cleanup() { [ -n "$W" ] && [ "$W" != / ] || return 0; chmod -R u+rwX "$W" 2>/dev/null; find "$W" -mindepth 1 -delete 2>/dev/null; rmdir "$W" 2>/dev/null; }
trap cleanup EXIT
trap 'exit 143' TERM INT HUP
fails=0; n=0
ok() { n=$((n+1)); if [ "$1" = 0 ]; then echo "ok   $2"; else echo "FAIL $2"; fails=$((fails+1)); fi; }

# o motorista: roda o bloco extraído com as funções falsas. $1=bloco $2=modo (A mktemp-falha | B mktemp-ok | C recusa) $3=log
cat > "$W/drv.sh" <<'EOF'
LOG="$3"; : > "$LOG"
pkill()     { echo "pkill $*" >> "$LOG"; return 0; }
kill()      { echo "kill $*" >> "$LOG"; return 0; }
systemctl() { echo "systemctl $*" >> "$LOG"; return 0; }
ps() { case "$*" in *" -p "*) echo 111 ;; *) printf '%s\n' "222 /usr/sbin/cfprefsd" "333 /System/Library/CoreServices/Finder.app/Contents/MacOS/Finder" ;; esac; return 0; }
if [ "$2" != B ]; then   # fora do caso B nada de remover de verdade: com T vazio ou `/` o find/chmod reais seriam o desastre
  find()  { echo "find $*" >> "$LOG"; return 0; }
  chmod() { echo "chmod $*" >> "$LOG"; return 0; }
  rmdir() { echo "rmdir $*" >> "$LOG"; return 0; }
fi
if [ "$2" = A ]; then mktemp() { return 1; }; fi   # o Seatbelt nega o mktemp com caminho: sem saída e rc ≠ 0
. "$1"
echo "$T" > "$LOG.T"
if [ "$2" = C ]; then
  : > "$LOG"
  T=""; killtree "$T/"; killtree ""; cleanup
  T="/"; killtree "$T/"; killtree "//"; cleanup
  trap - EXIT
fi
EOF

# extract_block SCRIPT OUT — da primeira linha `T=` até `trap cleanup EXIT`. vazio ou sem o trap (o selftest mudou de forma) → rc 1 e o caso reprova com o motivo dito
extract_block() { awk '/^T=/ && !s { s = 1 } s { print } s && /^trap cleanup EXIT/ { exit }' "$1" > "$2" 2>/dev/null; [ -s "$2" ] && grep -q '^trap cleanup EXIT' "$2"; }

for s in hetzner-ballast hetzner-ballast-wa-suite hetzner-ballast-items; do
  f="$HERE/$s.selftest.sh"
  blk="$W/$s.blk"
  extract_block "$f" "$blk"; ok $? "$s: o bloco T=…trap cleanup EXIT foi extraído (se isto falha, o selftest mudou de forma e este teste precisa acompanhar)"
  [ -s "$blk" ] || continue
  # (A) mktemp negado
  mkdir -p "$W/cwd"; ( cd "$W/cwd" && "$BASH_BIN" "$W/drv.sh" "$blk" A "$W/$s.A.log" > /dev/null 2>&1 ); rc=$?
  [ "$rc" = 2 ]; ok $? "$s (A): mktemp negado → o selftest sai 2 (rc=$rc), não segue com T vazio"
  [ ! -s "$W/$s.A.log" ]; ok $? "$s (A): mktemp negado → nenhum kill/pkill/find/chmod/rmdir/systemctl (chamadas: $(tr '\n' '|' < "$W/$s.A.log" | cut -c1-200))"
  # (B) mktemp ok: o cleanup de sempre
  ( cd "$W/cwd" && "$BASH_BIN" "$W/drv.sh" "$blk" B "$W/$s.B.log" > /dev/null 2>&1 ); rc=$?
  tdir=$(cat "$W/$s.B.log.T" 2>/dev/null)
  [ "$rc" = 0 ] && [ -n "$tdir" ]; ok $? "$s (B): mktemp ok → o bloco roda e T é uma pasta (rc=$rc, T=$tdir)"
  [ -n "$tdir" ] && [ ! -e "$tdir" ]; ok $? "$s (B): a pasta de trabalho some no fim"
  np=$(grep -c '^pkill ' "$W/$s.B.log"); ng=$(grep -cE '^pkill -f /.+/$' "$W/$s.B.log")
  [ "$np" = "$ng" ] && [ "$np" -ge 1 ]; ok $? "$s (B): todo pkill leva padrão /…/ (nunca vazio nem /): $np pkill, $ng com padrão válido"
  ! grep -q '^kill ' "$W/$s.B.log"; ok $? "$s (B): nenhum kill sem alvo do próprio teste"
  # (C) defesa em profundidade
  ( cd "$W/cwd" && "$BASH_BIN" "$W/drv.sh" "$blk" C "$W/$s.C.log" > /dev/null 2>&1 )
  [ ! -s "$W/$s.C.log" ]; ok $? "$s (C): killtree e cleanup com T vazio ou / não fazem nada (chamadas: $(tr '\n' '|' < "$W/$s.C.log" | cut -c1-200))"
done

# o construto perigoso: cd/pushd sobre o que o mktemp devolve (em $( ), crases, com ou sem aspas). É o mesmo padrão do CONSTRUCT do mktemp-workdir-guard.selftest.sh: mexeu aqui, mexa lá
CONSTRUCT='(^|[;&|(]|[[:space:]])(cd|pushd)[[:space:]]+("?\$\(|"?`)[[:space:]]*(command[[:space:]]+)?mktemp'
# (D) as outras selftests: a 1ª linha T= que é forma de risco — mktemp em /tmp FIXO (o Seatbelt da rodada noturna o nega) ou cd sobre o mktemp com QUALQUER caminho — carrega a guarda na MESMA linha.
# Fica no 1º nível de scripts/ como sempre: o marcador é textual e nos subdiretórios há selftests com outra guarda válida (o gmail-totp tem `|| { echo "FATAL: sem scratch"…; exit 2; }`), que ele reprovaria à toa; a
# classe do construto, em toda a árvore, é a (D2). Também não casa mktemp com "${TMPDIR:-/tmp}/…" SEM o cd: essa forma é outro defeito (a variável só fica vazia, nunca vira $PWD) e é de dezenas de selftests
# (medido em 18/12, já sem o cd: 81 só neste nível, 21 com `|| exit N` na própria linha e 60 sem guarda nela): exigir o marcador de todas daria falso positivo em massa.
# vazio (nenhuma selftest de risco) → reprova: a varredura sumiu; ilegível (grep com erro no arquivo) → reprova, nunca é pulada
nd=0; bad=""
for f in "$HERE"/*.selftest.sh "$HERE"/*.selftest.lib.sh; do
  [ -e "$f" ] || continue                                             # glob sem arquivo: o padrão fica literal
  l=$(grep -m1 '^T=' "$f" 2>/dev/null); grc=$?
  [ "$grc" = 1 ] && continue                                          # sem linha T=: não é desta varredura
  [ "$grc" = 0 ] || { bad="$bad $(basename "$f")(ilegível)"; continue; }
  case "$l" in *"mktemp -d /tmp/"*) ;; *) printf '%s\n' "$l" | grep -qE "$CONSTRUCT" || continue ;; esac
  nd=$((nd+1))
  case "$l" in *"mktemp falhou"*"exit 2"*) ;; *) bad="$bad $(basename "$f")" ;; esac
done
[ -z "$bad" ] && [ "$nd" -ge 1 ]; ok $? "varredura: as $nd selftests com T= de risco (mktemp em /tmp fixo ou cd+mktemp) falham alto com mktemp negado (sem guarda:${bad:- nenhuma})"

# (D2) a CLASSE, sem depender de a linha ser a 1ª T= (a (D) não via TMP= nem WORK=): nenhum .sh do hq tem o construto em linha de código. Com o mktemp falhando o `cd ""` dá T vazio (bash 5.3) ou o $PWD (bash 3.2).
# vazio (nenhuma ocorrência) → ok, mas só com os dois controles abaixo (o padrão acha uma amostra; a varredura enxerga scripts que usam mktemp); ilegível (grep rc ≥ 2) → reprova
MK=mktemp   # o nome entra por variável só para este arquivo não conter, nem em string, o construto que a varredura procura
sample='x=$(cd "$('"$MK"' -d)" && pwd -P)'
printf '%s\n' "$sample" | grep -qE "$CONSTRUCT"; ok $? "(D2) controle: o padrão do construto acha uma amostra dele"
grep -rlI --include='*.sh' mktemp "$HQ" 2>/dev/null | grep -q .; ok $? "(D2) controle: a varredura enxerga scripts que usam mktemp"
grep -rnEI --include='*.sh' "$CONSTRUCT" "$HQ" > "$W/d2.txt" 2> "$W/d2.err"; g2=$?
grep -vE '^[^:]+:[0-9]+:[[:space:]]*#' "$W/d2.txt" > "$W/d2.code"   # só linha de código (comentário puro fora); nenhuma linha → arquivo vazio, o grep sai 1 e isso não é erro
viol=$(wc -l < "$W/d2.code" | tr -d ' ')
[ "$g2" -le 1 ] && [ "$viol" = 0 ]; ok $? "(D2) nenhuma linha de código de .sh do hq tem o construto cd+mktemp (achadas: $viol; grep rc=$g2) $(head -3 "$W/d2.code" | sed "s|^$HQ/||" | cut -c1-120 | tr '\n' '|')"

echo "[$n verificações, $fails falha(s)]"
[ "$fails" = 0 ]
