#!/usr/bin/env bash
# pilot-dispatcher.wa-node-pass.selftest.sh — ga-2hd02v.9 (a bead de WA que o nó levaria chega ao gancho do nó, mesmo carimbada pelo mini)
#
# Contents
#   O que prova · Como roda · Controle negativo
#
# POR QUE ESTA FATIA NÃO É A "ISENÇÃO DE YIELD" DO CORPO DA BEAD (revisão adversarial, conferida no artefato em 21/10): 173 de 182 beads de WA abertas que o Pilot cedeu nas varreduras recentes (95%) já levam
#   gc.routed_to=wa-worker, carimbo que o PRÓPRIO Pilot grava ao ceder/enfileirar; o `apply` do wa-node-dispatch.sh recusa (rc 12) toda bead com rota. Isentar essas beads do yield / do teto só as levaria à claim
#   e a um rc 12. O que move carga é uma PASSADA própria de WA no nó (PILOT_WA_NODE_EXEMPT=off|shadow|on, padrão off) que classifica barato (`check`), adota a rota carimbada (tira e, se o nó não ficar, recoloca)
#   e entrega a dispatch_one com a bandeira _PILOT_WA_NODE_PASS=1: sem yield, sem teto, e a bead que o nó não levou é solta SÓ por rótulo — nunca o carimbo nem o braço do mini.
#
# O QUE PROVA: (1) o modo: só `shadow|on` ligam, `on` só com rota label|auto, `shadow` com shadow|label|auto; DRY_RUN desliga, a passada só-nó do disk floor NÃO (ga-2hd02v.3.9: o disco do mini oscila em volta do piso e a só-nó é onde o nó mais precisa receber WA) · (2) a decisão pré-claim, sem escrita: bead com dono, rota
#   que não seja wa-worker, rótulo de veto, node:mini, falta de node:ok no modo label, recusa do probe do pool (ou recusa que não se sabe dizer) = NÃO · (3) a memória de vereditos (mini 6 h, unknown 1 h, solta 15 min,
#   chave id+updated_at) · (4) a sonda `check` (só o rc 0 com JSON node vale) · (5) adotar/devolver a rota com um bd falso COM estado: confirma lendo, restaura no desfazer, nunca toca bead que mudou de dono ·
#   (6) a passada inteira: shadow só observa e grava; on tenta na ordem, para na capacidade (rc 12) e nos orçamentos (sondas, segundos, falhas, vagas do nó), memoriza o que o nó recusou, tira da pista o que ficou ·
#   (7) as regiões VERBATIM de dispatch_one: o bloco do yield (alvo que não é wa-worker do store do WA solta) e o braço do pool (adota antes do gancho; rc 1 devolve a rota e solta; rc 2 não mexe; adotar que falha
#   não chega ao gancho) · (8) o gancho exporta o rc do apply · (9) a ordem dos pontos de chamada · (6b, ga-2hd02v.3.16) o waiter P0/P1 da cessão: a pista dele é percorrida primeiro, ele sem veredito legível (unknown/timeout/erro, sondado ou memorizado) segura a P2+ com veredito node, e o resumo conta as P2+ que foram ao nó com um P0/P1 esperando · (6c, ga-2hd02v.3.16, gate 1) os TRÊS estados do waiter: "não se sabe se ele vai ao nó" (pré-filtro ilegível / recusa que não se lê, apply rc 11 ou que nem chegou ao apply, memória `released`) segura
#   a P2+ — só o motivo DEFINITIVO (dono, veto, rota alheia, node:mini, recusa do pool, apply rc 10, memória mini) o solta ·
#   (6g, ga-7xd8g8f) a CLASSE manda primeiro, a pista só desempata: duas rodadas (hot = P0/P1, rest = P2+ e prioridade ilegível) sobre as mesmas pistas e os mesmos contadores — a P0/P1 com veredito node passa à frente de qualquer P2+ de QUALQUER pista, no nó e no orçamento
#   de sondas; a P0/P1 mini-only não segura a P2+ (política A do Athos); a partição não perde nem duplica bead; sem a biblioteca de ordem a passada anda como antes e AVISA; a linha da sonda guarda a prioridade que a passada leu (ilegível → null) ·
#   (7z, ga-2hd02v.3.25) o conjunto _PWP_NODE_BOUND: o que a passada JULGOU node e NÃO despachou (retida pelo waiter, Dolt saturado, apply rc fora da tabela) é o único que o «Hetzner primeiro» segura do MBP;
#   despachada, mini/unknown/released (apply rc 10/11/sem apply), não sondada (orçamento de segundos/sondas, limite de vagas) e rc 12 (nó cheio) NÃO constam, e o conjunto zera a cada passada ·
#   (6i, ga-0qcsdce) o domínio que EXIGE dono persistente (warming → oracle-wa, hex → batista-wa; a classificação do dispatch_one) é pulado ANTES da sonda e da claim, sem memória, só para quem ia ser sondada, e o waiter com esse motivo é out ·
#   o apply rc 14 (a PRÓPRIA bead bloqueada ou vetada, nada escrito) NÃO para a passada como o rc 12: conta uma falha, memoriza released (só P2+) e segue com a próxima; o gancho o devolve como rc 1 e deixa _PWN_APPLY_RC=14.
# COMO RODA: as funções e as regiões são extraídas VERBATIM do dispatcher (awk) e rodam em shells filhos sob `set -euo pipefail`, PATH de sandbox (selftest-sandbox-path.lib.sh: sem gc/bd reais), bd e
#   wa-node-dispatch.sh falsos. Contra um dispatcher sem a fatia o arquivo se recusa a começar — o vermelho honesto.
# CONTROLE NEGATIVO: cada guarda desligada numa cópia do dispatcher (WNP_NO_MUTANTS=1 pula) tem que reprovar este arquivo.
# Variáveis: PILOT_DISPATCHER_PATH · WNP_NO_MUTANTS=1 (ou o argumento --no-mutants: o `mbp-run.sh --repo hq` repassa argumentos ao `bash`, nunca variáveis de ambiente)
# FATIA (ga-2hd02v.3.26): a bateria inteira (mais de 150 mutantes, ~27 s cada no nó) passa do teto de 3600 s do `mbp-run.sh`. `--mut-slice A-B` roda só os mutantes de A a B (contados de 1, na ordem do mutants.txt),
#   em fatias paralelas no nó. vazio (argumento ausente) → todos os mutantes; falhou/ilegível (o que não é N-M com 1 <= A <= B) → recusa com rc 2 sem rodar nada: uma fatia errada não pode passar por bateria inteira.
set -uo pipefail
[ "${1:-}" != "--no-mutants" ] || WNP_NO_MUTANTS=1
MUT_FROM=1; MUT_TO=999999
if [ "${1:-}" = "--mut-slice" ]; then
  case "${2:-}" in
    [0-9]*-[0-9]*) MUT_FROM="${2%%-*}"; MUT_TO="${2##*-}" ;;
    *) echo "FATAL: --mut-slice quer A-B (números), veio '${2:-}'" >&2; exit 2 ;;
  esac
  case "$MUT_FROM$MUT_TO" in *[!0-9]*) echo "FATAL: --mut-slice quer A-B (números), veio '$2'" >&2; exit 2 ;; esac
  [ "$2" = "$MUT_FROM-$MUT_TO" ] || { echo "FATAL: --mut-slice quer A-B (números), veio '$2'" >&2; exit 2; }
  if [ "$MUT_FROM" -lt 1 ] || [ "$MUT_FROM" -gt "$MUT_TO" ]; then echo "FATAL: --mut-slice quer 1 <= A <= B, veio '$2'" >&2; exit 2; fi
fi
SELF_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
DISPATCHER="${PILOT_DISPATCHER_PATH:-$SELF_DIR/pilot-dispatcher.sh}"
PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); [ -n "${WNP_MUTANT:-}" ] || echo "  ✓ $*"; }
bad() { FAIL=$((FAIL+1)); echo "  ✗ $*"; [ -z "${WNP_MUTANT:-}" ] || { echo "RESULT $FAIL/$((PASS+FAIL))"; exit 1; }; }
[ -f "$DISPATCHER" ] || { echo "FATAL: dispatcher not found at $DISPATCHER" >&2; exit 2; }
. "$SELF_DIR/selftest-sandbox-path.lib.sh" || { echo "FATAL: cannot source $SELF_DIR/selftest-sandbox-path.lib.sh" >&2; exit 2; }
# ga-2hd02v.3.16: a classe de prioridade (P0/P1 vs P2+) é a DA CIDADE — a biblioteca de ordem real, não uma cópia (a mesma que o selftest do yield carrega)
WO_LIB="${PILOT_WORK_ORDER_LIB:-$SELF_DIR/scripts/work-order.sh}"
[ -f "$WO_LIB" ] || { echo "FATAL: work-order library not found at $WO_LIB" >&2; exit 2; }
# shellcheck disable=SC1090
. "$WO_LIB" || { echo "FATAL: cannot source $WO_LIB" >&2; exit 2; }
[ -n "${WORK_ORDER_JQ_DEFS:-}" ] || { echo "FATAL: $WO_LIB did not define WORK_ORDER_JQ_DEFS" >&2; exit 2; }

# vazio (a função/região não existe) → texto vazio e o need_fn recusa começar; falhou/ilegível (dispatcher que o awk não lê) → idem, nunca um valor inventado
fn_src() { awk -v n="$1" '$0 ~ "^"n"\\(\\) *\\{"{f=1} f{print} f&&/^}$/{exit}' "$DISPATCHER"; }
need_fn() { local s; s="$(fn_src "$1")"; [ -n "$s" ] || { echo "FATAL: $1() not found in $DISPATCHER (ga-2hd02v.9 not applied)" >&2; exit 2; }; printf '%s' "$s"; }
region() { RA="$1" RB="$2" awk 'f==0 && $0 ~ ENVIRON["RA"] {f=1} f==1 && n>0 && $0 ~ ENVIRON["RB"] {exit} f==1 {print; n++}' "$DISPATCHER"; }
F_MODE="$(need_fn _pilot_wa_node_pass_mode)"; F_PRE="$(need_fn _pilot_wa_node_pass_pre)"
F_MHIT="$(need_fn _pilot_wa_node_pass_memo_hit)"; F_MPUT="$(need_fn _pilot_wa_node_pass_memo_put)"
F_CHECK="$(need_fn _pilot_wa_node_pass_check)"; F_ADOPT="$(need_fn _pilot_wa_node_adopt)"; F_UNADOPT="$(need_fn _pilot_wa_node_unadopt)"
F_PASS="$(need_fn _pilot_wa_node_pass)"; F_VETO="$(need_fn _pilot_node_first_veto)"; F_SPAWN="$(need_fn _pilot_wa_node_spawn_mode)"
F_DECIDE="$(need_fn _pilot_wa_node_decide)"; F_STATE="$(need_fn _pilot_wa_node_pass_state)"
F_CLASS="$(need_fn _pilot_priority_class_of)"
F_HOLD="$(need_fn _pilot_wa_node_pass_hold_for)"; F_WLANE="$(need_fn _pilot_wa_node_pass_waiter_lane)"
F_WHYV="$(need_fn _pilot_wa_node_pass_why_verdict)"
# ga-2hd02v.3.17: opcional DE PROPÓSITO (fn_src, não need_fn): num dispatcher sem o registro de motivos o arquivo tem de reprovar nos testes (6d), não abortar com FATAL
F_PNOTE="$(fn_src _pilot_wa_node_pass_probe_note)"
F_HPRIOR="$(need_fn _pilot_wa_node_pass_hold_prior)"; F_HPUT="$(need_fn _pilot_wa_node_pass_hold_put)"
# ga-2hd02v.3.26: a memória «released» só para P2+ e a reserva do nó para o P0/P1 cujo gancho falhou. fn_src, não need_fn, DE PROPÓSITO: num dispatcher sem a fatia (o HEAD anterior) o arquivo tem de reprovar caso a
# caso nos testes (6f), não abortar com FATAL — é o controle negativo que diz QUAIS casos o conserto muda
F_RMEMO="$(fn_src _pilot_wa_node_pass_released_memo)"; F_RSON="$(fn_src _pilot_node_reserve_on)"; F_RSSET="$(fn_src _pilot_node_reserve_set)"; F_RSCLR="$(fn_src _pilot_node_reserve_clear)"
F_RSFOR="$(fn_src _pilot_node_reserved_for)"; F_P2HOLD="$(fn_src _pilot_node_p2_hold_for)"
# ga-31u0zl7: o modo do botão unknown→nó. fn_src, não need_fn, DE PROPÓSITO: num dispatcher sem a fatia o arquivo tem de reprovar caso a caso nos testes (6h), não abortar com FATAL
F_U2N="$(fn_src _pilot_wa_node_pass_u2n_mode)"
# ga-0qcsdce: o domínio que o dispatch_one usa para escolher o alvo (bead_domain + rig_domain_requires_persistent_owner: funções puras, só jq/grep) e o helper da passada que o aplica ANTES da claim. need_fn nas duas que já existem; fn_src, não need_fn, no helper
# DE PROPÓSITO: num dispatcher sem a fatia o arquivo tem de reprovar caso a caso nos testes (6i), não abortar com FATAL
F_BDOM="$(need_fn bead_domain)"; F_RDPO="$(need_fn rig_domain_requires_persistent_owner)"; F_PPO="$(fn_src _pilot_wa_node_pass_persistent_owner)"
VETO_LINE="$(grep -E '^PILOT_NODE_FIRST_VETO_LABELS="' "$DISPATCHER" | head -1)"
PWP_INIT="$(grep -E '^(_PWP_[A-Z_]+|_PNR_[A-Z_]+|_PNH_[A-Z_]+|_PILOT_WA_NODE_PASS|_PWN_APPLY_RC|_PWN_BJ)=' "$DISPATCHER")"
EXEMPT_LINE="$(grep -E '^PILOT_WA_NODE_EXEMPT="' "$DISPATCHER" | head -1)"
{ [ -n "$VETO_LINE" ] && [ -n "$PWP_INIT" ] && [ -n "$EXEMPT_LINE" ]; } || { echo "FATAL: config lines (veto / _PWP_* / PILOT_WA_NODE_EXEMPT) not found in $DISPATCHER" >&2; exit 2; }
BLOCK_SRC="$(region '^  local _PYS_TARGET _PYS_NATIVE=0$' '^  # ── wa-root-worktree-isolation')"
ARM_SRC="$(region '^        local _RP_NODE_RC=0$' '^        : # pool: leave UNASSIGNED')"
{ [ -n "$BLOCK_SRC" ] && [ -n "$ARM_SRC" ]; } || { echo "FATAL: regiões de dispatch_one não achadas em $DISPATCHER" >&2; exit 2; }

WORK="$(mktemp -d "${TMPDIR:-/tmp}/pilot-wa-node-pass-selftest.XXXXXX")"
trap 'chmod -R u+rwX "$WORK" 2>/dev/null; rm -rf "$WORK"' EXIT
mkdir -p "$WORK/bin" "$WORK/city/.gc" "$WORK/scripts"
# wa-node-dispatch.sh falso: `check <id> --store S` conta a chamada, dorme se houver $WORK/chk.sleep e sai com o rc de $WORK/chk.<id> (padrão 11) imprimindo o JSON coerente; `apply` registra e sai com $WORK/apply.rc (padrão 12)
cat > "$WORK/scripts/wa-node-dispatch.sh" <<'EOF'
#!/bin/sh
W="${SELFTEST_WORK:?}"
echo "$*" >> "$W/wnd.calls"
cmd="$1"; id="$2"
# ga-31u0zl7: o que o script recebeu em WA_NODE_ACCEPT_UNKNOWN nesta chamada (UNSET = nem existe no ambiente; vazio = existe e vazio)
echo "$cmd $id ACCEPT=${WA_NODE_ACCEPT_UNKNOWN-UNSET}" >> "$W/wnd.accept"
[ -f "$W/chk.sleep" ] && sleep "$(cat "$W/chk.sleep")"
if [ "$cmd" = apply ]; then rc=12; [ -f "$W/apply.rc" ] && rc=$(cat "$W/apply.rc"); exit "$rc"; fi
rc=11; [ -f "$W/chk.$id" ] && rc=$(cat "$W/chk.$id")
basis=text; [ -f "$W/chk.$id.basis" ] && basis=$(cat "$W/chk.$id.basis")
# ga-31u0zl7: chk.<id>.promote = «a bead é unknown só por falta de prova»: com WA_NODE_ACCEPT_UNKNOWN=sem-prova no ambiente o script de verdade a promove (rc 0, base sem-prova); sem ele continua unknown
promoted=0
if [ "$rc" = 11 ] && [ -f "$W/chk.$id.promote" ] && [ "${WA_NODE_ACCEPT_UNKNOWN:-}" = sem-prova ]; then rc=0; basis=sem-prova; promoted=1; fi
# ga-2hd02v.3.17: chk.<id>.reasons / chk.<id>.paths trazem a lista JSON que o classificador daria; chk.<id>.raw substitui a saída inteira (o que o jq não lê)
rs='["x"]'; [ -f "$W/chk.$id.reasons" ] && rs=$(cat "$W/chk.$id.reasons")
ps='[]'; [ -f "$W/chk.$id.paths" ] && ps=$(cat "$W/chk.$id.paths")
if [ -f "$W/chk.$id.raw" ]; then cat "$W/chk.$id.raw"; exit "$rc"; fi
# ga-31u0zl7: chk.<id>.info = a lista JSON do `info` do classificador (os sinais fracos e as leituras que falharam); sem o arquivo a chave nem existe na saída
ik=""; [ -f "$W/chk.$id.info" ] && ik=",\"info\":$(cat "$W/chk.$id.info")"
case "$rc" in
  0)  rs='[]'; [ "$promoted" = 1 ] && rs='["sem-prova-de-codigo-e-teste"]'; [ -f "$W/chk.$id.reasons" ] && rs=$(cat "$W/chk.$id.reasons"); echo "{\"verdict\":\"node\",\"basis\":\"$basis\",\"reasons\":$rs,\"paths\":$ps$ik}" ;;
  10) echo "{\"verdict\":\"mini\",\"basis\":\"\",\"reasons\":$rs,\"paths\":$ps$ik}" ;;
  11) echo "{\"verdict\":\"unknown\",\"basis\":\"\",\"reasons\":$rs,\"paths\":$ps$ik}" ;;
  99) echo 'isto nao e json' ; rc=0 ;;
esac
exit "$rc"
EOF
chmod +x "$WORK/scripts/wa-node-dispatch.sh"
# bd falso COM estado: a bead é $WORK/bead.json. show imprime [bead]; update --unset-metadata K / --set-metadata K=V mexe no arquivo (a não ser que exista bd.noeffect: aceita e não persiste — o "rc 0 que não gravou");
# bd.show.rc / bd.update.rc != 0 fazem o verbo falhar. Toda chamada vai para bd.calls.
cat > "$WORK/bin/bd" <<'EOF'
#!/bin/sh
W="${SELFTEST_WORK:?}"
echo "$*" >> "$W/bd.calls"
shift 2
verb="$1"; shift
case "$verb" in
  show)
    n=$(cat "$W/bd.show.n" 2>/dev/null || echo 0); n=$((n+1)); echo "$n" > "$W/bd.show.n"
    [ -f "$W/bd.show.failafter" ] && [ "$n" -gt "$(cat "$W/bd.show.failafter")" ] && exit 1
    [ -f "$W/bd.show.rc" ] && [ "$(cat "$W/bd.show.rc")" != 0 ] && exit "$(cat "$W/bd.show.rc")"
    jq -c '[.]' "$W/bead.json" ;;
  update)
    shift
    [ -f "$W/bd.update.rc" ] && [ "$(cat "$W/bd.update.rc")" != 0 ] && exit "$(cat "$W/bd.update.rc")"
    while [ $# -gt 0 ]; do
      case "$1" in
        --unset-metadata) [ -f "$W/bd.noeffect" ] || { jq --arg k "$2" 'del(.metadata[$k])' "$W/bead.json" > "$W/bead.tmp" && mv "$W/bead.tmp" "$W/bead.json"; }; shift 2 ;;
        --set-metadata) k="${2%%=*}"; v="${2#*=}"; [ -f "$W/bd.noeffect" ] || { jq --arg k "$k" --arg v "$v" '.metadata[$k]=$v' "$W/bead.json" > "$W/bead.tmp" && mv "$W/bead.tmp" "$W/bead.json"; }; shift 2 ;;
        *) shift ;;
      esac
    done
    [ -f "$W/bd.update.partial" ] && exit 1 ;;
  *) : ;;
esac
exit 0
EOF
chmod +x "$WORK/bin/bd"
sandbox_path_init "$WORK" jq date timeout mkdir dirname cat rm sh awk mv wc tr sleep grep sort || exit 2
reset() { rm -f "$WORK"/chk.* "$WORK"/apply.rc "$WORK"/wnd.calls "$WORK"/bd.calls "$WORK"/bd.show.rc "$WORK"/bd.show.n "$WORK"/bd.show.failafter "$WORK"/bd.update.rc "$WORK"/bd.update.partial "$WORK"/bd.noeffect "$WORK"/d1.* "$WORK"/notes "$WORK"/city/.gc/*.tsv "$WORK"/city/.gc/*.jsonl "$WORK"/block.rel "$WORK"/lines "$WORK"/wnd.accept "$WORK"/city/.gc/wa-node-unknown-shadow.done; }
chk() { echo "$2" > "$WORK/chk.$1"; }
wnd_calls() { [ -f "$WORK/wnd.calls" ] && wc -l < "$WORK/wnd.calls" | tr -d ' ' || echo 0; }
bd_writes() { [ -f "$WORK/bd.calls" ] || { echo 0; return; }; grep -c ' update ' "$WORK/bd.calls" || true; }
bead() { printf '%s' "$1" > "$WORK/bead.json"; }
MEMO="$WORK/city/.gc/wa-node-pass-memo.tsv"; PLOG="$WORK/city/.gc/wa-node-exempt.jsonl"

# prelúdio comum dos filhos: funções verbatim + stubs. NÃO usa `set -e` dentro do código de teste além do que o dispatcher usa (ele roda sob set -e; o filho também).
PRELUDE='
  set -euo pipefail
  PATH="$SANDBOX_PATH"; SELFTEST_WORK="$WORK"; export SELFTEST_WORK
  log()  { echo "LOG $*" >> "$WORK/lines"; }
  warn() { echo "WARN $*" >> "$WORK/lines"; }
  GC_CITY="$WORK/city"; PILOT_WA_NODE_SCRIPTS="$WORK/scripts"; DRY_RUN="${T_DRY:-0}"; _PILOT_NODE_ONLY="${T_NODE_ONLY:-0}"
  PILOT_WA_NODE_ROUTE="${T_ROUTE-auto}"
  PILOT_WA_NODE_EXEMPT="${T_EXEMPT-on}"
  [ -z "${T_SPAWN+x}" ] || PILOT_WA_NODE_SPAWN="$T_SPAWN"
  [ -z "${T_SLOTS+x}" ] || PILOT_WA_NODE_SLOTS="$T_SLOTS"
  [ -z "${T_PROBES+x}" ] || PILOT_WA_NODE_PASS_PROBES="$T_PROBES"
  [ -z "${T_SECS+x}" ] || PILOT_WA_NODE_PASS_SECS="$T_SECS"
  [ -z "${T_FAILS+x}" ] || PILOT_WA_NODE_PASS_MAX_FAILS="$T_FAILS"
  [ -z "${T_MEMO_TTL+x}" ] || PILOT_WA_NODE_PASS_MINI_TTL="$T_MEMO_TTL"
  eval "$VETO_LINE"; eval "$PWP_INIT"
  PILOT_WA_NODE_UNKNOWN_MARKER="$WORK/city/.gc/wa-node-unknown-shadow.done"
  if [ -n "${T_U2N_UNSET:-}" ]; then unset PILOT_WA_NODE_UNKNOWN_TO_NODE; else PILOT_WA_NODE_UNKNOWN_TO_NODE="${T_U2N-off}"; fi
  PILOT_WA_NODE_PASS_MEMO="$WORK/city/.gc/wa-node-pass-memo.tsv"; PILOT_WA_NODE_PASS_LOG="$WORK/city/.gc/wa-node-exempt.jsonl"
  PILOT_WA_NODE_PASS_HOLD_STATE="${T_HOLD_STATE-$WORK/city/.gc/wa-node-pass-hold.tsv}"
  [ -z "${T_HOLD_MAX+x}" ] || PILOT_WA_NODE_PASS_HOLD_MAX_SWEEPS="$T_HOLD_MAX"
  eval "$F_VETO"; eval "$F_SPAWN"; eval "$F_MODE"; eval "$F_PRE"; eval "$F_MHIT"; eval "$F_MPUT"; eval "$F_CHECK"; eval "$F_STATE"; eval "$F_ADOPT"; eval "$F_UNADOPT"; eval "$F_CLASS"; eval "$F_HOLD"; eval "$F_WLANE"; eval "$F_WHYV"; eval "$F_U2N"; eval "$F_HPRIOR"; eval "$F_HPUT"; eval "$F_RMEMO"; eval "$F_RSON"; eval "$F_RSSET"; eval "$F_RSCLR"; eval "$F_RSFOR"; eval "$F_P2HOLD"; eval "$F_BDOM"; eval "$F_RDPO"; eval "$F_PPO"; eval "$F_PASS"; eval "$F_PNOTE"
  _PY_WAIT_ID="${T_WAIT-}"; _PY_WAIT_PRIO=1   # o waiter da cessão (ga-5fn5p3), como a varredura do waiter o deixa antes da passada; vazio = nenhum P0/P1 espera
  # T_REFUSAL vale para toda bead; com T_REFUSAL_ID, SÓ para a bead desse id (as demais: ninguém recusa) — é como o waiter tem a recusa ilegível e a P2 não
  _pilot_priority_refusal_of() { local _ri=""; if [ -n "${T_REFUSAL_ID-}" ]; then _ri=$(printf "%s" "$1" | jq -r ".id // empty" 2>/dev/null) || _ri=""; [ "$_ri" = "$T_REFUSAL_ID" ] || return 0; fi; case "${T_REFUSAL-}" in FAIL) return 1 ;; *) printf "%s" "${T_REFUSAL-}"; return 0 ;; esac; }
  _top_candidate() { printf "%s" "$1" | jq -c ".[0]"; }
  _bead_tier() { echo feature; }
  _pilot_sweep_note() { echo "$*" >> "$WORK/notes"; }
  _pilot_dispatch_should_stop() { [ -n "${T_STOP:-}" ]; }
  _dolt_saturated() { [ -n "${T_DOLT:-}" ]; }
  dispatch_one() {
    local _i; _i=$(printf "%s" "$1" | jq -r .id)
    echo "$_i $2 $3 pass=${_PILOT_WA_NODE_PASS:-?}" >> "$WORK/d1.calls"
    echo "$_i ${WA_NODE_ACCEPT_UNKNOWN-UNSET}" >> "$WORK/d1.accept"   # ga-31u0zl7: o ambiente que o apply real herdaria
    _PWN_APPLY_RC=""; [ ! -f "$WORK/d1.apply.$_i" ] || _PWN_APPLY_RC=$(cat "$WORK/d1.apply.$_i")
    # ga-2hd02v.3.26: o gancho real (decide→open) registra a reserva do nó quando a sessão não abre; d1.reserve.<id> (o rc do open) faz o stub fazer o mesmo, com a bead JSON que a passada entregou
    [ ! -f "$WORK/d1.reserve.$_i" ] || _pilot_node_reserve_set "$1" "$_i" "stub: a sessão do nó não abriu" "$(cat "$WORK/d1.reserve.$_i")"
    DISPATCH_RESULT="r_$_i"
    return "$(cat "$WORK/d1.rc.$_i" 2>/dev/null || echo 1)"
  }
  DISPATCHED=0; SMALL_SLOTS="${T_SLOTS_SMALL:-5}"; BIG_SLOTS="${T_SLOTS_BIG:-5}"
'
# run_t '<código>' — roda o código depois do prelúdio e imprime a ÚLTIMA linha que ele echo-ar
run_t() { ( eval "$PRELUDE"; eval "$1" ) 2>&1 | tail -1; }
jb() { # jb <id> <upd> <rota|-> <labels csv> [owner] — JSON de candidata
  local rt='{}'; [ "$3" = "-" ] || rt="{\"gc.routed_to\":\"$3\"}"
  local lb; lb=$(printf '%s' "$4" | jq -R 'split(",") | map(select(length>0))')
  jq -cn --arg id "$1" --arg upd "$2" --argjson md "$rt" --argjson lb "$lb" --arg ow "${5:-}" '{id:$id,updated_at:$upd,priority:2,status:"open",labels:$lb,metadata:$md} + (if $ow=="" then {} else {assignee:$ow} end)'
}

echo "── (1) o modo: shadow|on só com a rota que o permite; DRY_RUN e disk floor desligam"
mode() { run_t '_pilot_wa_node_pass_mode; echo "$_PWP_MODE"'; }
for combo in "on auto on" "on label on" "on shadow off" "on off off" "on '' off" "on bogus off" "shadow shadow shadow" "shadow auto shadow" "shadow label shadow" "shadow off off" "off auto off" "'' auto off" "ON auto off" "maybe auto off"; do
  eval "set -- $combo"; ex="$1"; rt="$2"; want="$3"
  r=$(T_EXEMPT="$ex" T_ROUTE="$rt" mode)
  [ "$r" = "$want" ] && ok "EXEMPT='$ex' ROUTE='$rt' → $want" || bad "EXEMPT='$ex' ROUTE='$rt' deu '$r' (esperado $want)"
done
r=$(T_DRY=1 mode);       [ "$r" = off ] && ok "DRY_RUN=1: off (a passada sonda e grava memória)" || bad "DRY_RUN=1 ligou a passada ($r)"
r=$(T_NODE_ONLY=1 mode); [ "$r" = on ] && ok "passada só-nó do disk floor em curso + on/auto: on (ga-2hd02v.3.9: o mini no piso de disco é o caso normal, e a passada só escreve depois de veredito node)" || bad "a passada só-nó do disk floor desligou a passada de WA ($r)"
r=$(T_NODE_ONLY=1 T_EXEMPT=shadow mode); [ "$r" = shadow ] && ok "só-nó + shadow: shadow (só leitura e linha-sombra; os dados do shadow não ficam sem as varreduras de disco baixo)" || bad "só-nó + shadow deu '$r'"
r=$(T_NODE_ONLY=1 T_ROUTE=label mode);   [ "$r" = on ] && ok "só-nó + on/label: on" || bad "só-nó + on/label deu '$r'"
r=$(T_NODE_ONLY=1 T_ROUTE=shadow mode);  [ "$r" = off ] && ok "só-nó + on com rota shadow: off (a regra da rota continua valendo na só-nó)" || bad "só-nó + on/shadow deu '$r'"
r=$(T_NODE_ONLY=1 T_EXEMPT=off mode);    [ "$r" = off ] && ok "só-nó + EXEMPT=off: off (o padrão segue desligado)" || bad "só-nó + off deu '$r'"
r=$(T_NODE_ONLY=1 T_DRY=1 mode);         [ "$r" = off ] && ok "só-nó + DRY_RUN: off (DRY_RUN continua vencendo)" || bad "DRY_RUN não venceu na só-nó ($r)"
r=$(run_t 'unset PILOT_WA_NODE_EXEMPT; _pilot_wa_node_pass_mode; echo "$_PWP_MODE"'); [ "$r" = off ] && ok "variável nunca definida: off (o padrão)" || bad "sem a variável ligou ($r)"

echo "── (2) a decisão pré-claim (sem escrita)"
runpre() { local j="$1"; shift; ( eval "$PRELUDE"; _pilot_wa_node_pass_mode; x=0; _pilot_wa_node_pass_pre "$j" || x=$?; echo "$x ${_PWP_WHY:-} stamped=$_PWP_STAMPED" ) 2>&1 | tail -1; }
r=$(runpre "$(jb wa-a 2026-10-21T01:00:00Z - story:approved)");                                  [ "$r" = "0  stamped=0" ] && ok "bead livre sem rota: elegível (stamped=0)" || bad "bead livre: '$r'"
r=$(runpre "$(jb wa-a 2026-10-21T01:00:00Z wa-worker story:approved)");                          [ "$r" = "0  stamped=1" ] && ok "bead carimbada gc.routed_to=wa-worker: elegível e marcada stamped=1" || bad "bead carimbada: '$r'"
r=$(runpre "$(jb wa-a 2026-10-21T01:00:00Z wa-worker-remote story:approved)");                   [ "$r" = "1 routed:wa-worker-remote stamped=0" ] && ok "rota do nó (wa-worker-remote): NÃO" || bad "rota do nó passou: '$r'"
r=$(runpre "$(jb wa-a 2026-10-21T01:00:00Z mila-wa story:approved)");                            [ "$r" = "1 routed:mila-wa stamped=0" ] && ok "rota de crew: NÃO" || bad "rota de crew passou: '$r'"
r=$(runpre "$(jb wa-a 2026-10-21T01:00:00Z - story:approved mila-wa)");                          [ "$r" = "1 has-owner stamped=0" ] && ok "bead com dono: NÃO" || bad "bead com dono passou: '$r'"
r=$(runpre "$(jb ps-a 2026-10-21T01:00:00Z - story:approved)");                                  [ "$r" = "1 not-wa stamped=0" ] && ok "ps-*: NÃO" || bad "ps-* passou: '$r'"
r=$(runpre "$(jb ga-a 2026-10-21T01:00:00Z - story:approved)");                                  [ "$r" = "1 not-wa stamped=0" ] && ok "ga-*: NÃO (bead de dog tem o caminho dela)" || bad "ga-* passou: '$r'"
r=$(runpre "$(jb wa-a 2026-10-21T01:00:00Z - story:approved,node:never)");                       [ "$r" = "1 veto:node:never stamped=0" ] && ok "rótulo de veto (node:never): NÃO" || bad "veto passou: '$r'"
r=$(runpre "$(jb wa-a 2026-10-21T01:00:00Z - story:approved,exec:manual)");                      [ "$r" = "1 veto:exec:manual stamped=0" ] && ok "exec:manual: NÃO" || bad "exec:manual passou: '$r'"
r=$(runpre "$(jb wa-a 2026-10-21T01:00:00Z - story:approved,node:mini)");                        [ "$r" = "1 node:mini stamped=0" ] && ok "node:mini (decisão humana): NÃO, sem gastar sonda" || bad "node:mini passou: '$r'"
r=$(T_REFUSAL=label:story:refino-escalado runpre "$(jb wa-a 2026-10-21T01:00:00Z wa-worker story:approved)"); [ "$r" = "1 refused:label:story:refino-escalado stamped=0" ] && ok "a sonda do pool recusa a bead: NÃO (ninguém a pegaria; o nó também não)" || bad "recusa do pool ignorada: '$r'"
r=$(T_REFUSAL=FAIL runpre "$(jb wa-a 2026-10-21T01:00:00Z - story:approved)");                   [ "$r" = "1 refusal-unknown stamped=0" ] && ok "recusa que não se sabe dizer: NÃO (nunca 'ninguém recusa')" || bad "recusa ilegível virou elegível: '$r'"
r=$(runpre "isto não é json");                                                                   [ "${r%% *}" = 1 ] && ok "JSON ilegível: NÃO" || bad "JSON ilegível passou: '$r'"
r=$(runpre "");                                                                                  [ "${r%% *}" = 1 ] && ok "entrada vazia: NÃO" || bad "entrada vazia passou: '$r'"
r=$(runpre '{"id":"wa-x y","labels":[],"metadata":{}}');                                         [ "${r%% *}" = 1 ] && ok "id fora de [A-Za-z0-9._-]: NÃO (vai a um arquivo TSV)" || bad "id estranho passou: '$r'"
r=$(T_ROUTE=label runpre "$(jb wa-a 2026-10-21T01:00:00Z - story:approved)");                    [ "$r" = "1 no-node-ok stamped=0" ] && ok "modo label sem node:ok: NÃO" || bad "label sem node:ok passou: '$r'"
r=$(T_ROUTE=label runpre "$(jb wa-a 2026-10-21T01:00:00Z wa-worker story:approved,node:ok)");    [ "$r" = "0  stamped=1" ] && ok "modo label com node:ok: elegível" || bad "label com node:ok: '$r'"

echo "── (3) memória de vereditos: chave id+updated_at, TTL por veredito"
now=$(date +%s)
reset; ( eval "$PRELUDE"; _pilot_wa_node_pass_memo_put wa-a U1 mini; _pilot_wa_node_pass_memo_put wa-b U1 unknown ) >/dev/null 2>&1
mhit() { ( eval "$PRELUDE"; x=0; _pilot_wa_node_pass_memo_hit "$1" "$2" || x=$?; echo "$x ${_PWP_MEMO_V:-}" ) 2>&1 | tail -1; }
[ "$(mhit wa-a U1)" = "0 mini" ] && ok "mini gravado agora: acerto (veredito mini)" || bad "acerto de mini: '$(mhit wa-a U1)'"
[ "$(mhit wa-b U1)" = "0 unknown" ] && ok "unknown gravado agora: acerto" || bad "acerto de unknown: '$(mhit wa-b U1)'"
[ "$(mhit wa-a U2)" = "1 " ] && ok "updated_at mudou (a bead foi editada): sem acerto — sonda de novo" || bad "updated_at diferente acertou: '$(mhit wa-a U2)'"
[ "$(mhit wa-c U1)" = "1 " ] && ok "outra bead: sem acerto" || bad "bead sem memória acertou: '$(mhit wa-c U1)'"
[ "$(mhit wa-a '')" = "1 " ] && ok "sem updated_at não há chave: sem acerto" || bad "sem updated_at acertou"
printf '%s\twa-old\tU1\tmini\n%s\twa-oldu\tU1\tunknown\n' "$((now-21500))" "$((now-3500))" >> "$MEMO"
[ "$(mhit wa-old U1)" = "0 mini" ] && ok "mini com 21500 s (< 6 h): ainda vale" || bad "mini quase vencido não acertou: '$(mhit wa-old U1)'"
[ "$(mhit wa-oldu U1)" = "0 unknown" ] && ok "unknown com 3500 s (< 1 h): ainda vale" || bad "unknown quase vencido não acertou: '$(mhit wa-oldu U1)'"
printf '%s\twa-exp\tU1\tmini\n%s\twa-expu\tU1\tunknown\n' "$((now-21700))" "$((now-3700))" >> "$MEMO"
[ "$(mhit wa-exp U1)" = "1 " ] && ok "mini com 21700 s (> 6 h): vencido, sem acerto" || bad "mini vencido acertou: '$(mhit wa-exp U1)'"
[ "$(mhit wa-expu U1)" = "1 " ] && ok "unknown com 3700 s: vencido (o TTL de unknown é 1 h, não 6 h)" || bad "unknown vencido acertou: '$(mhit wa-expu U1)'"
printf '%s\twa-rel\tU1\treleased\n' "$((now-100))" >> "$MEMO"
[ "$(mhit wa-rel U1)" = "0 released" ] && ok "released (solta há 100 s): acerto" || bad "released recente não acertou: '$(mhit wa-rel U1)'"
printf '%s\twa-rel2\tU1\treleased\n' "$((now-1000))" >> "$MEMO"
[ "$(mhit wa-rel2 U1)" = "1 " ] && ok "released com 1000 s: vencido (15 min)" || bad "released vencido acertou"
# sampled (a bead que o shadow do passo da carimbada já mediu, ga-w7qwl1.2.6): TTL próprio de 6 h, e NÃO o 0 dos veredictos que ninguém conhece
printf '%s\twa-smp\tU1\tsampled\n%s\twa-smp2\tU1\tsampled\n' "$((now-21500))" "$((now-21700))" >> "$MEMO"
[ "$(mhit wa-smp U1)" = "0 sampled" ] && ok "sampled com 21500 s (< 6 h): ainda vale" || bad "sampled recente não acertou: '$(mhit wa-smp U1)'"
[ "$(mhit wa-smp2 U1)" = "1 " ] && ok "sampled com 21700 s (> 6 h): vencido" || bad "sampled vencido acertou: '$(mhit wa-smp2 U1)'"
r=$(PILOT_WA_NODE_PASS_SAMPLED_TTL=100 mhit wa-smp U1); [ "$r" = "1 " ] && ok "PILOT_WA_NODE_PASS_SAMPLED_TTL=100: sampled com 21500 s vence" || bad "TTL do sampled não valeu: '$r'"
r=$(PILOT_WA_NODE_PASS_SAMPLED_TTL=abc mhit wa-smp U1); [ "$r" = "0 sampled" ] && ok "TTL do sampled ilegível: vale o padrão (6 h)" || bad "TTL ilegível do sampled: '$r'"
printf '%s\twa-lw\tU1\tmini\n%s\twa-lw\tU1\treleased\n' "$((now-5000))" "$((now-10))" >> "$MEMO"
[ "$(mhit wa-lw U1)" = "0 released" ] && ok "duas linhas da mesma bead: a ÚLTIMA vale" || bad "a última linha não valeu: '$(mhit wa-lw U1)'"
printf 'lixo sem tabs\n\t\t\t\n' >> "$MEMO"
[ "$(mhit wa-a U1)" = "0 mini" ] && ok "linha ilegível no arquivo não derruba a leitura nem apaga as outras" || bad "linha ilegível quebrou a leitura"
rm -f "$MEMO"; [ "$(mhit wa-a U1)" = "1 " ] && ok "sem arquivo: sem memória (sonda)" || bad "sem arquivo acertou"
mkdir -p "$MEMO"; [ "$(mhit wa-a U1)" = "1 " ] && ok "arquivo ilegível (é uma pasta): sem acerto — a sonda decide, nunca 'mini' por chute" || bad "arquivo ilegível acertou"
rmdir "$MEMO"
mkdir -p "$MEMO"; rm -f "$WORK/lines"
( eval "$PRELUDE"; x=0; _pilot_wa_node_pass_memo_put wa-a U1 mini || x=$?; echo "$x" ) >"$WORK/put.out" 2>&1
[ "$(tail -1 "$WORK/put.out")" = 0 ] && grep -q 'WARN' "$WORK/lines" && ok "memória que não grava (o caminho é uma pasta): avisa e devolve 0 — a sonda é só orçamento" || bad "falha ao gravar memória derrubou ou ficou muda ($(tail -1 "$WORK/put.out"))"
rmdir "$MEMO"
# aparar: > 5000 linhas ficam só as de menos de 24 h
awk -v now="$now" 'BEGIN{for(i=0;i<5100;i++) printf "%d\twa-old%d\tU1\tmini\n", now-200000, i; printf "%d\twa-fresh\tU1\tmini\n", now-100}' > "$MEMO"
( eval "$PRELUDE"; _pilot_wa_node_pass_memo_put wa-new U1 mini ) >/dev/null 2>&1
[ "$(wc -l < "$MEMO" | tr -d ' ')" = 2 ] && grep -q 'wa-fresh' "$MEMO" && grep -q 'wa-new' "$MEMO" && ! grep -q 'wa-old' "$MEMO" && ok "arquivo com > 5000 linhas é aparado: ficam só as de menos de 24 h (wa-fresh e a nova)" || bad "aparo da memória: $(wc -l < "$MEMO") linhas"
rm -f "$MEMO"

echo "── (4) a sonda: só o rc 0 com JSON node vale"
ck() { ( eval "$PRELUDE"; _pilot_wa_node_pass_check "$1" "$WORK/store"; echo "$_PWP_V ${_PWP_BASIS:-}" ) 2>&1 | tail -1; }
reset; chk wa-a 0;  [ "$(ck wa-a)" = "node text" ]  && ok "rc 0 + JSON node: node (basis text)" || bad "rc 0: '$(ck wa-a)'"
reset; chk wa-a 10; [ "$(ck wa-a)" = "mini " ]      && ok "rc 10: mini" || bad "rc 10: '$(ck wa-a)'"
reset; chk wa-a 11; [ "$(ck wa-a)" = "unknown " ]   && ok "rc 11: unknown" || bad "rc 11: '$(ck wa-a)'"
reset; chk wa-a 99; [ "$(ck wa-a)" = "error " ]     && ok "rc 0 com saída que não é JSON de node: error (nunca node)" || bad "saída ilegível com rc 0: '$(ck wa-a)'"
reset; chk wa-a 124; [ "$(ck wa-a)" = "timeout " ]  && ok "rc 124: timeout" || bad "rc 124: '$(ck wa-a)'"
reset; chk wa-a 2;  [ "$(ck wa-a)" = "error " ]     && ok "rc 2 (uso): error" || bad "rc 2: '$(ck wa-a)'"
reset; [ "$(ck wa-a)" = "unknown " ] && ok "sem arquivo de rc, o falso responde 11: unknown" || bad "padrão do falso: '$(ck wa-a)'"
reset; r=$( ( eval "$PRELUDE"; PILOT_WA_NODE_SCRIPTS="$WORK/nao-existe"; _pilot_wa_node_pass_check wa-a "$WORK/store"; echo "$_PWP_V" ) 2>&1 | tail -1 ); [ "$r" = missing ] && ok "wa-node-dispatch.sh ausente: missing (a passada para)" || bad "script ausente: '$r'"
reset; chk wa-a 0; ck wa-a >/dev/null; [ "$(cat "$WORK/wnd.calls")" = "check wa-a --store $WORK/store" ] && ok "a sonda é 'check <id> --store <loja>' (só leitura: nunca apply)" || bad "argv da sonda: '$(cat "$WORK/wnd.calls")'"

echo "── (5) adotar e devolver a rota (bd falso com estado)"
BEAD_FREE='{"id":"wa-a","status":"open","metadata":{}}'
BEAD_STAMPED='{"id":"wa-a","status":"open","metadata":{"gc.routed_to":"wa-worker"}}'
ad() { ( eval "$PRELUDE"; x=0; _pilot_wa_node_adopt wa-a "$WORK/store" || x=$?; echo "$x adopted=$_PWP_ADOPTED route=$(jq -r '.metadata["gc.routed_to"] // "-"' "$WORK/bead.json")" ) 2>&1 | tail -1; }
reset; bead "$BEAD_STAMPED"; r=$(ad); [ "$r" = "0 adopted=1 route=-" ] && [ "$(bd_writes)" = 1 ] && ok "carimbada: tira o carimbo (UMA escrita), confirma lendo e marca adotada — $r" || bad "adotar carimbada: '$r' escritas=$(bd_writes)"
reset; bead "$BEAD_FREE"; r=$(ad); [ "$r" = "0 adopted=0 route=-" ] && [ "$(bd_writes)" = 0 ] && ok "já sem rota: nada a tirar, nenhuma escrita" || bad "adotar livre: '$r' escritas=$(bd_writes)"
for st in '{"id":"wa-a","status":"in_progress","metadata":{"gc.routed_to":"wa-worker"}}' '{"id":"wa-a","status":"open","assignee":"mila-wa","metadata":{"gc.routed_to":"wa-worker"}}' '{"id":"wa-a","status":"open","metadata":{"gc.routed_to":"wa-worker-remote"}}' '{"id":"wa-a","status":"open","metadata":{"gc.routed_to":"mila-wa"}}' '{"id":"wa-OUTRA","status":"open","metadata":{}}'; do
  reset; bead "$st"; r=$(ad)
  [ "${r%% *}" = 1 ] && [ "$(bd_writes)" = 0 ] && ok "bead que não é mais livre/mudou de dono ou rota ($(printf '%s' "$st" | jq -r '[.status,(.assignee//"-"),(.metadata["gc.routed_to"]//"-"),.id]|join("/")')): 1, SEM escrever" || bad "adotou bead alheia: '$r' escritas=$(bd_writes)"
done
reset; bead "$BEAD_STAMPED"; echo 1 > "$WORK/bd.show.rc"; r=$(ad); [ "${r%% *}" = 1 ] && [ "$(bd_writes)" = 0 ] && ok "bd show falhou: 1, sem escrever (não sei o que há lá)" || bad "show falhou e adotou: '$r'"
reset; bead "$BEAD_STAMPED"; echo 1 > "$WORK/bd.update.rc"; r=$(ad); [ "${r%% *}" = 1 ] && jq -e '.metadata["gc.routed_to"]=="wa-worker"' "$WORK/bead.json" >/dev/null && ok "a escrita falhou: 1 e o carimbo continua onde estava" || bad "escrita falha: '$r'"
reset; bead "$BEAD_STAMPED"; : > "$WORK/bd.noeffect"; r=$(ad); [ "${r%% *}" = 1 ] && jq -e '.metadata["gc.routed_to"]=="wa-worker"' "$WORK/bead.json" >/dev/null && ok "rc 0 que NÃO gravou (a releitura ainda vê o carimbo): 1 — o efeito, não o retorno" || bad "confiou no rc: '$r'"
reset; bead "$BEAD_STAMPED"; : > "$WORK/bd.update.partial"; r=$(ad); [ "${r%% *}" = 1 ] && jq -e '.metadata["gc.routed_to"]=="wa-worker"' "$WORK/bead.json" >/dev/null && [ "$(bd_writes)" = 2 ] \
  && ok "a escrita PEGOU mas o bd reportou falha (prazo estourado): adotar devolve 1 e RECOLOCA o carimbo (2 escritas: tirar + devolver)" || bad "escrita que pegou e reportou falha: '$r' escritas=$(bd_writes) rota=$(jq -r '.metadata["gc.routed_to"] // "-"' "$WORK/bead.json")"
reset; bead "$BEAD_STAMPED"; echo 1 > "$WORK/bd.show.failafter"; r=$(ad); [ "${r%% *}" = 1 ] && jq -e '(.metadata["gc.routed_to"] // "-")=="-"' "$WORK/bead.json" >/dev/null && [ "$(bd_writes)" = 1 ] \
  && ok "a escrita pegou e a RELEITURA falhou: adotar devolve 1 e, sem ler, NÃO escreve de novo (a bead sem rota é inerte) — $r" || bad "releitura falha após a escrita: '$r' escritas=$(bd_writes)"
un() { ( eval "$PRELUDE"; _PWP_ADOPTED="${1:-1}"; x=0; _pilot_wa_node_unadopt wa-a "$WORK/store" || x=$?; echo "$x adopted=$_PWP_ADOPTED route=$(jq -r '.metadata["gc.routed_to"] // "-"' "$WORK/bead.json")" ) 2>&1 | tail -1; }
reset; bead "$BEAD_FREE"; r=$(un 1); [ "$r" = "0 adopted=0 route=wa-worker" ] && ok "devolver: bead ainda livre → recoloca gc.routed_to=wa-worker" || bad "devolver: '$r'"
reset; bead "$BEAD_FREE"; r=$(un 0); [ "$r" = "0 adopted=0 route=-" ] && [ "$(bd_writes)" = 0 ] && ok "devolver sem ter adotado: no-op, nenhuma escrita" || bad "devolver sem adotar escreveu: '$r'"
for st in '{"id":"wa-a","status":"open","assignee":"wa-worker-remote-1","metadata":{}}' '{"id":"wa-a","status":"in_progress","metadata":{}}' '{"id":"wa-a","status":"open","metadata":{"gc.routed_to":"wa-worker-remote"}}'; do
  reset; bead "$st"; r=$(un 1)
  [ "$(bd_writes)" = 0 ] && ok "devolver não pisa em bead que mudou ($(printf '%s' "$st" | jq -r '[.status,(.assignee//"-"),(.metadata["gc.routed_to"]//"-")]|join("/")')): 0 escritas (o nó pode ter ficado com ela)" || bad "devolver pisou numa bead alheia: '$r' escritas=$(bd_writes)"
done
reset; bead "$BEAD_FREE"; echo 1 > "$WORK/bd.show.rc"; r=$(un 1); [ "$(bd_writes)" = 0 ] && ok "devolver com bd show falho: não escreve (inerte: a bead sem rota é o estado de primeira vista)" || bad "devolver escreveu sem ler"

echo "── (6) a passada inteira"
S3="[$(jb wa-m1 U1 wa-worker story:approved),$(jb wa-n1 U1 wa-worker story:approved),$(jb wa-n2 U1 wa-worker story:approved)]"
pass() { # pass '<small json>' [big json] → imprime estado final
  local s="$1" b="${2:-[]}"
  SJ="$s" BJ="$b" run_t 'SMALL_CANDIDATES="$SJ"; BIG_CANDIDATES="$BJ"; SMALL_COUNT=$(echo "$SMALL_CANDIDATES"|jq length 2>/dev/null || echo 0); BIG_COUNT=$(echo "$BIG_CANDIDATES"|jq length 2>/dev/null || echo 0)
    _pilot_wa_node_pass; echo "S=$(echo "$SMALL_CANDIDATES"|jq -r "[.[].id]|join(\",\")" 2>/dev/null || echo "?") B=$(echo "$BIG_CANDIDATES"|jq -r "[.[].id]|join(\",\")" 2>/dev/null || echo "?") SS=$SMALL_SLOTS BS=$BIG_SLOTS D=$DISPATCHED C=$SMALL_COUNT/$BIG_COUNT PASSFLAG=${_PILOT_WA_NODE_PASS:-0}"'
}
d1() { [ -f "$WORK/d1.calls" ] && tr '\n' ';' < "$WORK/d1.calls" || printf -- '-'; }
memo_of() { [ -f "$MEMO" ] && awk -F'\t' '{print $2":"$4}' "$MEMO" | sort | tr '\n' ',' || printf -- '-'; }

# shadow: observa e grava, não escreve em bead nenhuma e não mexe na pista
reset; chk wa-m1 10; chk wa-n1 0; chk wa-n2 11
r=$(T_EXEMPT=shadow pass "$S3")
[ "$r" = "S=wa-m1,wa-n1,wa-n2 B= SS=5 BS=5 D=0 C=3/0 PASSFLAG=0" ] && ok "shadow: a pista e as vagas ficam como estavam — $r" || bad "shadow mexeu no estado: $r"
[ "$(d1)" = "-" ] && [ ! -f "$WORK/bd.calls" ] && ok "shadow: dispatch_one nunca chamado e NENHUMA chamada ao bd" || bad "shadow dispatchou ou escreveu (d1=$(d1) bd=$(cat "$WORK/bd.calls" 2>/dev/null | tr '\n' '|'))"
[ "$(wnd_calls)" = 3 ] && ! grep -q '^apply' "$WORK/wnd.calls" && ok "shadow: 3 sondas, todas 'check' (nenhum apply)" || bad "shadow: sondas=$(wnd_calls) $(tr '\n' '|' < "$WORK/wnd.calls")"
[ "$(memo_of)" = "wa-m1:mini,wa-n2:unknown," ] && ok "shadow: mini e unknown viram memória; o node NÃO (ele precisa ser sondado de novo quando houver vaga)" || bad "memória do shadow: '$(memo_of)'"
jq -e 'select(.event=="wa-node-pass-shadow" and .bead=="wa-n1" and .stamped==1)' "$PLOG" >/dev/null 2>&1 && jq -e 'select(.event=="wa-node-pass-summary" and .mode=="shadow" and .node==1 and .mini==1 and .unknown==1 and .probed==3 and .kept==0)' "$PLOG" >/dev/null 2>&1 \
  && ok "shadow: grava a linha 'iria ao nó' (stamped=1) e o resumo da varredura (probed=3 node=1 mini=1 unknown=1 kept=0)" || bad "jsonl do shadow: $(cat "$PLOG" 2>/dev/null | cut -c1-300)"

# on: tenta na ordem; o 1º node fica (pool: 1 vaga no nó) e a passada para por limite de vagas
reset; chk wa-m1 10; chk wa-n1 0; chk wa-n2 0; echo 0 > "$WORK/d1.rc.wa-n1"
r=$(pass "$S3")
[ "$r" = "S=wa-m1,wa-n2 B= SS=4 BS=5 D=1 C=2/0 PASSFLAG=0" ] && ok "on: n1 ficou com o nó → sai da pista, a vaga da pista cai (5→4), DISPATCHED +1, a bandeira volta a 0 — $r" || bad "on, estado final: $r"
[ "$(d1)" = "wa-n1 small feature pass=1;" ] && ok "on: dispatch_one só para n1, com a bandeira _PILOT_WA_NODE_PASS=1 (m1 é mini e n2 fica pelo limite de 1 vaga do nó)" || bad "on, chamadas: $(d1)"
[ "$(cat "$WORK/notes" 2>/dev/null)" = "wa-n1 0 r_wa-n1" ] && ok "on: o desfecho de n1 entra no resumo da varredura (rc 0)" || bad "nota do desfecho: '$(cat "$WORK/notes" 2>/dev/null)'"
# N vagas (modo pilot, 2): n1 e n2 ficam
reset; chk wa-n1 0; chk wa-n2 0; echo 0 > "$WORK/d1.rc.wa-n1"; echo 0 > "$WORK/d1.rc.wa-n2"
r=$(T_SPAWN=pilot T_SLOTS=2 pass "$S3")
[ "$(d1)" = "wa-n1 small feature pass=1;wa-n2 small feature pass=1;" ] && ok "modo pilot com 2 vagas: n1 e n2 ficam (o limite por varredura é _PWN_SLOTS)" || bad "2 vagas: $(d1) / $r"
reset; chk wa-n1 0; chk wa-n2 0; echo 0 > "$WORK/d1.rc.wa-n1"; echo 0 > "$WORK/d1.rc.wa-n2"
r=$(DISPATCH_TO_CAPACITY=0 T_SPAWN=pilot T_SLOTS=2 pass "$S3"); [ "$(d1)" = "wa-n1 small feature pass=1;" ] && ok "DISPATCH_TO_CAPACITY=0 (uma bead por pista): com 2 vagas do nó, só n1 fica" || bad "DISPATCH_TO_CAPACITY=0 não limitou a 1: $(d1)"
# rc 12 do apply = o nó está cheio → para sem memorizar a bead
reset; chk wa-n1 0; chk wa-n2 0; echo 1 > "$WORK/d1.rc.wa-n1"; echo 12 > "$WORK/d1.apply.wa-n1"
r=$(pass "$S3")
[ "$(d1)" = "wa-n1 small feature pass=1;" ] && ok "apply rc 12 (nó cheio): a passada PARA — n2 nem é tentada" || bad "rc 12 não parou: $(d1)"
! grep -q 'wa-n1' "$MEMO" 2>/dev/null && ok "rc 12: a bead NÃO entra na memória (capacidade é do nó, não da bead)" || bad "rc 12 memorizou a bead: $(memo_of)"
jq -e 'select(.event=="wa-node-pass-summary" and .stopped=="capacity" and .kept==0 and .released==1)' "$PLOG" >/dev/null 2>&1 && ok "resumo: stopped=capacity released=1" || bad "resumo do rc 12: $(tail -1 "$PLOG" 2>/dev/null | cut -c1-300)"
# rc 10 / 11 do apply → memoriza e segue; guarda sem apply (vazio) → memoriza 'released' e segue
reset; chk wa-m1 0; chk wa-n1 0; chk wa-n2 0; for i in wa-m1 wa-n1 wa-n2; do echo 1 > "$WORK/d1.rc.$i"; done; echo 10 > "$WORK/d1.apply.wa-m1"; echo 11 > "$WORK/d1.apply.wa-n1"
r=$(pass "$S3")
[ "$(memo_of)" = "wa-m1:mini,wa-n1:unknown,wa-n2:released," ] && ok "apply 10→mini, 11→unknown, e guarda antes do apply (vazio)→released; a passada continua até acabar as falhas permitidas" || bad "memória após falhas: '$(memo_of)' / d1=$(d1)"
reset; for i in a b c d e; do chk wa-$i 0; echo 1 > "$WORK/d1.rc.wa-$i"; done
L5="[$(jb wa-a U1 wa-worker x),$(jb wa-b U1 wa-worker x),$(jb wa-c U1 wa-worker x),$(jb wa-d U1 wa-worker x),$(jb wa-e U1 wa-worker x)]"
pass "$L5" >/dev/null
[ "$(grep -c . "$WORK/d1.calls")" = 3 ] && ok "no máximo 3 falhas por varredura (padrão): 5 candidatas, 3 tentativas" || bad "teto de falhas: $(d1)"
reset; for i in a b c d e; do chk wa-$i 0; echo 1 > "$WORK/d1.rc.wa-$i"; done
T_FAILS=1 pass "$L5" >/dev/null; [ "$(grep -c . "$WORK/d1.calls")" = 1 ] && ok "PILOT_WA_NODE_PASS_MAX_FAILS=1: 1 tentativa" || bad "MAX_FAILS=1: $(d1)"
reset; for i in a b c d e; do chk wa-$i 0; echo 1 > "$WORK/d1.rc.wa-$i"; done
T_FAILS=zzz pass "$L5" >/dev/null; [ "$(grep -c . "$WORK/d1.calls")" = 3 ] && ok "teto de falhas ilegível volta ao padrão (3)" || bad "MAX_FAILS ilegível: $(d1)"
# outro rc do apply (13, 124...) = a escrita pode ter acontecido → para sem memorizar
reset; chk wa-n1 0; chk wa-n2 0; echo 1 > "$WORK/d1.rc.wa-n1"; echo 13 > "$WORK/d1.apply.wa-n1"
pass "$S3" >/dev/null
[ "$(d1)" = "wa-n1 small feature pass=1;" ] && ! grep -q 'wa-n1' "$MEMO" 2>/dev/null && ok "apply rc 13 (incerto): para e não memoriza" || bad "rc 13: d1=$(d1) memo=$(memo_of)"

# orçamentos de sonda
reset; for i in a b c d e; do chk wa-$i 10; done
T_PROBES=2 pass "$L5" >/dev/null; [ "$(wnd_calls)" = 2 ] && ok "PILOT_WA_NODE_PASS_PROBES=2: só 2 sondas" || bad "teto de sondas: $(wnd_calls)"
jq -e 'select(.event=="wa-node-pass-summary" and .stopped=="budget-probes" and .probed==2)' "$PLOG" >/dev/null 2>&1 && ok "resumo: stopped=budget-probes" || bad "resumo do teto: $(tail -1 "$PLOG" | cut -c1-300)"
reset; for i in a b c d e; do chk wa-$i 10; done
T_PROBES=zzz pass "$L5" >/dev/null; [ "$(wnd_calls)" = 5 ] && ok "teto de sondas ilegível volta ao padrão (30): as 5 são sondadas" || bad "teto ilegível: $(wnd_calls)"
# o padrão é 30 (ga-2hd02v.3.17): com 35 elegíveis e o teto sem valor, a passada sonda 30 e para por orçamento de sondas (com 12 pararia em 12)
reset; L35="["; for i in $(seq 1 35); do chk wa-q$i 10; L35="$L35$([ "$i" -gt 1 ] && echo ,)$(jb wa-q$i U1 wa-worker x)"; done; L35="$L35]"
pass "$L35" >/dev/null; [ "$(wnd_calls)" = 30 ] && ok "sem PILOT_WA_NODE_PASS_PROBES: 30 sondas de 35 elegíveis" || bad "padrão de sondas: $(wnd_calls)"
jq -e 'select(.event=="wa-node-pass-summary" and .stopped=="budget-probes" and .probed==30)' "$PLOG" >/dev/null 2>&1 && ok "resumo: stopped=budget-probes com probed=30" || bad "resumo do padrão: $(tail -1 "$PLOG" | cut -c1-300)"
# memória evita re-sondar a cabeça da fila: 2ª varredura (outro processo) não sonda as mesmas
reset; for i in a b c d e; do chk wa-$i 10; done
T_PROBES=3 pass "$L5" >/dev/null; pass "$L5" >/dev/null
[ "$(wnd_calls)" = 5 ] && ok "memória: 1ª varredura sonda a,b,c (teto 3); a 2ª pula as 3 memorizadas e sonda d,e — a fila anda em vez de re-sondar a cabeça" || bad "a fila não andou: sondas=$(wnd_calls) $(tr '\n' ' ' < "$WORK/wnd.calls")"
# segundos
reset; for i in a b c; do chk wa-$i 10; done; echo 2 > "$WORK/chk.sleep"
pass "$(echo "$L5" | jq -c '.[0:3]')" >/dev/null 2>&1; n_slow=$(wnd_calls)
reset; for i in a b c; do chk wa-$i 10; done; echo 2 > "$WORK/chk.sleep"
T_SECS=2 pass "$(echo "$L5" | jq -c '.[0:3]')" >/dev/null 2>&1
[ "$n_slow" = 3 ] && [ "$(wnd_calls)" = 1 ] && ok "orçamento em SEGUNDOS: com 2 s por sonda e PILOT_WA_NODE_PASS_SECS=2, para depois da 1ª (sem ele, as 3; SECONDS tem granularidade de 1 s, por isso 2 e não 1)" || bad "orçamento de segundos: sem=$n_slow com=$(wnd_calls)"
reset; for i in a b c; do chk wa-$i 10; done
T_SECS=0 pass "$(echo "$L5" | jq -c '.[0:3]')" >/dev/null; [ "$(wnd_calls)" = 0 ] && ok "PILOT_WA_NODE_PASS_SECS=0: nenhuma sonda (0 segundos de orçamento)" || bad "SECS=0 sondou"
# dispatch halted
reset; chk wa-n1 0; echo 0 > "$WORK/d1.rc.wa-n1"
T_STOP=1 pass "$S3" >/dev/null; [ "$(wnd_calls)" = 0 ] && [ "$(d1)" = "-" ] && ok "fase de despacho já parada (_pilot_dispatch_should_stop): nem sonda nem despacha" || bad "passada correu com o despacho parado"
# Dolt saturado: a sonda (leitura) corre, mas nenhuma escrita (dispatch_one) começa
reset; chk wa-n1 0; echo 0 > "$WORK/d1.rc.wa-n1"
T_DOLT=1 pass "$S3" >/dev/null; [ "$(d1)" = "-" ] && [ "$(wnd_calls)" -ge 1 ] && ok "Dolt saturado agora (_dolt_saturated): sondou, mas NÃO despachou" || bad "despachou com o Dolt saturado: $(d1)"
jq -e 'select(.event=="wa-node-pass-summary" and .stopped=="dolt-saturated" and .kept==0)' "$PLOG" >/dev/null 2>&1 && ok "resumo: stopped=dolt-saturated" || bad "resumo do Dolt saturado: $(tail -1 "$PLOG" 2>/dev/null | cut -c1-300)"
reset; chk wa-n1 0; echo 0 > "$WORK/d1.rc.wa-n1"
r=$(PILOT_DOLT_SATURATED_AT_START=1 pass "$S3"); [ "$(d1)" = "-" ] && ok "Dolt saturado NO INÍCIO da varredura: não despacha" || bad "despachou com PILOT_DOLT_SATURATED_AT_START=1: $(d1)"
reset; chk wa-n1 0; echo 0 > "$WORK/d1.rc.wa-n1"
r=$(PILOT_DOLT_SATURATED_AT_START=0 pass "$S3"); [ "$(d1)" = "wa-n1 small feature pass=1;" ] && ok "Dolt são (START=0, _dolt_saturated=1): despacha" || bad "Dolt são não despachou: $(d1)"
# pista cheia
reset; chk wa-n1 0; echo 0 > "$WORK/d1.rc.wa-n1"
T_SLOTS_SMALL=0 pass "$S3" >/dev/null; [ "$(d1)" = "-" ] && ok "pista sem vaga (0): a passada on não despacha nela" || bad "despachou em pista cheia: $(d1)"
# filtros de entrada: nada disso é sondado
reset; chk wa-x 0
MIX="[$(jb wa-own U1 - x mila-wa),$(jb ps-p U1 - x),$(jb wa-rt U1 mila-wa x),$(jb wa-vt U1 - x,node:never),$(jb wa-mn U1 - x,node:mini)]"
pass "$MIX" >/dev/null; [ "$(wnd_calls)" = 0 ] && ok "com dono, ps-*, rota de crew, veto, node:mini: 0 sondas" || bad "sondou o que não podia: $(wnd_calls)"
reset; chk wa-l1 0; chk wa-l2 0
r=$(T_ROUTE=label pass "[$(jb wa-l1 U1 wa-worker x),$(jb wa-l2 U1 wa-worker x,node:ok)]" "[]"); [ "$(wnd_calls)" = 1 ] && grep -q 'wa-l2' "$WORK/wnd.calls" && ok "modo label: só a que tem node:ok é sondada" || bad "modo label sondou a errada: $(tr '\n' ' ' < "$WORK/wnd.calls")"
reset; chk wa-l2 0 ; echo text > "$WORK/chk.wa-l2.basis"; echo 0 > "$WORK/d1.rc.wa-l2"
T_ROUTE=label pass "[$(jb wa-l2 U1 wa-worker x,node:ok)]" >/dev/null; [ "$(d1)" = "-" ] && ok "modo label com veredito node por base 'text' (não pela etiqueta): não tenta — o apply recusaria por base" || bad "modo label tentou com base text: $(d1)"
# pista big e ordem small → big; o que ficou na big sai da big
reset; chk wa-b1 0; echo 0 > "$WORK/d1.rc.wa-b1"
r=$(pass "[]" "[$(jb wa-b1 U1 wa-worker x)]"); [ "$r" = "S= B= SS=5 BS=4 D=1 C=0/0 PASSFLAG=0" ] && [ "$(d1)" = "wa-b1 big feature pass=1;" ] && ok "pista big: a bead ficou no nó, sai da pista big e consome a vaga da big — $r" || bad "pista big: $r / $(d1)"
# pista ilegível
reset; r=$(pass "isto não é json"); case "$r" in *"D=0"*) ok "pista ilegível: a passada não faz nada (e não derruba)" ;; *) bad "pista ilegível: $r" ;; esac
# DRY_RUN
reset; chk wa-n1 0; T_DRY=1 pass "$S3" >/dev/null; [ "$(wnd_calls)" = 0 ] && ok "DRY_RUN: a passada não corre" || bad "DRY_RUN sondou"

# ga-2hd02v.3.9 — a passada na varredura SÓ-NÓ do disk floor (_PILOT_NODE_ONLY=1). Medido 22/10 07:29: o log dizia 'INERTE ... passada só-nó=1' e a bead node:ok carimbada wa-worker nunca ia ao Hetzner.
reset; chk wa-m1 10; chk wa-n1 0; chk wa-n2 0; echo 0 > "$WORK/d1.rc.wa-n1"
r=$(T_NODE_ONLY=1 pass "$S3")
[ "$r" = "S=wa-m1,wa-n2 B= SS=4 BS=5 D=1 C=2/0 PASSFLAG=0" ] && [ "$(d1)" = "wa-n1 small feature pass=1;" ] && ok "só-nó: a bead carimbada com veredito node é entregue a dispatch_one com a bandeira, sai da pista e consome a vaga — $r" || bad "só-nó, on: $r / d1=$(d1)"
grep -q 'passada de WA no nó (modo=on)' "$WORK/lines" 2>/dev/null && ! grep -q 'INERTE' "$WORK/lines" 2>/dev/null && ok "só-nó: o log diz 'passada de WA no nó (modo=on)' e NÃO diz INERTE (o critério de pronto do ga-2hd02v.3.9)" || bad "log da só-nó: $(cut -c1-200 "$WORK/lines" 2>/dev/null | tr '\n' '|')"
# nada é escrito em bead que o nó não levaria: veredito mini/unknown/timeout/erro → zero bd, zero dispatch_one (o disco do mini está baixo)
reset; chk wa-m1 10; chk wa-n2 11; chk wa-x 124; chk wa-y 99
r=$(T_NODE_ONLY=1 pass "[$(jb wa-m1 U1 wa-worker x),$(jb wa-n2 U1 wa-worker x),$(jb wa-x U1 wa-worker x),$(jb wa-y U1 wa-worker x)]")
[ "$(d1)" = "-" ] && [ ! -f "$WORK/bd.calls" ] && ok "só-nó: veredito mini/unknown/timeout/erro → NENHUMA chamada ao bd e dispatch_one nunca chamado (4 sondas, 0 escritas)" || bad "só-nó escreveu em bead que o nó não levaria (d1=$(d1) bd=$(tr '\n' '|' < "$WORK/bd.calls" 2>/dev/null))"
[ "$(wnd_calls)" = 4 ] && ok "só-nó: as 4 candidatas foram sondadas só com 'check' (leitura)" || bad "só-nó, sondas: $(wnd_calls)"
# modo label: node por texto não é o que o apply levaria → não chega a dispatch_one, mesmo na só-nó
reset; chk wa-l2 0; echo text > "$WORK/chk.wa-l2.basis"; echo 0 > "$WORK/d1.rc.wa-l2"
T_NODE_ONLY=1 T_ROUTE=label pass "[$(jb wa-l2 U1 wa-worker x,node:ok)]" >/dev/null; [ "$(d1)" = "-" ] && [ ! -f "$WORK/bd.calls" ] && ok "só-nó + label com veredito node por base 'text': não tenta e não escreve" || bad "só-nó + label tentou com base text: d1=$(d1)"
reset; chk wa-l2 0; echo label > "$WORK/chk.wa-l2.basis"; echo 0 > "$WORK/d1.rc.wa-l2"
T_NODE_ONLY=1 T_ROUTE=label pass "[$(jb wa-l2 U1 wa-worker x,node:ok)]" >/dev/null; [ "$(d1)" = "wa-l2 small feature pass=1;" ] && ok "só-nó + label com node:ok e base 'label': entrega (a bead node:ok carimbada wa-worker do critério de pronto)" || bad "só-nó + label não entregou: d1=$(d1)"
# Dolt saturado e despacho parado valem também na só-nó
reset; chk wa-n1 0; echo 0 > "$WORK/d1.rc.wa-n1"
T_NODE_ONLY=1 T_DOLT=1 pass "$S3" >/dev/null; [ "$(d1)" = "-" ] && ok "só-nó + Dolt saturado: sondou, não despachou" || bad "só-nó despachou com o Dolt saturado: $(d1)"
reset; chk wa-n1 0; echo 0 > "$WORK/d1.rc.wa-n1"
T_NODE_ONLY=1 T_STOP=1 pass "$S3" >/dev/null; [ "$(wnd_calls)" = 0 ] && [ "$(d1)" = "-" ] && ok "só-nó + despacho parado: nem sonda nem despacha" || bad "só-nó correu com o despacho parado"
# nó cheio (apply rc 12) na só-nó: o custo é UMA tentativa por varredura — a passada para na 1ª e não memoriza a bead
reset; chk wa-n1 0; chk wa-n2 0; echo 1 > "$WORK/d1.rc.wa-n1"; echo 12 > "$WORK/d1.apply.wa-n1"
T_NODE_ONLY=1 pass "$S3" >/dev/null
[ "$(d1)" = "wa-n1 small feature pass=1;" ] && ! grep -q 'wa-n1' "$MEMO" 2>/dev/null && ok "só-nó + nó cheio (rc 12): UMA tentativa por varredura (n2 nem é tentada) e a bead não é memorizada" || bad "só-nó + rc 12: d1=$(d1) memo=$(memo_of)"

echo "── (6b) ga-2hd02v.3.16: o waiter P0/P1 da cessão e a vaga do nó"
# Medido 30/10 00:2x (Mayor): "priority yield: 176 P2+ ceded to P1 wa-j6r97f (wa-worker 2/2)" e o Hetzner ocioso. A cessão (ga-5fn5p3) protege a RAM do MINI; a vaga do NÓ não é a que o waiter espera (a passada já corre ANTES das pistas
# e dispensa o yield — ga-2hd02v.9). O que sobra, e é o que esta seção prova: (a) a P2+ com veredito node vai ao nó mesmo com um P1 esperando o mini, e o log conta quantas foram; (b) o PRÓPRIO waiter, se o nó o quer, passa à frente
# das P2+ mesmo quando está na outra pista (a passada anda small→big, e as 1–3 vagas por varredura iam para as P2+ da small antes de o waiter ser olhado); (c) o waiter SEM veredito legível (unknown/timeout/erro, sondado agora ou
# memorizado) segura a P2+ — "nunca solta P2 ao nó num palpite sobre a P1" — e nada mais: P0/P1 que não é o waiter, classe ilegível, waiter fora do nó, sem waiter e a chave PILOT_WA_NODE_PASS_HOLD=0 não seguram.
jbp() { local p="$1"; shift; jb "$@" | jq -c --argjson p "$p" '.priority=$p'; }
W1="$(jbp 1 wa-w1 U1 wa-worker story:approved)"; Q1="$(jbp 1 wa-q1 U1 wa-worker story:approved)"
P2A="$(jbp 2 wa-p2a U1 wa-worker story:approved)"; P2B="$(jbp 2 wa-p2b U1 wa-worker story:approved)"
setok() { local i; for i in "$@"; do echo 0 > "$WORK/d1.rc.$i"; done; }
summ() { jq -c 'select(.event=="wa-node-pass-summary")' "$PLOG" 2>/dev/null | tail -1; }
# (a) P1 espera o mini (veredito mini), P2 tem veredito node e há vaga: a P2 vai ao nó — e o resumo conta a P2+ que foi apesar da cessão
reset; chk wa-w1 10; chk wa-p2a 0; setok wa-p2a
T_WAIT=wa-w1 pass "[$W1,$P2A]" >/dev/null
[ "$(d1)" = "wa-p2a small feature pass=1;" ] && ok "waiter P1 com veredito mini + P2 com veredito node + vaga: a P2 vai ao nó (a vaga do nó não é a que o waiter espera)" || bad "P2 não foi ao nó com o waiter em mini: $(d1)"
summ | jq -e '.p2_to_node==1 and .held==0' >/dev/null 2>&1 && ok "resumo: p2_to_node=1 held=0 (quantas P2+ foram ao nó com um P0/P1 esperando)" || bad "resumo sem p2_to_node: $(summ | cut -c1-300)"
grep -q 'P2+ ao nó com P0/P1 esperando=1' "$WORK/lines" 2>/dev/null && ok "o log da varredura diz 'P2+ ao nó com P0/P1 esperando=1'" || bad "log sem a contagem de P2+ ao nó: $(grep 'passada de WA' "$WORK/lines" 2>/dev/null | cut -c1-400)"
# (b) o waiter está na pista big e as P2 na small; UMA vaga: o waiter (veredito node) fica com ela
reset; chk wa-w1 0; chk wa-p2a 0; chk wa-p2b 0; setok wa-w1 wa-p2a wa-p2b
T_WAIT=wa-w1 pass "[$P2A,$P2B]" "[$W1]" >/dev/null
[ "$(d1)" = "wa-w1 big feature pass=1;" ] && ok "waiter na pista big, P2s na small, 1 vaga: o waiter (veredito node) vai ao nó PRIMEIRO" || bad "o waiter perdeu a vaga para as P2+ da outra pista: $(d1)"
reset; chk wa-w1 0; chk wa-p2a 0; chk wa-p2b 0; setok wa-w1 wa-p2a wa-p2b
T_WAIT=wa-w1 T_SPAWN=pilot T_SLOTS=3 pass "[$P2A,$P2B]" "[$W1]" >/dev/null
[ "$(d1)" = "wa-w1 big feature pass=1;wa-p2a small feature pass=1;wa-p2b small feature pass=1;" ] && ok "com 3 vagas: o waiter primeiro e as duas P2 depois (a ordem das pistas só muda para o waiter)" || bad "ordem com 3 vagas: $(d1)"
reset; chk wa-w1 0; chk wa-p2a 0; setok wa-w1 wa-p2a
pass "[$P2A]" "[$P2B]" >/dev/null
[ "$(d1)" = "wa-p2a small feature pass=1;" ] && ok "SEM waiter, MESMA classe (P2 na small, P2 na big), 1 vaga: a ordem de sempre, small antes de big (ga-7xd8g8f: a classe manda primeiro, a pista só desempata dentro dela)" || bad "sem waiter, mesma classe, a ordem das pistas mudou: $(d1)"
reset; chk wa-w1 0; chk wa-p2a 0; setok wa-w1 wa-p2a
T_WAIT=wa-w1 pass "[$W1,$P2A]" >/dev/null
[ "$(d1)" = "wa-w1 small feature pass=1;" ] && ok "waiter e P2 na MESMA pista, 1 vaga: o waiter (P1, antes na ordem) fica com ela" || bad "waiter na mesma pista: $(d1)"
# (c) waiter SEM veredito legível segura a P2+ com veredito node: nada vai ao nó, ninguém escreve em bead, a P2+ não vira memória
for rc in 11 124 99; do
  reset; chk wa-w1 $rc; chk wa-p2a 0; setok wa-p2a
  T_WAIT=wa-w1 pass "[$W1,$P2A]" >/dev/null
  [ "$(d1)" = "-" ] && [ ! -f "$WORK/bd.calls" ] && ok "waiter com sonda rc $rc (unknown/timeout/erro): a P2 com veredito node NÃO vai ao nó e nada é escrito em bead" || bad "P2 foi ao nó com o waiter rc $rc ilegível: d1=$(d1)"
  summ | jq -e '.held==1 and .p2_to_node==0 and .kept==0' >/dev/null 2>&1 && ok "waiter rc $rc: resumo held=1 p2_to_node=0 kept=0" || bad "resumo do waiter rc $rc: $(summ | cut -c1-300)"
done
! grep -q 'wa-p2a' "$MEMO" 2>/dev/null && ok "a P2 segurada não entra na memória (o node não se memoriza: é sondada de novo quando o waiter tiver veredito)" || bad "a P2 segurada foi memorizada: $(memo_of)"
reset; ( eval "$PRELUDE"; _pilot_wa_node_pass_memo_put wa-w1 U1 unknown ) >/dev/null 2>&1; chk wa-p2a 0; setok wa-p2a
T_WAIT=wa-w1 pass "[$W1,$P2A]" >/dev/null
[ "$(d1)" = "-" ] && [ "$(wnd_calls)" = 1 ] && grep -q 'wa-p2a' "$WORK/wnd.calls" && ok "waiter JÁ memorizado como unknown (nenhuma sonda dele): segura do mesmo jeito — só a P2 foi sondada" || bad "waiter memorizado unknown: d1=$(d1) sondas=$(wnd_calls)"
# o memo_hit só devolve mini|unknown|released|sampled (outro valor tem TTL 0 e nem acerta): o `*` do caso é a rede de um valor NOVO — segura, nunca libera a P2+ num palpite sobre o waiter
reset; chk wa-p2a 0; setok wa-p2a
SJ="[$W1,$P2A]" T_WAIT=wa-w1 run_t 'SMALL_CANDIDATES="$SJ"; BIG_CANDIDATES="[]"; SMALL_COUNT=2; BIG_COUNT=0
  _pilot_wa_node_pass_memo_hit() { case "$1" in wa-w1) _PWP_MEMO_V=zzz-novo; return 0 ;; *) return 1 ;; esac; }
  _pilot_wa_node_pass; echo done' >/dev/null
[ "$(d1)" = "-" ] && [ "$(wnd_calls)" = 1 ] && ok "memo_hit devolvendo um valor que a passada não conhece (waiter): segura (a P2 com veredito node não vai)" || bad "valor novo do memo_hit não segurou: d1=$(d1) sondas=$(wnd_calls)"
# o que NÃO segura
reset; ( eval "$PRELUDE"; _pilot_wa_node_pass_memo_put wa-w1 U1 mini ) >/dev/null 2>&1; chk wa-p2a 0; setok wa-p2a
T_WAIT=wa-w1 pass "[$W1,$P2A]" >/dev/null; [ "$(d1)" = "wa-p2a small feature pass=1;" ] && ok "waiter memorizado como mini: não segura" || bad "waiter mini memorizado segurou: $(d1)"
reset; W1V="$(jbp 1 wa-w1 U1 wa-worker story:approved,node:never)"; chk wa-p2a 0; setok wa-p2a
T_WAIT=wa-w1 pass "[$W1V,$P2A]" >/dev/null; [ "$(d1)" = "wa-p2a small feature pass=1;" ] && ok "waiter com rótulo de veto (nunca irá ao nó): não segura" || bad "waiter vetado segurou: $(d1)"
reset; W1O="$(jbp 1 wa-w1 U1 wa-worker story:approved mila-wa)"; chk wa-p2a 0; setok wa-p2a
T_WAIT=wa-w1 pass "[$W1O,$P2A]" >/dev/null; [ "$(d1)" = "wa-p2a small feature pass=1;" ] && ok "waiter com dono (a passada nem o sonda): não segura" || bad "waiter com dono segurou: $(d1)"
reset; chk wa-w1 11; chk wa-p2a 0; setok wa-p2a
T_WAIT=ps-zz pass "[$W1,$P2A]" >/dev/null; [ "$(d1)" = "wa-p2a small feature pass=1;" ] && ok "waiter que NÃO está nas pistas de WA: não segura" || bad "waiter fora da passada segurou: $(d1)"
# a lista das pistas mistura beads de todos os rigs: o waiter ps-*/ga-* está NELA, mas a passada só itera wa-* e nunca o veria — ficaria "unseen" e seguraria toda P2+ para sempre
for NW in ps-zz ga-zz; do
  reset; chk wa-w1 11; chk wa-p2a 0; setok wa-p2a; NWB="$(jbp 1 $NW U1 - story:approved)"
  T_WAIT=$NW pass "[$NWB,$W1,$P2A]" "[]" >/dev/null; [ "$(d1)" = "wa-p2a small feature pass=1;" ] && ok "waiter $NW ESTÁ na pista (bead de outro rig): o nó não o ajuda, não segura — senão ficaria 'unseen' para sempre" || bad "waiter $NW (outro rig) na pista segurou a P2: $(d1)"
done
# a pista do waiter sem vaga de despacho: ele não pode ir ao nó nesta varredura, então não segura as P2+ da outra pista
reset; chk wa-w1 0; chk wa-p2a 0; setok wa-w1 wa-p2a
T_WAIT=wa-w1 T_SLOTS_BIG=0 pass "[$P2A]" "[$W1]" >/dev/null; [ "$(d1)" = "wa-p2a small feature pass=1;" ] && ok "waiter na pista big SEM vaga de despacho: não vai ao nó nesta varredura e por isso não segura a P2 da small" || bad "waiter sem vaga de pista segurou a P2: $(d1)"
reset; chk wa-w1 11; chk wa-p2a 0; setok wa-p2a
pass "[$W1,$P2A]" >/dev/null; [ "$(d1)" = "wa-p2a small feature pass=1;" ] && ok "sem waiter (a cessão ociosa): P1 unknown não segura P2 — o comportamento de sempre" || bad "sem waiter segurou: $(d1)"
reset; chk wa-w1 11; chk wa-q1 0; setok wa-q1
T_WAIT=wa-w1 pass "[$W1,$Q1]" >/dev/null; [ "$(d1)" = "wa-q1 small feature pass=1;" ] && ok "outro P1 (não é o waiter) com veredito node: nunca é segurado — só P2+ cede" || bad "P1 não-waiter foi segurado: $(d1)"
reset; chk wa-w1 11; chk wa-p2a 0; setok wa-p2a; P9="$(jbp 9 wa-p2a U1 wa-worker story:approved)"
T_WAIT=wa-w1 pass "[$W1,$P9]" >/dev/null; [ "$(d1)" = "wa-p2a small feature pass=1;" ] && ok "prioridade ilegível (classe 5): não segura — 'não sei a classe' nunca segura trabalho (a regra do yield)" || bad "classe ilegível segurou: $(d1)"
summ | jq -e '.class_blind==1 and .held==0' >/dev/null 2>&1 && ok "…e a classe ilegível é CONTADA (class_blind=1, held=0): o fail-open não é silencioso" || bad "classe ilegível não foi contada: $(summ | cut -c1-300)"
grep -q 'classe de prioridade ILEGÍVEL' "$WORK/lines" 2>/dev/null && ok "…e AVISADA no log (WARN com a causa)" || bad "classe ilegível sem aviso: $(cut -c1-160 "$WORK/lines" 2>/dev/null | tr '\n' '|')"
reset; chk wa-w1 10; chk wa-p2a 0; setok wa-p2a
T_WAIT=wa-w1 pass "[$W1,$P9]" >/dev/null; summ | jq -e '.class_blind==0' >/dev/null 2>&1 && ok "classe ilegível com o waiter COM veredito (mini): nada a contar (class_blind=0) — só conta quando a retenção valeria" || bad "contou classe ilegível sem retenção: $(summ | cut -c1-300)"
reset; chk wa-w1 11; chk wa-p2a 0; setok wa-p2a
PILOT_WA_NODE_PASS_HOLD=0 T_WAIT=wa-w1 pass "[$W1,$P2A]" >/dev/null; [ "$(d1)" = "wa-p2a small feature pass=1;" ] && ok "PILOT_WA_NODE_PASS_HOLD=0 desliga a retenção (o comportamento anterior)" || bad "HOLD=0 não desligou: $(d1)"
reset; chk wa-w1 11; chk wa-p2a 0; setok wa-p2a
PILOT_WA_NODE_PASS_HOLD=zzz T_WAIT=wa-w1 pass "[$W1,$P2A]" >/dev/null; [ "$(d1)" = "-" ] && ok "PILOT_WA_NODE_PASS_HOLD com valor ilegível: vale o padrão (ligada) — só '0' desliga" || bad "valor ilegível desligou a retenção: $(d1)"
# o waiter quer o nó, mas o nó está cheio (apply rc 12): a passada para como sempre — a P2 não passa na frente
reset; chk wa-w1 0; chk wa-p2a 0; echo 1 > "$WORK/d1.rc.wa-w1"; echo 12 > "$WORK/d1.apply.wa-w1"; setok wa-p2a
T_WAIT=wa-w1 T_SPAWN=pilot T_SLOTS=3 pass "[$W1,$P2A]" >/dev/null; [ "$(d1)" = "wa-w1 small feature pass=1;" ] && ok "waiter com veredito node e nó cheio (rc 12): a passada para, a P2 nem é tentada" || bad "P2 passou na frente do waiter com o nó cheio: $(d1)"
# pista ilegível COM waiter: não sei onde ele está (talvez na pista que não leio) — o estado inerte é segurar, nunca "sem waiter"; a pista legível ainda é percorrida (e sem waiter, a ilegível não segura nada)
reset; chk wa-p2a 0; setok wa-p2a
T_WAIT=wa-w1 pass "isto não é json" "[$P2A]" >/dev/null; [ "$(d1)" = "-" ] && ok "pista small ilegível + waiter conhecido: a P2 da big NÃO vai ao nó (não sei onde o waiter está)" || bad "pista ilegível com waiter não segurou: $(d1)"
reset; chk wa-p2a 0; setok wa-p2a
pass "isto não é json" "[$P2A]" >/dev/null; [ "$(d1)" = "wa-p2a big feature pass=1;" ] && ok "pista small ilegível SEM waiter: a big é percorrida como sempre" || bad "pista ilegível sem waiter: $(d1)"

# os ajudantes sozinhos
wlane() { SJ="$1" BJ="$2" run_t 'SMALL_CANDIDATES="$SJ"; BIG_CANDIDATES="$BJ"; x=0; o=$(_pilot_wa_node_pass_waiter_lane) || x=$?; echo "rc=$x out=[$o]"'; }
r=$(T_WAIT=wa-w1 wlane "[$P2A]" "[$W1]");        [ "$r" = "rc=0 out=[big]" ]   && ok "pista do waiter: big" || bad "waiter_lane big: $r"
r=$(T_WAIT=wa-w1 wlane "[$W1]" "[$P2A]");        [ "$r" = "rc=0 out=[small]" ] && ok "pista do waiter: small" || bad "waiter_lane small: $r"
r=$(T_WAIT=wa-w1 wlane "[$P2A]" "[]");           [ "$r" = "rc=0 out=[none]" ]  && ok "waiter em nenhuma pista: none" || bad "waiter_lane none: $r"
r=$(T_WAIT= wlane "[$W1]" "[]");                 [ "$r" = "rc=0 out=[none]" ]  && ok "sem waiter: none" || bad "waiter_lane sem waiter: $r"
r=$(T_WAIT=ps-zz wlane "[$(jbp 1 ps-zz U1 - x)]" "[]"); [ "$r" = "rc=0 out=[none]" ] && ok "waiter que não é wa-*: none, mesmo estando na pista" || bad "waiter_lane ps: $r"
r=$(T_WAIT=wa-w1 wlane "isto não é json" "[]");  [ "$r" = "rc=1 out=[]" ]      && ok "pista ilegível: rc 1 e NADA impresso (nunca 'none')" || bad "waiter_lane ilegível: $r"
r=$(T_WAIT=wa-w1 wlane "[]" "isto não é json");  [ "$r" = "rc=1 out=[]" ]      && ok "pista big ilegível: rc 1 também" || bad "waiter_lane big ilegível: $r"
hold() { run_t "x=0; _pilot_wa_node_pass_hold_for '$1' '$2' || x=\$?; echo \"rc=\$x\""; }
r=$(T_WAIT=wa-w1 hold "$P2A" blind);  [ "$r" = "rc=0" ] && ok "hold_for: P2 + waiter blind → segura" || bad "hold_for P2/blind: $r"
r=$(T_WAIT=wa-w1 hold "$P2A" unseen); [ "$r" = "rc=0" ] && ok "hold_for: P2 + waiter unseen → segura" || bad "hold_for P2/unseen: $r"
for v in node out ""; do r=$(T_WAIT=wa-w1 hold "$P2A" "$v"); [ "$r" = "rc=1" ] && ok "hold_for: P2 + waiter '$v' → não segura" || bad "hold_for P2/'$v': $r"; done
r=$(T_WAIT=wa-w1 hold "$Q1" blind);   [ "$r" = "rc=1" ] && ok "hold_for: P1 nunca é segurado" || bad "hold_for P1: $r"
r=$(T_WAIT= hold "$P2A" blind);       [ "$r" = "rc=1" ] && ok "hold_for: sem waiter → não segura" || bad "hold_for sem waiter: $r"
P9B="$(jbp 9 wa-p9 U1 wa-worker x)"
r=$(T_WAIT=wa-w1 hold "$P9B" blind);  [ "$r" = "rc=2" ] && ok "hold_for: classe ilegível + waiter blind → rc 2 (não segura, e quem chama CONTA)" || bad "hold_for classe ilegível/blind: $r"
r=$(T_WAIT=wa-w1 hold "$P9B" unseen); [ "$r" = "rc=2" ] && ok "hold_for: classe ilegível + waiter unseen → rc 2" || bad "hold_for classe ilegível/unseen: $r"
r=$(T_WAIT=wa-w1 hold "$P9B" out);    [ "$r" = "rc=1" ] && ok "hold_for: classe ilegível mas o waiter tem veredito → rc 1 (a retenção nem valeria: nada a contar)" || bad "hold_for classe ilegível/out: $r"
r=$(T_WAIT=wa-w1 hold "" blind);      [ "$r" = "rc=2" ] && ok "hold_for: bead ilegível/vazia + waiter blind → rc 2, nunca 0" || bad "hold_for bead vazia: $r"

echo "── (6c) ga-2hd02v.3.16 (gate 1): o waiter em TRÊS estados — 'não se sabe' segura a P2+, só o motivo DEFINITIVO a solta"
# O gate reprovou a 1ª entrega (root-class error-vs-empty): "não consegui saber se o waiter vai ao nó" virava _pw_wv=out e SOLTAVA a P2+ — o palpite sobre o P1 que a mudança existe para tirar. Dois caminhos reproduzidos pelo revisor:
# (1a) o pré-filtro do waiter falha por motivo ILEGÍVEL (unreadable, refusal-unknown) e não por motivo definitivo (dono, veto, rota alheia, node:mini, recusa do pool); (1b) o waiter tem veredito node, o dispatch_one falha e o apply
# sai com rc 11 (unknown) ou nem chega ao apply — o resto DESTA passada seguia com wv=node. Mais um irmão da mesma classe: a memória `released` (tentativa anterior que nunca chegou a veredito) era lida como "não vai ao nó".
# (1a) pré-filtro do waiter ilegível: a recusa do probe do pool não se lê SÓ para o waiter (a P2 é lida normalmente) — nada vai ao nó, nada é escrito em bead, e o resumo diz blind (não "out")
reset; chk wa-p2a 0; setok wa-p2a
T_REFUSAL=FAIL T_REFUSAL_ID=wa-w1 T_WAIT=wa-w1 pass "[$W1,$P2A]" >/dev/null
[ "$(d1)" = "-" ] && [ ! -f "$WORK/bd.calls" ] && ok "(1a) waiter com a recusa do pool ilegível (refusal-unknown): a P2 com veredito node NÃO vai ao nó e nada é escrito em bead" || bad "(1a) P2 tomou a vaga do nó com a recusa do waiter ilegível: d1=$(d1)"
summ | jq -e '.held==1 and .p2_to_node==0 and .waiter_verdict=="blind" and .skipped["refusal-unknown"]==1' >/dev/null 2>&1 && ok "(1a) resumo: held=1 p2_to_node=0 waiter_verdict=blind (o sinal de que ninguém sabia NÃO some) e skipped.refusal-unknown=1" || bad "(1a) resumo do waiter refusal-unknown: $(summ | cut -c1-300)"
[ "$(wnd_calls)" = 1 ] && grep -q 'wa-p2a' "$WORK/wnd.calls" && ok "(1a) o waiter nem foi sondado (o pré-filtro o parou); só a P2 foi" || bad "(1a) sondas: $(wnd_calls)"
WSP="$(jbp 1 'wa-w x' U1 wa-worker story:approved)"
reset; chk wa-p2a 0; setok wa-p2a
T_WAIT='wa-w x' pass "[$WSP,$P2A]" >/dev/null
[ "$(d1)" = "-" ] && ok "(1a) waiter com id fora de [A-Za-z0-9._-] (unreadable): a P2 NÃO vai ao nó" || bad "(1a) waiter unreadable soltou a P2: d1=$(d1)"
summ | jq -e '.held==1 and .waiter_verdict=="blind" and .skipped.unreadable==1' >/dev/null 2>&1 && ok "(1a) resumo: waiter_verdict=blind e skipped.unreadable=1" || bad "(1a) resumo do waiter unreadable: $(summ | cut -c1-300)"
# o que continua DEFINITIVO e solta a P2+: a recusa do pool que se LEU (refused:*) — o nó também não o levaria
reset; chk wa-p2a 0; setok wa-p2a
T_REFUSAL=label:story:refino-escalado T_REFUSAL_ID=wa-w1 T_WAIT=wa-w1 pass "[$W1,$P2A]" >/dev/null
[ "$(d1)" = "wa-p2a small feature pass=1;" ] && ok "(1a) waiter recusado pelo pool (refused, lido): não vai ao nó e não segura a P2" || bad "(1a) waiter refused segurou a P2: d1=$(d1)"
summ | jq -e '.held==0 and .p2_to_node==1 and .waiter_verdict=="out" and .skipped.refused==1' >/dev/null 2>&1 && ok "(1a) resumo: waiter_verdict=out held=0 p2_to_node=1 skipped.refused=1" || bad "(1a) resumo do waiter refused: $(summ | cut -c1-300)"
# a tabela do motivo do pré-filtro → veredito do waiter: SÓ o definitivo é out; ilegível, vazio e motivo que ninguém conhece são blind (um motivo NOVO nunca solta a P2+ por omissão)
whyv() { WHY="$1" run_t 'echo "[$(_pilot_wa_node_pass_why_verdict "$WHY")]"'; }
for w in not-wa has-owner no-node-ok node:mini routed:mila-wa routed:wa-worker-remote veto:node:never veto:exec:manual refused:label:story:refino-escalado; do
  [ "$(whyv "$w")" = "[out]" ] && ok "motivo '$w' (definitivo): o waiter é out" || bad "motivo '$w' deveria ser out: $(whyv "$w")"
done
for w in unreadable refusal-unknown "" zzz-novo; do
  [ "$(whyv "$w")" = "[blind]" ] && ok "motivo '$w' (não se sabe / desconhecido): o waiter é blind" || bad "motivo '$w' deveria ser blind: $(whyv "$w")"
done
# (1b) o waiter tem veredito node, o dispatch_one falha: o que o apply disse manda no resto DA MESMA passada. rc 11 e 'nada chegou ao apply' = não se sabe (segura); rc 10 = o apply disse mini (solta)
reset; chk wa-w1 0; chk wa-p2a 0; echo 1 > "$WORK/d1.rc.wa-w1"; echo 11 > "$WORK/d1.apply.wa-w1"; setok wa-p2a
T_WAIT=wa-w1 T_SPAWN=pilot T_SLOTS=3 pass "[$W1,$P2A]" >/dev/null
[ "$(d1)" = "wa-w1 small feature pass=1;" ] && [ "$(memo_of)" = "wa-w1:unknown," ] && ok "(1b) waiter node + apply rc 11: a P2 NÃO toma a vaga na MESMA passada (e o waiter fica memorizado unknown)" || bad "(1b) apply rc 11: d1=$(d1) memo=$(memo_of)"
summ | jq -e '.held==1 and .p2_to_node==0 and .released==1 and .waiter_verdict=="blind"' >/dev/null 2>&1 && ok "(1b) apply rc 11: resumo held=1 p2_to_node=0 released=1 waiter_verdict=blind (não 'node')" || bad "(1b) resumo do apply rc 11: $(summ | cut -c1-300)"
reset; chk wa-w1 0; chk wa-p2a 0; echo 1 > "$WORK/d1.rc.wa-w1"; setok wa-p2a
T_WAIT=wa-w1 T_SPAWN=pilot T_SLOTS=3 pass "[$W1,$P2A]" >/dev/null
# ga-2hd02v.3.26: o waiter aqui é P1 — a memória «released» (TTL 900 s) só existe para P2+; a P1 é tentada de novo na varredura seguinte (a prova com P2 está em (6f))
[ "$(d1)" = "wa-w1 small feature pass=1;" ] && [ "$(memo_of)" = "-" ] && ok "(1b) waiter P1 node + nada chegou ao apply: a P2 NÃO toma a vaga na mesma passada e a P1 NÃO fica memorizada released" || bad "(1b) sem apply: d1=$(d1) memo=$(memo_of)"
summ | jq -e '.held==1 and .p2_to_node==0 and .released==1 and .waiter_verdict=="blind"' >/dev/null 2>&1 && ok "(1b) sem apply: resumo held=1 p2_to_node=0 waiter_verdict=blind" || bad "(1b) resumo sem apply: $(summ | cut -c1-300)"
reset; chk wa-w1 0; chk wa-p2a 0; echo 1 > "$WORK/d1.rc.wa-w1"; echo 7 > "$WORK/d1.apply.wa-w1"; setok wa-p2a
T_WAIT=wa-w1 T_SPAWN=pilot T_SLOTS=3 pass "[$W1,$P2A]" >/dev/null
[ "$(d1)" = "wa-w1 small feature pass=1;" ] && summ | jq -e '.waiter_verdict=="blind" and .stopped=="hook-held" and .p2_to_node==0' >/dev/null 2>&1 && ok "(1b) apply com outro rc (a escrita pode ter acontecido): a passada para e o resumo diz blind, não 'node'" || bad "(1b) apply rc 7: d1=$(d1) $(summ | cut -c1-300)"
reset; chk wa-w1 0; chk wa-p2a 0; echo 1 > "$WORK/d1.rc.wa-w1"; echo 10 > "$WORK/d1.apply.wa-w1"; setok wa-p2a
T_WAIT=wa-w1 T_SPAWN=pilot T_SLOTS=3 pass "[$W1,$P2A]" >/dev/null
[ "$(d1)" = "wa-w1 small feature pass=1;wa-p2a small feature pass=1;" ] && [ "$(memo_of)" = "wa-w1:mini," ] && ok "(1b) waiter node + apply rc 10 (o apply DISSE mini: definitivo): a P2 vai ao nó na mesma passada" || bad "(1b) apply rc 10: d1=$(d1) memo=$(memo_of)"
summ | jq -e '.held==0 and .p2_to_node==1 and .waiter_verdict=="out"' >/dev/null 2>&1 && ok "(1b) apply rc 10: resumo held=0 p2_to_node=1 waiter_verdict=out" || bad "(1b) resumo do apply rc 10: $(summ | cut -c1-300)"
# memória do waiter: `released` (tentativa anterior sem veredito) e `sampled` (o shadow mediu node, mas a chave dele é outra) NÃO são "não vai ao nó": seguram. Só `mini` solta (testado acima: "waiter memorizado como mini: não segura").
for mv in released sampled; do
  reset; ( eval "$PRELUDE"; _pilot_wa_node_pass_memo_put wa-w1 U1 "$mv" ) >/dev/null 2>&1; chk wa-p2a 0; setok wa-p2a
  T_WAIT=wa-w1 pass "[$W1,$P2A]" >/dev/null
  [ "$(d1)" = "-" ] && [ "$(wnd_calls)" = 1 ] && ok "(memória) waiter memorizado como $mv (sem veredito de verdade): a P2 NÃO vai ao nó — só ela foi sondada" || bad "(memória) waiter $mv soltou a P2: d1=$(d1) sondas=$(wnd_calls)"
  summ | jq -e '.held==1 and .waiter_verdict=="blind"' >/dev/null 2>&1 && ok "(memória) waiter $mv: resumo held=1 waiter_verdict=blind" || bad "(memória) resumo do waiter $mv: $(summ | cut -c1-300)"
done

echo "── (6d) ga-2hd02v.3.17: o porquê de cada sonda fica no log (uma linha por sonda + a soma no resumo)"
# a passada de 05:39Z sondou 12 e mandou 0 ao nó; o log só dizia "mini 5 · não sei 7". Aqui cada sonda grava veredito, motivos, classes e caminhos; "não li" nunca é "sem motivo".
probe_of() { jq -c --arg b "$1" 'select(.event=="wa-node-pass-probe" and .bead==$b)' "$PLOG" 2>/dev/null | tail -1; }
sumr() { jq -c 'select(.event=="wa-node-pass-summary") | .reasons' "$PLOG" 2>/dev/null | tail -1; }
reset; chk wa-m1 10; echo '["moles:banco-de-dados","caminho-fora-do-filtro:shared/data/x.json"]' > "$WORK/chk.wa-m1.reasons"; echo '["shared/data/x.json"]' > "$WORK/chk.wa-m1.paths"
T_EXEMPT=shadow pass "$S3" >/dev/null
pl=$(probe_of wa-m1)
[ "$(printf '%s' "$pl" | jq -c '[.verdict,.lane,.reasons,.classes,.paths]' 2>/dev/null)" = '["mini","small",["moles:banco-de-dados","caminho-fora-do-filtro:shared/data/x.json"],["caminho-fora-do-filtro","moles"],["shared/data/x.json"]]' ] \
  && ok "mini: a linha da sonda traz veredito, pista, motivos, classes (motivo até o 1º ':') e caminhos" || bad "linha da sonda do mini: '$pl'"
# vazio ([]): o classificador respondeu SEM motivo → reasons [] e a palavra "sem-motivo"; não é null
reset; chk wa-m1 11; echo '[]' > "$WORK/chk.wa-m1.reasons"
T_EXEMPT=shadow pass "$S3" >/dev/null
[ "$(probe_of wa-m1 | jq -c '[.verdict,.reasons,.classes]' 2>/dev/null)" = '["unknown",[],[]]' ] && [ "$(sumr | jq -r '.["unknown:sem-motivo"] // "-"' 2>/dev/null)" = 1 ] \
  && ok "reasons [] (o classificador respondeu sem motivo): a linha guarda [] e o resumo conta 'unknown:sem-motivo'" || bad "reasons []: linha='$(probe_of wa-m1)' resumo='$(sumr)'"
# falhou/ilegível: saída que o jq não lê, ou JSON sem a lista, é null e "ilegivel" — NUNCA "sem-motivo"
reset; chk wa-m1 10; echo 'isto nao e json' > "$WORK/chk.wa-m1.raw"
T_EXEMPT=shadow pass "$S3" >/dev/null
[ "$(probe_of wa-m1 | jq -c '[.verdict,.reasons,.classes,.paths]' 2>/dev/null)" = '["mini",null,null,null]' ] && [ "$(sumr | jq -r '.["mini:ilegivel"] // "-"' 2>/dev/null)" = 1 ] && [ "$(sumr | jq -r '.["mini:sem-motivo"] // "-"' 2>/dev/null)" = "-" ] \
  && ok "rc 10 com saída ilegível: reasons=null e 'mini:ilegivel' no resumo (o veredito mini fica; 'não li' nunca vira 'sem motivo')" || bad "saída ilegível: linha='$(probe_of wa-m1)' resumo='$(sumr)'"
reset; chk wa-m1 11; echo '{"verdict":"unknown","basis":"","reasons":"texto"}' > "$WORK/chk.wa-m1.raw"
T_EXEMPT=shadow pass "$S3" >/dev/null
[ "$(probe_of wa-m1 | jq -c '[.reasons,.classes]' 2>/dev/null)" = '[null,null]' ] && [ "$(sumr | jq -r '.["unknown:ilegivel"] // "-"' 2>/dev/null)" = 1 ] \
  && ok "reasons que não é lista: null e 'unknown:ilegivel'" || bad "reasons que não é lista: linha='$(probe_of wa-m1)' resumo='$(sumr)'"
# ga-2hd02v.3.17 (gate 1): "a leitura FALHOU" é um estado próprio da linha da sonda. O classificador respondeu (veredito e motivos), mas o `info` dele diz o que não conseguiu ler (`caminho-solto-ilegivel:…`,
# `espelho-ilegivel:…`, `teste-derivado-ilegivel:…`) e o veredito pode estar pior do que o certo. `leitura`: lista com as entradas *-ilegivel (até 6 de 80 caracteres) = a leitura falhou; [] = leu tudo;
# null = o `info` não foi lido (sem saída, saída ilegível, sem `info`, `info` que não é lista). Os três nunca se confundem, e o contrato de palavras do resumo (veredito:classe) não muda.
reset; chk wa-m1 10; echo '{"verdict":"mini","basis":"","reasons":["caminho-fora-do-filtro:loose.html"],"paths":["loose.html"],"info":["tela-ao-vivo","caminho-solto-ilegivel:repo-git-rc-128","espelho-ilegivel:espelho-ausente"]}' > "$WORK/chk.wa-m1.raw"
T_EXEMPT=shadow pass "$S3" >/dev/null
[ "$(probe_of wa-m1 | jq -c '[.verdict,.classes,.leitura]' 2>/dev/null)" = '["mini",["caminho-fora-do-filtro"],["caminho-solto-ilegivel:repo-git-rc-128","espelho-ilegivel:espelho-ausente"]]' ] && [ "$(sumr | jq -r '.["mini:caminho-fora-do-filtro"] // "-"' 2>/dev/null)" = 1 ] && [ "$(sumr | jq -r '[keys[] | select(test("ilegivel"))] | length' 2>/dev/null)" = 0 ] \
  && ok "leitura: a linha da sonda guarda só as entradas *-ilegivel do info ('tela-ao-vivo' fica de fora) e o resumo continua com as palavras veredito:classe" || bad "leitura que falhou: linha='$(probe_of wa-m1)' resumo='$(sumr)'"
reset; chk wa-m1 10; echo '{"verdict":"mini","basis":"","reasons":["moles:x"],"paths":[],"info":[]}' > "$WORK/chk.wa-m1.raw"
T_EXEMPT=shadow pass "$S3" >/dev/null
[ "$(probe_of wa-m1 | jq -c '.leitura' 2>/dev/null)" = '[]' ] && ok "leitura: info [] (o classificador leu tudo) fica [] — não é null nem falha" || bad "info []: '$(probe_of wa-m1)'"
reset; chk wa-m1 10; echo '{"verdict":"mini","basis":"","reasons":["moles:x"],"paths":[]}' > "$WORK/chk.wa-m1.raw"
T_EXEMPT=shadow pass "$S3" >/dev/null
[ "$(probe_of wa-m1 | jq -c '[.leitura, .classes]' 2>/dev/null)" = '[null,["moles"]]' ] && ok "leitura: sem info na saída é null (não li o info), sem tocar nas classes" || bad "sem info: '$(probe_of wa-m1)'"
reset; chk wa-m1 11; echo '{"verdict":"unknown","basis":"","reasons":["moles:x"],"paths":[],"info":"caminho-solto-ilegivel:x"}' > "$WORK/chk.wa-m1.raw"
T_EXEMPT=shadow pass "$S3" >/dev/null
[ "$(probe_of wa-m1 | jq -c '.leitura' 2>/dev/null)" = 'null' ] && ok "leitura: info que não é lista é null (texto não vira falha nem leitura limpa)" || bad "info texto: '$(probe_of wa-m1)'"
reset; chk wa-m1 124; chk wa-n1 2
T_EXEMPT=shadow pass "$S3" >/dev/null
[ "$(probe_of wa-m1 | jq -c '.leitura' 2>/dev/null)" = 'null' ] && [ "$(probe_of wa-n1 | jq -c '.leitura' 2>/dev/null)" = 'null' ] && ok "leitura: sem saída do classificador (timeout, error) é null" || bad "sem saída: m1='$(probe_of wa-m1)' n1='$(probe_of wa-n1)'"
long=$(printf 'y%.0s' $(seq 1 100))
reset; chk wa-m1 10; jq -cn --arg long "$long" '{verdict:"mini",basis:"",reasons:["moles:x"],paths:[],info:([range(0;8) | "teste-derivado-ilegivel:\(.)" + $long])}' > "$WORK/chk.wa-m1.raw"
T_EXEMPT=shadow pass "$S3" >/dev/null
[ "$(probe_of wa-m1 | jq -c '[(.leitura|length), (.leitura|map(length)|max), (.leitura[0]|startswith("teste-derivado-ilegivel:0"))]' 2>/dev/null)" = '[6,80,true]' ] \
  && ok "leitura: no máximo 6 entradas de 80 caracteres (a linha da sonda não cresce com o info)" || bad "teto da leitura: $(probe_of wa-m1 | cut -c1-300)"
# ga-2hd02v.3.20: `custo` = o que o classificador mediu de si (ms total, ms da derivação de caminho, cache das irmãs). Vai para a linha da sonda para o custo por sonda ser LIDO, não suposto.
# Objeto -> carregado; ausente ou que não é objeto -> null (o campo todo); campo que não é número/texto -> null NESSE campo. "Não medi" nunca vira 0 ms.
reset; chk wa-m1 11; echo '{"verdict":"unknown","basis":"","reasons":["sem-prova-de-codigo-e-teste"],"paths":[],"custo":{"ms":412,"derivacao_ms":380,"cache":"miss"},"info":[]}' > "$WORK/chk.wa-m1.raw"
T_EXEMPT=shadow pass "$S3" >/dev/null
[ "$(probe_of wa-m1 | jq -c '.custo' 2>/dev/null)" = '{"ms":412,"derivacao_ms":380,"cache":"miss"}' ] && ok "custo: o objeto que o classificador mediu vai inteiro para a linha da sonda" || bad "custo carregado: '$(probe_of wa-m1)'"
reset; chk wa-m1 11; echo '{"verdict":"unknown","basis":"","reasons":["sem-prova-de-codigo-e-teste"],"paths":[],"info":[]}' > "$WORK/chk.wa-m1.raw"
T_EXEMPT=shadow pass "$S3" >/dev/null
[ "$(probe_of wa-m1 | jq -c '.custo' 2>/dev/null)" = 'null' ] && ok "custo: saída sem o campo (classificador antigo) é null, não {ms:0}" || bad "custo ausente: '$(probe_of wa-m1)'"
reset; chk wa-m1 11; echo '{"verdict":"unknown","basis":"","reasons":["sem-prova-de-codigo-e-teste"],"paths":[],"custo":"rapido","info":[]}' > "$WORK/chk.wa-m1.raw"
T_EXEMPT=shadow pass "$S3" >/dev/null
[ "$(probe_of wa-m1 | jq -c '.custo' 2>/dev/null)" = 'null' ] && ok "custo: valor que não é objeto é null (texto não vira custo)" || bad "custo texto: '$(probe_of wa-m1)'"
reset; chk wa-m1 11; echo '{"verdict":"unknown","basis":"","reasons":["sem-prova-de-codigo-e-teste"],"paths":[],"custo":{"ms":"muito","derivacao_ms":5,"cache":7},"info":[]}' > "$WORK/chk.wa-m1.raw"
T_EXEMPT=shadow pass "$S3" >/dev/null
[ "$(probe_of wa-m1 | jq -c '.custo' 2>/dev/null)" = '{"ms":null,"derivacao_ms":5,"cache":null}' ] && ok "custo: campo que não é número/texto fica null só nele (o vizinho válido sobrevive, nada vira 0)" || bad "custo com campos ruins: '$(probe_of wa-m1)'"
reset; chk wa-m1 11; echo '{"verdict":"unknown","basis":"","reasons":["sem-prova-de-codigo-e-teste"],"paths":[],"custo":{"ms":5,"derivacao_ms":"x","cache":"hit"},"info":[]}' > "$WORK/chk.wa-m1.raw"
T_EXEMPT=shadow pass "$S3" >/dev/null
[ "$(probe_of wa-m1 | jq -c '.custo' 2>/dev/null)" = '{"ms":5,"derivacao_ms":null,"cache":"hit"}' ] && ok "custo: derivacao_ms que não é número também fica null só nele (ms e cache válidos sobrevivem, nada vira 0)" || bad "custo com derivacao_ms ruim: '$(probe_of wa-m1)'"
reset; chk wa-m1 11; jq -cn --arg long "$long" '{verdict:"unknown",basis:"",reasons:["sem-prova-de-codigo-e-teste"],paths:[],custo:{ms:1,derivacao_ms:1,cache:("hit"+$long)},info:[]}' > "$WORK/chk.wa-m1.raw"
T_EXEMPT=shadow pass "$S3" >/dev/null
[ "$(probe_of wa-m1 | jq -c '[(.custo.cache|length), (.custo.cache|startswith("hit"))]' 2>/dev/null)" = '[16,true]' ] && ok "custo: o texto do cache é cortado em 16 caracteres (a linha da sonda não cresce)" || bad "teto do cache: $(probe_of wa-m1 | cut -c1-300)"
reset; chk wa-m1 124; chk wa-n1 2
T_EXEMPT=shadow pass "$S3" >/dev/null
[ "$(probe_of wa-m1 | jq -c '.custo' 2>/dev/null)" = 'null' ] && [ "$(probe_of wa-n1 | jq -c '.custo' 2>/dev/null)" = 'null' ] && ok "custo: sem saída do classificador (timeout, error) é null" || bad "custo sem saída: m1='$(probe_of wa-m1)' n1='$(probe_of wa-n1)'"
# sem saída por definição (prazo, rc fora do contrato): 'sem-saida', a sonda ainda é contada
reset; chk wa-m1 124; chk wa-n1 2
T_EXEMPT=shadow pass "$S3" >/dev/null
[ "$(probe_of wa-m1 | jq -c '[.verdict,.reasons]' 2>/dev/null)" = '["timeout",null]' ] && [ "$(probe_of wa-n1 | jq -c '[.verdict,.reasons]' 2>/dev/null)" = '["error",null]' ] \
  && [ "$(sumr | jq -c '[.["timeout:sem-saida"], .["error:sem-saida"]]' 2>/dev/null)" = '[1,1]' ] && ok "timeout e error: a linha da sonda existe (reasons null) e o resumo conta 'sem-saida'" || bad "timeout/error: m1='$(probe_of wa-m1)' n1='$(probe_of wa-n1)' resumo='$(sumr)'"
# a soma do resumo: uma palavra veredito:classe por sonda (classe repetida na mesma sonda conta UMA vez)
reset; chk wa-m1 10; echo '["caminho-fora-do-filtro:a.db","caminho-fora-do-filtro:b.db","moles:credencial"]' > "$WORK/chk.wa-m1.reasons"; chk wa-n1 0; echo '["prova-teste-derivado:1-teste(s)+1-codigo(s)"]' > "$WORK/chk.wa-n1.reasons"; chk wa-n2 11; echo '["sem-prova-de-codigo-e-teste"]' > "$WORK/chk.wa-n2.reasons"
T_EXEMPT=shadow pass "$S3" >/dev/null
[ "$(sumr | jq -cS . 2>/dev/null)" = '{"mini:caminho-fora-do-filtro":1,"mini:moles":1,"node:prova-teste-derivado":1,"unknown:sem-prova-de-codigo-e-teste":1}' ] \
  && ok "o resumo soma motivo × contagem por veredito (3 sondas → 4 palavras; classe repetida na mesma sonda conta 1)" || bad "soma do resumo: '$(sumr)'"
grep -q 'motivos: .*mini:moles=1' "$WORK/lines" 2>/dev/null && ok "a linha do log do Pilot traz 'motivos: …' (o que o Athos lê sem abrir o jsonl)" || bad "log sem motivos: $(grep 'passada de WA' "$WORK/lines" 2>/dev/null | cut -c1-300)"
# nenhuma sonda → {} (verdade: nada sondado), não null
reset
T_EXEMPT=shadow pass "[]" >/dev/null
[ "$(sumr)" = '{}' ] && ok "passada sem sonda nenhuma: reasons {} no resumo (nada foi sondado), não null" || bad "resumo sem sondas: '$(sumr)'"
# memória acertou → não houve sonda → nenhuma linha de sonda nova (a linha é por SONDA, não por candidata)
reset; chk wa-m1 10; chk wa-n1 0; chk wa-n2 11; T_EXEMPT=shadow pass "$S3" >/dev/null; n1=$(grep -c '"wa-node-pass-probe"' "$PLOG" 2>/dev/null || true)
T_EXEMPT=shadow pass "$S3" >/dev/null; n2=$(grep -c '"wa-node-pass-probe"' "$PLOG" 2>/dev/null || true)
[ "$n1" = 3 ] && [ "$n2" = 4 ] && ok "a 2ª varredura só sonda o que a memória não tem (3 sondas na 1ª; na 2ª m1 mini e n2 unknown vêm da memória e só o node n1, que não é memorizado, é sondado: +1)" || bad "linhas de sonda: 1ª=$n1 2ª=$n2 (esperado 3 e 4)"
# o teto: motivos e caminhos são aparados (12 × 80 e 10 × 120), mas as CLASSES saem da lista inteira — o motivo que vem depois do corte não some
long=$(printf 'x%.0s' $(seq 1 100))
reasons=$(jq -cn --arg long "$long" '[range(0;20) | "caminho-fora-do-filtro:p\(.)"] + ["so-no-mac:z", ("longo:" + $long)]')
paths=$(jq -cn '[range(0;15) | "d/p\(.).db"]')
reset; chk wa-m1 10; printf '%s' "$reasons" > "$WORK/chk.wa-m1.reasons"; printf '%s' "$paths" > "$WORK/chk.wa-m1.paths"
T_EXEMPT=shadow pass "$S3" >/dev/null
[ "$(probe_of wa-m1 | jq -c '[(.reasons|length), (.paths|length), (.classes|index("so-no-mac") != null), (.classes|index("longo") != null)]' 2>/dev/null)" = '[12,10,true,true]' ] \
  && ok "teto: 12 motivos e 10 caminhos na linha, mas as classes vêm da lista inteira (so-no-mac e longo, depois do corte, aparecem)" || bad "teto: $(probe_of wa-m1 | cut -c1-300)"
reset; chk wa-m1 10; printf '%s' "$reasons" > "$WORK/chk.wa-m1.reasons"
T_EXEMPT=shadow pass "$S3" >/dev/null
[ "$(printf '%s' "$reasons" | jq -c '.[21]|length')" -gt 80 ] && [ "$(sumr | jq -r 'to_entries | map(.key|length) | max' 2>/dev/null)" -lt 60 ] && ok "motivo de 100+ caracteres: a classe do resumo é só o prefixo até ':' (chave curta)" || bad "chave do resumo longa: '$(sumr)'"
# modo on: a linha de sonda também sai (a bead que ficou com o nó tem veredito node e base)
reset; chk wa-n1 0; echo '["prova-teste-derivado:1-teste(s)+1-codigo(s)"]' > "$WORK/chk.wa-n1.reasons"; echo derivado > "$WORK/chk.wa-n1.basis"; echo 0 > "$WORK/d1.rc.wa-n1"
pass "$S3" >/dev/null
[ "$(probe_of wa-n1 | jq -c '[.verdict,.basis,.reasons]' 2>/dev/null)" = '["node","derivado",["prova-teste-derivado:1-teste(s)+1-codigo(s)"]]' ] && ok "modo on: a bead que ficou com o nó também tem linha de sonda (node, base derivado, motivo da prova)" || bad "modo on sem linha de sonda: '$(probe_of wa-n1)'"
# observar não decide: log que não grava (o caminho é uma pasta) avisa e a passada segue — veredito, memória e despacho iguais
reset; chk wa-m1 10; chk wa-n1 0; echo 0 > "$WORK/d1.rc.wa-n1"
r=$(SJ="$S3" run_t 'PILOT_WA_NODE_PASS_LOG="$WORK/city/.gc"; SMALL_CANDIDATES="$SJ"; BIG_CANDIDATES="[]"; _pilot_wa_node_pass; echo "D=$DISPATCHED"')
[ "$r" = "D=1" ] && [ "$(memo_of)" = "wa-m1:mini," ] && grep -q 'WARN ga-2hd02v.3.17: não consegui gravar a linha de sonda' "$WORK/lines" 2>/dev/null \
  && ok "log que não grava: avisa e a passada segue igual (n1 despachada, m1 memorizada como mini) — o registro só observa" || bad "log inescrevível mudou a decisão: r=$r memo=$(memo_of) avisos=$(grep -c WARN "$WORK/lines" 2>/dev/null)"
# nada do registro vaza para a decisão: o veredito da sonda não muda com reasons ilegível
reset; chk wa-n1 0; echo 'lixo' > "$WORK/chk.wa-n1.raw"; echo 0 > "$WORK/d1.rc.wa-n1"
pass "$S3" >/dev/null
[ "$(d1)" = "-" ] && ok "rc 0 com saída ilegível continua error (nunca node) — o detalhe dos motivos não abre porta nenhuma" || bad "saída ilegível despachou: $(d1)"

echo "── (6e) ga-2hd02v.3.18: o hold do waiter blind tem FIM — a 3ª passada seguida solta a P2+ com veredito node"
# Medido 30/10 06:20 (pilot-dispatcher.log): "seguradas pelo waiter sem veredito=4 · ficaram com o nó=0" varredura após varredura, com o Hetzner a 14,4% de CPU há 773 min e 1 wa-worker-remote vivo de 6. O hold do 3.16 é certo por UMA
# passada ("não consegui ler" não vira "o waiter não vai ao nó"), mas não tinha fim: um waiter cujo classificador responde unknown de forma PERSISTENTE congelava o nó inteiro para WA. Esta seção prova: (a) o contador por waiter
# (arquivo de estado que sobrevive entre varreduras) e o fim do hold na 3ª passada blind seguida (PILOT_WA_NODE_PASS_HOLD_MAX_SWEEPS, padrão 2; 0 = o comportamento anterior); (b) o veredito legível (node/out) ZERA o contador, e
# waiter outro recomeça do 0; (c) o contador só anda quando o waiter foi de fato olhado nesta passada (pista sem vaga, falta de leitura e ausência de waiter não andam nem zeram); (d) estado ilegível/que não grava NÃO solta a P2+
# (segue segurando, e AVISA); (e) o waiter é sondado ANTES de qualquer P2+ (orçamento de sondas) para que o hold acabe por veredito quando possível.
HOLD_STATE="$WORK/city/.gc/wa-node-pass-hold.tsv"
hold_of() { [ -f "$HOLD_STATE" ] && awk -F'\t' '{print $2":"$3}' "$HOLD_STATE" | tr '\n' ',' || printf -- '-'; }
# uma varredura: a memória de vereditos e o estado do hold SOBREVIVEM entre varreduras; só o que a anterior deixou em d1/lines/resumo é apagado
sweep() { rm -f "$WORK/d1.calls" "$WORK/lines" "$PLOG" "$WORK/bd.calls"; pass "$@" >/dev/null; }
# (a) o contador sobe a cada passada em que o waiter termina blind; com o padrão 2, as passadas 1 e 2 seguram e a 3ª solta
reset; chk wa-w1 11; chk wa-p2a 0; setok wa-p2a
T_WAIT=wa-w1 sweep "[$W1,$P2A]"
[ "$(d1)" = "-" ] && [ "$(hold_of)" = "wa-w1:1," ] && ok "(a) passada 1, waiter blind: segura a P2 (nada vai ao nó) e o contador grava wa-w1:1" || bad "(a) passada 1: d1=$(d1) estado=$(hold_of)"
T_WAIT=wa-w1 sweep "[$W1,$P2A]"
[ "$(d1)" = "-" ] && [ "$(hold_of)" = "wa-w1:2," ] && ok "(a) passada 2, o mesmo waiter blind (memória unknown): segura de novo e o contador sobe para 2" || bad "(a) passada 2: d1=$(d1) estado=$(hold_of)"
T_WAIT=wa-w1 sweep "[$W1,$P2A]"
[ "$(d1)" = "wa-p2a small feature pass=1;" ] && [ "$(hold_of)" = "wa-w1:3," ] && ok "(a) passada 3, o mesmo waiter AINDA blind: o hold expira e a P2 com veredito node VAI ao nó (só ela: o waiter blind não é despachado)" || bad "(a) passada 3: d1=$(d1) estado=$(hold_of)"
summ | jq -e '.hold_expired==1 and .held==0 and .p2_to_node==1 and .waiter_blind_passes==3 and .waiter_verdict=="blind"' >/dev/null 2>&1 && ok "(a) resumo da passada 3: hold_expired=1 held=0 p2_to_node=1 waiter_blind_passes=3 waiter_verdict=blind (o sinal de que o waiter segue cego NÃO some)" || bad "(a) resumo da passada 3: $(summ | cut -c1-400)"
grep -q 'hold expirado (waiter blind há 3 passadas)' "$WORK/lines" 2>/dev/null && ok "(a) o log diz 'hold expirado (waiter blind há 3 passadas)'" || bad "(a) log sem 'hold expirado': $(grep 'ga-2hd02v' "$WORK/lines" 2>/dev/null | cut -c1-300)"
grep -q 'holds expirados=1' "$WORK/lines" 2>/dev/null && ok "(a) a linha de resumo da passada traz 'holds expirados=1'" || bad "(a) linha de resumo sem holds expirados: $(grep 'passada de WA' "$WORK/lines" 2>/dev/null | cut -c1-500)"
T_WAIT=wa-w1 sweep "[$W1,$P2A]"
[ "$(d1)" = "wa-p2a small feature pass=1;" ] && [ "$(hold_of)" = "wa-w1:4," ] && ok "(a) passada 4: continua solto (o contador segue contando: wa-w1:4) — o hold não volta enquanto o waiter estiver blind" || bad "(a) passada 4: d1=$(d1) estado=$(hold_of)"
# (b) o waiter que GANHA veredito zera o contador; depois disso o hold volta a valer por 2 passadas
reset; chk wa-w1 11; chk wa-p2a 0; setok wa-p2a
T_WAIT=wa-w1 sweep "[$W1,$P2A]"; T_WAIT=wa-w1 sweep "[$W1,$P2A]"
[ "$(hold_of)" = "wa-w1:2," ] || bad "(b) preparo: estado=$(hold_of)"
W1U2="$(jbp 1 wa-w1 U2 wa-worker story:approved)"; chk wa-w1 10
T_WAIT=wa-w1 sweep "[$W1U2,$P2A]"
[ "$(d1)" = "wa-p2a small feature pass=1;" ] && [ "$(hold_of)" = "wa-w1:0," ] && ok "(b) o waiter muda (updated_at novo), a sonda diz mini (veredito legível): a P2 vai ao nó e o contador ZERA (wa-w1:0)" || bad "(b) veredito legível: d1=$(d1) estado=$(hold_of)"
W1U3="$(jbp 1 wa-w1 U3 wa-worker story:approved)"; chk wa-w1 11
T_WAIT=wa-w1 sweep "[$W1U3,$P2A]"
[ "$(d1)" = "-" ] && [ "$(hold_of)" = "wa-w1:1," ] && ok "(b) o waiter volta a ficar blind: o hold recomeça do 1 (segura) — o contador antigo não vazou" || bad "(b) recomeço: d1=$(d1) estado=$(hold_of)"
reset; chk wa-w1 11; chk wa-p2a 0; setok wa-p2a
T_WAIT=wa-w1 sweep "[$W1,$P2A]"; T_WAIT=wa-w1 sweep "[$W1,$P2A]"
chk wa-w1 0; echo 0 > "$WORK/d1.rc.wa-w1"; W1U4="$(jbp 1 wa-w1 U4 wa-worker story:approved)"
T_WAIT=wa-w1 sweep "[$W1U4,$P2A]"
[ "$(hold_of)" = "wa-w1:0," ] && ok "(b) o waiter ganha veredito node: o contador zera também (node e out zeram)" || bad "(b) node não zerou: estado=$(hold_of)"
# (b2) outro waiter recomeça do 0 (o contador é DO waiter, não da cidade)
reset; chk wa-w1 11; chk wa-w2 11; chk wa-p2a 0; setok wa-p2a; W2="$(jbp 1 wa-w2 U1 wa-worker story:approved)"
T_WAIT=wa-w1 sweep "[$W1,$P2A]"; T_WAIT=wa-w1 sweep "[$W1,$P2A]"
T_WAIT=wa-w2 sweep "[$W2,$P2A]"
[ "$(d1)" = "-" ] && [ "$(hold_of)" = "wa-w2:1," ] && ok "(b2) outro waiter (wa-w2) blind: recomeça do 1 e segura — a contagem de wa-w1 não vale para ele" || bad "(b2) outro waiter: d1=$(d1) estado=$(hold_of)"
# o botão: valor de HOLD_MAX_SWEEPS
reset; chk wa-w1 11; chk wa-p2a 0; setok wa-p2a
for i in 1 2 3; do T_HOLD_MAX=3 T_WAIT=wa-w1 sweep "[$W1,$P2A]"; [ "$(d1)" = "-" ] || bad "(botão) MAX=3 soltou na passada $i: $(d1)"; done
T_HOLD_MAX=3 T_WAIT=wa-w1 sweep "[$W1,$P2A]"
[ "$(d1)" = "wa-p2a small feature pass=1;" ] && ok "(botão) HOLD_MAX_SWEEPS=3: três passadas seguram e a 4ª solta" || bad "(botão) MAX=3 na passada 4: d1=$(d1) estado=$(hold_of)"
reset; chk wa-w1 11; chk wa-p2a 0; setok wa-p2a
T_HOLD_MAX=1 T_WAIT=wa-w1 sweep "[$W1,$P2A]"; r1="$(d1)"; T_HOLD_MAX=1 T_WAIT=wa-w1 sweep "[$W1,$P2A]"
[ "$r1" = "-" ] && [ "$(d1)" = "wa-p2a small feature pass=1;" ] && ok "(botão) HOLD_MAX_SWEEPS=1: a 1ª passada segura e a 2ª solta" || bad "(botão) MAX=1: 1ª=$r1 2ª=$(d1)"
reset; chk wa-w1 11; chk wa-p2a 0; setok wa-p2a
for i in 1 2 3 4 5; do T_HOLD_MAX=0 T_WAIT=wa-w1 sweep "[$W1,$P2A]"; done
[ "$(d1)" = "-" ] && [ "$(hold_of)" = "-" ] && ok "(botão) HOLD_MAX_SWEEPS=0: o comportamento anterior — 5 passadas seguram, e o estado nem é gravado" || bad "(botão) MAX=0: d1=$(d1) estado=$(hold_of)"
reset; chk wa-w1 11; chk wa-p2a 0; setok wa-p2a
for i in 1 2; do T_HOLD_MAX=zzz T_WAIT=wa-w1 sweep "[$W1,$P2A]"; done; T_HOLD_MAX=zzz T_WAIT=wa-w1 sweep "[$W1,$P2A]"
[ "$(d1)" = "wa-p2a small feature pass=1;" ] && ok "(botão) valor ilegível (zzz): vale o padrão 2 — a 3ª passada solta" || bad "(botão) MAX=zzz: d1=$(d1)"
reset; chk wa-w1 11; chk wa-p2a 0; setok wa-p2a
for i in 1 2 3 4; do PILOT_WA_NODE_PASS_HOLD=0 T_WAIT=wa-w1 sweep "[$W1,$P2A]"; done
[ "$(hold_of)" = "-" ] && ok "(botão) PILOT_WA_NODE_PASS_HOLD=0 (sem retenção): o contador nem anda" || bad "(botão) HOLD=0 gravou estado: $(hold_of)"
# (c) o contador só anda quando o waiter foi de fato olhado
reset; chk wa-w1 11; chk wa-p2a 0; setok wa-p2a
T_WAIT=wa-w1 sweep "[$W1,$P2A]"; T_WAIT=wa-w1 sweep "[$W1,$P2A]"
sweep "[$P2A]"
[ "$(hold_of)" = "wa-w1:2," ] && [ "$(d1)" = "wa-p2a small feature pass=1;" ] && ok "(c) varredura SEM waiter: nada é segurado, e o estado fica como estava (wa-w1:2) — um waiter que pisca não reinicia o contador" || bad "(c) sem waiter: d1=$(d1) estado=$(hold_of)"
T_WAIT=wa-w1 sweep "[$W1,$P2A]"
[ "$(d1)" = "wa-p2a small feature pass=1;" ] && [ "$(hold_of)" = "wa-w1:3," ] && ok "(c) o waiter volta blind: o contador continua de onde parou (wa-w1:3) e a P2 vai ao nó" || bad "(c) waiter volta: d1=$(d1) estado=$(hold_of)"
reset; chk wa-w1 11; chk wa-p2a 0; setok wa-p2a
T_WAIT=wa-w1 sweep "[$W1,$P2A]"; T_WAIT=wa-w1 sweep "[$W1,$P2A]"
T_WAIT=wa-w1 T_SLOTS_BIG=0 sweep "[$P2A]" "[$W1]"
[ "$(hold_of)" = "wa-w1:2," ] && ok "(c) waiter na pista big SEM vaga de despacho (não foi olhado): o contador não anda nem zera" || bad "(c) pista sem vaga mexeu no contador: estado=$(hold_of)"
reset; chk wa-w1 11; chk wa-p2a 0; setok wa-p2a
T_WAIT=wa-w1 sweep "[$W1,$P2A]"; T_WAIT=wa-w1 sweep "[$W1,$P2A]"
T_WAIT=wa-w1 sweep "isto não é json" "[$P2A]"
[ "$(hold_of)" = "wa-w1:2," ] && [ "$(d1)" = "wa-p2a big feature pass=1;" ] && ok "(c) pista small ilegível (não sei onde o waiter está): o contador não anda; o hold já expirado (2 passadas) vale" || bad "(c) pista ilegível: d1=$(d1) estado=$(hold_of)"
reset; chk wa-w1 11; chk wa-p2a 0; setok wa-p2a
T_EXEMPT=shadow T_WAIT=wa-w1 sweep "[$W1,$P2A]"; T_EXEMPT=shadow T_WAIT=wa-w1 sweep "[$W1,$P2A]"
[ "$(hold_of)" = "-" ] && ok "(c) modo shadow (nunca segura nem despacha): o contador não anda" || bad "(c) shadow gravou estado: $(hold_of)"
# o waiter com veredito node cujo apply devolve rc 11 termina blind: conta
reset; chk wa-w1 0; chk wa-p2a 0; echo 1 > "$WORK/d1.rc.wa-w1"; echo 11 > "$WORK/d1.apply.wa-w1"; setok wa-p2a
T_WAIT=wa-w1 T_SPAWN=pilot T_SLOTS=3 sweep "[$W1,$P2A]"
[ "$(hold_of)" = "wa-w1:1," ] && ok "(c) waiter node + apply rc 11 (termina blind): o contador anda (wa-w1:1)" || bad "(c) apply rc 11: estado=$(hold_of)"
# (c2) a P2+ solta pelo fim do hold e cujo dispatch FALHA não conta como 'foi ao nó por hold expirado'
reset; chk wa-w1 11; chk wa-p2a 0; echo 1 > "$WORK/d1.rc.wa-p2a"
for i in 1 2; do T_WAIT=wa-w1 sweep "[$W1,$P2A]"; done; T_WAIT=wa-w1 sweep "[$W1,$P2A]"
summ | jq -e '.hold_expired==0 and .released==1' >/dev/null 2>&1 && ok "(c2) hold expirado mas o dispatch da P2 falhou (rc 1): hold_expired=0 released=1 — só conta a que ficou com o nó" || bad "(c2) resumo: $(summ | cut -c1-400)"
# (d) estado ilegível ou que não grava NUNCA solta a P2+ — segue segurando, e AVISA
reset; chk wa-w1 11; chk wa-p2a 0; setok wa-p2a; printf '1\twa-w1\tabc\n' > "$HOLD_STATE"
T_WAIT=wa-w1 sweep "[$W1,$P2A]"
[ "$(d1)" = "-" ] && [ "$(hold_of)" = "wa-w1:1," ] && ok "(d) estado com contagem ilegível ('abc'): conta como 0 — segura a P2, e a escrita da passada conserta o arquivo (wa-w1:1)" || bad "(d) contagem ilegível: d1=$(d1) estado=$(hold_of)"
grep -q 'WARN.*leitura do estado do hold falhou' "$WORK/lines" 2>/dev/null && ok "(d) …e AVISA no log (o estado ilegível não passa calado)" || bad "(d) estado ilegível sem aviso: $(cut -c1-200 "$WORK/lines" 2>/dev/null | tr '\n' '|')"
reset; chk wa-w1 11; chk wa-p2a 0; setok wa-p2a; echo x > "$WORK/city/.gc/notadir"
for i in 1 2 3; do T_HOLD_STATE="$WORK/city/.gc/notadir/h.tsv" T_WAIT=wa-w1 sweep "[$W1,$P2A]"; done
[ "$(d1)" = "-" ] && ok "(d) estado que não grava (pasta impossível): a P2 NUNCA é solta por isso — o contador não anda e o hold segura (o comportamento anterior)" || bad "(d) estado sem escrita soltou a P2: d1=$(d1)"
grep -q 'WARN.*escrita do estado do hold falhou' "$WORK/lines" 2>/dev/null && ok "(d) …e AVISA que não gravou (sem isso o congelamento voltaria em silêncio)" || bad "(d) escrita falha sem aviso: $(cut -c1-200 "$WORK/lines" 2>/dev/null | tr '\n' '|')"
rm -f "$WORK/city/.gc/notadir"
# (e) o waiter é sondado ANTES de qualquer P2+ (a lista é [P2, waiter]). O waiter aqui é P2 (W1P2), da MESMA classe da candidata: com um waiter P1 a ordem por classe (ga-7xd8g8f) já o poria à frente
# sozinha e o mutante '3.18: o waiter nao e sondado primeiro' sobrevivia (equivalente nesse teste); sendo P2, só a precedência do waiter explica a sonda ir para ele.
W1P2="$(jbp 2 wa-w1 U1 wa-worker story:approved)"
reset; chk wa-w1 11; chk wa-p2a 0; setok wa-p2a
T_PROBES=1 T_WAIT=wa-w1 pass "[$P2A,$W1P2]" >/dev/null
[ "$(wnd_calls)" = 1 ] && grep -q 'wa-w1' "$WORK/wnd.calls" && ok "(e) 1 sonda no orçamento e a P2 vem antes na lista: a sonda vai para o WAITER (não para a P2)" || bad "(e) a sonda não foi ao waiter: $(cat "$WORK/wnd.calls" 2>/dev/null | tr '\n' '|')"
summ | jq -e '.waiter_verdict=="blind" and .probed==1' >/dev/null 2>&1 && ok "(e) resumo: waiter_verdict=blind (ele foi olhado, não ficou unseen por falta de orçamento)" || bad "(e) resumo: $(summ | cut -c1-300)"
reset; chk wa-w1 0; chk wa-p2a 0; setok wa-w1 wa-p2a
T_PROBES=1 T_WAIT=wa-w1 pass "[$P2A,$W1P2]" >/dev/null
[ "$(d1)" = "wa-w1 small feature pass=1;" ] && ok "(e) waiter com veredito node e a P2 antes na lista, 1 sonda: o waiter fica com a vaga do nó" || bad "(e) waiter perdeu a vaga para a P2: $(d1)"
reset; chk wa-w1 0; chk wa-p2a 0; setok wa-w1 wa-p2a
T_WAIT=ps-zz pass "[$P2A,$P2B]" >/dev/null
[ "$(d1)" = "wa-p2a small feature pass=1;" ] && ok "(e) waiter de outro rig: a ordem da lista não muda (só o waiter de WA passa à frente; a P1 que passa à frente por CLASSE, não por ser waiter, é a seção 6g)" || bad "(e) ordem mudou sem waiter de WA: $(d1)"
# os ajudantes sozinhos: hold_for com o hold expirado, e o estado
holdx() { run_t "_PWP_HOLD_MAX=$1; _PWP_HOLD_PRIOR=$2; x=0; _pilot_wa_node_pass_hold_for '$3' '$4' || x=\$?; echo \"rc=\$x\""; }
r=$(T_WAIT=wa-w1 holdx 2 1 "$P2A" blind);  [ "$r" = "rc=0" ] && ok "hold_for: prior 1 < max 2 → segura (rc 0)" || bad "hold_for prior<max: $r"
r=$(T_WAIT=wa-w1 holdx 2 2 "$P2A" blind);  [ "$r" = "rc=3" ] && ok "hold_for: prior 2 >= max 2 → rc 3 (a retenção valeria e EXPIROU: segue, e quem chama conta)" || bad "hold_for prior=max: $r"
r=$(T_WAIT=wa-w1 holdx 2 7 "$P2A" unseen); [ "$r" = "rc=3" ] && ok "hold_for: prior 7, waiter unseen → rc 3" || bad "hold_for prior>max unseen: $r"
r=$(T_WAIT=wa-w1 holdx 0 9 "$P2A" blind);  [ "$r" = "rc=0" ] && ok "hold_for: max 0 → nunca expira (rc 0)" || bad "hold_for max=0: $r"
r=$(T_WAIT=wa-w1 holdx 2 5 "$Q1" blind);   [ "$r" = "rc=1" ] && ok "hold_for: P1 com hold expirado → rc 1 (nunca foi segurado: nada a contar)" || bad "hold_for P1 expirado: $r"
r=$(T_WAIT=wa-w1 holdx 2 5 "$P9B" blind);  [ "$r" = "rc=2" ] && ok "hold_for: classe ilegível com hold expirado → rc 2 (a classe ilegível segue contada, não vira 'expirado')" || bad "hold_for classe ilegível expirado: $r"
r=$(T_WAIT=wa-w1 holdx 2 5 "$P2A" node);   [ "$r" = "rc=1" ] && ok "hold_for: waiter com veredito + hold expirado → rc 1" || bad "hold_for node expirado: $r"
prior() { PID="$1" run_t 'x=0; o=$(_pilot_wa_node_pass_hold_prior "$PID") || x=$?; echo "rc=$x out=[$o]"'; }
reset; r=$(prior wa-w1);                                                       [ "$r" = "rc=0 out=[0]" ] && ok "prior: sem arquivo → 0 (rc 0: ainda não houve passada blind)" || bad "prior sem arquivo: $r"
( eval "$PRELUDE"; _pilot_wa_node_pass_hold_put wa-w1 4 ) >/dev/null 2>&1
r=$(prior wa-w1);                                                              [ "$r" = "rc=0 out=[4]" ] && ok "prior: put 4 → prior 4" || bad "prior depois do put: $r"
r=$(prior wa-w2);                                                              [ "$r" = "rc=0 out=[0]" ] && ok "prior: outro waiter → 0" || bad "prior de outro waiter: $r"
r=$(prior "");                                                                 [ "$r" = "rc=0 out=[0]" ] && ok "prior: sem id → 0" || bad "prior sem id: $r"
printf '1\twa-w1\n' > "$HOLD_STATE"; r=$(prior wa-w1);                         [ "$r" = "rc=1 out=[0]" ] && ok "prior: linha do waiter SEM contagem → 0 e rc 1 (ilegível, quem chama avisa)" || bad "prior sem contagem: $r"
printf '1\twa-w1\t-3\n' > "$HOLD_STATE"; r=$(prior wa-w1);                     [ "$r" = "rc=1 out=[0]" ] && ok "prior: contagem negativa → 0 e rc 1" || bad "prior negativo: $r"
( eval "$PRELUDE"; _pilot_wa_node_pass_hold_put 'wa-w x' 2 ) >/dev/null 2>&1
r=$(prior 'wa-w x');                                                           [ "$r" = "rc=0 out=[2]" ] && [ "$(wc -l < "$HOLD_STATE" | tr -d ' ')" = 1 ] && ok "put/prior: id com espaço é normalizado igual nos dois lados e continua UMA linha de TSV" || bad "id estranho: $r linhas=$(wc -l < "$HOLD_STATE")"
reset

echo "── (6f) ga-2hd02v.3.26: o P0/P1 que perde o gancho NÃO perde a vaga — memória released só para P2+, reserva do nó, retenção na passada só-nó"
# passx '<small json>' '<código depois da passada>' — roda a passada e depois o código (no MESMO shell: a reserva e o veredito final são do processo). PX_PRE='<código>' roda ANTES da passada (a PRELUDE zera os globais da reserva, então o resto de uma varredura anterior se planta aqui, não no ambiente)
passx() { SJ="$1" run_t 'SMALL_CANDIDATES="$SJ"; BIG_CANDIDATES="[]"; SMALL_COUNT=$(echo "$SMALL_CANDIDATES"|jq length 2>/dev/null || echo 0); BIG_COUNT=0
    eval "${PX_PRE:-}"; _pilot_wa_node_pass; '"$2"; }
P1R="$(jbp 1 wa-r1 U1 wa-worker story:approved)"; P3A="$(jbp 3 wa-p3a U1 wa-worker story:approved)"
hold_expr() { printf '%s' 'x=0; _pilot_node_p2_hold_for "$P3J" || x=$?; echo "hold=$x why=${_PNH_WHY:-} ids=[${_PNR_RESERVED_IDS:-}] n=${_PNR_RESERVED_N:-0} wv=${_PWP_WV_FINAL:-}"'; }
export P3J="$P3A" P1J="$P1R"
# (a) o gancho do P1 falha DEPOIS do apply (rc 0 = o nó foi escrito, a sessão não abriu → desfeito): a passada para, o P1 reserva o nó, a P3 do disk floor (mesma varredura) fica de fora
reset; chk wa-r1 0; chk wa-p3a 0; echo 1 > "$WORK/d1.rc.wa-r1"; echo 0 > "$WORK/d1.apply.wa-r1"; echo 1 > "$WORK/d1.reserve.wa-r1"; setok wa-p3a
r=$(passx "[$P1R,$P3A]" "$(hold_expr)")
[ "$(d1)" = "wa-r1 small feature pass=1;" ] && ok "(6f) P1 com gancho falho (apply rc 0, sessão não abriu): a passada para ali — a P3 não é despachada" || bad "(6f) a P3 tomou a vaga na passada: d1=$(d1)"
[ "$r" = "hold=0 why=reserved ids=[ wa-r1 ] n=1 wv=" ] && ok "(6f) a P3 FICA FORA do nó depois da falha do P1: reserva em pé (ids=[ wa-r1 ], 1), motivo 'reserved' (sem waiter da cessão: o veredito final é vazio) — a passada só-nó do disk floor não lhe dá a vaga" || bad "(6f) reserva/retenção após a falha do P1: '$r'"
summ | jq -e '.stopped=="hook-held" and .node_reserved==1 and .p2_to_node==0' >/dev/null 2>&1 && ok "(6f) resumo da passada: stopped=hook-held node_reserved=1 p2_to_node=0" || bad "(6f) resumo da reserva: $(summ | cut -c1-300)"
[ "$(memo_of)" = "-" ] && ok "(6f) o P1 que perdeu o gancho NÃO fica memorizado released (nem unknown): a próxima varredura o tenta de novo" || bad "(6f) memória do P1 após a falha: $(memo_of)"
grep -q 'RESERVADO' "$WORK/lines" && ok "(6f) o log diz que o nó ficou RESERVADO e para quem" || bad "(6f) sem a linha da reserva no log: $(cat "$WORK/lines" 2>/dev/null | cut -c1-200)"
# (b) o MESMO caso mas com P2+ reprovada no gancho: a falha de uma P2+ não reserva o nó (só P0/P1)
reset; chk wa-p2a 0; echo 1 > "$WORK/d1.rc.wa-p2a"; echo 0 > "$WORK/d1.apply.wa-p2a"; echo 1 > "$WORK/d1.reserve.wa-p2a"
r=$(passx "[$P2A]" "$(hold_expr)")
case "$r" in "hold=1 why= ids=[] n=0"*) ok "(6f) o gancho de uma P2 que falha NÃO reserva o nó: $r" ;; *) bad "(6f) P2 reservou o nó: '$r'" ;; esac
# (c) a reserva é por varredura e some sozinha: sem falha de gancho nada fica reservado, e uma P0/P1 NUNCA é retida pela reserva
reset; chk wa-r1 0; chk wa-p3a 0; setok wa-r1 wa-p3a
r=$(passx "[$P1R,$P3A]" "$(hold_expr)")
case "$r" in "hold=1 why= ids=[] n=0"*) ok "(6f) passada sem falha de gancho: nenhuma reserva, a P3 não é retida: $r" ;; *) bad "(6f) reserva sem falha de gancho: '$r'" ;; esac
reset; chk wa-r1 0; echo 1 > "$WORK/d1.rc.wa-r1"; echo 0 > "$WORK/d1.apply.wa-r1"; echo 1 > "$WORK/d1.reserve.wa-r1"
r=$(passx "[$P1R]" 'x=0; _pilot_node_p2_hold_for "$P1J" || x=$?; echo "hold=$x"')
[ "$r" = "hold=1" ] && ok "(6f) a reserva do P1 NÃO retém um P0/P1 (a outra P1 segue livre para tentar)" || bad "(6f) P1 retido pela reserva: '$r'"
reset; chk wa-r1 0; echo 1 > "$WORK/d1.rc.wa-r1"; echo 0 > "$WORK/d1.apply.wa-r1"; echo 1 > "$WORK/d1.reserve.wa-r1"
r=$(PILOT_WA_NODE_RESERVE=0 passx "[$P1R]" "$(hold_expr)")
case "$r" in "hold=1 why= ids=[] n=0"*) ok "(6f) PILOT_WA_NODE_RESERVE=0 desliga a reserva: nada reservado, a P3 não é retida" ;; *) bad "(6f) PILOT_WA_NODE_RESERVE=0 não desligou: '$r'" ;; esac
r=$(PILOT_WA_NODE_RESERVE=talvez passx "[$P1R]" "$(hold_expr)")
case "$r" in "hold=0 why=reserved"*) ok "(6f) PILOT_WA_NODE_RESERVE='talvez' (ilegível): continua LIGADA — o erro de digitação nunca desliga a proteção" ;; *) bad "(6f) reserva ilegível desligou: '$r'" ;; esac
# (d) o dispatch_one PRÓPRIO do gancho (rc 2 «segura») reserva mesmo fora das passadas; um rc 1 fora delas não (o P0/P1 cai no pool do mini)
reset
r=$(run_t '_PILOT_WA_NODE_PASS=0; _PILOT_NODE_ONLY=0; _pilot_node_reserve_set "$P1J" wa-r1 "teste" 1; echo "ids=[${_PNR_RESERVED_IDS:-}]"')
[ "$r" = "ids=[]" ] && ok "(6f) rc 1 FORA das passadas (o P0/P1 cai no pool do mini): não reserva o nó" || bad "(6f) rc 1 fora das passadas reservou: '$r'"
r=$(run_t '_PILOT_WA_NODE_PASS=0; _PILOT_NODE_ONLY=0; _pilot_node_reserve_set "$P1J" wa-r1 "teste" 2; echo "ids=[${_PNR_RESERVED_IDS:-}]"')
[ "$r" = "ids=[ wa-r1 ]" ] && ok "(6f) rc 2 («segura», a bead pode estar com o nó) reserva mesmo fora das passadas" || bad "(6f) rc 2 não reservou: '$r'"
r=$(run_t '_PILOT_WA_NODE_PASS=1; _pilot_node_reserve_set "$P1J" wa-r1 "teste" 1; _pilot_node_reserve_set "$P1J" wa-r1 "de novo" 1; echo "ids=[${_PNR_RESERVED_IDS:-}] n=${_PNR_RESERVED_N:-0}"')
[ "$r" = "ids=[ wa-r1 ] n=1" ] && ok "(6f) a mesma bead reservada duas vezes conta UMA" || bad "(6f) reserva duplicada: '$r'"
r=$(run_t '_PILOT_WA_NODE_PASS=1; _pilot_node_reserve_set "$P1J" wa-r1 "teste" 1; _pilot_node_reserve_clear wa-r1; echo "ids=[${_PNR_RESERVED_IDS:-}]"; x=0; _pilot_node_p2_hold_for "$P3J" || x=$?; echo "hold=$x"' )
[ "$r" = "hold=1" ] && ok "(6f) a bead que ficou com o nó sai da reserva (clear): a P3 deixa de ser retida" || bad "(6f) clear não soltou a P3: '$r'"
# (e) falhou/ilegível: classe da bead que não se lê → NÃO reserva e AVISA (classe ilegível nunca segura trabalho); id ilegível → nada
reset
r=$(run_t '_PILOT_WA_NODE_PASS=1; _pilot_node_reserve_set "isto não é json" wa-r1 "teste" 1; echo "ids=[${_PNR_RESERVED_IDS:-}]"')
[ "$r" = "ids=[]" ] && grep -q 'classe de prioridade dela não se lê' "$WORK/lines" && ok "(6f) JSON da bead ilegível: NÃO reserva e avisa (nunca 'P0/P1' por palpite)" || bad "(6f) JSON ilegível: '$r' / $(cat "$WORK/lines" 2>/dev/null | cut -c1-200)"
r=$(run_t '_PILOT_WA_NODE_PASS=1; _pilot_node_reserve_set "$P1J" "" "teste" 1; echo "ids=[${_PNR_RESERVED_IDS:-}]"')
[ "$r" = "ids=[]" ] && ok "(6f) id vazio: não reserva" || bad "(6f) id vazio reservou: '$r'"
reset
r=$(run_t '_PNR_RESERVED_IDS=" wa-r1 "; x=0; _pilot_node_reserved_for "isto não é json" || x=$?; echo "x=$x"')
[ "$r" = "x=1" ] && grep -q 'NÃO é segurada' "$WORK/lines" && ok "(6f) reserva em pé + bead cuja classe não se lê: NÃO é segurada, com aviso" || bad "(6f) classe ilegível segurou: '$r' / $(cat "$WORK/lines" 2>/dev/null | cut -c1-200)"
# (f) a memória «released» é só de P2+ (a classe da biblioteca de ordem): a P2 sem apply fica memorizada 900 s como sempre; a P1, não
reset; chk wa-p2a 0; echo 1 > "$WORK/d1.rc.wa-p2a"
pass "[$P2A]" >/dev/null
[ "$(memo_of)" = "wa-p2a:released," ] && ok "(6f) P2 que soltou sem chegar ao apply: memória released como sempre" || bad "(6f) P2 sem apply: memo=$(memo_of)"
reset; chk wa-r1 0; echo 1 > "$WORK/d1.rc.wa-r1"
pass "[$P1R]" >/dev/null
[ "$(memo_of)" = "-" ] && grep -q 'NÃO memorizo' "$WORK/lines" && ok "(6f) P1 que soltou sem chegar ao apply: NÃO fica memorizada e o log diz por quê" || bad "(6f) P1 sem apply: memo=$(memo_of) / $(cat "$WORK/lines" 2>/dev/null | cut -c1-200)"
reset; chk wa-r1 0; echo 1 > "$WORK/d1.rc.wa-r1"
r=$(run_t '_pilot_wa_node_pass_released_memo "isto não é json" wa-zz U9; echo done'); [ "$(memo_of)" = "wa-zz:released," ] && ok "(6f) released_memo com bead ilegível: a classe não se lê → segue memorizando como antes (a regra de antes; só P0/P1 lida é isentada)" || bad "(6f) released_memo ilegível: memo=$(memo_of) r=$r"
# (g) o veredito FINAL do waiter fica guardado e a passada só-nó o consulta: waiter blind segura a P2+ lá também
reset; chk wa-w1 0; chk wa-p3a 0; echo 1 > "$WORK/d1.rc.wa-w1"; setok wa-p3a
r=$(T_WAIT=wa-w1 T_SPAWN=pilot T_SLOTS=3 passx "[$W1,$P3A]" "$(hold_expr)")
[ "$r" = "hold=0 why=waiter ids=[] n=0 wv=blind" ] && ok "(6f) waiter P1 que acabou blind: a passada só-nó (mesmo shell) retém a P3 — motivo 'waiter', veredito final 'blind'" || bad "(6f) retenção do waiter na só-nó: '$r'"
reset; chk wa-w1 0; chk wa-p3a 0; setok wa-w1 wa-p3a
r=$(T_WAIT=wa-w1 passx "[$W1,$P3A]" "$(hold_expr)")
case "$r" in "hold=1 why= "*) ok "(6f) waiter que foi ao nó (veredito não é blind/unseen): a P3 não é retida na só-nó: $r" ;; *) bad "(6f) waiter despachado reteve a P3: '$r'" ;; esac
r=$(run_t '_PY_WAIT_ID=wa-w1; x=0; _pilot_node_p2_hold_for "$P3J" || x=$?; echo "hold=$x wv=[${_PWP_WV_FINAL:-}]"')
[ "$r" = "hold=1 wv=[]" ] && ok "(6f) passada que não rodou (veredito final vazio): a P3 não é retida — vazio nunca vira 'waiter cego'" || bad "(6f) veredito vazio reteve: '$r'"
# (h) só o rc 0 da retenção do waiter segura a P2+ na só-nó: o rc 1 (não há o que reter), o 2 (classe ilegível) e o 3 (hold expirado) a deixam seguir ao nó — a peça é trocada por um falso que devolve cada rc
hf() { run_t '_pilot_wa_node_pass_hold_for() { return '"$1"'; }; x=0; _pilot_node_p2_hold_for "$P3J" || x=$?; echo "hold=$x why=[${_PNH_WHY:-}]"'; }
r=$(hf 0); [ "$r" = "hold=0 why=[waiter]" ] && ok "(6f) retenção do waiter com rc 0: a só-nó segura a P3, motivo 'waiter'" || bad "(6f) rc 0 da retenção: '$r'"
for c in 1 2 3; do
  r=$(hf $c); [ "$r" = "hold=1 why=[]" ] && ok "(6f) retenção do waiter com rc $c (1 nada a reter, 2 classe ilegível, 3 hold expirado): a só-nó NÃO segura a P3" || bad "(6f) rc $c da retenção segurou a P3: '$r'"
done
# (i) a reserva, o veredito final e a contagem de retidas valem POR VARREDURA: o que sobrou de uma passada anterior (reserva velha, veredito blind, retidas) é zerado na entrada da passada, com ela ligada e com ela desligada
reset
r=$(PX_PRE='_PNR_RESERVED_IDS=" wa-velha "; _PNR_RESERVED_N=1; _PWP_WV_FINAL=blind; _PNH_HELD=4' passx "[]" 'echo "ids=[${_PNR_RESERVED_IDS:-}] n=${_PNR_RESERVED_N:-0} wv=[${_PWP_WV_FINAL:-}] held=${_PNH_HELD:-0}"')
[ "$r" = "ids=[] n=0 wv=[] held=0" ] && ok "(6f) a passada zera na entrada a reserva, o veredito final e as retidas que sobraram da varredura anterior" || bad "(6f) resto da varredura anterior sobreviveu à passada: '$r'"
reset
r=$(T_EXEMPT=off PX_PRE='_PNR_RESERVED_IDS=" wa-velha "; _PNR_RESERVED_N=1; _PWP_WV_FINAL=blind; _PNH_HELD=4' passx "[]" 'echo "ids=[${_PNR_RESERVED_IDS:-}] n=${_PNR_RESERVED_N:-0} wv=[${_PWP_WV_FINAL:-}] held=${_PNH_HELD:-0}"')
[ "$r" = "ids=[] n=0 wv=[] held=0" ] && ok "(6f) o mesmo com a passada DESLIGADA (volta antes de tudo): o resto da varredura anterior também é zerado" || bad "(6f) resto da varredura anterior sobreviveu à passada desligada: '$r'"

echo "── (6g) ga-7xd8g8f: a P0/P1 que o classificador manda ao nó passa à frente de QUALQUER P2+, em qualquer pista — a classe manda primeiro, a pista só desempata"
# Decisão do Athos 02/11 (AskUserQuestion do Mayor, «Pode, e leve P0/P1 lá»): opção A (a P2/P3 segue usando o nó quando a P0/P1 que espera é mini-only) + opção C (a P0/P1 que PODE ir ao nó vai primeiro). Antes a passada andava pista a pista (small → big): uma P3 da small com
# veredito node tomava a vaga do nó, e as 30 sondas / 120 s do orçamento, antes de uma P0 da big ser olhada. Medido em 02/11 (24 h, .gc/wa-node-exempt.jsonl): 34 de 56 passadas pararam por orçamento (12 sondas · 22 segundos) e NENHUMA dessas sondou a big.
H0B="$(jbp 0 wa-h0b U1 wa-worker story:approved)"; H1B="$(jbp 1 wa-h1b U1 wa-worker story:approved)"; H1S="$(jbp 1 wa-h1s U1 wa-worker story:approved)"
P3S="$(jbp 3 wa-p3s U1 wa-worker story:approved)"; P3B="$(jbp 3 wa-p3b U1 wa-worker story:approved)"; P9S="$(jbp 9 wa-p9s U1 wa-worker story:approved)"
probed_order() { [ -f "$WORK/wnd.calls" ] && awk '{printf "%s ", $2}' "$WORK/wnd.calls" || printf -- '-'; }
# (a) a P3 da small e a P0 da big, as duas com veredito node, UMA vaga: a P0 fica com o nó
reset; chk wa-p3s 0; chk wa-h0b 0; setok wa-p3s wa-h0b
r=$(pass "[$P3S]" "[$H0B]")
[ "$(d1)" = "wa-h0b big feature pass=1;" ] && ok "(a) P3 na small + P0 na big, ambas node, 1 vaga: a P0 vai ao nó PRIMEIRO (era a P3, por andar a small antes)" || bad "(a) a P3 tomou a vaga da P0: $(d1)"
[ "$r" = "S=wa-p3s B= SS=5 BS=4 D=1 C=1/0 PASSFLAG=0" ] && ok "(a) estado final: a P0 saiu da big e consumiu a vaga DA BIG; a P3 segue na small — $r" || bad "(a) estado final: $r"
summ | jq -e '.kept==1 and .stopped=="keep-limit"' >/dev/null 2>&1 && ok "(a) resumo: kept=1, a passada parou por limite de vagas (a P3 não foi tentada)" || bad "(a) resumo: $(summ | cut -c1-300)"
reset; chk wa-p3s 0; chk wa-h0b 0; setok wa-p3s wa-h0b
T_SPAWN=pilot T_SLOTS=3 pass "[$P3S]" "[$H0B]" >/dev/null
[ "$(d1)" = "wa-h0b big feature pass=1;wa-p3s small feature pass=1;" ] && ok "(b) com 3 vagas: a P0 primeiro e a P3 depois — o nó continua adiantando a P3 quando há vaga sobrando" || bad "(b) ordem com 3 vagas: $(d1)"
# (c) política A (decisão do Athos): a P0 é mini-only → NÃO espera nem segura o nó; a P3 com veredito node usa a capacidade própria do nó
reset; chk wa-h0b 10; chk wa-p3s 0; setok wa-p3s
pass "[$P3S]" "[$H0B]" >/dev/null
[ "$(d1)" = "wa-p3s small feature pass=1;" ] && [ "$(memo_of)" = "wa-h0b:mini," ] && ok "(c) P0 mini-only na big + P3 node na small: a P3 vai ao nó (o nó é capacidade própria) e a P0 vira memória mini" || bad "(c) a P0 mini-only segurou a P3: d1=$(d1) memo=$(memo_of)"
reset; chk wa-h0b 11; chk wa-p3s 0; setok wa-p3s
pass "[$P3S]" "[$H0B]" >/dev/null
[ "$(d1)" = "wa-p3s small feature pass=1;" ] && ok "(c) P0 com veredito unknown (a passada não sabe) NÃO segura a P3 sozinha: segurar é do waiter da cessão (6c), não da ordem" || bad "(c) P0 unknown segurou a P3: $(d1)"
# (d) o orçamento de sondas vai primeiro para a P0/P1, em qualquer pista
reset; chk wa-p3s 0; chk wa-h0b 11
T_PROBES=1 pass "[$P3S]" "[$H0B]" >/dev/null
[ "$(wnd_calls)" = 1 ] && grep -q 'wa-h0b' "$WORK/wnd.calls" && ok "(d) 1 sonda no orçamento, a P0 está na big e a P3 na small: a sonda vai para a P0 (antes ia para a P3 e a big nem era olhada)" || bad "(d) a sonda foi para $(probed_order)"
summ | jq -e '.probed==1 and .stopped=="budget-probes"' >/dev/null 2>&1 && ok "(d) resumo: probed=1 stopped=budget-probes" || bad "(d) resumo: $(summ | cut -c1-300)"
# (e) as duas rodadas PARTICIONAM as pistas: cada bead é sondada UMA vez, nenhuma some, e a ordem é hot (small, big) e depois rest (small, big)
reset; for i in h1s h0b p3s p3b; do chk wa-$i 10; done
pass "[$P3S,$H1S]" "[$H0B,$P3B]" >/dev/null
[ "$(probed_order)" = "wa-h1s wa-h0b wa-p3s wa-p3b " ] && ok "(e) ordem das sondas: P1 da small, P0 da big (rodada hot), depois P3 da small e P3 da big (rodada rest) — 4 beads, cada uma uma vez" || bad "(e) ordem/partição: '$(probed_order)'"
summ | jq -e '.wa_candidates==4 and .probed==4 and .mini==4' >/dev/null 2>&1 && ok "(e) resumo: wa_candidates=4 probed=4 (as rodadas somam as pistas inteiras)" || bad "(e) resumo: $(summ | cut -c1-300)"
# limite conhecido (fora do que o Athos pediu): DENTRO da rodada hot a ordem das pistas continua small → big; P0 contra P1 entre pistas não é reordenado
reset; chk wa-h1s 0; chk wa-h0b 0; setok wa-h1s wa-h0b
pass "[$H1S]" "[$H0B]" >/dev/null
[ "$(d1)" = "wa-h1s small feature pass=1;" ] && ok "(e) limite conhecido: P1 da small e P0 da big na MESMA rodada hot, 1 vaga — a small vem antes (a ordem entre P0 e P1 de pistas diferentes não é o que a decisão de 02/11 muda)" || bad "(e) ordem dentro da rodada hot: $(d1)"
# (f) prioridade que a biblioteca não lê (classe 5): «não sei a classe» NUNCA passa à frente de ninguém, mas também não some
reset; chk wa-p9s 0; chk wa-h0b 0; setok wa-p9s wa-h0b
pass "[$P9S]" "[$H0B]" >/dev/null
[ "$(d1)" = "wa-h0b big feature pass=1;" ] && ok "(f) prioridade ilegível na small + P0 na big, 1 vaga: a P0 passa à frente (a ilegível cai na rodada rest)" || bad "(f) a ilegível passou à frente da P0: $(d1)"
reset; chk wa-p9s 0; chk wa-h0b 0; setok wa-p9s wa-h0b
T_SPAWN=pilot T_SLOTS=3 pass "[$P9S]" "[$H0B]" >/dev/null
[ "$(d1)" = "wa-h0b big feature pass=1;wa-p9s small feature pass=1;" ] && ok "(f) com 3 vagas a prioridade ilegível também é tentada (na rodada rest): nenhuma bead some na partição" || bad "(f) a prioridade ilegível sumiu: $(d1)"
# (f2) a fronteira das rodadas é 1|2: a P2 (classe 2) é da rodada rest, não some nem entra na hot
reset; chk wa-p2a 0; chk wa-h0b 0; setok wa-p2a wa-h0b
T_SPAWN=pilot T_SLOTS=3 pass "[$P2A]" "[$H0B]" >/dev/null
[ "$(d1)" = "wa-h0b big feature pass=1;wa-p2a small feature pass=1;" ] && ok "(f2) P2 na small + P0 na big, 3 vagas: a P0 primeiro e a P2 depois (a classe 2 é da rodada rest)" || bad "(f2) fronteira P1|P2: $(d1)"
# (g) biblioteca de ordem ausente (WORK_ORDER_JQ_DEFS vazio): não se sabe a classe de ninguém → UMA rodada sem filtro, a ordem de antes (pista a pista), e AVISA — nunca «nada a fazer»
reset; chk wa-p3s 0; chk wa-h0b 0; setok wa-p3s wa-h0b
SJ="[$P3S]" BJ="[$H0B]" T_SPAWN=pilot T_SLOTS=3 run_t 'WORK_ORDER_JQ_DEFS=""; SMALL_CANDIDATES="$SJ"; BIG_CANDIDATES="$BJ"; SMALL_COUNT=1; BIG_COUNT=1; _pilot_wa_node_pass; echo done' >/dev/null
[ "$(d1)" = "wa-p3s small feature pass=1;wa-h0b big feature pass=1;" ] && ok "(g) sem a biblioteca de ordem: as duas beads são tentadas, pista a pista (small → big) — nada some e nada é tratado como vazio" || bad "(g) sem biblioteca: $(d1)"
grep -q 'ga-7xd8g8f: a biblioteca de ordem' "$WORK/lines" 2>/dev/null && ok "(g) …e o aviso diz que a P0/P1 da big NÃO passa à frente nesta varredura" || bad "(g) sem aviso da biblioteca ausente: $(cut -c1-160 "$WORK/lines" 2>/dev/null | tr '\n' '|')"
# (h) a linha da sonda guarda a prioridade QUE A PASSADA LEU (a de hoje não serve: wa-mb4goy foi sondada como P3 e hoje é P1); ilegível → null, nunca 0
reset; for i in h0b p3s p9s; do chk wa-$i 10; done
pass "[$P3S,$P9S]" "[$H0B]" >/dev/null
r=$(jq -rs '[.[] | select(.event=="wa-node-pass-probe") | "\(.bead)=\(.prio)"] | sort | join(",")' "$PLOG" 2>/dev/null)
[ "$r" = "wa-h0b=0,wa-p3s=3,wa-p9s=null" ] && ok "(h) a linha de sonda traz prio: P0→0, P3→3, prioridade ilegível→null (não 0) — $r" || bad "(h) prio na linha da sonda: '$r'"
reset; chk wa-h0b 10
SJ="[]" BJ="[$H0B]" run_t 'WORK_ORDER_JQ_DEFS=""; SMALL_CANDIDATES="$SJ"; BIG_CANDIDATES="$BJ"; SMALL_COUNT=0; BIG_COUNT=1; _pilot_wa_node_pass; echo done' >/dev/null
[ "$(jq -rs '[.[] | select(.event=="wa-node-pass-probe") | .prio] | map(tostring) | join(",")' "$PLOG" 2>/dev/null)" = "null" ] && ok "(h) sem a biblioteca (classe que não vem): prio=null, a sonda continua sendo gravada" || bad "(h) prio sem biblioteca: $(cat "$PLOG" 2>/dev/null | cut -c1-200)"
# (i) shadow só observa: as duas rodadas não duplicam a linha-sombra nem mexem na pista
reset; for i in h1s h0b p3s p3b; do chk wa-$i 0; done
r=$(T_EXEMPT=shadow pass "[$P3S,$H1S]" "[$H0B,$P3B]")
[ "$r" = "S=wa-p3s,wa-h1s B=wa-h0b,wa-p3b SS=5 BS=5 D=0 C=2/2 PASSFLAG=0" ] && [ "$(d1)" = "-" ] && ok "(i) shadow: as pistas e as vagas ficam como estavam e nada é despachado — $r" || bad "(i) shadow mexeu no estado: $r d1=$(d1)"
[ "$(jq -rs '[.[] | select(.event=="wa-node-pass-shadow") | .bead] | sort | join(",")' "$PLOG" 2>/dev/null)" = "wa-h0b,wa-h1s,wa-p3b,wa-p3s" ] && ok "(i) shadow: uma linha-sombra por bead (4 beads, cada uma uma vez — a rodada rest não relê a hot)" || bad "(i) linhas-sombra: $(jq -rs '[.[] | select(.event=="wa-node-pass-shadow") | .bead] | join(",")' "$PLOG" 2>/dev/null)"
# (j) pista ilegível: UM aviso por varredura (a 2ª rodada lê a mesma pista e repetiria a mesma causa), e a outra pista segue sendo percorrida
reset; chk wa-p3b 0; setok wa-p3b
pass "isto não é json" "[$P3B]" >/dev/null
[ "$(grep -c 'não é uma lista que eu leia' "$WORK/lines" 2>/dev/null)" = 1 ] && [ "$(d1)" = "wa-p3b big feature pass=1;" ] && ok "(j) pista small ilegível: UM aviso (não dois, um por rodada) e a big é percorrida" || bad "(j) avisos=$(grep -c 'não é uma lista que eu leia' "$WORK/lines" 2>/dev/null) d1=$(d1)"
# (k) o nó cheio (apply rc 12) com a P0 na mão para a passada inteira: a P3 NÃO toma a vaga que a P0 acabou de tentar
reset; chk wa-h0b 0; chk wa-p3s 0; echo 1 > "$WORK/d1.rc.wa-h0b"; echo 12 > "$WORK/d1.apply.wa-h0b"; setok wa-p3s
T_SPAWN=pilot T_SLOTS=3 pass "[$P3S]" "[$H0B]" >/dev/null
[ "$(d1)" = "wa-h0b big feature pass=1;" ] && summ | jq -e '.stopped=="capacity" and .kept==0' >/dev/null 2>&1 && ok "(k) P0 com veredito node e o nó cheio (rc 12): a passada PARA, a P3 nem é tentada" || bad "(k) a P3 passou depois do rc 12 da P0: d1=$(d1) $(summ | cut -c1-200)"
# (l) o waiter da cessão continua com a pista dele primeiro DENTRO da rodada hot (6b-b); uma P0 não-waiter da outra pista vem depois dele
reset; chk wa-h1b 0; chk wa-h0s 0; setok wa-h1b wa-h0s; H0S="$(jbp 0 wa-h0s U1 wa-worker story:approved)"
T_WAIT=wa-h1b pass "[$H0S]" "[$H1B]" >/dev/null
[ "$(d1)" = "wa-h1b big feature pass=1;" ] && ok "(l) waiter P1 na big + P0 não-waiter na small, 1 vaga: a pista do waiter vai primeiro dentro da rodada hot (a regra do 6b segue valendo)" || bad "(l) waiter: $(d1)"

echo "── (6h) ga-31u0zl7: o unknown que é só falta de prova vai ao nó (PILOT_WA_NODE_UNKNOWN_TO_NODE off|shadow|on|auto)"
MARK="$WORK/city/.gc/wa-node-unknown-shadow.done"
promote() { local i; for i in "$@"; do : > "$WORK/chk.$i.promote"; done; }
u2m() { run_t '_pilot_wa_node_pass_mode; _pilot_wa_node_pass_u2n_mode; echo "$_PWP_U2N $_PWP_U2N_AUTO"'; }
# (a) a tabela do botão: três estados, e o duvidoso cai no inerte (off), nunca no «ligado por engano»
reset; r=$(T_U2N_UNSET=1 u2m);          [ "$r" = "shadow 1" ] && ok "botão AUSENTE e sem marcador: shadow (a sombra que falta; auto=1)" || bad "botão ausente: '$r'"
reset; : > "$MARK"; r=$(T_U2N_UNSET=1 u2m); [ "$r" = "on 0" ] && ok "botão AUSENTE e marcador presente: on" || bad "botão ausente + marcador: '$r'"
reset; r=$(T_U2N=auto u2m);             [ "$r" = "shadow 1" ] && ok "auto sem marcador: shadow" || bad "auto sem marcador: '$r'"
reset; : > "$MARK"; r=$(T_U2N=auto u2m);    [ "$r" = "on 0" ] && ok "auto com marcador: on" || bad "auto com marcador: '$r'"
reset; mkdir "$MARK"; r=$(T_U2N=auto u2m);  [ "$r" = "shadow 1" ] && ok "auto com marcador que NÃO se lê (diretório): shadow — ligar sem a prova de que a sombra rodou é o que não se faz" || bad "marcador diretório: '$r'"
rmdir "$MARK" 2>/dev/null
for combo in "on|on 0" "shadow|shadow 0" "off|off 0" "|off 0" "ON|off 0" "bogus|off 0" "true|off 0" "1|off 0" " on|off 0"; do
  v="${combo%%|*}"; want="${combo#*|}"; reset
  r=$(T_U2N="$v" u2m); [ "$r" = "$want" ] && ok "botão='$v' → $want (vazio e erro de digitação = off)" || bad "botão='$v' deu '$r' (esperado $want)"
done
reset; r=$(T_ROUTE=label T_U2N=on u2m);                [ "$r" = "off 0" ] && ok "rota label: off (o apply do modo label recusa base que não é label)" || bad "rota label: '$r'"
reset; r=$(T_ROUTE=shadow T_EXEMPT=shadow T_U2N=on u2m); [ "$r" = "off 0" ] && ok "rota shadow: off" || bad "rota shadow: '$r'"
reset; r=$(T_EXEMPT=shadow T_U2N=on u2m);              [ "$r" = "shadow 0" ] && ok "passada em modo shadow (nada despacha) com botão on: shadow, nunca on" || bad "passada shadow: '$r'"
reset; r=$(T_EXEMPT=off T_U2N=on u2m);                 [ "$r" = "off 0" ] && ok "passada desligada: off" || bad "passada off: '$r'"
reset; r=$(T_DRY=1 T_U2N=on u2m);                      [ "$r" = "off 0" ] && ok "DRY_RUN: off" || bad "dry-run: '$r'"
# (b) o 3º argumento do check: o ambiente só existe quando se pede, e só com o valor exato
ckacc() { ( eval "$PRELUDE"; _pilot_wa_node_pass_check "$1" "$WORK/store" "${2-}"; echo "$_PWP_V ${_PWP_BASIS:-}" ) 2>&1 | tail -1; }
accept_seen() { awk -v i="$1" '$2 == i {print $3}' "$WORK/wnd.accept" 2>/dev/null | tail -1; }
reset; chk wa-a 11; promote wa-a
r=$(ckacc wa-a sem-prova); [ "$r" = "node sem-prova" ] && [ "$(accept_seen wa-a)" = "ACCEPT=sem-prova" ] && ok "check com o 3º argumento sem-prova: o script recebe WA_NODE_ACCEPT_UNKNOWN=sem-prova e a bead promovida volta node/sem-prova" || bad "check com sem-prova: '$r' / $(accept_seen wa-a)"
reset; chk wa-a 11; promote wa-a
r=$(ckacc wa-a); [ "$r" = "unknown " ] && [ "$(accept_seen wa-a)" = "ACCEPT=" ] && ok "check SEM o argumento: o script recebe a variável VAZIA e a bead segue unknown (o de sempre)" || bad "check sem argumento: '$r' / $(accept_seen wa-a)"
reset; chk wa-a 11; promote wa-a
r=$(ckacc wa-a true); [ "$r" = "unknown " ] && [ "$(accept_seen wa-a)" = "ACCEPT=" ] && ok "check com argumento ilegível (true): tratado como ausente — o valor exato é o único que liga" || bad "check com true: '$r' / $(accept_seen wa-a)"
reset; chk wa-a 0
r=$(ckacc wa-a sem-prova); [ "$r" = "node text" ] && ok "node de verdade com o argumento: continua node/text (a base não muda)" || bad "node de verdade: '$r'"
# (c) a passada inteira
U1="$(jb wa-u1 U1 wa-worker story:approved)"; U2="$(jb wa-u2 U1 wa-worker story:approved)"; G1="$(jb wa-g1 U1 wa-worker story:approved)"
SU="[$U1,$U2,$G1]"
passenv() { SJ="$1" run_t 'SMALL_CANDIDATES="$SJ"; BIG_CANDIDATES="[]"; SMALL_COUNT=$(echo "$SMALL_CANDIDATES"|jq length); BIG_COUNT=0; _pilot_wa_node_pass; echo "D=$DISPATCHED ENV=${WA_NODE_ACCEPT_UNKNOWN-UNSET}"'; }
acc_of() { awk -v i="$1" '$1 == i {print $2}' "$WORK/d1.accept" 2>/dev/null | tail -1; }
# T1 — shadow explícito: grava «iria ao nó», não despacha, memoriza 15 min (released) e não 1 h, e NÃO escreve o marcador
reset; chk wa-u1 11; promote wa-u1; chk wa-u2 11; chk wa-g1 10
r=$(T_U2N=shadow passenv "$SU")
[ "$r" = "D=0 ENV=UNSET" ] && [ "$(d1)" = "-" ] && ok "shadow: nenhuma bead despachada e o ambiente fica limpo — $r" || bad "shadow despachou ou vazou o ambiente: $r / d1=$(d1)"
jq -e 'select(.event=="wa-node-pass-shadow-unknown" and .bead=="wa-u1" and .basis=="sem-prova" and .u2n_mode=="shadow" and .prio==2)' "$PLOG" >/dev/null 2>&1 && ok "shadow: grava wa-node-pass-shadow-unknown da wa-u1 (base sem-prova, modo, prioridade lida)" || bad "shadow: linha ausente: $(cat "$PLOG" 2>/dev/null | cut -c1-300)"
[ "$(jq -c 'select(.event=="wa-node-pass-shadow-unknown")' "$PLOG" | wc -l | tr -d ' ')" = 1 ] && ok "shadow: SÓ a wa-u1 gera a linha (a wa-u2, unknown por outro caminho, não)" || bad "shadow: linhas demais"
jq -e 'select(.event=="wa-node-pass-probe" and .bead=="wa-u1" and .verdict=="unknown" and .basis=="sem-prova")' "$PLOG" >/dev/null 2>&1 && ok "shadow: a linha da sonda guarda verdict=unknown com basis=sem-prova (é o «iria ao nó» da sombra)" || bad "shadow: sonda: $(jq -c 'select(.event=="wa-node-pass-probe" and .bead=="wa-u1")' "$PLOG" | cut -c1-300)"
[ "$(memo_of)" = "wa-g1:mini,wa-u1:released,wa-u2:unknown," ] && ok "shadow: a sombra memoriza released (15 min), o unknown comum segue unknown (1 h)" || bad "shadow: memória '$(memo_of)'"
summ | jq -e '.unknown_shadow==1 and .node_from_unknown==0 and .kept_from_unknown==0 and .u2n_mode=="shadow" and .unknown==2 and .kept==0' >/dev/null 2>&1 && ok "shadow: resumo com unknown_shadow=1 node_from_unknown=0 kept_from_unknown=0 u2n_mode=shadow" || bad "shadow: resumo $(summ | cut -c1-400)"
[ "$(accept_seen wa-u1)" = "ACCEPT=sem-prova" ] && [ ! -e "$MARK" ] && ok "shadow explícito: o check pediu a promoção e o marcador NÃO foi escrito (só o auto escreve)" || bad "shadow: accept=$(accept_seen wa-u1) marcador=$([ -e "$MARK" ] && echo sim || echo nao)"
grep -q 'unknown→nó (modo shadow): promovidas=0 despachadas=0 sombra=1' "$WORK/lines" && ok "shadow: o log da varredura diz «unknown→nó (modo shadow): promovidas=0 despachadas=0 sombra=1»" || bad "shadow: log $(grep 'passada de WA' "$WORK/lines" | cut -c1-500)"
# T2 — on: a promovida vai ao despacho COM o ambiente; a node de verdade vai SEM; o ambiente é limpo depois
reset; chk wa-u1 11; promote wa-u1; chk wa-u2 11; chk wa-g1 0; setok wa-u1 wa-g1
r=$(T_U2N=on T_SPAWN=pilot T_SLOTS=3 passenv "$SU")
[ "$r" = "D=2 ENV=UNSET" ] && ok "on: duas despachadas e o ambiente limpo depois — $r" || bad "on: $r"
[ "$(d1)" = "wa-u1 small feature pass=1;wa-g1 small feature pass=1;" ] && ok "on: dispatch_one para wa-u1 (promovida) e wa-g1 (node de verdade), nessa ordem; wa-u2 (unknown comum) não" || bad "on: chamadas $(d1)"
[ "$(acc_of wa-u1)" = sem-prova ] && ok "on: o apply da promovida herda WA_NODE_ACCEPT_UNKNOWN=sem-prova" || bad "on: ambiente da wa-u1 = '$(acc_of wa-u1)'"
[ "$(acc_of wa-g1)" = UNSET ] && ok "on: o apply da node de VERDADE NÃO recebe a variável (só a promovida a carrega)" || bad "on: ambiente da wa-g1 = '$(acc_of wa-g1)'"
summ | jq -e '.node_from_unknown==1 and .kept_from_unknown==1 and .kept==2 and .node==2 and .unknown_shadow==0 and .u2n_mode=="on"' >/dev/null 2>&1 && ok "on: resumo node_from_unknown=1 kept_from_unknown=1 (kept=2 node=2)" || bad "on: resumo $(summ | cut -c1-400)"
jq -e 'select(.event=="wa-node-pass-probe" and .bead=="wa-u1" and .verdict=="node" and .basis=="sem-prova" and (.classes == ["sem-prova-de-codigo-e-teste"]))' "$PLOG" >/dev/null 2>&1 && ok "on: a linha da sonda guarda verdict=node basis=sem-prova com o motivo original" || bad "on: sonda $(jq -c 'select(.event=="wa-node-pass-probe" and .bead=="wa-u1")' "$PLOG" | cut -c1-300)"
[ "$(memo_of)" = "wa-u2:unknown," ] && ok "on: só o unknown comum entra na memória (a promovida despachada e a node não)" || bad "on: memória '$(memo_of)'"
# T3 — on, mas o apply desmente (rc 11): a bead volta a unknown na memória, conta falha, e o ambiente também é limpo
reset; chk wa-u1 11; promote wa-u1; echo 1 > "$WORK/d1.rc.wa-u1"; echo 11 > "$WORK/d1.apply.wa-u1"
r=$(T_U2N=on passenv "[$U1]")
[ "$r" = "D=0 ENV=UNSET" ] && [ "$(memo_of)" = "wa-u1:unknown," ] && summ | jq -e '.node_from_unknown==1 and .kept_from_unknown==0 and .released==1' >/dev/null 2>&1 && ok "on, apply rc 11: ambiente limpo, memória unknown, node_from_unknown=1 kept_from_unknown=0 released=1" || bad "on com apply 11: $r / $(memo_of) / $(summ | cut -c1-300)"
# T4 — botão off: o check NÃO pede a promoção, nada é registrado, a bead é o unknown de sempre
reset; chk wa-u1 11; promote wa-u1
r=$(T_U2N=off passenv "[$U1]")
[ "$r" = "D=0 ENV=UNSET" ] && [ "$(accept_seen wa-u1)" = "ACCEPT=" ] && [ "$(memo_of)" = "wa-u1:unknown," ] && ! grep -q shadow-unknown "$PLOG" && summ | jq -e '.u2n_mode=="off" and .unknown_shadow==0 and .node_from_unknown==0' >/dev/null 2>&1 && ok "off: o check vai com a variável VAZIA, a bead é o unknown de sempre (memória 1 h), sem linha-sombra" || bad "off: $r / accept=$(accept_seen wa-u1) / $(memo_of) / $(summ | cut -c1-300)"
# T5 — auto sem marcador: esta passada é a sombra e ESCREVE o marcador; a passada seguinte (marcador presente) liga
reset; chk wa-u1 11; promote wa-u1; chk wa-u2 11
r=$(T_U2N_UNSET=1 passenv "[$U1,$U2]")
[ "$r" = "D=0 ENV=UNSET" ] && [ -s "$MARK" ] && ok "auto sem marcador: a passada é sombra (nada despachado) e GRAVA o marcador (com a hora)" || bad "auto/sombra: $r / marcador=$([ -e "$MARK" ] && echo sim || echo nao)"
grep -q 'a passada-sombra rodou (sondadas=2, respondidas=2, unknown que iria ao nó=1)' "$WORK/lines" && ok "auto: o log diz que a sombra rodou (sondadas=2, respondidas=2, iria ao nó=1) e onde está o marcador" || bad "auto: log $(grep 'ga-31u0zl7' "$WORK/lines" | cut -c1-400)"
summ | jq -e '.u2n_mode=="shadow" and .unknown_shadow==1' >/dev/null 2>&1 && ok "auto/sombra: resumo u2n_mode=shadow unknown_shadow=1" || bad "auto/sombra: resumo $(summ | cut -c1-300)"
reset; chk wa-u1 11; promote wa-u1; chk wa-u2 11; setok wa-u1; : > "$MARK"
r=$(T_U2N_UNSET=1 passenv "[$U1,$U2]")
[ "$r" = "D=1 ENV=UNSET" ] && [ "$(acc_of wa-u1)" = sem-prova ] && summ | jq -e '.u2n_mode=="on" and .node_from_unknown==1 and .kept_from_unknown==1' >/dev/null 2>&1 && ok "auto COM marcador: a passada seguinte é on — a promovida despacha com o ambiente" || bad "auto/on: $r / $(summ | cut -c1-300)"
# T6 — auto sem sonda NÃO conta como sombra: marcador não é escrito
reset; r=$(T_U2N_UNSET=1 passenv "[]"); [ ! -e "$MARK" ] && ok "auto, passada sem candidata: NENHUMA sonda → sem marcador (a sombra não rodou)" || bad "auto sem sonda escreveu o marcador"
reset; OW="$(jb wa-o1 U1 wa-worker story:approved mila-wa)"; r=$(T_U2N_UNSET=1 passenv "[$OW]"); [ ! -e "$MARK" ] && ok "auto, só bead com dono (pulada antes da sonda): sem marcador" || bad "auto, bead com dono escreveu o marcador"
reset; chk wa-u1 11; promote wa-u1
r=$(T_U2N_UNSET=1 SJ="[$U1]" run_t 'PILOT_WA_NODE_SCRIPTS="$WORK/nao-existe"; SMALL_CANDIDATES="$SJ"; BIG_CANDIDATES="[]"; SMALL_COUNT=1; BIG_COUNT=0; _pilot_wa_node_pass; echo "stop=$_PWP_LAST_STOP"')
[ "$r" = "stop=check-missing" ] && [ ! -e "$MARK" ] && ok "auto com o script do check ausente (check-missing): a sonda não provou nada → sem marcador" || bad "auto/check-missing: $r / marcador=$([ -e "$MARK" ] && echo sim || echo nao)"
# T6b — gate-fix 1: sonda SEM resposta (timeout, saída que não é veredito) não prova que a sombra rodou; UMA resposta (node, mini ou unknown) basta
for rcx in 124 99; do
  reset; chk wa-u1 "$rcx"; chk wa-u2 "$rcx"
  r=$(T_U2N_UNSET=1 passenv "[$U1,$U2]"); [ ! -e "$MARK" ] && ok "auto, todas as sondas sem resposta (rc $rcx do check): sondou, mas NÃO escreve o marcador" || bad "auto com sondas sem resposta (rc $rcx) escreveu o marcador"
done
reset; chk wa-u1 124; chk wa-u2 11; promote wa-u2
r=$(T_U2N_UNSET=1 passenv "[$U1,$U2]"); [ -s "$MARK" ] && grep -q 'sondadas=2, respondidas=1,' "$WORK/lines" && ok "auto, 1 timeout + 1 unknown respondido: UMA resposta basta — marcador escrito e o log conta sondadas=2, respondidas=1" || bad "auto misto: marcador=$([ -e "$MARK" ] && echo sim || echo nao) / $(grep 'ga-31u0zl7' "$WORK/lines" | cut -c1-300)"
reset; chk wa-g1 10
r=$(T_U2N_UNSET=1 passenv "[$G1]"); [ -s "$MARK" ] && ok "auto, só um mini respondido: o classificador respondeu — marcador escrito" || bad "auto com só um mini: sem marcador"
reset; chk wa-g1 0; setok wa-g1
r=$(T_U2N_UNSET=1 passenv "[$G1]"); [ -s "$MARK" ] && ok "auto, só um node respondido: marcador escrito" || bad "auto com só um node: sem marcador"
# T7 — marcador que não grava: avisa e a passada seguinte é sombra de novo
reset; chk wa-u1 11; promote wa-u1; : > "$WORK/notadir"
r=$(T_U2N_UNSET=1 SJ="[$U1]" run_t 'PILOT_WA_NODE_UNKNOWN_MARKER="$WORK/notadir/sub/x.done"; SMALL_CANDIDATES="$SJ"; BIG_CANDIDATES="[]"; SMALL_COUNT=1; BIG_COUNT=0; _pilot_wa_node_pass; echo "D=$DISPATCHED"')
[ "$r" = "D=0" ] && grep -q 'WARN ga-31u0zl7: não consegui gravar o marcador da sombra' "$WORK/lines" && [ ! -e "$WORK/notadir/sub/x.done" ] && ok "marcador que não grava: AVISA, nada é despachado e a próxima passada será sombra de novo" || bad "marcador que não grava: $r / $(grep ga-31u0zl7 "$WORK/lines" | cut -c1-300)"
rm -f "$WORK/notadir"
# T8 — a P0/P1 da sombra NÃO é memorizada (tentada de novo na próxima passada), a P2 é
reset; V1="$(jbp 1 wa-v1 U1 wa-worker story:approved)"; chk wa-v1 11; promote wa-v1
r=$(T_U2N=shadow passenv "[$V1]")
[ "$(memo_of)" = "-" ] && jq -e 'select(.event=="wa-node-pass-shadow-unknown" and .bead=="wa-v1" and .prio==1)' "$PLOG" >/dev/null 2>&1 && ok "sombra de P1: a linha sai com prio=1 e a bead NÃO entra na memória (P0/P1 é tentada na varredura seguinte)" || bad "sombra de P1: memória '$(memo_of)' / $(cat "$PLOG" 2>/dev/null | cut -c1-200)"
# T9 — o waiter da cessão que a sombra olha fica blind (não se sabe se irá), como com qualquer unknown
reset; chk wa-w1 11; promote wa-w1
T_WAIT=wa-w1 T_U2N=shadow passenv "[$W1]" >/dev/null
summ | jq -e '.waiter=="wa-w1" and .waiter_verdict=="blind"' >/dev/null 2>&1 && ok "waiter promovido pela sombra: veredito blind (a retenção da P2+ segue valendo)" || bad "waiter na sombra: $(summ | cut -c1-300)"
# T10 — rota label: o botão é off e o check vai sem a promoção
reset; L1="$(jb wa-l1 U1 wa-worker story:approved,node:ok)"; chk wa-l1 11; promote wa-l1
r=$(T_ROUTE=label T_U2N=on passenv "[$L1]")
[ "$(accept_seen wa-l1)" = "ACCEPT=" ] && [ "$r" = "D=0 ENV=UNSET" ] && ok "rota label com o botão on: o check vai sem a promoção (o apply do modo label recusaria)" || bad "rota label: $r / accept=$(accept_seen wa-l1)"
# T11 — o script promoveu (node/sem-prova) mas o botão está off: NÃO despacha (o inerte), e deixa a linha-sombra
reset; chk wa-u1 0; echo sem-prova > "$WORK/chk.wa-u1.basis"; setok wa-u1
r=$(T_U2N=off passenv "[$U1]")
[ "$r" = "D=0 ENV=UNSET" ] && [ "$(d1)" = "-" ] && jq -e 'select(.event=="wa-node-pass-shadow-unknown" and .bead=="wa-u1" and .u2n_mode=="off")' "$PLOG" >/dev/null 2>&1 && ok "node/sem-prova com o botão off (o script promoveu sem ser pedido): NÃO despacha e deixa a linha-sombra" || bad "sem-prova com botão off: $r / d1=$(d1)"
# T10b — `sinais`: o que o classificador pôs no info (só o prefixo, sem repetição), em três estados: lista / [] / null
reset; chk wa-u1 11; promote wa-u1; echo '["palavra-mole:banco-de-dados","dado-de-lead:leads","palavra-mole:credencial","envio-whatsapp:x"]' > "$WORK/chk.wa-u1.info"
chk wa-u2 11; promote wa-u2; echo '[]' > "$WORK/chk.wa-u2.info"
chk wa-u3 11; promote wa-u3
U3="$(jb wa-u3 U1 wa-worker story:approved)"
T_U2N=shadow passenv "[$U1,$U2,$U3]" >/dev/null
jq -e 'select(.event=="wa-node-pass-probe" and .bead=="wa-u1" and .sinais == ["dado-de-lead","envio-whatsapp","palavra-mole"])' "$PLOG" >/dev/null 2>&1 && ok "sinais: a sonda guarda os PREFIXOS do info, sem repetir e em ordem (palavra-mole 2x vira 1)" || bad "sinais da wa-u1: $(jq -c 'select(.event=="wa-node-pass-probe" and .bead=="wa-u1")' "$PLOG" | cut -c1-300)"
jq -e 'select(.event=="wa-node-pass-shadow-unknown" and .bead=="wa-u1" and .sinais == ["dado-de-lead","envio-whatsapp","palavra-mole"])' "$PLOG" >/dev/null 2>&1 && ok "sinais: a linha-sombra também os carrega (é o que se cruza com a taxa de devolução)" || bad "sinais na sombra: $(jq -c 'select(.event=="wa-node-pass-shadow-unknown" and .bead=="wa-u1")' "$PLOG" | cut -c1-300)"
jq -e 'select(.event=="wa-node-pass-probe" and .bead=="wa-u2" and (has("sinais")) and .sinais == [])' "$PLOG" >/dev/null 2>&1 && ok "sinais: info [] = o classificador NÃO pôs sinal nenhum -> []" || bad "sinais da wa-u2 (info vazio): $(jq -c 'select(.event=="wa-node-pass-probe" and .bead=="wa-u2")' "$PLOG" | cut -c1-300)"
jq -e 'select(.event=="wa-node-pass-probe" and .bead=="wa-u3" and (has("sinais")) and .sinais == null)' "$PLOG" >/dev/null 2>&1 && ok "sinais: info AUSENTE = não li -> null (nunca [] nem «sem sinal»)" || bad "sinais da wa-u3 (sem info): $(jq -c 'select(.event=="wa-node-pass-probe" and .bead=="wa-u3")' "$PLOG" | cut -c1-300)"
reset; chk wa-u1 11; echo '"palavra-mole:x"' > "$WORK/chk.wa-u1.info"; T_U2N=off passenv "[$U1]" >/dev/null
jq -e 'select(.event=="wa-node-pass-probe" and .bead=="wa-u1" and .sinais == null)' "$PLOG" >/dev/null 2>&1 && ok "sinais: info que não é lista -> null" || bad "sinais com info texto: $(jq -c 'select(.event=="wa-node-pass-probe" and .bead=="wa-u1")' "$PLOG" | cut -c1-300)"
# T12 — passada em modo shadow com o botão on: sombra, nunca despacho
reset; chk wa-u1 11; promote wa-u1; setok wa-u1
r=$(T_EXEMPT=shadow T_U2N=on passenv "[$U1]")
[ "$r" = "D=0 ENV=UNSET" ] && [ "$(d1)" = "-" ] && jq -e 'select(.event=="wa-node-pass-shadow-unknown" and .u2n_mode=="shadow")' "$PLOG" >/dev/null 2>&1 && ok "passada em modo shadow + botão on: só sombra (nada é despachado)" || bad "passada shadow + botão on: $r / d1=$(d1)"
# (d) o escopo do ambiente, no texto do dispatcher: UM export, depois do check; UM unset depois do dispatch_one; o outro chamador do check (passo do MBP) não pede a promoção
[ "$(grep -c 'export WA_NODE_ACCEPT_UNKNOWN' "$DISPATCHER")" = 1 ] && ok "o dispatcher exporta WA_NODE_ACCEPT_UNKNOWN em UM lugar só" || bad "export de WA_NODE_ACCEPT_UNKNOWN: $(grep -c 'export WA_NODE_ACCEPT_UNKNOWN' "$DISPATCHER") lugares"
L_EXP=$(grep -n 'export WA_NODE_ACCEPT_UNKNOWN' "$DISPATCHER" | head -1 | cut -d: -f1); L_D1=$(awk -v s="$L_EXP" 'NR > s && /dispatch_one "\$_pw_pick"/ {print NR; exit}' "$DISPATCHER"); L_UN=$(awk -v s="$L_EXP" 'NR > s && /^      unset WA_NODE_ACCEPT_UNKNOWN$/ {print NR; exit}' "$DISPATCHER")
{ [ -n "$L_EXP" ] && [ -n "$L_D1" ] && [ -n "$L_UN" ] && [ "$L_EXP" -lt "$L_D1" ] && [ "$L_D1" -lt "$L_UN" ]; } && ok "export ($L_EXP) → dispatch_one ($L_D1) → unset ($L_UN): a variável existe só durante o despacho" || bad "escopo do export: export=$L_EXP dispatch=$L_D1 unset=$L_UN"
grep -qE '^  _pilot_wa_node_pass_check "\$\{1:-\}" "\$\{2:-\}"$' "$DISPATCHER" && ok "o OUTRO chamador do check (passo do MBP) segue sem o 3º argumento: a promoção é só da passada de WA" || bad "o passo do MBP mudou a chamada do check"

echo "── (6i) ga-0qcsdce: dono persistente NUNCA vai ao nó (pulada antes da sonda e da claim) e o apply rc 14 (bead bloqueada/vetada) pula a bead sem parar a passada"
# Medido 16/11 (dog-1, ga-384rcm6): wa-yc9qdn (P3, domain=warming → oracle-wa) era sondada TODA volta e nunca chegava ao nó — o dispatch_one a claimava, via «alvo oracle-wa não é o pool wa-worker» e a soltava (~3 escritas bd + 1 sonda por volta, 20 das 26 sondas node
# de 6 h eram esta bead). O apply recusava com rc 12 a bead com dependência aberta/veto, o que a passada lê como «nó cheio» e PARA; agora é o rc 14, e a passada pula a bead e segue.
PW1="$(jbp 2 wa-pw1 U1 wa-worker story:approved,domain:warming)"; PH1="$(jbp 2 wa-ph1 U1 wa-worker story:approved,domain:hex)"; PD1="$(jbp 2 wa-pd1 U1 wa-worker story:approved,domain:data)"
PT1="$(jq -cn '{id:"wa-pt1",updated_at:"U1",priority:2,status:"open",title:"warm-up do chip no aparelho: ajustar a rampa",labels:["story:approved"],metadata:{"gc.routed_to":"wa-worker"}}')"
runpo() { local j="$1"; ( eval "$PRELUDE"; x=0; _pilot_wa_node_pass_persistent_owner "$j" || x=$?; echo "$x ${_PWP_WHY:-}" ) 2>&1 | tail -1; }
r=$(runpo "$PW1");  [ "$r" = "0 persistent-owner:warming" ] && ok "(6i) domain:warming (rótulo de domínio): exige dono persistente — motivo persistent-owner:warming" || bad "(6i) warming por rótulo: '$r'"
r=$(runpo "$PT1");  [ "$r" = "0 persistent-owner:warming" ] && ok "(6i) warming derivado do TEXTO (a mesma classificação que o dispatch_one faz): exige dono persistente" || bad "(6i) warming por texto: '$r'"
r=$(runpo "$PH1");  [ "$r" = "0 persistent-owner:hex" ] && ok "(6i) domain:hex (batista-wa): exige dono persistente" || bad "(6i) hex: '$r'"
r=$(runpo "$PD1");  [ "$r" = "1 " ] && ok "(6i) domain:data (o pool wa-worker absorve): NÃO exige dono persistente — segue para a sonda" || bad "(6i) data: '$r'"
r=$(runpo "$(jb wa-pn1 U1 wa-worker story:approved)"); [ "$r" = "1 " ] && ok "(6i) bead sem domínio: segue para a sonda (vazio nunca vira dono persistente)" || bad "(6i) sem domínio: '$r'"
for rg in '"wa"' '"whatsapp_automation"' '""' '"null"'; do
  r=$(runpo "$(jq -c --argjson g "$rg" '.metadata["story.rig"]=$g' <<<"$PW1")"); [ "$r" = "0 persistent-owner:warming" ] && ok "(6i) story.rig=$rg: o rig é o do prefixo wa- (WA) — exige dono persistente, como no dispatch_one" || bad "(6i) story.rig=$rg: '$r'"
done
r=$(runpo "$(jq -c '.metadata["story.rig"]="gascity"' <<<"$PW1")"); [ "$r" = "1 " ] && ok "(6i) story.rig=gascity explícito: o dispatch_one NÃO a leva ao dono do WA (cai no pool de dog) — o helper não a pula por isto" || bad "(6i) story.rig=gascity: '$r'"
r=$(runpo "isto não é json"); [ "$r" = "1 " ] && ok "(6i) JSON ilegível: domínio vazio — segue como antes (o dispatch_one decide e solta), nunca «dono persistente» por palpite" || bad "(6i) JSON ilegível: '$r'"
r=$(runpo ""); [ "$r" = "1 " ] && ok "(6i) entrada vazia: segue como antes" || bad "(6i) entrada vazia: '$r'"
r=$( ( eval "$PRELUDE"; bead_domain() { return 1; }; x=0; _pilot_wa_node_pass_persistent_owner "$PW1" || x=$?; echo "$x ${_PWP_WHY:-}" ) 2>&1 | tail -1 ); [ "$r" = "1 " ] && ok "(6i) bead_domain que FALHA: domínio vazio, a bead segue como antes (o dispatch_one decide e solta) — nunca «dono persistente» por palpite" || bad "(6i) bead_domain que falha: '$r'"
r=$( ( eval "$PRELUDE"; unset -f bead_domain; x=0; _pilot_wa_node_pass_persistent_owner "$PW1" || x=$?; echo "$x ${_PWP_WHY:-}" ) 2>&1 | tail -1 ); [ "$r" = "1 " ] && ok "(6i) bead_domain AUSENTE (biblioteca não carregada): segue como antes" || bad "(6i) bead_domain ausente: '$r'"
# a passada inteira: a de dono persistente não é sondada, não chega ao dispatch_one (a claim mora lá), não entra na memória; a de dados, sim
reset; chk wa-pw1 0; chk wa-ph1 0; chk wa-pd1 0; setok wa-pd1
pass "[$PW1,$PH1,$PD1]" >/dev/null
[ "$(wnd_calls)" = 1 ] && grep -q 'wa-pd1' "$WORK/wnd.calls" && ok "(6i) a passada sonda SÓ a de dados: warming e hex não gastam sonda" || bad "(6i) sondas: $(tr '\n' '|' < "$WORK/wnd.calls" 2>/dev/null)"
[ "$(d1)" = "wa-pd1 small feature pass=1;" ] && ok "(6i) só a de dados chega ao dispatch_one — warming e hex nem são claimadas (o custo de 3 escritas por volta some)" || bad "(6i) dispatch_one: $(d1)"
[ "$(memo_of)" = "-" ] && ok "(6i) a pulada não entra na memória (nada de released/mini a vencer de 15 em 15 min)" || bad "(6i) memória: $(memo_of)"
summ | jq -e '.skipped["persistent-owner"]==2 and .probed==1 and .kept==1 and .released==0' >/dev/null 2>&1 && ok "(6i) resumo: skipped.persistent-owner=2 probed=1 kept=1 released=0" || bad "(6i) resumo: $(summ | cut -c1-300)"
grep -q 'persistent-owner=2' "$WORK/lines" 2>/dev/null && ok "(6i) o log da varredura diz «puladas: persistent-owner=2»" || bad "(6i) log: $(grep 'passada de WA' "$WORK/lines" 2>/dev/null | cut -c1-300)"
# a pulada NÃO segura nem consome nada: as demais seguem na ordem (a pulada fica no meio de duas que vão ao nó, com 2 vagas)
reset; chk wa-pd1 0; chk wa-pw1 0; chk wa-p2a 0; setok wa-pd1 wa-pw1 wa-p2a
T_SPAWN=pilot T_SLOTS=2 pass "[$PD1,$PW1,$P2A]" >/dev/null
[ "$(d1)" = "wa-pd1 small feature pass=1;wa-p2a small feature pass=1;" ] && ok "(6i) a pulada no meio da fila não consome vaga do nó: as duas P2 de verdade vão ao nó" || bad "(6i) fila com a pulada no meio: $(d1)"
# o domínio só é calculado para quem ia ser sondada: bead com memória fresca NÃO paga o jq+grep (o custo por candidata de ~85 por varredura)
domcalls() { [ -f "$WORK/dom.calls" ] && wc -l < "$WORK/dom.calls" | tr -d ' ' || echo 0; }
DOMSTUB='bead_domain() { echo x >> "$WORK/dom.calls"; echo ""; }'
reset; ( eval "$PRELUDE"; _pilot_wa_node_pass_memo_put wa-pd1 U1 mini ) >/dev/null 2>&1
PX_PRE="$DOMSTUB" passx "[$PD1]" 'true' >/dev/null
[ "$(domcalls)" = 0 ] && [ "$(wnd_calls)" = 0 ] && ok "(6i) bead com memória fresca (mini): o domínio NÃO é calculado e ela não é sondada" || bad "(6i) memória fresca: domínio=$(domcalls) sondas=$(wnd_calls)"
reset; chk wa-pd1 10
PX_PRE="$DOMSTUB" passx "[$PD1]" 'true' >/dev/null
[ "$(domcalls)" = 1 ] && [ "$(wnd_calls)" = 1 ] && ok "(6i) bead sem memória: o domínio é calculado UMA vez, antes da sonda" || bad "(6i) sem memória: domínio=$(domcalls) sondas=$(wnd_calls)"
# o waiter: a de dono persistente que é o waiter da cessão NÃO vai ao nó e isso é DEFINITIVO (out) — não segura a P2+ num palpite (blind) sobre um waiter que nunca irá ao nó
r=$(whyv "persistent-owner:warming"); [ "$r" = "[out]" ] && ok "(6i) motivo persistent-owner:warming (definitivo): o waiter é out" || bad "(6i) waiter persistent-owner: $r"
r=$(whyv "persistent-owner:hex");     [ "$r" = "[out]" ] && ok "(6i) motivo persistent-owner:hex: o waiter é out" || bad "(6i) waiter persistent-owner hex: $r"
PW9="$(jbp 1 wa-pw9 U1 wa-worker story:approved,domain:warming)"
reset; chk wa-pd1 0; setok wa-pd1
T_WAIT=wa-pw9 pass "[$PW9,$PD1]" >/dev/null
[ "$(d1)" = "wa-pd1 small feature pass=1;" ] && [ "$(wnd_calls)" = 1 ] && summ | jq -e '.held==0 and .p2_to_node==1 and .waiter_verdict=="out" and .skipped["persistent-owner"]==1' >/dev/null 2>&1 && ok "(6i) waiter P1 de dono persistente: a P2 de dados vai ao nó (o waiter é out, held=0) — sem sondar o waiter" || bad "(6i) waiter de dono persistente: d1=$(d1) $(summ | cut -c1-300)"
# o apply rc 14: a PRÓPRIA bead não é despachável (dependência aberta ou veto) — a passada NÃO para (o 12 é o único que para como capacity), conta UMA falha e memoriza released (só P2+), e segue com a próxima
reset; chk wa-m1 10; chk wa-n1 0; chk wa-n2 0; echo 1 > "$WORK/d1.rc.wa-n1"; echo 14 > "$WORK/d1.apply.wa-n1"; echo 0 > "$WORK/d1.rc.wa-n2"
pass "$S3" >/dev/null
[ "$(d1)" = "wa-n1 small feature pass=1;wa-n2 small feature pass=1;" ] && ok "(6i) apply rc 14 em n1: a passada NÃO para — n2 é tentada e vai ao nó" || bad "(6i) rc 14 parou a passada: $(d1)"
[ "$(memo_of)" = "wa-m1:mini,wa-n1:released," ] && ok "(6i) apply rc 14: a P2 fica memorizada released (15 min: o bloqueio pode cair), NUNCA mini (6 h) nem unknown (1 h)" || bad "(6i) memória do rc 14: '$(memo_of)'"
summ | jq -e '.stopped=="none" and .released==1 and .kept==1' >/dev/null 2>&1 && ok "(6i) apply rc 14: resumo stopped=none released=1 kept=1 (não é capacity nem hook-held)" || bad "(6i) resumo do rc 14: $(summ | cut -c1-300)"
reset; chk wa-r1 0; chk wa-n2 0; echo 1 > "$WORK/d1.rc.wa-r1"; echo 14 > "$WORK/d1.apply.wa-r1"; echo 0 > "$WORK/d1.rc.wa-n2"
pass "[$P1R,$(jb wa-n2 U1 wa-worker story:approved)]" >/dev/null
[ "$(d1)" = "wa-r1 small feature pass=1;wa-n2 small feature pass=1;" ] && [ "$(memo_of)" = "-" ] && ok "(6i) apply rc 14 numa P1: a passada segue e a P1 NÃO é memorizada (P0/P1 é tentada de novo na próxima varredura)" || bad "(6i) rc 14 numa P1: d1=$(d1) memo=$(memo_of)"
reset; chk wa-w1 0; chk wa-p2a 0; echo 1 > "$WORK/d1.rc.wa-w1"; echo 14 > "$WORK/d1.apply.wa-w1"; setok wa-p2a
T_WAIT=wa-w1 T_SPAWN=pilot T_SLOTS=3 pass "[$W1,$P2A]" >/dev/null
[ "$(d1)" = "wa-w1 small feature pass=1;wa-p2a small feature pass=1;" ] && summ | jq -e '.held==0 and .p2_to_node==1 and .waiter_verdict=="out"' >/dev/null 2>&1 && ok "(6i) waiter node + apply rc 14 (bloqueado/vetado: DEFINITIVO, ele não vai a lugar nenhum): a P2 vai ao nó na mesma passada, waiter_verdict=out" || bad "(6i) waiter + rc 14: d1=$(d1) $(summ | cut -c1-300)"
reset; for i in a b c d e; do chk wa-$i 0; echo 1 > "$WORK/d1.rc.wa-$i"; echo 14 > "$WORK/d1.apply.wa-$i"; done
pass "$L5" >/dev/null
[ "$(grep -c . "$WORK/d1.calls")" = 3 ] && ok "(6i) apply rc 14 conta como falha: 5 candidatas, 3 tentativas (o teto de falhas da passada vale)" || bad "(6i) rc 14 e o teto de falhas: $(d1)"
reset; chk wa-n1 0; chk wa-n2 0; echo 1 > "$WORK/d1.rc.wa-n1"; echo 15 > "$WORK/d1.apply.wa-n1"
pass "$S3" >/dev/null
[ "$(d1)" = "wa-n1 small feature pass=1;" ] && ! grep -q 'wa-n1' "$MEMO" 2>/dev/null && ok "(6i) um rc fora da tabela que NÃO é o 14 (15) segue parando a passada sem memorizar: a escrita pode ter acontecido" || bad "(6i) rc 15: d1=$(d1) memo=$(memo_of)"

echo "── (7) dispatch_one: o bloco do yield e o braço do pool (regiões VERBATIM)"
run_block() {
  (
    set -euo pipefail
    PATH="$SANDBOX_PATH"; SELFTEST_WORK="$WORK"; export SELFTEST_WORK
    log() { :; }
    STORY_ID=wa-blk1; STORY_BEAD_CITY="${BL_CITY:-$WORK/wa-store}"; GC_CITY="$WORK/city"; STORY_LABELS=""; STORY='{}'
    BUILDER_TARGET="${BL_TARGET:-wa-worker-1}"; DISPATCH_RESULT=""; _PNY_EXEMPT_THIS=0
    _PILOT_NODE_ONLY="${BL_NODE_ONLY:-0}"; _PILOT_WA_NODE_PASS="${BL_PASS:-1}"; DRY_RUN=0
    # as duas rotas ligadas: se a bandeira da passada NÃO vencesse a só-nó, o elif da só-nó seguiria a bead de ps-worker (rota do PS ligada) em vez de soltá-la; é o caso que distingue os dois ramos (o wa-worker do store do WA segue nos dois)
    PILOT_WA_NODE_ROUTE=auto; PILOT_PS_NODE_ROUTE=auto
    _pilot_priority_node_exempt() { return 1; }
    _pilot_priority_yield_for() { echo YIELD_ASKED >> "$WORK/block.rel"; return 0; }
    _pilot_priority_yield_say() { :; }
    _pilot_priority_yield_release() { echo "RELEASE $4" >> "$WORK/block.rel"; }
    eval "$(fn_src wa_worker_template)"; eval "$(fn_src _pilot_priority_target_is_pool)"; eval "$(fn_src _pilot_node_only_wa_route_on)"; eval "$(fn_src _pilot_node_only_ps_route_on)"
    blkfn() { eval "$BLOCK_SRC"; echo "CONTINUED"; }
    r=0; blkfn > "$WORK/blk.out" || r=$?
    out="$(cat "$WORK/blk.out" 2>/dev/null || true)"
    echo "rc=$r result=${DISPATCH_RESULT:-} ${out:-NOT-CONTINUED} rel=$(tr '\n' ',' < "$WORK/block.rel" 2>/dev/null || true)"
  ) 2>&1 | tail -1
}
blk() { rm -f "$WORK/block.rel"; run_block; }
r=$(blk);                                                       [ "$r" = "rc=0 result= CONTINUED rel=" ] && ok "passada de WA, alvo wa-worker no store do WA: SEGUE, sem consultar o yield (a vaga do nó não é a da P0/P1) — $r" || bad "bloco, caso feliz: $r"
r=$(BL_CITY="$WORK/city" blk);                                  [ "$r" = "rc=1 result=wa_node_pass_released NOT-CONTINUED rel=RELEASE wa-node-pass," ] && ok "bead do HQ com alvo wa-worker: solta SEM carimbo (4º arg 'wa-node-pass', não wa-worker) — $r" || bad "bloco, HQ: $r"
r=$(BL_TARGET=ps-worker-1 blk);                                 case "$r" in "rc=1 result=wa_node_pass_released"*"RELEASE wa-node-pass,") ok "ps-worker: solta sem carimbo — $r" ;; *) bad "bloco, ps-worker: $r" ;; esac
r=$(BL_TARGET=oracle-wa blk);                                   case "$r" in "rc=1 result=wa_node_pass_released"*"RELEASE wa-node-pass,") ok "crew nomeada: solta sem carimbo (a passada só leva ao nó, nunca a uma crew) — $r" ;; *) bad "bloco, crew: $r" ;; esac
r=$(BL_PASS=0 blk);                                             case "$r" in *YIELD_ASKED*) ok "fora da passada: o yield é consultado, como sempre" ;; *) bad "fora da passada o yield não foi consultado: $r" ;; esac
# ga-2hd02v.3.9: com a passada rodando na só-nó, a bandeira da passada vence o elif da só-nó (que seguiria o ps-worker e o wa-worker com rota ligada)
r=$(BL_NODE_ONLY=1 blk);                                        [ "$r" = "rc=0 result= CONTINUED rel=" ] && ok "só-nó, passada de WA, wa-worker no store do WA: SEGUE, sem consultar o yield — $r" || bad "bloco, só-nó, caso feliz: $r"
r=$(BL_NODE_ONLY=1 BL_TARGET=ps-worker-1 blk);                  case "$r" in "rc=1 result=wa_node_pass_released"*"RELEASE wa-node-pass,") ok "só-nó + passada, ps-worker (com a rota do PS ligada): solta sem carimbo — a bandeira da passada vence o elif da só-nó — $r" ;; *) bad "bloco, só-nó, ps-worker: $r" ;; esac
r=$(BL_NODE_ONLY=1 BL_CITY="$WORK/city" blk);                   [ "$r" = "rc=1 result=wa_node_pass_released NOT-CONTINUED rel=RELEASE wa-node-pass," ] && ok "só-nó + passada, bead do HQ com alvo wa-worker: solta sem carimbo — $r" || bad "bloco, só-nó, HQ: $r"
r=$(BL_NODE_ONLY=1 BL_TARGET=oracle-wa blk);                    case "$r" in "rc=1 result=wa_node_pass_released"*"RELEASE wa-node-pass,") ok "só-nó + passada, crew nomeada: solta sem carimbo — $r" ;; *) bad "bloco, só-nó, crew: $r" ;; esac

run_arm() {
  (
    set -euo pipefail
    PATH="$SANDBOX_PATH"; SELFTEST_WORK="$WORK"; export SELFTEST_WORK
    log() { :; }
    warn() { :; }
    STORY_ID=wa-arm1; STORY_BEAD_CITY="$WORK/wa-store"; _SLING_TARGET=wa-worker; BUILDER_TARGET=wa-worker-1; DISPATCH_RESULT=""
    _PILOT_NODE_ONLY="${AR_NODE_ONLY:-0}"; _PILOT_WA_NODE_PASS="${AR_PASS:-1}"
    : > "$WORK/arm.ev"
    _pilot_wa_node_adopt()   { echo ADOPT >> "$WORK/arm.ev"; return "${AR_ADOPT:-0}"; }
    _pilot_wa_node_unadopt() { echo UNADOPT >> "$WORK/arm.ev"; return 0; }
    _pilot_wa_node_decide()  { echo DECIDE >> "$WORK/arm.ev"; return "${AR_RC:-1}"; }
    _pilot_priority_yield_release() { echo "RELEASE $4" >> "$WORK/arm.ev"; }
    unmark_pool_builder() { echo "UNMARK $1" >> "$WORK/arm.ev"; }
    armfn() { eval "$ARM_SRC"; echo "CONTINUED target=$_SLING_TARGET"; }
    r=0; armfn > "$WORK/arm.out" || r=$?
    out="$(cat "$WORK/arm.out" 2>/dev/null || true)"
    echo "rc=$r result=${DISPATCH_RESULT:-} ${out:-NOT-CONTINUED} ev=$(tr '\n' ',' < "$WORK/arm.ev")"
  ) 2>&1 | tail -1
}
reset; r=$(AR_RC=0 run_arm);  [ "$r" = "rc=0 result= CONTINUED target=wa-worker-remote ev=ADOPT,DECIDE,UNMARK wa-worker-1," ] && ok "gancho rc 0: adota ANTES de decidir, a bead é do nó, e a vaga virtual do mini volta (UNMARK) — $r" || bad "arm rc 0: $r"
reset; r=$(AR_RC=1 run_arm);  [ "$r" = "rc=1 result=wa_node_pass_released NOT-CONTINUED ev=ADOPT,DECIDE,UNADOPT,RELEASE wa-node-pass," ] && ok "gancho rc 1: devolve a rota (UNADOPT) e solta a claim SEM carimbo — nunca chega ao pool do mini — $r" || bad "arm rc 1: $r"
reset; r=$(AR_RC=2 run_arm);  case "$r" in "rc=1 result=wa_node_unknown"*"ev=ADOPT,DECIDE,") ok "gancho rc 2 (a escrita pode ter acontecido): NÃO devolve a rota (o nó pode ter ficado com a bead) e não despacha — $r" ;; *) bad "arm rc 2: $r" ;; esac
reset; r=$(AR_ADOPT=1 AR_RC=0 run_arm); [ "$r" = "rc=1 result=wa_node_pass_released NOT-CONTINUED ev=ADOPT,RELEASE wa-node-pass," ] && ok "adotar falhou: o gancho NEM é chamado, solta sem carimbo — $r" || bad "arm, adotar falhou: $r"
reset; r=$(AR_PASS=0 AR_RC=1 run_arm); [ "$r" = "rc=0 result= CONTINUED target=wa-worker ev=DECIDE," ] && ok "fora da passada: nada de adotar; rc 1 segue ao pool do mini, como sempre — $r" || bad "arm fora da passada: $r"
reset; r=$(AR_PASS=0 AR_RC=0 run_arm); [ "$r" = "rc=0 result= CONTINUED target=wa-worker-remote ev=DECIDE," ] && ok "fora da passada, rc 0: alvo do nó e a vaga virtual NÃO é devolvida (comportamento de antes)" || bad "arm fora da passada rc 0: $r"
# ga-2hd02v.3.9: na só-nó o braço da passada vem ANTES do elif da só-nó — rc 1 devolve a rota que a passada tirou (senão a bead perde o carimbo wa-worker) em vez de só soltar como disk_floor_node_only
reset; r=$(AR_NODE_ONLY=1 AR_RC=0 run_arm);  [ "$r" = "rc=0 result= CONTINUED target=wa-worker-remote ev=ADOPT,DECIDE,UNMARK wa-worker-1," ] && ok "só-nó + passada, gancho rc 0: a bead é do nó e a vaga virtual do mini volta — $r" || bad "arm só-nó rc 0: $r"
reset; r=$(AR_NODE_ONLY=1 AR_RC=1 run_arm);  [ "$r" = "rc=1 result=wa_node_pass_released NOT-CONTINUED ev=ADOPT,DECIDE,UNADOPT,RELEASE wa-node-pass," ] && ok "só-nó + passada, gancho rc 1: devolve a rota (UNADOPT) e solta com wa_node_pass_released, NÃO com disk_floor_node_only (que deixaria a bead sem o carimbo) — $r" || bad "arm só-nó rc 1: $r"
reset; r=$(AR_NODE_ONLY=1 AR_RC=2 run_arm);  case "$r" in "rc=1 result=wa_node_unknown"*"ev=ADOPT,DECIDE,") ok "só-nó + passada, gancho rc 2: não devolve a rota e não despacha — $r" ;; *) bad "arm só-nó rc 2: $r" ;; esac
reset; r=$(AR_NODE_ONLY=1 AR_ADOPT=1 AR_RC=0 run_arm); [ "$r" = "rc=1 result=wa_node_pass_released NOT-CONTINUED ev=ADOPT,RELEASE wa-node-pass," ] && ok "só-nó + passada, adotar falhou: o gancho NEM é chamado — $r" || bad "arm só-nó, adotar falhou: $r"
reset; r=$(AR_NODE_ONLY=1 AR_PASS=0 AR_RC=1 run_arm); case "$r" in "rc=1 result=disk_floor_node_only"*"ev=DECIDE,"*) ok "só-nó FORA da passada (bead de lane), gancho rc 1: continua soltando com disk_floor_node_only, sem tocar na rota — $r" ;; *) bad "arm só-nó fora da passada: $r" ;; esac

echo "── (7z) ga-2hd02v.3.25: o conjunto das beads que a passada JULGOU node e NÃO despachou (_PWP_NODE_BOUND) — só estas ficam para o Hetzner; o MBP toma as demais"
# A passada não memoriza `node` de propósito (um acerto de memória a faria PULAR a bead); então «julgada node nesta varredura» é este conjunto, e é ele que _pilot_mbp_stamped_pre lê na regra «Hetzner primeiro».
passb() { # passb '<small json>' [big json] → "BOUND=[ids] STOP=[parada]" depois de UMA passada
  SJ="$1" BJ="${2:-[]}" run_t 'SMALL_CANDIDATES="$SJ"; BIG_CANDIDATES="$BJ"; _pilot_wa_node_pass; echo "BOUND=[$_PWP_NODE_BOUND] STOP=[$_PWP_LAST_STOP]"'
}
# despachada (ficou com o nó): saiu da pista e é do nó — NÃO consta (a que não está na pista nem chega ao MBP); a mini e a n2 (parada pelo limite de 1 vaga) também não
reset; chk wa-m1 10; chk wa-n1 0; chk wa-n2 0; setok wa-n1
r=$(passb "$S3"); [ "$r" = "BOUND=[] STOP=[keep-limit]" ] && ok "(7z) despachada (rc 0), mini e a que o limite de vagas deixou sem sonda: conjunto vazio, parada keep-limit" || bad "(7z) despachada: $r"
# Dolt saturado: veredito node sem escrita → a bead é do nó e consta. A unknown (m1) sondada antes NÃO consta.
reset; chk wa-n1 0; setok wa-n1
r=$(T_DOLT=1 passb "$S3"); [ "$r" = "BOUND=[ wa-n1] STOP=[dolt-saturated]" ] && ok "(7z) Dolt saturado agora: a node sem despacho consta (e só ela: a unknown sondada antes não)" || bad "(7z) Dolt saturado: $r"
reset; chk wa-n1 0; setok wa-n1
r=$(PILOT_DOLT_SATURATED_AT_START=1 passb "$S3"); [ "$r" = "BOUND=[ wa-n1] STOP=[dolt-saturated]" ] && ok "(7z) Dolt saturado NO INÍCIO da varredura: a node sem despacho consta também" || bad "(7z) Dolt saturado no início: $r"
# apply com rc fora da tabela (a escrita pode ter acontecido): a bead consta e a passada para (hook-held); as seguintes não são sondadas e não constam
reset; chk wa-n1 0; chk wa-n2 0; echo 1 > "$WORK/d1.rc.wa-n1"; echo 7 > "$WORK/d1.apply.wa-n1"
r=$(passb "$S3"); [ "$r" = "BOUND=[ wa-n1] STOP=[hook-held]" ] && [ "$(d1)" = "wa-n1 small feature pass=1;" ] && ok "(7z) apply rc 7: a bead em mãos consta, a passada para em hook-held, n2 nem é sondada nem consta" || bad "(7z) hook-held: $r / $(d1)"
# apply rc 10/11/vazio: a memória guarda mini/unknown/released e a bead segue ao MBP: NÃO consta. rc 12: nó cheio, não consta.
reset; chk wa-m1 0; chk wa-n1 0; chk wa-n2 0; for i in wa-m1 wa-n1 wa-n2; do echo 1 > "$WORK/d1.rc.$i"; done; echo 10 > "$WORK/d1.apply.wa-m1"; echo 11 > "$WORK/d1.apply.wa-n1"
r=$(passb "$S3"); [ "$r" = "BOUND=[] STOP=[]" ] && [ "$(memo_of)" = "wa-m1:mini,wa-n1:unknown,wa-n2:released," ] && ok "(7z) apply rc 10 / 11 / sem apply: viram memória mini/unknown/released e NÃO constam (o MBP as examina)" || bad "(7z) rc 10/11/vazio: $r / $(memo_of)"
reset; chk wa-n1 0; echo 1 > "$WORK/d1.rc.wa-n1"; echo 12 > "$WORK/d1.apply.wa-n1"
r=$(passb "$S3"); [ "$r" = "BOUND=[] STOP=[capacity]" ] && ok "(7z) apply rc 12 (nó cheio): a passada para em capacity e a bead NÃO consta (o nó não a leva)" || bad "(7z) rc 12: $r"
# retida pelo waiter da cessão (P0/P1 sem veredito): as P2 com veredito node constam, na ordem; o waiter (pulado pelo pré) não
reset; chk wa-p2a 0; chk wa-p2b 0; setok wa-p2a wa-p2b
r=$(T_REFUSAL=FAIL T_REFUSAL_ID=wa-w1 T_WAIT=wa-w1 passb "[$W1,$P2A,$P2B]"); [ "$r" = "BOUND=[ wa-p2a wa-p2b] STOP=[]" ] && [ "$(d1)" = "-" ] && ok "(7z) retidas pelo waiter sem veredito: as duas P2 com veredito node constam (formato ' id1 id2'), nenhuma é despachada" || bad "(7z) retidas pelo waiter: $r / $(d1)"
# SEM sondar: orçamento de segundos ou de sondas, memória, base de texto em rota label, shadow — nada disso constitui «julgada node»
reset; chk wa-n1 0; setok wa-n1
r=$(T_SECS=0 passb "$S3"); [ "$r" = "BOUND=[] STOP=[budget-secs]" ] && [ "$(wnd_calls)" = 0 ] && ok "(7z) orçamento de segundos esgotado antes de sondar: conjunto vazio (nada foi julgado), parada budget-secs — é o caso dos 222 de 227 de 31/10" || bad "(7z) budget-secs: $r / sondas=$(wnd_calls)"
reset; chk wa-n1 0; setok wa-n1
r=$(T_PROBES=1 passb "$S3"); [ "$r" = "BOUND=[] STOP=[budget-probes]" ] && ok "(7z) orçamento de sondas esgotado (1ª sonda foi a unknown): conjunto vazio, parada budget-probes" || bad "(7z) budget-probes: $r"
reset; chk wa-n1 0; setok wa-n1; ( eval "$PRELUDE"; _pilot_wa_node_pass_memo_put wa-n1 U1 unknown ) >/dev/null 2>&1
r=$(passb "[$(jb wa-n1 U1 wa-worker story:approved)]"); [ "$r" = "BOUND=[] STOP=[]" ] && [ "$(wnd_calls)" = 0 ] && ok "(7z) bead com memória unknown fresca: pulada sem sonda, NÃO consta (vai ao check do MBP)" || bad "(7z) memória unknown: $r"
reset; chk wa-n1 0; setok wa-n1
r=$(T_ROUTE=label passb "[$(jb wa-n1 U1 wa-worker story:approved,node:ok)]"); [ "$r" = "BOUND=[] STOP=[]" ] && [ "$(d1)" = "-" ] && [ "$(wnd_calls)" = 1 ] && summ | jq -e '.node==1 and .skipped.basis==1 and .kept==0' >/dev/null 2>&1 && ok "(7z) rota label com veredito node por TEXTO (a base não é label): o nó não a leva, NÃO consta" || bad "(7z) base de texto em rota label: $r / $(d1)"
reset; chk wa-n1 0; setok wa-n1
r=$(T_EXEMPT=shadow passb "$S3"); [ "$r" = "BOUND=[] STOP=[]" ] && ok "(7z) shadow: a passada só observa, conjunto vazio" || bad "(7z) shadow: $r"
# o conjunto zera em CADA passada, inclusive na desligada: o da varredura anterior nunca segura bead nesta
reset; chk wa-n1 0; setok wa-n1
r=$(SJ="$S3" BJ="[]" T_DOLT=1 run_t 'SMALL_CANDIDATES="$SJ"; BIG_CANDIDATES="$BJ"; _pilot_wa_node_pass; a="$_PWP_NODE_BOUND"; T_DOLT=""; _pilot_wa_node_pass; b="$_PWP_NODE_BOUND"; PILOT_WA_NODE_EXEMPT=off; _pilot_wa_node_pass; echo "1a=[$a] 2a=[$b] desligada=[$_PWP_NODE_BOUND]"')
[ "$r" = "1a=[ wa-n1] 2a=[] desligada=[]" ] && ok "(7z) o conjunto zera a cada passada (a 2ª, que despacha a n1, e a desligada começam do vazio)" || bad "(7z) zerar a cada passada: $r"
grep -qE '^_PWP_NODE_BOUND=""( |$)' <<<"$PWP_INIT" && ok "(7z) o conjunto nasce vazio (declarado junto de _PWP_LAST_STOP)" || bad "(7z) _PWP_NODE_BOUND não nasce vazio no dispatcher"

echo "── (8) o gancho exporta o rc do apply (a passada decide por ele: 12 = nó cheio)"
dec() { ( eval "$PRELUDE"; eval "$F_DECIDE"; _pilot_wa_node_open() { return 0; }; _pilot_slow_spawn_budget_spent() { return 1; }; _pilot_wa_node_settle() { :; }
          x=0; _pilot_wa_node_decide wa-a "$WORK/store" wa-worker || x=$?; echo "ret=$x apply_rc=${_PWN_APPLY_RC:-<vazio>}" ) 2>&1 | tail -1; }
reset; bead "$BEAD_FREE"; echo 12 > "$WORK/apply.rc"; r=$(dec);  [ "$r" = "ret=1 apply_rc=12" ] && ok "apply rc 12: o gancho devolve 1 e deixa _PWN_APPLY_RC=12" || bad "exporta rc 12: $r"
reset; bead "$BEAD_FREE"; echo 10 > "$WORK/apply.rc"; r=$(dec);  [ "$r" = "ret=1 apply_rc=10" ] && ok "apply rc 10: _PWN_APPLY_RC=10" || bad "exporta rc 10: $r"
reset; bead "$BEAD_FREE"; echo 14 > "$WORK/apply.rc"; r=$(dec);  [ "$r" = "ret=1 apply_rc=14" ] && ok "apply rc 14 (ga-0qcsdce: bead bloqueada ou vetada, nada escrito): o gancho devolve 1 — NUNCA 2 («segura», que reservaria o nó) — e deixa _PWN_APPLY_RC=14 para a passada" || bad "exporta rc 14: $r"
reset; bead "$BEAD_FREE"; echo 0 > "$WORK/apply.rc";  r=$(dec);  [ "$r" = "ret=0 apply_rc=0" ] && ok "apply rc 0 (modo pool): _PWN_APPLY_RC=0 e o gancho devolve 0" || bad "exporta rc 0: $r"
# ga-31u0zl7 (gate-fix 1): o gancho que o dispatch_one chama lê o MESMO veto de rótulo da passada (PILOT_NODE_FIRST_VETO_LABELS): a bead que o worker do nó devolveu (node:never) não chama o apply e não deixa rc; rótulos que não se leem = 1 também
reset; bead '{"id":"wa-a","status":"open","labels":["story:approved","node:never"],"metadata":{}}'; echo 0 > "$WORK/apply.rc"; r=$(dec)
[ "$r" = "ret=1 apply_rc=<vazio>" ] && [ "$(wnd_calls)" = 0 ] && ok "gancho com node:never: 1, o apply NÃO roda e não deixa rc (a bead devolvida pelo worker não volta ao nó)" || bad "gancho com veto: $r / chamadas do script=$(wnd_calls)"
reset; bead '{"id":"wa-a","status":"open","labels":"node:never","metadata":{}}'; echo 0 > "$WORK/apply.rc"; r=$(dec)
[ "$r" = "ret=1 apply_rc=<vazio>" ] && [ "$(wnd_calls)" = 0 ] && ok "gancho com rótulos que não se leem: 1, sem apply (na dúvida a bead fica no mini)" || bad "gancho com labels ilegível: $r / chamadas do script=$(wnd_calls)"
reset; bead '{"id":"wa-a","status":"open","labels":["story:approved"],"metadata":{}}'; echo 0 > "$WORK/apply.rc"; r=$(dec)
[ "$r" = "ret=0 apply_rc=0" ] && [ "$(wnd_calls)" = 1 ] && ok "gancho com outro rótulo (controle): o apply roda e a bead vai ao nó" || bad "gancho com outro rótulo: $r / chamadas do script=$(wnd_calls)"
reset; r=$( ( eval "$PRELUDE"; eval "$F_DECIDE"; _PWN_APPLY_RC=12; PILOT_WA_NODE_ROUTE=off; x=0; _pilot_wa_node_decide wa-a "$WORK/store" wa-worker || x=$?; echo "ret=$x apply_rc=${_PWN_APPLY_RC:-<vazio>}" ) 2>&1 | tail -1 )
[ "$r" = "ret=1 apply_rc=<vazio>" ] && ok "gancho que sai antes do apply (rota off): zera o rc — um rc velho nunca é lido como o desta bead" || bad "rc velho vazou: $r"

echo "── (8b) ga-svly3kb.2.2.2.4: o gancho do mini 16 fala com a passada pelo MESMO canal do Hetzner (_PWN_APPLY_RC) — braço REAL do dispatch_one + decide REAL + try REAL do 16 + despachante do 16 falso"
# O 2 do 16 («a escrita pode ter acontecido») sem rc de apply lia-se como «nada chegou ao apply»: a passada contava falha, memorizava released e SEGUIA despachando. fn_src (não need_fn) DE PROPÓSITO: num dispatcher sem a fatia os casos reprovam, o arquivo não aborta
F_M16=""; for _f in _pilot_mini16_flag_state _pilot_mini16_flag_on _pilot_mini16_node_try _pilot_mini16_node_open _pilot_mini16_node_settle _pilot_mini16_cooling _pilot_wa_node_read; do F_M16="$F_M16"$'\n'"$(fn_src "$_f")"; done
cat > "$WORK/scripts/mini16-node-dispatch.sh" <<'EOF'
#!/bin/sh
W="${SELFTEST_WORK:?}"
echo "$*" >> "$W/m16.calls"
exit "$(cat "$W/m16.rc" 2>/dev/null || echo 12)"
EOF
chmod +x "$WORK/scripts/mini16-node-dispatch.sh"
D16='eval "$F_M16"; eval "$F_DECIDE"
  PILOT_MINI16_NODE_SCRIPTS="$WORK/scripts"
  _pilot_slow_spawn_budget_spent() { return 1; }
  _pilot_node_remote_rollback() { return 0; }
  _pilot_priority_yield_release() { :; }
  unmark_pool_builder() { :; }
  dispatch_one() {
    local STORY_ID BUILDER_TARGET=wa-worker-1 _SLING_TARGET=wa-worker STORY_BEAD_CITY="$WORK/store"
    STORY_ID=$(printf "%s" "$1" | jq -r .id); echo "$STORY_ID" >> "$WORK/d1.calls"
    eval "$ARM_SRC"
    return 0
  }'
p16() { SJ="$1" run_t "$D16"'; SMALL_CANDIDATES="$SJ"; BIG_CANDIDATES="[]"; _pilot_wa_node_pass; echo "BOUND=[$_PWP_NODE_BOUND] STOP=[$_PWP_LAST_STOP]"'; }
m16case() { rm -f "$WORK"/m16.calls; reset; : > "$WORK/city/.gc/pilot-remote-mini16.on"; chk wa-n1 0; chk wa-n2 0; bead '{"id":"wa-n1","status":"open","metadata":{}}'; echo "$1" > "$WORK/m16.rc"; echo "${2:-12}" > "$WORK/apply.rc"; }
S2P="[$(jb wa-n1 U1 - story:approved),$(jb wa-n2 U1 - story:approved)]"
m16case 13; r=$(p16 "$S2P")
[ "$r" = "BOUND=[ wa-n1] STOP=[hook-held]" ] && [ "$(d1)" = "wa-n1;" ] && [ "$(wc -l < "$WORK/m16.calls" | tr -d ' ')" = 1 ] && ok "(8b) o 16 com escrita incerta (rc 13): a passada PARA em hook-held, a bead fica em _PWP_NODE_BOUND (o MBP não a toma) e a seguinte nem é despachada" || bad "(8b) 16 rc 13: $r d1=$(d1)"
m16case 137; r=$(p16 "$S2P")
[ "$r" = "BOUND=[ wa-n1] STOP=[hook-held]" ] && [ "$(d1)" = "wa-n1;" ] && ok "(8b) o 16 morto por sinal (137): o mesmo — para e retém" || bad "(8b) 16 rc 137: $r d1=$(d1)"
m16case 0; r=$(p16 "$S2P")
[ "$r" = "BOUND=[ wa-n1] STOP=[hook-held]" ] && [ "$(d1)" = "wa-n1;" ] && ok "(8b) o 16 escreveu (apply 0) e a bead não ficou com a cara do apply (o open devolve 2): rc 0 também está fora da tabela — para e retém" || bad "(8b) 16 rc 0 sem sessão: $r d1=$(d1)"
m16case 12 12; r=$(p16 "$S2P")
[ "$r" = "BOUND=[] STOP=[capacity]" ] && [ "$(wc -l < "$WORK/m16.calls" | tr -d ' ')" = 1 ] && ok "(8b) controle: o 16 sem vaga (12) e o Hetzner cheio (12): a cadeia seguiu ao Hetzner e a passada leu o rc DELE — para em capacity, nada retido" || bad "(8b) controle 16 12 + Hetzner 12: $r"
rm -f "$WORK/city/.gc/pilot-remote-mini16.on" "$WORK"/m16.*

echo "── (9) a ordem no dispatcher"
L_PASSDEF=$(grep -n '^_pilot_wa_node_pass() {' "$DISPATCHER" | head -1 | cut -d: -f1)
L_CALL=$(grep -n '^_pilot_wa_node_pass$\|^_pilot_wa_node_pass || true$' "$DISPATCHER" | head -1 | cut -d: -f1)
L_SMALL=$(grep -n '^  dispatch_lane "small"' "$DISPATCHER" | head -1 | cut -d: -f1)
[ -n "$L_PASSDEF" ] && [ -n "$L_CALL" ] && [ -n "$L_SMALL" ] && [ "$L_PASSDEF" -lt "$L_CALL" ] && [ "$L_CALL" -lt "$L_SMALL" ] && ok "a passada é definida ($L_PASSDEF), chamada ($L_CALL) e só então vêm as pistas normais ($L_SMALL)" || bad "ordem da passada: def=$L_PASSDEF call=$L_CALL small=$L_SMALL"
grep -qE '^_PILOT_WA_NODE_PASS=0( |$)' <<<"$PWP_INIT" && ok "a bandeira nasce em 0" || bad "a bandeira não nasce em 0"
L_ADOPT=$(grep -n '_pilot_wa_node_adopt "\$STORY_ID"' "$DISPATCHER" | head -1 | cut -d: -f1); L_DEC=$(grep -n '_pilot_wa_node_decide "\$STORY_ID"' "$DISPATCHER" | head -1 | cut -d: -f1)
[ -n "$L_ADOPT" ] && [ -n "$L_DEC" ] && [ "$L_ADOPT" -lt "$L_DEC" ] && ok "dispatch_one adota ($L_ADOPT) antes de chamar o gancho ($L_DEC)" || bad "adotar não vem antes do gancho ($L_ADOPT / $L_DEC)"
grep -q '"wa_node_pass_released"' "$DISPATCHER" && grep -q 'wa_node_pass_released' <(awk '/def cls\(\$o\)/,/else "failed_other" end;/' "$DISPATCHER") && ok "wa_node_pass_released está classificado no pilot_sweep (refused_by_guard)" || bad "wa_node_pass_released fora do jq do pilot_sweep (cai em failed_other)"

if [ -z "${WNP_MUTANT:-}" ] && [ -z "${WNP_NO_MUTANTS:-}" ]; then
  echo "── controle negativo: cada guarda desligada numa cópia do dispatcher tem que reprovar este arquivo"
  nm=0
  mutant() {
    nm=$((nm+1)); local m="$WORK/disp.mut$nm.sh"
    python3 -I -c 'import sys
s=open(sys.argv[1],encoding="utf-8").read()
if s.count(sys.argv[2])!=1: sys.exit(3)
open(sys.argv[4],"w",encoding="utf-8").write(s.replace(sys.argv[2],sys.argv[3]))' "$DISPATCHER" "$2" "$3" "$m" 2>/dev/null \
      || { bad "mutante '$1': a âncora não casa exatamente 1 vez"; return; }
    local r; r=$(WNP_MUTANT=1 PILOT_DISPATCHER_PATH="$m" bash "$0" 2>&1 | tail -1)
    case "$r" in "RESULT 0/"*) bad "mutante '$1' NÃO foi pego ($r)" ;; "RESULT "*) ok "mutante '$1' pego ($r)" ;; *) bad "mutante '$1': sem resultado ($r)" ;; esac
  }
  # as âncoras são ASCII de propósito (o python3 lê o argv no locale do shell e o arquivo em UTF-8)
  MUTANTS_FILE="$SELF_DIR/pilot-dispatcher.wa-node-pass.mutants.txt"
  if [ -f "$MUTANTS_FILE" ]; then
    # formato: nome<TAB>âncora<TAB>troca, uma linha por mutante (\n escrito como \\n)
    mi=0
    while IFS=$'\t' read -r mname manchor mrepl; do
      [ -n "$mname" ] || continue
      mi=$((mi+1))
      if [ "$mi" -lt "$MUT_FROM" ] || [ "$mi" -gt "$MUT_TO" ]; then continue; fi
      manchor="${manchor//\\n/$'\n'}"; mrepl="${mrepl//\\n/$'\n'}"
      mutant "$mname" "$manchor" "$mrepl"
    done < "$MUTANTS_FILE"
  else
    bad "lista de mutantes ausente ($MUTANTS_FILE)"
  fi
fi
echo "── $PASS ok, $FAIL falhas"
[ "$FAIL" = 0 ]
