#!/bin/bash
# gate-kzulj9w4-latch-release-repro.selftest.sh — ga-crajhwb: o trinco de reserva por marker do quality-gate-dispatcher.sh (ga-kzulj9w.4) deixa a varredura
# seguinte MORRER ou pular o marker da cabeça. Reproduz os achados D1-D3 da auditoria ga-xegimg2 e o D4, achado ao reproduzi-los.
#
# Contents
#   O que reproduz · Controles · Como roda · Plataforma
#
# O QUE REPRODUZ (o dispatcher REAL: os blocos extraídos pelos sentinelas SELFTEST-EXTRACT e a função _release_gate_lock, sob `set -euo pipefail` como ele roda):
#   D1  GATE_ADMIT_INSTANCE vazio (o modo único, o que roda em produção): o trinco não pode nascer, e uma saída antecipada não pode travar a varredura seguinte.
#   D2  o trinco foi pego e a varredura SAI antes do claim terminar (claim read FAILED, already dispatching, no longer queued, label add que falha, abort sob
#       set -e): o trinco tem de ser solto na saída, senão a varredura seguinte olha um trinco que ninguém segura (até o TTL de 180 s).
#   D4  trinco FRESCO de outra admissão = pular para o próximo marker; pasta do trinco ilegível = sair 0 sem reservar. Sob set -e o `take; rc=$?` MATA a varredura
#       nos dois (ela sai com o rc do take, 1 ou 2, sem aviso): o selftest irmão roda o bloco sem set -e e nunca viu.
# CONTROLES (passam antes e depois do conserto): o claim feliz solta o trinco E o lock; a soltura de saída não toca o trinco de OUTRA admissão.
# COMO: cada cenário é um processo bash novo (uma varredura), com log/warn/err/bd falsos e o trap EXIT do lock como o dispatcher o instala antes do claim.
# PLATAFORMA: o stat do nó Linux é o GNU; o cenário emula só o formato do macOS que o dispatcher usa (stat -f %m), e só quando o stat da máquina não o entende.
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"
DISP="${DISPATCHER:-$HERE/quality-gate-dispatcher.sh}"
T=$(mktemp -d "${TMPDIR:-/tmp}/crajhwb.XXXXXX") || { echo "FATAL: mktemp falhou" >&2; exit 2; }
trap 'rm -rf "$T"' EXIT
pass=0; fail=0
ok()  { pass=$((pass+1)); echo "ok   $1"; }
bad() { fail=$((fail+1)); echo "FAIL $1"; }
has() { case "$1" in *"$2"*) return 0 ;; *) return 1 ;; esac; }
extract() { sed -n "/# SELFTEST-EXTRACT $1: BEGIN/,/# SELFTEST-EXTRACT $1: END/p" "$2"; }
finish() { echo "gate-kzulj9w4-latch-release-repro selftest: PASS=$pass FAIL=$fail"; [ "$fail" = 0 ]; }

extract claim-latch-fns "$DISP" > "$T/fns.sh"; extract claim-latch-select "$DISP" > "$T/sel.sh"; extract claim-verify "$DISP" > "$T/verify.sh"
sed -n '/^_release_gate_lock() {$/,/^}$/p' "$DISP" > "$T/rel.sh"
if [ ! -s "$T/fns.sh" ] || [ ! -s "$T/sel.sh" ] || [ ! -s "$T/verify.sh" ] || [ ! -s "$T/rel.sh" ]; then
  bad "blocos do dispatcher ausentes (fns=$(wc -c < "$T/fns.sh") sel=$(wc -c < "$T/sel.sh") verify=$(wc -c < "$T/verify.sh") rel=$(wc -c < "$T/rel.sh") bytes em $DISP)"
  finish; exit 1
fi

# A varredura: um processo bash por cenário. Entrada por ambiente: L (pasta dos trincos), LOCKD (o lock), ORDER, INST (GATE_ADMIT_INSTANCE), AFTER, FAKE.
cat > "$T/drv.sh" <<'DRV'
set -euo pipefail
case "$(stat -f %m / 2>/dev/null || true)" in ''|*[!0-9]*) stat() { if [ "${1:-}" = "-f" ] && [ "${2:-}" = "%m" ]; then shift 2; command stat -c %Y "$@"; else command stat "$@"; fi; } ;; esac
GC_CITY=/fake/city; GATE_CLAIM_LATCH_DIR="$L"; MARKER_ORDER_JSON="$ORDER"
log() { echo "LOG: $*"; }; warn() { echo "WARN: $*"; }; err() { echo "ERR: $*"; }
# ga-9r7febl: o claim relê o marker que falhou até 3 vezes, com GATE_CLAIM_READ_RETRY_SLEEP s (padrão 8) entre as leituras. Estes cenários só olham a SAÍDA do claim
# (o trinco solto, o rc), não o cochilo: sem isto cada cenário `fail` dormia 16 s de verdade e o arquivo passou de 1 s para ~50 s. O número de leituras continua o do dispatcher.
export GATE_CLAIM_READ_RETRY_SLEEP=0
if [ -n "$INST" ]; then export GATE_ADMIT_INSTANCE="$INST"; else unset GATE_ADMIT_INSTANCE; fi
bd() {  # o `bd show` do claim-verify; os outros usos do bd não existem neste cenário
  case "${FAKE:-}" in
    fail)        return 1 ;;
    dispatching) printf '[{"id":"%s","labels":["type:quality-gate-marker","gate-status:dispatching"]}]' "$MARKER_ID" ;;
    raced)       printf '[{"id":"%s","labels":["type:quality-gate-marker","gate-status:needs-rebase"]}]' "$MARKER_ID" ;;
    queued)      printf '[{"id":"%s","labels":["type:quality-gate-marker","gate-status:queued"]}]' "$MARKER_ID" ;;
  esac
}
# o lock que o dispatcher segura nesta altura: o trap EXIT o solta pelo token (o controle C1 confere que ele continua sendo solto)
GATE_LOCK_DIR="$LOCKD"; GATE_LOCK_HB="$LOCKD/heartbeat"; GATE_LOCK_TOKEN="$$:tok"
mkdir -p "$GATE_LOCK_DIR"; printf '%s\n' "$GATE_LOCK_TOKEN" > "$GATE_LOCK_HB"
. "$FNS"; . "$REL"
trap '_release_gate_lock' EXIT
# o que a seleção por prioridade (marker-select) deixa antes do bloco do trinco: a cabeça da ordem
MARKER=$(printf '%s' "$MARKER_ORDER_JSON" | jq '.[0]'); MARKER_CLASS=$(printf '%s' "$MARKER_ORDER_JSON" | jq -r '.[0].gate_order_class // empty')
MARKER_ID=$(printf '%s' "$MARKER" | jq -r '.id // empty')
. "$SEL"
printf 'PICKED=%s\n' "$MARKER_ID"
# o que existe na pasta dos trincos ENQUANTO a varredura corre (depois da saída o trap já soltou tudo): vazio → nenhum trinco ou pasta ausente, que é o esperado do modo único
printf 'DURING=%s\n' "$(ls -A "$L" 2>/dev/null | tr '\n' ' ' | sed 's/ *$//')"
case "$AFTER" in
  none)    ;;
  verify)  . "$VERIFY"; echo FELL-THROUGH ;;
  exit1)   exit 1 ;;
  abort)   false ;;
  claimed) [ -z "${GATE_CLAIM_LATCH_HELD:-}" ] || gate_claim_latch_drop "$GATE_CLAIM_LATCH_HELD"; exit 0 ;;
esac
DRV

ORDER='[{"id":"ga-p0","gate_order_class":"P0/bug"},{"id":"ga-p1","gate_order_class":"P1/bug"},{"id":"ga-p2","gate_order_class":"P2/task"}]'
n=0; L=""; LOCKD=""; OUT=""; RC=0
fresh() { n=$((n+1)); L="$T/c$n/latch"; LOCKD="$T/c$n/lock.d"; mkdir -p "$T/c$n"; }
sweep() {  # sweep <instância> <depois> [bd-falso] → OUT (stdout+stderr da varredura) e RC
  OUT=$(L="$L" LOCKD="$LOCKD" ORDER="$ORDER" INST="$1" AFTER="$2" FAKE="${3:-}" FNS="$T/fns.sh" SEL="$T/sel.sh" VERIFY="$T/verify.sh" REL="$T/rel.sh" "${BASH:-bash}" "$T/drv.sh" 2>&1); RC=$?
}
picked() { printf '%s\n' "$OUT" | sed -n 's/^PICKED=//p' | head -n 1; }
# vazio → pasta ausente ou sem entradas = nenhum trinco; falhou/ilegível → "LS-FAILED", nunca lido como vazio (o caso reprova)
listing() { local e; [ -d "$1" ] || return 0; if e=$(ls -A "$1" 2>/dev/null); then printf '%s' "$e" | tr '\n' ' ' | sed 's/ *$//'; else printf 'LS-FAILED'; fi; }

echo "== ga-crajhwb: trinco de reserva do gate — soltura na saída e modo único =="

# D1: instância não declarada (o modo único): o claim falha cedo e a varredura seguinte segue como sempre, sem trinco nenhum
fresh; sweep "" verify fail; o1="$OUT"; held=$(listing "$L"); during=$(printf '%s\n' "$o1" | sed -n 's/^DURING=//p' | head -n 1); sweep "" none; p2=$(picked)
if has "$o1" "PICKED=ga-p0" && has "$o1" "DURING=" && [ -z "$during" ] && [ -z "$held" ] && [ "$RC" = 0 ] && [ "$p2" = "ga-p0" ]; then ok "[D1] modo único (GATE_ADMIT_INSTANCE vazio): nenhum trinco nasce e a varredura seguinte pega ga-p0 com rc 0"
else bad "[D1] modo único (GATE_ADMIT_INSTANCE vazio): trinco durante=[$during] depois=[$held] 2ª varredura rc=$RC pegou=[$p2] (esperado: nenhum trinco e ga-p0 com rc 0)"; fi

# D2: instância declarada; o trinco pego e a saída antecipada que vem depois (cada uma por um caminho real do dispatcher)
sai_e_solta() {  # <rótulo> <depois> <bd-falso>
  fresh; sweep 2 "$2" "$3"; local o1="$OUT" held p2; held=$(listing "$L"); sweep 2 none; p2=$(picked)
  if has "$o1" "PICKED=ga-p0" && [ -z "$held" ] && [ "$RC" = 0 ] && [ "$p2" = "ga-p0" ]; then ok "[D2] $1: trinco solto na saída, a varredura seguinte pega ga-p0"
  else bad "[D2] $1: trinco depois da saída=[$held] 2ª varredura rc=$RC pegou=[$p2] (esperado: solto e ga-p0 com rc 0)"; fi
}
sai_e_solta "claim read FAILED (bd show falhou)" verify fail
sai_e_solta "already dispatching" verify dispatching
sai_e_solta "no longer queued (raced away)" verify raced
sai_e_solta "label add dispatching falhou (exit 1)" exit1 ""
sai_e_solta "abort sob set -e depois do trinco" abort ""

# D4: o `take; rc=$?` sob set -e
fresh; mkdir -p "$L/ga-p0"; sweep 2 none
if [ "$RC" = 0 ] && [ "$(picked)" = "ga-p1" ]; then ok "[D4] trinco fresco de outra admissão em ga-p0: pula para ga-p1, rc 0"
else bad "[D4] trinco fresco de outra admissão em ga-p0: rc=$RC pegou=[$(picked)] (esperado: ga-p1 com rc 0; a varredura morria com rc 1 sem aviso)"; fi
fresh; : > "$L"; sweep 2 none
if [ "$RC" = 0 ] && has "$OUT" "WARN" && [ -z "$(picked)" ]; then ok "[D4] pasta do trinco ilegível (um arquivo no lugar): avisa, sai 0 e não reserva nada"
else bad "[D4] pasta do trinco ilegível (um arquivo no lugar): rc=$RC pegou=[$(picked)] aviso=$(has "$OUT" WARN && echo sim || echo não) (esperado: WARN, rc 0, nada reservado)"; fi

# controles
fresh; sweep 2 claimed
if [ "$RC" = 0 ] && has "$OUT" "PICKED=ga-p0" && [ -z "$(listing "$L")" ] && [ ! -d "$LOCKD" ]; then ok "controle: o claim feliz solta o trinco e o trap solta o lock"
else bad "controle: o claim feliz: rc=$RC trinco=[$(listing "$L")] lock=$([ -d "$LOCKD" ] && echo preso || echo solto) (esperado: os dois soltos)"; fi
fresh; mkdir -p "$L/ga-p1"; sweep 2 verify fail
if has "$OUT" "PICKED=ga-p0" && [ -d "$L/ga-p1" ]; then ok "controle: a saída solta só o trinco que esta varredura segura (o de ga-p1, de outra admissão, fica)"
else bad "controle: o trinco de ga-p1, de outra admissão, sumiu ou a varredura não pegou ga-p0 (pegou=[$(picked)] trincos=[$(listing "$L")])"; fi
# a instância 1 declarada (o job 1 quando o -2 está ligado) pega o trinco como as outras: sem isso as duas reservariam o mesmo marker (GATE_ADMIT_INSTANCE_EFF só vale para 2-9)
fresh; sweep 1 none; during=$(printf '%s\n' "$OUT" | sed -n 's/^DURING=//p' | head -n 1)
if has "$OUT" "PICKED=ga-p0" && [ "$during" = "ga-p0" ]; then ok "controle: a instância 1 declarada também pega o trinco (com o -2 ligado, as duas reservam pelo mesmo trinco)"
else bad "controle: a instância 1 declarada não pegou o trinco (durante=[$during] pegou=[$(picked)])"; fi

finish
