#!/usr/bin/env bash
# hetzner-ballast-tmpfail.selftest.sh — ga-429mmeb (origem wa-02nmt1l.1). Trava o bug da madrugada de 18/12:
# sob o Seatbelt da rodada noturna (`com.gascity.hq-selftests-mini64`) o `mktemp -d /tmp/hb.XXXXXX` é NEGADO, o `T=$(cd "$(mktemp …)" && pwd -P)`
# deixa T VAZIO (no bash 5.3 `cd ""` falha) e o trap EXIT dos selftests hetzner-ballast* roda `killtree "$T/"` + `pkill -f "$T/"` = `pkill -f "/"`,
# que casa ~636 dos ~807 processos do uid 501. O que este teste afirma, por selftest:
#   (A) mktemp falho → o selftest SAI com 2 antes de armar o trap e não chama kill/pkill/find/chmod/rmdir/systemctl nenhum (reprovado, não limpa às cegas);
#   (B) mktemp ok → o cleanup continua funcionando: pkill só com padrão `/…/` (nunca vazio nem `/`) e a pasta de trabalho some;
#   (C) killtree/cleanup recusam T vazio e `/` mesmo que cheguem lá por outro caminho (defesa em profundidade);
#   (D) a varredura das outras selftests com `T=$(cd "$(mktemp -d /tmp/…` (as 14 da ga-429mmeb): a MESMA linha tem a guarda de mktemp falho.
# HERMÉTICO e SEGURO: o bloco `T=…` até `trap cleanup EXIT` de cada selftest é extraído e roda num bash filho em que kill, pkill, ps, find, chmod, rmdir e systemctl
# são FUNÇÕES que só registram (nada real é morto nem apagado, nem na base com o bug). Uso: bash scripts/hetzner-ballast-tmpfail.selftest.sh
# HB_TMPFAIL_BASH troca o bash dos casos (a rodada noturna usa o bash 5.3 do homebrew).
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"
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

# (D) as outras selftests com mktemp em /tmp fixo: a linha do T= carrega a guarda. vazio (nenhum arquivo casa) → reprova: a varredura sumiu; ilegível → reprova
nd=0; bad=""
for f in "$HERE"/*.selftest.sh; do
  l=$(grep -m1 '^T=' "$f" 2>/dev/null) || continue
  case "$l" in *"mktemp -d /tmp/"*) ;; *) continue ;; esac
  nd=$((nd+1))
  case "$l" in *"mktemp falhou"*"exit 2"*) ;; *) bad="$bad $(basename "$f")" ;; esac
done
[ -z "$bad" ] && [ "$nd" -ge 1 ]; ok $? "varredura: as $nd selftests com T=…mktemp -d /tmp/… falham alto com mktemp negado (sem guarda:${bad:- nenhuma})"

echo "[$n verificações, $fails falha(s)]"
[ "$fails" = 0 ]
