#!/usr/bin/env bash
# pilot-dispatcher.wa-node-spawn.selftest.sh — testes do MODO PILOT do gancho de WA no nó (ga-2hd02v.3).
#
# O gancho _pilot_wa_node_decide (ga-2hd02v.1.10) tem dois modos de abrir a sessão do wa-worker-remote:
#   pool   (padrão, PILOT_WA_NODE_SPAWN ausente) — o da 1.10 byte a byte: o pool abre a sessão, 1 slot. Provado em pilot-dispatcher.wa-node-route.selftest.sh.
#   pilot  (PILOT_WA_NODE_SPAWN=pilot) — o gancho abre (ou acorda) a sessão do alias wa-worker-remote-<k> que o wa-node-dispatch.sh escolheu, e o N de slots vem
#          de PILOT_WA_NODE_SLOTS (1..9). É a receita que o dog-remote já provou (_pilot_node_first_dispatch). ESTE arquivo prova esse modo.
#
# O que este arquivo prova (as funções são as REAIS, extraídas palavra por palavra do pilot-dispatcher.sh; bd, gc e wa-node-dispatch.sh são falsos, o bd com estado):
#   A. a leitura do modo (_pilot_wa_node_spawn_mode): só "pilot" exato liga; SLOTS é UM dígito de 1 a 9; qualquer outra coisa é o estado inerte (pool, 1 slot).
#   B. _pilot_node_remote_open (genérica por template/alias/chave, a bead de PS pelo nó usa a mesma): sessão nova · sessão dormindo vira wake · alias ocupado, de outro template, lista
#      ilegível = não abre · estados mortos (closed, stopped, archived, drained) não seguram o alias · nudge · qualquer falha desfaz (fecha a sessão SÓ se tocou nela, solta a bead com
#      --if-assignee, confirma lendo) · desfazer não confirmado = 2 (segura) · prazo estourado gasta o orçamento de spawn do sweep.
#   C. _pilot_wa_node_open: só abre para a cara exata do que o apply escreve (dono wa-worker-remote-1..9, marca igual ao dono, in_progress); qualquer outra coisa = 2 sem escrever; o título entra
#      na dica da sessão sem CR, LF e "|".
#   D. o decide inteiro em modo pilot: env passado ao script (dry-run e real), a ordem das chamadas, o orçamento de spawn (só no modo pilot, só na escrita real), dry-run, shadow, off.
#   E. _pilot_wa_node_settle: rc incerto do apply (13, prazo, sinal) → desfaz SÓ o que tem a cara do apply (sem sessão), nunca pisa em bead de outro, e o decide devolve 2 de qualquer jeito.
#   F. a fiação (grep no fonte) e as peças genéricas.
#   G0. o mutador recusa (rc ≠ 0, destino não escrito) origem ausente, origem sem o trecho e nome que não existe.
#   G. mutantes: cada quebra tem de derrubar este selftest. Cada um roda o arquivo inteiro e para no 1º FAIL; rodam em paralelo (WA_NODE_SPAWN_ST_JOBS, padrão 4).
#
# Run:  bash packs/town-deltas/assets/pilot-dispatcher.wa-node-spawn.selftest.sh
# Exit 0 iff tudo passa. Saída: linhas ok/FAIL, "N/N ok", "SELFTEST OK". Bash 3.2 (macOS) basta.

set -uo pipefail

# --jobs N: quantos mutantes rodam juntos (o mbp-run.sh repassa argumentos, não ambiente; no nó de 16 núcleos: --jobs 12). Padrão 4.
if [ "${1:-}" = "--jobs" ]; then WA_NODE_SPAWN_ST_JOBS="${2:-4}"; fi
case "${WA_NODE_SPAWN_ST_JOBS:-4}" in [1-9]|[1-9][0-9]) ;; *) echo "FATAL: --jobs quer um número de 1 a 99 (veio '${WA_NODE_SPAWN_ST_JOBS}')" >&2; exit 2 ;; esac

SELF="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/$(basename "${BASH_SOURCE[0]}")"
SELF_DIR="$(dirname "$SELF")"
DISPATCHER="${WA_NODE_SPAWN_SELFTEST_FILE:-$SELF_DIR/pilot-dispatcher.sh}"

PASS=0
FAIL=0
ok()   { echo "  ok   $*"; PASS=$((PASS+1)); }
# Rodando como mutante (WA_NODE_SPAWN_SELFTEST_FILE) o primeiro FAIL já diz "morto": sai na hora.
fail() { echo "  FAIL $*"; FAIL=$((FAIL+1)); [ -z "${WA_NODE_SPAWN_SELFTEST_FILE:-}" ] || exit 1; }
eq() { # eq <descrição> <obtido> <esperado>
  if [ "$2" = "$3" ]; then ok "$1"; else fail "$1 — obtido '$2', esperado '$3'"; fi
}

[ -f "$DISPATCHER" ] || { echo "FATAL: $DISPATCHER não existe" >&2; exit 2; }
fn_of() { awk -v n="$1" '$0 ~ "^"n"\\(\\)"{f=1} f{print} f&&/^}$/{exit}' "$DISPATCHER"; }
FNS=""
for _f in _pilot_wa_node_decide _pilot_wa_node_spawn_mode _pilot_wa_node_read _pilot_wa_node_open _pilot_wa_node_settle _pilot_node_remote_open _pilot_node_remote_rollback _pilot_slow_spawn_budget_spent _pilot_note_spawn_timing gc_json_or_unknown _pilot_ps_node_open _pilot_node_idle_secs _pilot_wa_node_reapply _pilot_wa_node_rc_uncertain _pilot_node_reserve_on _pilot_node_reserve_set _pilot_node_reserve_clear _pilot_node_reserved_for _pilot_priority_class_of _pilot_dispatch_should_stop _pilot_node_first_veto; do
  _b="$(fn_of "$_f")"
  [ -n "$_b" ] || { echo "FATAL: $_f() não está em $DISPATCHER" >&2; exit 2; }
  FNS="$FNS"$'\n'"$_b"
done

T="$(mktemp -d "${TMPDIR:-/tmp}/wa-node-spawn.XXXXXX")" || exit 2
trap 'rm -rf "$T"' EXIT
mkdir -p "$T/scripts" "$T/city" "$T/bin"
export FAKE_STATE="$T/state.json" FAKE_LOG="$T/calls" FAKE_BD_LOG="$T/bdcalls" FAKE_GC_LOG="$T/gccalls" FAKE_ORDER="$T/order" FAKE_NSHOW="$T/nshow" T_SLOW="$T/slow" T_RSV="$T/rsv" T_PNR="$T/pnr"

# wa-node-dispatch.sh falso: anota os argumentos e o ambiente que recebeu (WA_NODE_SPAWN/WA_NODE_SLOTS), e — no apply de verdade — "escreve": copia FAKE_BEAD2 para o estado.
# FAKE_APPLY_WRITES: 1 escreve, 0 não (padrão: escreve só se o rc for 0).
cat > "$T/scripts/wa-node-dispatch.sh" <<'EOF'
#!/usr/bin/env bash
# ga-2hd02v.3.26: WA_NODE_SKIP_ALIASES só entra na linha quando existe (as linhas dos testes de antes não mudam); com ele, o script falso age como o de verdade: escolhe OUTRO alias
# (FAKE_BEAD2_SKIP) e/ou sai com outro rc (FAKE_RC_SKIP); sem esses knobs devolve o mesmo que sem o pulo (o «nenhum alias livre» visto de fora)
printf '%s | SPAWN=%s SLOTS=%s%s\n' "$*" "${WA_NODE_SPAWN-unset}" "${WA_NODE_SLOTS-unset}" "${WA_NODE_SKIP_ALIASES+ SKIP=[$WA_NODE_SKIP_ALIASES]}" >> "$FAKE_LOG"
echo "script:${1:-}" >> "$FAKE_ORDER"
rc="${FAKE_RC:-0}"
if [ "${1:-}" = apply ]; then
  dry=0; for a in "$@"; do [ "$a" = --dry-run ] && dry=1; done
  b2="$FAKE_BEAD2"
  if [ -n "${WA_NODE_SKIP_ALIASES:-}" ]; then rc="${FAKE_RC_SKIP:-$rc}"; b2="${FAKE_BEAD2_SKIP:-$b2}"; fi
  w="${FAKE_APPLY_WRITES:-}"
  if [ -z "$w" ]; then if [ "$rc" = 0 ]; then w=1; else w=0; fi; fi
  if [ "$dry" = 0 ] && [ "$w" = 1 ]; then cp "$b2" "$FAKE_STATE"; fi
fi
echo "${FAKE_OUT:-fake}"
exit "$rc"
EOF
chmod +x "$T/scripts/wa-node-dispatch.sh"

# bd falso COM ESTADO: entende `bd -C <loja> show <id> --json` e `bd -C <loja> update <id> [--if-assignee X] [--assignee Y] [--status S] [--set-metadata K=V] [--unset-metadata K]… -q`.
# Anota cada chamada (argumentos separados por "|"). Knobs: FAKE_BD_SHOW_FAIL_FROM=N (o N-ésimo show e os seguintes falham), FAKE_BD_UPDATE_RC (o update falha com esse rc),
# FAKE_BD_UPDATE_MODE=noop (sai 0 e não muda nada) | partial (só solta o dono) | keepstatus (solta dono e marca, o status fica) | keepmark (solta dono e status, a marca fica) | keepsk (tira tudo MENOS o id da sessão, ga-dzexg3i.1).
# FAKE_BD_SET_RC=N (ga-dzexg3i.1): só o update que traz --set-metadata sai com esse rc, sem mudar nada.
cat > "$T/bin/bd" <<'EOF'
#!/usr/bin/env bash
j=""; for x in "$@"; do j="$j|$x"; done
printf '%s\n' "$j" >> "$FAKE_BD_LOG"
[ "${1:-}" = -C ] || exit 64
verb="${3:-}"
echo "bd:$verb" >> "$FAKE_ORDER"
case "$verb" in
  show)
    n=$(cat "$FAKE_NSHOW" 2>/dev/null || echo 0); n=$((n+1)); echo "$n" > "$FAKE_NSHOW"
    if [ -n "${FAKE_BD_SHOW_FAIL_FROM:-}" ] && [ "$n" -ge "$FAKE_BD_SHOW_FAIL_FROM" ]; then exit 1; fi
    printf '['; cat "$FAKE_STATE"; printf ']\n'
    exit 0 ;;
  update)
    [ "${FAKE_BD_UPDATE_RC:-0}" = 0 ] || exit "${FAKE_BD_UPDATE_RC}"
    [ "${FAKE_BD_UPDATE_MODE:-}" = noop ] && exit 0
    shift 4
    ifa="__none__"; asg="__keep__"; st=""; ums=""; sm=""
    while [ $# -gt 0 ]; do
      case "$1" in
        --if-assignee) ifa="$2"; shift 2 ;;
        --assignee) asg="$2"; shift 2 ;;
        --status) st="$2"; shift 2 ;;
        --set-metadata) sm="$2"; shift 2 ;;
        --unset-metadata) ums="$ums $2"; shift 2 ;;
        *) shift ;;
      esac
    done
    if [ -n "$sm" ] && [ -n "${FAKE_BD_SET_RC:-}" ]; then exit "${FAKE_BD_SET_RC}"; fi
    # ga-dzexg3i.1 (gate ga-7kbg9he): o update de PRÉ-voo (só --unset-metadata, sem --assignee: não é o desfazer) falha com FAKE_BD_PRE_RC
    if [ -n "$ums" ] && [ "$asg" = "__keep__" ] && [ -z "$sm" ] && [ -n "${FAKE_BD_PRE_RC:-}" ]; then exit "${FAKE_BD_PRE_RC}"; fi
    cur=$(jq -r '.assignee // ""' "$FAKE_STATE" 2>/dev/null) || exit 1
    if [ "$ifa" != "__none__" ] && [ "$cur" != "$ifa" ]; then exit 1; fi
    f='.'
    [ "$asg" != "__keep__" ] && f="$f | (if \$a == \"\" then del(.assignee) else .assignee = \$a end)"
    if [ "${FAKE_BD_UPDATE_MODE:-}" != partial ]; then
      [ -n "$st" ] && [ "${FAKE_BD_UPDATE_MODE:-}" != keepstatus ] && f="$f | .status = \$s"
      for um in $ums; do
        [ "${FAKE_BD_UPDATE_MODE:-}" = keepmark ] && continue
        [ "${FAKE_BD_UPDATE_MODE:-}" = keepsk ] && [ "$um" = pilot.node_session ] && continue
        f="$f | del(.metadata[\"$um\"])"
      done
    fi
    [ -n "$sm" ] && f="$f | .metadata = ((.metadata // {}) + {(\"${sm%%=*}\"): \"${sm#*=}\"})"
    jq --arg a "$asg" --arg s "$st" "$f" "$FAKE_STATE" > "$FAKE_STATE.new" && mv "$FAKE_STATE.new" "$FAKE_STATE"
    exit 0 ;;
esac
exit 64
EOF
chmod +x "$T/bin/bd"

# gc falso: `gc --city C session list --json` devolve $FAKE_SESSIONS; new/wake/close/nudge devolvem o rc do knob. Anota cada chamada (argumentos separados por "|").
cat > "$T/bin/gc" <<'EOF'
#!/usr/bin/env bash
j=""; for x in "$@"; do j="$j|$x"; done
printf '%s\n' "$j" >> "$FAKE_GC_LOG"
[ "${1:-}" = --city ] && [ "${3:-}" = session ] || exit 64
verb="${4:-}"
echo "gc:$verb" >> "$FAKE_ORDER"
case "$verb" in
  list) rc="${FAKE_GC_LIST_RC:-0}"; [ "$rc" = 0 ] || exit "$rc"; cat "$FAKE_SESSIONS"; exit 0 ;;
  new) [ -z "${FAKE_GC_NEW_OUT:-}" ] || printf '%s\n' "$FAKE_GC_NEW_OUT"; exit "${FAKE_GC_NEW_RC:-0}" ;;   # ga-dzexg3i.1: o --json da sessão nova (o id vem aqui)
  wake) exit "${FAKE_GC_WAKE_RC:-0}" ;;
  close) exit "${FAKE_GC_CLOSE_RC:-0}" ;;
  nudge) # o CLI de verdade (medido pelo pool-idle-nobead-guard): sai 0 também quando só ENFILEIRA, e só o --json diz qual foi. O provider exec do nó não espera ociosidade, então o padrão (wait-idle)
         # SEMPRE enfileira e --delivery immediate digita. FAKE_GC_NUDGE_QUEUES=always: até o immediate enfileira. FAKE_GC_NUDGE_JSON: a saída crua do --json (vazia também vale), no lugar da do modelo.
         rc="${FAKE_GC_NUDGE_RC:-0}"; [ "$rc" = 0 ] || exit "$rc"
         shift 4; mode=wait-idle; json=""; tgt=""   # o gc aceita as flags em qualquer posição: o alvo é o 1º argumento que não é flag
         while [ $# -gt 0 ]; do case "$1" in (--delivery) mode="$2"; shift 2 ;; (--json) json=1; shift ;; (*) [ -n "$tgt" ] || tgt="$1"; shift ;; esac; done
         [ -n "$json" ] || exit 0
         if [ "${FAKE_GC_NUDGE_JSON+x}" = x ]; then printf '%s' "$FAKE_GC_NUDGE_JSON"; exit 0; fi
         oc=delivered; if [ "$mode" = wait-idle ] || [ "${FAKE_GC_NUDGE_QUEUES:-}" = always ]; then oc=queued; fi
         printf '{"schema_version":"1","ok":true,"target":"%s","delivery":"%s","queued":%s,"outcome":"%s"}\n' "$tgt" "$mode" "$([ "$oc" = queued ] && echo true || echo false)" "$oc"
         exit 0 ;;
esac
exit 64
EOF
chmod +x "$T/bin/gc"
export PATH="$T/bin:$PATH"

# ga-2hd02v.3.26: a classe de prioridade (P0/P1 vs P2+) é a DA CIDADE — a biblioteca de ordem real (a mesma que os selftests da passada e do yield carregam), não uma cópia
WO_LIB="${PILOT_WORK_ORDER_LIB:-$SELF_DIR/scripts/work-order.sh}"
[ -f "$WO_LIB" ] || { echo "FATAL: work-order library não está em $WO_LIB" >&2; exit 2; }
PRELUDE='warn(){ echo "WARN $*" >&2; }
log(){ echo "LOG $*" >&2; }
timeout(){ shift; "$@"; }
. "'"$WO_LIB"'" || exit 99'
# ga-31u0zl7 (gate-fix 1): o gancho lê o veto de rótulo; a lista é a linha de configuração REAL do dispatcher (vazia, o helper não vê veto nenhum)
VETO_LINE="$(grep -E '^PILOT_NODE_FIRST_VETO_LABELS="' "$DISPATCHER" | head -1)"
[ -n "$VETO_LINE" ] || { echo "FATAL: a linha PILOT_NODE_FIRST_VETO_LABELS não está em $DISPATCHER" >&2; exit 2; }
PRELUDE="$PRELUDE"$'\n'"$VETO_LINE"

ID=wa-abc12
ST=/x/whatsapp_automation

# mkb <arquivo> <status> <dono> <marca> [título] [id] [chave da marca] — a bead falsa, no formato de `bd show` (o bd omite dono e marca vazios)
mkb() {
  jq -n --arg id "${6:-$ID}" --arg s "$2" --arg a "$3" --arg m "$4" --arg t "${5-Título X}" --arg k "${7:-pilot.wa_node_alias}" \
    '{id:$id,status:$s,title:$t,metadata:(if $m=="" then {} else {($k):$m} end)} + (if $a=="" then {} else {assignee:$a} end)' > "$1"
}
mkb "$T/b.free.json" open "" ""
k=1; while [ "$k" -le 9 ]; do mkb "$T/b.ap$k.json" in_progress "wa-worker-remote-$k" "wa-worker-remote-$k"; k=$((k+1)); done
mkb "$T/b.foreign.json" in_progress mila-wa ""
sj() { printf '{"sessions":%s}' "$2" > "$1"; }   # sj <arquivo> <array json>
sj "$T/s.empty.json" '[]'

reset() {
  : > "$T/calls"; : > "$T/bdcalls"; : > "$T/gccalls"; : > "$T/err"; : > "$T/order"
  echo 0 > "$T/nshow"; echo 0 > "$T/slow"
  rm -f "$T/city/.gc/wa-node-route.jsonl" "$T/rsv" "$T/pnr" "$T/pnr.done"
  cp "$T/b.free.json" "$T/state.json"
  unset FAKE_BD_UPDATE_MODE FAKE_BD_UPDATE_RC FAKE_BD_SET_RC FAKE_BD_PRE_RC FAKE_BD_SHOW_FAIL_FROM FAKE_GC_LIST_RC FAKE_GC_NEW_RC FAKE_GC_NEW_OUT FAKE_GC_WAKE_RC FAKE_GC_CLOSE_RC FAKE_GC_NUDGE_RC FAKE_GC_NUDGE_QUEUES FAKE_GC_NUDGE_JSON \
        FAKE_APPLY_WRITES FAKE_RC FAKE_RC_SKIP FAKE_BEAD2_SKIP FAKE_OUT PRE_SLOW PRE_EVAL _PILOT_HALT PWN_SPAWN PWN_SLOTS PWN_BJ PRE_PASS PRE_NODEONLY PRE_RSV PILOT_WA_NODE_RESERVE PILOT_WA_NODE_SPAWN PILOT_WA_NODE_SLOTS PILOT_WA_NODE_ROUTE DRY_RUN PILOT_SLOW_SPAWN_SECS
  export FAKE_SESSIONS="$T/s.empty.json" FAKE_BEAD2="$T/b.ap2.json"
}
pilot() { export PILOT_WA_NODE_SPAWN=pilot PILOT_WA_NODE_SLOTS="${1:-3}"; }

# H <função> <args…> — roda a função REAL (extraída) num shell novo, com os falsos no PATH; imprime só "rc=N". O que ficou em _PILOT_SLOW_SPAWN_SEEN vai para $T_SLOW.
H() {
  GC_CITY="$T/city" PILOT_WA_NODE_SCRIPTS="$T/scripts" \
    bash -c "$PRELUDE"$'\n'"$FNS"$'\n''_PILOT_SLOW_SPAWN_SEEN="${PRE_SLOW:-0}"; _PWN_SPAWN="${PWN_SPAWN:-pool}"; _PWN_SLOTS="${PWN_SLOTS:-1}"
# ga-2hd02v.3.26: o contexto da reserva do nó — passada de WA / passada só-nó em curso (PRE_PASS, PRE_NODEONLY), a bead que o decide leu (PWN_BJ) e a reserva já em pé (PRE_RSV); o que sobra dela vai para $T/rsv
_PILOT_WA_NODE_PASS="${PRE_PASS:-0}"; _PILOT_NODE_ONLY="${PRE_NODEONLY:-0}"; _PWN_BJ="${PWN_BJ:-}"; _PNR_RESERVED_IDS="${PRE_RSV:-}"; _PNR_RESERVED_N=0
# PRE_EVAL: código do teste que roda ANTES da função (um falso no lugar de uma peça, ou uma variável de uma chamada anterior que ficou); _PNR_FAIL e _PNR_FAIL_ALIAS vão para $T_PNR
eval "${PRE_EVAL:-}"
"$@"; _hrc=$?; echo "$_PILOT_SLOW_SPAWN_SEEN" > "$T_SLOW"; echo "$_PNR_RESERVED_IDS" > "$T_RSV"; echo "${_PNR_FAIL:-}|${_PNR_FAIL_ALIAS:-}" > "$T_PNR"; echo "rc=$_hrc"' _ "$@" 2>>"$T/err" | tail -1
}
D() { # D <modo> <rc do script> [dry] — o decide inteiro, alvo wa-worker
  export PILOT_WA_NODE_ROUTE="$1" FAKE_RC="${2:-0}" DRY_RUN="${3:-0}"
  H _pilot_wa_node_decide "$ID" "$ST" wa-worker
}
O() { H _pilot_node_remote_open wa-worker-remote "$1" "$ID" "$ST" "${2-Título X}" pilot.wa_node_alias "" whatsapp_automation; }   # O <alias> [título]   (o 8º argumento é o rig do `bd -C`, como o chamador real passa; o 7º, a quietude, vai vazio = ociosa desligada)
W() { H _pilot_wa_node_open "$ID" "$ST"; }
OR() { H _pilot_node_remote_open wa-worker-remote "$1" "$ID" "$ST" "${2-Título X}" pilot.wa_node_alias "${3-300}"; }   # OR <alias> [título] [quietude mínima, s]: com o 7º argumento a sessão ociosa vale (ga-2hd02v.3.12)
PSO() { H _pilot_ps_node_open "$ID" "$ST"; }
ago() { python3 -I -c 'import sys,time; print(time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime(time.time() - int(sys.argv[1]))))' "$1"; }   # o carimbo de N segundos atrás (negativo = futuro)
qs() { printf '[{"alias":"%s","template":"%s","state":"active","closed":false,"last_active":"%s"}]' "${2:-wa-worker-remote-2}" "${3:-wa-worker-remote}" "$(ago "${1:-600}")"; }   # qs [s quieta] [alias] [template]: a sessão ativa do alias, quieta há N s

ord()   { tr '\n' ' ' < "$T/order"; }   # cada chamada + 1 espaço (inclusive a última): quem junta com outra coisa não põe espaço
nupd()  { grep -c '|update|' "$T/bdcalls" || true; }
# ga-dzexg3i.1 (gate ga-7kbg9he): antes de abrir/acordar/avisar o despacho tira a chave velha da sessão (1 update de pré-voo, guardado); nupd_w conta as escritas que NÃO são essa
nupd_w() { { grep '|update|' "$T/bdcalls" | grep -vc -- '|update|[^|]*|--if-assignee|[^|]*|--unset-metadata|pilot.node_session|-q$'; } || true; }
nshow() { grep -c '|show|' "$T/bdcalls" || true; }
stt()   { jq -r '[.status, (.assignee // "-"), (.metadata["pilot.wa_node_alias"] // "-")] | join(",")' "$T/state.json"; }
slow()  { cat "$T/slow"; }
GL()    { printf '|--city|%s|%s' "$T/city" "$1"; }
UPD()   { printf '|-C|%s|update|%s|--if-assignee|%s|--assignee||--status|open|--unset-metadata|%s|-q' "$ST" "$ID" "$1" "${2:-pilot.wa_node_alias}"; }
hasgc() { grep -qxF -- "$(GL "$1")" "$T/gccalls"; }
hasbd() { grep -qxF -- "$1" "$T/bdcalls"; }
FREE="open,-,-"
AP2="in_progress,wa-worker-remote-2,wa-worker-remote-2"

echo "pilot-dispatcher.wa-node-spawn.selftest — ga-2hd02v.3"

# ═════════════════════════════════════════════════════════════════════════════════════════════════════════════
echo
echo "=== A. o modo (PILOT_WA_NODE_SPAWN / PILOT_WA_NODE_SLOTS) ==="
P() { # P <SPAWN|-> <SLOTS|-> → "spawn slots" (- = variável ausente)
  ( if [ "$1" = "-" ]; then unset PILOT_WA_NODE_SPAWN; else export PILOT_WA_NODE_SPAWN="$1"; fi
    if [ "$2" = "-" ]; then unset PILOT_WA_NODE_SLOTS; else export PILOT_WA_NODE_SLOTS="$2"; fi
    bash -c "$PRELUDE"$'\n'"$FNS"$'\n''_pilot_wa_node_spawn_mode; echo "$_PWN_SPAWN $_PWN_SLOTS"' )
}
eq "SPAWN ausente: pool, 1 slot (o desenho da 1.10)" "$(P - -)" "pool 1"
eq "SPAWN ausente e SLOTS=5: continua pool, 1 slot (o N sozinho não liga nada)" "$(P - 5)" "pool 1"
for v in pool Pilot PILOT " pilot" "pilot " on 1 true yes ""; do
  eq "SPAWN='$v' não é exatamente 'pilot': pool, 1 slot (mesmo com SLOTS=4)" "$(P "$v" 4)" "pool 1"
done
eq "pilot sem SLOTS: 1 slot" "$(P pilot -)" "pilot 1"
for n in 1 2 3 4 5 6 7 8 9; do eq "pilot, SLOTS=$n" "$(P pilot $n)" "pilot $n"; done
for v in 0 10 12 99 "3 " " 3" -1 2.5 abc "" "1;2" 01 "1 2"; do
  eq "pilot, SLOTS='$v' não é UM dígito de 1 a 9: 1 slot (erro de digitação nunca vira mais sessões)" "$(P pilot "$v")" "pilot 1"
done

# ═════════════════════════════════════════════════════════════════════════════════════════════════════════════
echo
echo "=== A2. _pilot_node_idle_secs (WA_NODE_IDLE_SECS lida do mesmo jeito que o wa-node-dispatch.sh) ==="
I() { ( if [ "$1" = "-" ]; then unset WA_NODE_IDLE_SECS; else export WA_NODE_IDLE_SECS="$1"; fi; bash -c "$PRELUDE"$'\n'"$FNS"$'\n''_pilot_node_idle_secs' ); }
eq "ausente: 300" "$(I -)" "300"
eq "vazio: 300" "$(I '')" "300"
eq "90: 90" "$(I 90)" "90"
eq "0 vale: 0" "$(I 0)" "0"
eq "0300 é decimal (nunca octal): 300" "$(I 0300)" "300"
eq "010 é decimal: 10" "$(I 010)" "10"
for v in abc -5 3.5 ' 30' '30 ' '3 0' 1e3 99999999999999999999 0x10; do eq "'$v' (ilegível) volta a 300" "$(I "$v")" "300"; done

echo
echo "=== B. _pilot_node_remote_open (genérica) ==="

# --- sessão nova ---
reset; cp "$T/b.ap2.json" "$T/state.json"
r=$(O wa-worker-remote-2)
eq "alias livre: devolve 0" "$r" "rc=0"
eq "alias livre: lê as sessões, abre e avisa — nessa ordem, e não mexe na bead" "$(ord)" "gc:list bd:update gc:new gc:nudge "
hasgc 'session|list|--json' && ok "lê as sessões com 'session list --json'" || fail "list: $(cat "$T/gccalls")"
hasgc 'session|new|wa-worker-remote|--alias|wa-worker-remote-2|--no-attach|--title-hint|build wa-abc12: Título X|--json' && ok "abre 'session new wa-worker-remote --alias wa-worker-remote-2 --no-attach --title-hint …' (o template e o alias vêm dos argumentos)" || fail "new: $(cat "$T/gccalls")"
grep -qF -- "|--city|$T/city|session|nudge|wa-worker-remote-2|Bead nova para você: $ID — Título X. Ela já está atribuída ao seu alias (GC_ALIAS=wa-worker-remote-2): ache com " "$T/gccalls" \
  && grep -qF -- '--assignee "$GC_ALIAS" --json --limit 5' "$T/gccalls" && ok "o aviso diz a bead, o título, o alias e como achá-la por GC_ALIAS" || fail "nudge: $(cat "$T/gccalls")"
# ga-2hd02v.4.13: o worker do nó roda `bd` por um atalho que, SEM -C, lê a loja da cidade — onde a bead do rig não existe —, e o prompt dele manda usar `bd -C <rig>`. O aviso tem de dar o MESMO comando,
# senão a lista volta vazia e "vazio" é "bead não atribuída" (o worker avisa o Mayor e para, com a bead presa ao alias). Texto exato do que o worker recebe (argv do `gc session nudge`):
grep -qF -- "ache com 'bd -C whatsapp_automation list --status in_progress --assignee \"\$GC_ALIAS\" --json --limit 5' e siga o seu protocolo." "$T/gccalls" \
  && ok "o aviso manda 'bd -C <rig> list …' (o mesmo comando do prompt do worker), com o rig vindo do argumento" || fail "nudge sem -C <rig>: $(cat "$T/gccalls")"
grep -qF -- "ache com 'bd list " "$T/gccalls" && fail "o aviso ainda traz o 'bd list' SEM -C (lista vazia no nó): $(cat "$T/gccalls")" || ok "o aviso não traz mais o 'bd list' sem -C"
eq "sessão aberta sem escrever na bead: o estado segue o do apply" "$(stt)" "$AP2"
eq "sessão rápida não gasta o orçamento de spawn" "$(slow)" "0"
# ga-hqtpf34: a sessão NOVA (e a que acorda) recebe o aviso padrão, SEM --delivery: o primeiro prompt dela drena a fila, e o immediate digita antes de ela aceitar entrada (teclas perdidas, ga-noxbv)
grep '|session|nudge|' "$T/gccalls" | grep -qF -- '--delivery' && fail "sessão nova: o aviso foi com --delivery: $(cat "$T/gccalls")" || ok "sessão nova: o aviso é o padrão, sem --delivery (o hook do 1º prompt drena a fila)"

# --- sem o rig (chamador antigo, 6 argumentos — nem quietude nem rig): o -C leva a pasta da loja, que o atalho também aceita; nunca o comando sem -C ---
reset; cp "$T/b.ap2.json" "$T/state.json"
H _pilot_node_remote_open wa-worker-remote wa-worker-remote-2 "$ID" "$ST" "Título X" pilot.wa_node_alias > "$T/r"; r=$(cat "$T/r")
grep -qF -- "ache com 'bd -C $ST list --status in_progress --assignee " "$T/gccalls" && eq "sem o rig (8º argumento): devolve 0 e o aviso usa 'bd -C <pasta da loja>'" "$r" "rc=0" || fail "nudge sem o rig: $(cat "$T/gccalls") / $r"

# --- sessão dormindo vira wake ---
reset; cp "$T/b.ap2.json" "$T/state.json"
sj "$T/s.asleep.json" '[{"alias":"wa-worker-remote-2","template":"wa-worker-remote","state":"asleep","closed":false}]'; export FAKE_SESSIONS="$T/s.asleep.json"
r=$(O wa-worker-remote-2)
eq "sessão do alias dormindo: devolve 0" "$r" "rc=0"
eq "dormindo: ACORDA (wake) e avisa; nada de session new" "$(ord)" "gc:list bd:update gc:wake gc:nudge "
grep '|session|nudge|' "$T/gccalls" | grep -qF -- '--delivery' && fail "dormindo: o aviso foi com --delivery: $(cat "$T/gccalls")" || ok "dormindo: o aviso à sessão que acordou é o padrão, sem --delivery"
hasgc 'session|wake|wa-worker-remote-2' && ok "o wake leva o alias" || fail "wake: $(cat "$T/gccalls")"
reset; cp "$T/b.ap2.json" "$T/state.json"
sj "$T/s.asleep2.json" '[{"alias":"wa-worker-remote-2","template":"wa-worker-remote","state":"asleep"},{"alias":"wa-worker-remote-2","template":"wa-worker-remote","state":"asleep","closed":false}]'; export FAKE_SESSIONS="$T/s.asleep2.json"
r=$(O wa-worker-remote-2); eq "duas sessões do alias, as duas dormindo: wake" "$(ord)" "gc:list bd:update gc:wake gc:nudge "

# --- outros alias não importam; mortas não seguram o alias ---
reset; cp "$T/b.ap2.json" "$T/state.json"
sj "$T/s.outros.json" '[null,"x",{"alias":"wa-worker-remote-1","template":"wa-worker-remote","state":"active"},{"alias":"dog-remote-2","template":"dog-remote","state":"active"},{"alias":"","template":"x","state":"active"}]'; export FAKE_SESSIONS="$T/s.outros.json"
r=$(O wa-worker-remote-2)
eq "sessões vivas de OUTROS alias (e itens que não são objeto) não seguram o alias: abre" "$r $(ord)" "rc=0 gc:list bd:update gc:new gc:nudge "
reset; cp "$T/b.ap2.json" "$T/state.json"
sj "$T/s.closed.json" '[{"alias":"wa-worker-remote-2","template":"wa-worker-remote","state":"active","closed":true}]'; export FAKE_SESSIONS="$T/s.closed.json"
r=$(O wa-worker-remote-2); eq "sessão com closed:true não segura o alias: abre uma nova" "$r $(ord)" "rc=0 gc:list bd:update gc:new gc:nudge "
for stt_ in closed stopped archived drained; do
  reset; cp "$T/b.ap2.json" "$T/state.json"
  sj "$T/s.dead.json" "[{\"alias\":\"wa-worker-remote-2\",\"template\":\"wa-worker-remote\",\"state\":\"$stt_\"}]"; export FAKE_SESSIONS="$T/s.dead.json"
  r=$(O wa-worker-remote-2); eq "sessão em estado '$stt_' não segura o alias (o script concorda): abre uma nova" "$r $(ord)" "rc=0 gc:list bd:update gc:new gc:nudge "
done

# --- alias ocupado: não abre, desfaz sem fechar sessão alheia ---
for spec in \
  'active|[{"alias":"wa-worker-remote-2","template":"wa-worker-remote","state":"active"}]' \
  'creating|[{"alias":"wa-worker-remote-2","template":"wa-worker-remote","state":"creating"}]' \
  'misto|[{"alias":"wa-worker-remote-2","template":"wa-worker-remote","state":"asleep"},{"alias":"wa-worker-remote-2","template":"wa-worker-remote","state":"active"}]' \
  'outro-template-dormindo|[{"alias":"wa-worker-remote-2","template":"dog-remote","state":"asleep"}]' \
  'outro-template-ativo|[{"alias":"wa-worker-remote-2","template":"dog-remote","state":"active"}]' \
  'sem-estado|[{"alias":"wa-worker-remote-2","template":"wa-worker-remote"}]'; do
  nm="${spec%%|*}"; arr="${spec#*|}"
  reset; cp "$T/b.ap2.json" "$T/state.json"; sj "$T/s.busy.json" "$arr"; export FAKE_SESSIONS="$T/s.busy.json"
  r=$(O wa-worker-remote-2)
  eq "alias ocupado ($nm): não abre nem acorda nem fecha nada, e desfaz a escrita — devolve 1" "$r $(ord)" "rc=1 gc:list bd:update bd:show "
  eq "alias ocupado ($nm): a bead volta livre e open" "$(stt)" "$FREE"
  grep -q 'alias já tem uma sessão viva' "$T/err" && ok "alias ocupado ($nm): o aviso diz por quê" || fail "alias ocupado ($nm): aviso: $(cat "$T/err")"
done
reset; cp "$T/b.ap2.json" "$T/state.json"; sj "$T/s.busy.json" '[{"alias":"wa-worker-remote-2","template":"wa-worker-remote","state":"active"}]'; export FAKE_SESSIONS="$T/s.busy.json"
r=$(O wa-worker-remote-2); hasbd "$(UPD wa-worker-remote-2)" && ok "o desfazer é UMA escrita guardada: --if-assignee <alias> --assignee '' --status open --unset-metadata <chave> -q" || fail "update: $(cat "$T/bdcalls")"

# --- sessão OCIOSA reaproveitada (ga-2hd02v.3.12) ---
# O wa-node-dispatch.sh só escolhe um alias com sessão viva se ela está sem bead e quieta há >= WA_NODE_IDLE_SECS. A peça confere DE NOVO (as duas leituras têm de concordar, senão o script escolheria
# para sempre um alias que a peça recusa) e, se confere, SÓ avisa: nada de session new nem wake, e o desfazer NUNCA fecha uma sessão que já existia (ela pode estar trabalhando). O 7º argumento é a opção
# do chamador: sem ele (o dog, qualquer chamador antigo) o alias ativo segue ocupado, como antes.
reset; cp "$T/b.ap2.json" "$T/state.json"; sj "$T/s.idle.json" "$(qs 600)"; export FAKE_SESSIONS="$T/s.idle.json"
r=$(OR wa-worker-remote-2); eq "ociosa (quieta há 10 min), reaproveitamento ligado: devolve 0" "$r" "rc=0"
eq "ociosa: lê as sessões e SÓ avisa — nada de session new nem wake" "$(ord)" "gc:list bd:update gc:nudge "
grep -qF -- "|--city|$T/city|session|nudge|--delivery|immediate|--json|wa-worker-remote-2|Bead nova para você: $ID — Título X. Ela já está atribuída ao seu alias (GC_ALIAS=wa-worker-remote-2)" "$T/gccalls" && ok "ociosa: o aviso diz a bead, o título e o alias (as flags do aviso digitado vão antes do alvo)" || fail "nudge: $(cat "$T/gccalls")"
eq "ociosa: a bead segue como o apply a deixou" "$(stt)" "$AP2"
eq "ociosa: não gasta o orçamento de spawn (ninguém foi aberto)" "$(slow)" "0"
grep -q 'alias wa-worker-remote-2 (sessão idle), avisada' "$T/err" && ok "ociosa: o log diz que a sessão do alias era a ociosa" || fail "log: $(cat "$T/err")"
reset; cp "$T/b.ap2.json" "$T/state.json"; sj "$T/s.idle.json" "$(qs 600)"; export FAKE_SESSIONS="$T/s.idle.json"
r=$(O wa-worker-remote-2); eq "SEM o 7º argumento o mesmo alias ativo e quieto segue OCUPADO: não avisa, desfaz (quem não optou não muda)" "$r $(ord)$(stt)" "rc=1 gc:list bd:update bd:show $FREE"
reset; cp "$T/b.ap2.json" "$T/state.json"; sj "$T/s.idle.json" "$(qs 300)"; export FAKE_SESSIONS="$T/s.idle.json"
r=$(OR wa-worker-remote-2 "Título X" 300); eq "ociosa: quieta há 300 s com corte 300 -> reaproveita (o teste só envelhece a sessão)" "$r" "rc=0"
reset; cp "$T/b.ap2.json" "$T/state.json"; sj "$T/s.idle.json" "$(qs 240)"; export FAKE_SESSIONS="$T/s.idle.json"
r=$(OR wa-worker-remote-2 "Título X" 300); eq "ociosa: quieta há 240 s com corte 300 (folga: o relógio anda durante o teste) -> ocupada (desfaz, sem fechar sessão)" "$r $(ord)$(stt)" "rc=1 gc:list bd:update bd:show $FREE"
reset; cp "$T/b.ap2.json" "$T/state.json"; sj "$T/s.idle.json" "$(qs 60)"; export FAKE_SESSIONS="$T/s.idle.json"
r=$(OR wa-worker-remote-2 "Título X" 30); eq "ociosa: quieta há 60 s com corte 30 -> reaproveita" "$r" "rc=0"
reset; cp "$T/b.ap2.json" "$T/state.json"; sj "$T/s.idle.json" "$(qs 0)"; export FAKE_SESSIONS="$T/s.idle.json"
r=$(OR wa-worker-remote-2 "Título X" 0); eq "ociosa: corte 0 (vale qualquer sessão sem bead) -> reaproveita" "$r" "rc=0"
# sem prova de ociosidade = ocupada: o inerte (não avisa a sessão, não abre outra, solta a bead SEM fechar a sessão que está lá)
BS='[{"alias":"wa-worker-remote-2","template":"wa-worker-remote","state":"active","closed":false'
for spec in \
  "sem-last_active|${BS}}]" \
  "last_active-nulo|${BS},\"last_active\":null}]" \
  "last_active-vazio|${BS},\"last_active\":\"\"}]" \
  "last_active-numero|${BS},\"last_active\":1792760000}]" \
  "last_active-texto|${BS},\"last_active\":\"ontem\"}]" \
  "last_active-com-fuso|${BS},\"last_active\":\"2026-10-23T12:59:50-03:00\"}]" \
  "last_active-data-invalida|${BS},\"last_active\":\"2026-13-45T99:99:99Z\"}]" \
  "no-futuro|$(qs -3600)" \
  "subindo|$(qs 600 | sed 's/"active"/"start-pending"/')" \
  "criando|$(qs 600 | sed 's/"active"/"creating"/')" \
  "estado-desconhecido|$(qs 600 | sed 's/"active"/"suspended"/')" \
  "outro-template|$(qs 600 wa-worker-remote-2 dog-remote)" \
  "duas-sessoes-quietas|$(qs 600 | sed 's/}]$/},{"alias":"wa-worker-remote-2","template":"wa-worker-remote","state":"active","closed":false,"last_active":"'"$(ago 600)"'"}]/')" \
  "uma-quieta-uma-dormindo|$(qs 600 | sed 's/}]$/},{"alias":"wa-worker-remote-2","template":"wa-worker-remote","state":"asleep","closed":false}]/')"; do
  nm="${spec%%|*}"; arr="${spec#*|}"
  reset; cp "$T/b.ap2.json" "$T/state.json"; sj "$T/s.busy.json" "$arr"; export FAKE_SESSIONS="$T/s.busy.json"
  r=$(OR wa-worker-remote-2)
  eq "ociosa ($nm): sem prova de ociosidade -> ocupada: não avisa, não abre, não fecha, desfaz — devolve 1" "$r $(ord)$(stt)" "rc=1 gc:list bd:update bd:show $FREE"
done
reset; cp "$T/b.ap2.json" "$T/state.json"; sj "$T/s.fut.json" "$(qs -3600)"; export FAKE_SESSIONS="$T/s.fut.json"
r=$(OR wa-worker-remote-2 "Título X" 0); eq "ociosa: corte 0 e last_active NO FUTURO -> ocupada (idade negativa nunca vale)" "$r $(ord)$(stt)" "rc=1 gc:list bd:update bd:show $FREE"
for iv in abc -1 3.5 '' '3 0'; do
  reset; cp "$T/b.ap2.json" "$T/state.json"; sj "$T/s.idle.json" "$(qs 600)"; export FAKE_SESSIONS="$T/s.idle.json"
  r=$(OR wa-worker-remote-2 "Título X" "$iv"); eq "ociosa: quietude mínima '$iv' (ilegível/vazia) desliga o reaproveitamento -> ocupada" "$r $(ord)" "rc=1 gc:list bd:update bd:show "
done
# o aviso falhou numa sessão que JÁ EXISTIA: desfaz a bead e NÃO fecha a sessão (ela pode estar trabalhando); desfazer não confirmado = 2 (segura), também sem fechar
reset; cp "$T/b.ap2.json" "$T/state.json"; sj "$T/s.idle.json" "$(qs 600)"; export FAKE_SESSIONS="$T/s.idle.json" FAKE_GC_NUDGE_RC=1
r=$(OR wa-worker-remote-2); eq "ociosa, o aviso falhou: solta a bead e NÃO fecha a sessão que já existia" "$r $(ord)$(stt)" "rc=1 gc:list bd:update gc:nudge bd:update bd:show $FREE"
hasgc 'session|close|wa-worker-remote-2' && fail "ociosa: o desfazer FECHOU a sessão ociosa que já existia" || ok "ociosa: nenhum session close foi chamado"
grep -q 'o aviso falhou (rc=1)' "$T/err" && ok "ociosa, o aviso falhou: o aviso diz o rc do nudge (não se confunde com 'não entregue')" || fail "ociosa, rc do nudge: aviso: $(cat "$T/err")"
reset; cp "$T/b.ap2.json" "$T/state.json"; sj "$T/s.idle.json" "$(qs 600)"; export FAKE_SESSIONS="$T/s.idle.json" FAKE_GC_NUDGE_RC=1 FAKE_BD_UPDATE_MODE=noop
r=$(OR wa-worker-remote-2); eq "ociosa, o aviso falhou e o desfazer não se confirma: 2 (segura), sem fechar a sessão" "$r $(ord)$(stt)" "rc=2 gc:list bd:update gc:nudge bd:update bd:show $AP2"
# ga-hqtpf34: o aviso à sessão OCIOSA tem de ser DIGITADO e CONFIRMADO. No provider do nó o padrão (wait-idle) só ENFILEIRA e sai 0; a fila de uma sessão parada só é drenada por um poller que pode morrer
# (ga-55jx16q) ou pelo hook do próximo prompt, que ela não dispara: o idle_timeout a matava em minutos, com a bead (aic37 e v7z1t, 08/11). O gc falso modela o CLI real: sem --delivery o outcome é queued.
reset; cp "$T/b.ap2.json" "$T/state.json"; sj "$T/s.idle.json" "$(qs 600)"; export FAKE_SESSIONS="$T/s.idle.json"
r=$(OR wa-worker-remote-2); eq "ociosa: aviso DIGITADO e confirmado (outcome delivered): devolve 0, só lê e avisa" "$r $(ord)" "rc=0 gc:list bd:update gc:nudge "
grep -qE -- '\|session\|nudge\|--delivery\|immediate\|--json\|wa-worker-remote-2\|Bead nova para você: [^|]*$' "$T/gccalls" && ok "ociosa: o aviso vai com --delivery immediate --json (nunca o padrão, que só enfileira)" || fail "ociosa: nudge sem --delivery immediate --json: $(cat "$T/gccalls")"
grep -q 'alias wa-worker-remote-2 (sessão idle), avisada, entregue' "$T/err" && ok "ociosa: o log diz que o aviso foi ENTREGUE" || fail "ociosa: log sem 'entregue': $(cat "$T/err")"
# o que não for 'entregue' (enfileirou mesmo no immediate, saída lixo, ok falso, sem outcome, outcome fora do enum, saída vazia) NÃO é aviso: desfaz, devolve 1 e a sessão que já existia nunca é fechada
for spec in "queued-mesmo-immediate|QUEUES=always" "json-lixo|JSON=nudge accepted" 'json-ok-falso|JSON={"ok":false,"outcome":"delivered"}' 'json-sem-outcome|JSON={"ok":true}' 'json-outcome-estranho|JSON={"ok":true,"outcome":"sent"}' "saida-vazia|JSON="; do
  nm="${spec%%|*}"; kv="${spec#*|}"
  reset; cp "$T/b.ap2.json" "$T/state.json"; sj "$T/s.idle.json" "$(qs 600)"; export FAKE_SESSIONS="$T/s.idle.json" "FAKE_GC_NUDGE_$kv"
  r=$(OR wa-worker-remote-2)
  eq "ociosa ($nm): aviso NÃO entregue -> solta a bead, devolve 1, sem fechar a sessão que já existia" "$r $(ord)$(stt)" "rc=1 gc:list bd:update gc:nudge bd:update bd:show $FREE"
  grep -q 'o aviso à sessão ociosa não foi entregue' "$T/err" && ok "ociosa ($nm): o aviso diz que não foi entregue" || fail "ociosa ($nm): aviso: $(cat "$T/err")"
done
reset; cp "$T/b.ap2.json" "$T/state.json"; export FAKE_SESSIONS="$T/s.bad.json" FAKE_GC_LIST_RC=1; printf '' > "$T/s.bad.json"
r=$(OR wa-worker-remote-2); eq "ociosa: a lista de sessões não leu -> não reaproveita (três estados), desfaz" "$r $(stt)" "rc=1 $FREE"
# os dois chamadores optam: o gancho do WA e o do PS (o PS usa o mesmo despachante, com um alias só)
reset; pilot 3; export FAKE_BEAD2="$T/b.ap2.json" FAKE_SESSIONS="$T/s.idle.json"; sj "$T/s.idle.json" "$(qs 600)"; r=$(D label 0)
eq "WA, o decide inteiro: o script escolheu o -2 e a sessão dele é a ociosa -> só avisa" "$r $(ord)" "rc=0 bd:show script:apply bd:show gc:list bd:update gc:nudge "
mkb "$T/b.ps1.json" in_progress ps-worker-remote-1 ps-worker-remote-1 "Titulo PS"
reset; cp "$T/b.ps1.json" "$T/state.json"; sj "$T/s.psidle.json" "$(qs 600 ps-worker-remote-1 ps-worker-remote)"; export FAKE_SESSIONS="$T/s.psidle.json"
r=$(PSO); eq "PS: a sessão ociosa do ps-worker-remote-1 é reaproveitada (relê a bead, lê as sessões, só avisa)" "$r $(ord)" "rc=0 bd:show gc:list bd:update gc:nudge "
grep -qF -- "|session|nudge|--delivery|immediate|--json|ps-worker-remote-1|" "$T/gccalls" && ok "PS: o aviso vai para o alias do PS" || fail "PS: $(cat "$T/gccalls")"
reset; cp "$T/b.ps1.json" "$T/state.json"; sj "$T/s.psbusy.json" "$(qs 60 ps-worker-remote-1 ps-worker-remote)"; export FAKE_SESSIONS="$T/s.psbusy.json"
r=$(PSO); eq "PS: quieta há só 60 s -> ocupada, desfaz sem fechar" "$r $(ord)" "rc=1 bd:show gc:list bd:update bd:show "
# a quietude mínima vem do ambiente (WA_NODE_IDLE_SECS), a MESMA variável que o script lê
reset; cp "$T/b.ap2.json" "$T/state.json"; sj "$T/s.idle.json" "$(qs 60)"; export FAKE_SESSIONS="$T/s.idle.json"
r=$(WA_NODE_IDLE_SECS=30 W); eq "WA_NODE_IDLE_SECS=30 chega à peça: quieta há 60 s -> reaproveita" "$r" "rc=0"
reset; cp "$T/b.ap2.json" "$T/state.json"; sj "$T/s.idle.json" "$(qs 60)"; export FAKE_SESSIONS="$T/s.idle.json"
r=$(W); eq "sem WA_NODE_IDLE_SECS o corte é 300 s: quieta há 60 s -> ocupada" "$r" "rc=1"

# --- lista de sessões ilegível: não abre ---
for spec in 'rc1|' 'objeto-vazio|{}' 'sessions-texto|{"sessions":"x"}' 'sessions-objeto|{"sessions":{}}' 'lixo|isto não é json' 'vazio|' 'ok-false|{"ok":false,"sessions":[]}' 'nulo|null'; do
  nm="${spec%%|*}"; body="${spec#*|}"
  reset; cp "$T/b.ap2.json" "$T/state.json"; printf '%s' "$body" > "$T/s.bad.json"; export FAKE_SESSIONS="$T/s.bad.json"
  [ "$nm" = rc1 ] && export FAKE_GC_LIST_RC=1
  r=$(O wa-worker-remote-2)
  eq "lista ilegível ($nm): não abre, desfaz e devolve 1" "$r $(ord)$(stt)" "rc=1 gc:list bd:update bd:show $FREE"
  grep -q 'não consegui ler a lista de sessões' "$T/err" && ok "lista ilegível ($nm): o aviso diz que foi a lista" || fail "lista ($nm): aviso: $(cat "$T/err")"
done
reset; cp "$T/b.ap2.json" "$T/state.json"; sj "$T/s.x.json" '[null,"x"]'; export FAKE_SESSIONS="$T/s.x.json"
r=$(O wa-worker-remote-2); eq "itens que não são objeto na lista: abre (o jq não pode quebrar neles)" "$r" "rc=0"

# --- ga-dzexg3i.1: o id da sessão NOVA vai para a bead (a vigia do failed-create lê a sessão por ele); a vigia nunca nasce de um id chutado ---
SK=pilot.node_session
SET()   { printf '|-C|%s|update|%s|--if-assignee|%s|--set-metadata|%s=%s|-q' "$ST" "$ID" "$1" "${3:-$SK}" "$2"; }   # SET <alias> <id> [chave]
UPDSK() { printf '|-C|%s|update|%s|--if-assignee|%s|--assignee||--unset-metadata|%s|--status|open|--unset-metadata|pilot.wa_node_alias|-q' "$ST" "$ID" "$1" "$SK"; }
skv()   { jq -r --arg k "$SK" '.metadata[$k] // "-"' "$T/state.json"; }
SIDJ='{"session_id":"ga-sess1","alias":"wa-worker-remote-2","template":"wa-worker-remote"}'
reset; cp "$T/b.ap2.json" "$T/state.json"; export FAKE_GC_NEW_OUT="$SIDJ"
r=$(O wa-worker-remote-2)
eq "session new devolve o id: guarda na bead ANTES do aviso e devolve 0" "$r $(ord)$(skv)" "rc=0 gc:list bd:update gc:new bd:update gc:nudge ga-sess1"
hasbd "$(SET wa-worker-remote-2 ga-sess1)" && ok "a escrita é guardada: --if-assignee <alias> --set-metadata pilot.node_session=<id> -q" || fail "set: $(cat "$T/bdcalls")"
eq "o dono e a marca do alias seguem como o apply deixou" "$(stt)" "$AP2"
grep -qF 'alias wa-worker-remote-2 (sessão new ga-sess1), avisada' "$T/err" && ok "o log de sucesso diz o id da sessão" || fail "log: $(cat "$T/err")"
for bad in 'não é json' '{}' '{"session_id":""}' '{"session_id":5}' '{"session_id":null}' '{"session_id":"-x"}' '{"session_id":".x"}' '{"session_id":"a b"}' '{"session_id":"a/b"}' '{"session_id":"a;b"}' '[{"session_id":"ga-s1"}]' '{"session_id":"ga-s1"}{"session_id":"ga-s2"}'; do
  reset; cp "$T/b.ap2.json" "$T/state.json"; export FAKE_GC_NEW_OUT="$bad"
  r=$(O wa-worker-remote-2)
  eq "session new com saída ilegível ($bad): abre e avisa mesmo assim, não grava id" "$r $(ord)$(nupd_w) $(skv)" "rc=0 gc:list bd:update gc:new gc:nudge 0 -"
  grep -qF 'não trouxe um session_id legível' "$T/err" && ok "  e avisa alto que ficou sem a vigia ($bad)" || fail "aviso ($bad): $(cat "$T/err")"
done
reset; cp "$T/b.ap2.json" "$T/state.json"
r=$(O wa-worker-remote-2); eq "session new sem NADA na saída: abre e avisa, não grava id" "$r $(ord)$(nupd_w) $(skv)" "rc=0 gc:list bd:update gc:new gc:nudge 0 -"
reset; cp "$T/b.ap2.json" "$T/state.json"; export FAKE_GC_NEW_OUT="$SIDJ" FAKE_BD_SET_RC=13
r=$(O wa-worker-remote-2)
eq "guardar o id falhou (rc 13: o dono mudou): o despacho SEGUE (abre e avisa), sem id na bead" "$r $(ord)$(skv)" "rc=0 gc:list bd:update gc:new bd:update gc:nudge -"
grep -qF 'não consegui guardar o id da sessão ga-sess1' "$T/err" && ok "o aviso do id que não foi guardado existe" || fail "aviso: $(cat "$T/err")"
reset; cp "$T/b.ap2.json" "$T/state.json"; export FAKE_GC_NEW_OUT="$SIDJ" FAKE_GC_NUDGE_RC=1
r=$(O wa-worker-remote-2)
eq "o aviso falhou com o id guardado: o desfazer leva a chave junto e confere — devolve 1" "$r $(ord)$(stt) $(skv)" "rc=1 gc:list bd:update gc:new bd:update gc:nudge gc:close bd:update bd:show $FREE -"
hasbd "$(UPDSK wa-worker-remote-2)" && ok "o desfazer é UMA escrita guardada que também tira pilot.node_session" || fail "rollback: $(cat "$T/bdcalls")"
reset; cp "$T/b.ap2.json" "$T/state.json"; export FAKE_GC_NEW_OUT="$SIDJ" FAKE_GC_NUDGE_RC=1 FAKE_BD_UPDATE_MODE=keepsk
r=$(O wa-worker-remote-2); eq "o desfazer soltou tudo MENOS o id da sessão: a releitura pega a chave que ficou — devolve 2" "$r $(stt) $(skv)" "rc=2 $FREE ga-sess1"
reset; cp "$T/b.ap2.json" "$T/state.json"; export FAKE_GC_NEW_OUT="$SIDJ" FAKE_BD_SET_RC=13 FAKE_GC_NUDGE_RC=1
r=$(O wa-worker-remote-2); eq "o id não foi guardado e o aviso falhou: o desfazer é o de sempre, sem a chave da sessão" "$r $(stt)" "rc=1 $FREE"
hasbd "$(UPD wa-worker-remote-2)" && ok "e a escrita do desfazer é a de antes (sem --unset-metadata da sessão)" || fail "rollback sem id: $(cat "$T/bdcalls")"
reset; cp "$T/b.ap2.json" "$T/state.json"; export FAKE_GC_NEW_OUT="$SIDJ" FAKE_GC_NEW_RC=1
r=$(O wa-worker-remote-2); eq "session new FALHOU (rc 1) mesmo com saída: nada de id na bead, o desfazer é o de sempre" "$r $(ord)$(stt)" "rc=1 gc:list bd:update gc:new gc:close bd:update bd:show $FREE"
reset; cp "$T/b.ap2.json" "$T/state.json"; export FAKE_GC_NEW_OUT="$SIDJ" PRE_EVAL='PILOT_NODE_SESSION_KEY=pilot.outra_chave'
r=$(O wa-worker-remote-2); hasbd "$(SET wa-worker-remote-2 ga-sess1 pilot.outra_chave)" && eq "PILOT_NODE_SESSION_KEY troca a chave onde o id é guardado" "$r" "rc=0" || fail "chave: $(cat "$T/bdcalls")"
# --- gate ga-7kbg9he (medium 2): a chave VELHA do id da sessão sai da bead ANTES de qualquer sessão ser aberta, acordada ou avisada ---
PRE()   { printf '|-C|%s|update|%s|--if-assignee|%s|--unset-metadata|%s|-q' "$ST" "$ID" "$1" "$SK"; }   # PRE <alias>: a escrita guardada de pré-voo
stale() { jq --arg k "$SK" '.metadata[$k] = "ga-velha"' "$T/b.ap2.json" > "$T/state.json"; }   # a bead do alias 2 com o id de uma sessão que já morreu
reset; stale; export FAKE_GC_NEW_OUT="$SIDJ"
r=$(O wa-worker-remote-2); eq "chave velha + session new com id novo: a chave velha sai antes e o id novo entra (nunca fica a velha)" "$r $(ord)$(skv)" "rc=0 gc:list bd:update gc:new bd:update gc:nudge ga-sess1"
hasbd "$(PRE wa-worker-remote-2)" && ok "o pré-voo é UMA escrita guardada: --if-assignee <alias> --unset-metadata pilot.node_session -q" || fail "pré-voo: $(cat "$T/bdcalls")"
reset; stale; export FAKE_GC_NEW_OUT='não é json'
r=$(O wa-worker-remote-2); eq "chave velha + session new SEM id legível: a velha saiu e nada novo entrou (a vigia não lê a sessão morta de antes)" "$r $(skv)" "rc=0 -"
reset; stale; export FAKE_GC_NEW_OUT="$SIDJ" FAKE_BD_SET_RC=13
r=$(O wa-worker-remote-2); eq "chave velha + o id novo não pôde ser guardado: a velha já tinha saído, fica sem chave" "$r $(skv)" "rc=0 -"
reset; stale; sj "$T/s.asleep.json" '[{"alias":"wa-worker-remote-2","template":"wa-worker-remote","state":"asleep","closed":false}]'; export FAKE_SESSIONS="$T/s.asleep.json"
r=$(O wa-worker-remote-2); eq "chave velha + WAKE (não grava id novo): a velha sai ANTES do wake, a bead fica sem chave" "$r $(ord)$(skv)" "rc=0 gc:list bd:update gc:wake gc:nudge -"
reset; stale; export FAKE_SESSIONS="$T/s.idle.json"; sj "$T/s.idle.json" "$(qs 600 wa-worker-remote-2)"
r=$(OR wa-worker-remote-2 "Título X" 300); eq "chave velha + sessão OCIOSA reaproveitada (só avisa): a velha sai antes do aviso" "$r $(ord)$(skv)" "rc=0 gc:list bd:update gc:nudge -"
reset; stale; export FAKE_BD_PRE_RC=13 FAKE_GC_NEW_OUT="$SIDJ"
r=$(O wa-worker-remote-2); eq "o pré-voo falhou (rc 13: o dono mudou): NÃO abre, não acorda, não avisa — desfaz e devolve 1" "$r $(ord)" "rc=1 gc:list bd:update bd:update bd:show "
grep -qF 'não consegui tirar da bead a chave da sessão antiga' "$T/err" && ok "...o aviso diz que foi a chave velha que não saiu" || fail "aviso do pré-voo: $(cat "$T/err")"
hasgc "new" && fail "o pré-voo falhou e mesmo assim abriu sessão" || ok "...e nenhuma sessão foi aberta (session new ausente)"
reset; stale; export FAKE_BD_PRE_RC=13; sj "$T/s.asleep.json" '[{"alias":"wa-worker-remote-2","template":"wa-worker-remote","state":"asleep","closed":false}]'; export FAKE_SESSIONS="$T/s.asleep.json"
r=$(O wa-worker-remote-2); eq "o pré-voo falhou com a sessão dormindo: NÃO acorda (a chave velha ficaria mandando na vigia)" "$r $(ord)" "rc=1 gc:list bd:update bd:update bd:show "
reset; export FAKE_SESSIONS="$T/s.empty.json" FAKE_GC_LIST_RC=1; cp "$T/b.ap2.json" "$T/state.json"
r=$(O wa-worker-remote-2); hasbd "$(PRE wa-worker-remote-2)" && fail "lista ilegível mas o pré-voo rodou: $(cat "$T/bdcalls")" || ok "alias ocupado/lista ilegível: o pré-voo NÃO roda (nada será aberto; só o desfazer escreve)"
reset; mkb "$T/b.ps.json" in_progress ps-worker-remote-1 ps-worker-remote-1 "Titulo PS" "$ID" pilot.ps_node_alias; cp "$T/b.ps.json" "$T/state.json"; export FAKE_GC_NEW_OUT='{"session_id":"ga-sess9"}'
H _pilot_node_remote_open ps-worker-remote ps-worker-remote-1 "$ID" "$ST" "Titulo PS" pilot.ps_node_alias > "$T/r"; r=$(cat "$T/r")
hasbd "$(SET ps-worker-remote-1 ga-sess9)" && eq "a bead de PS pelo nó guarda o id do mesmo jeito (mesma chave)" "$r" "rc=0" || fail "ps set: $(cat "$T/bdcalls")"
reset; cp "$T/b.ap2.json" "$T/state.json"; export FAKE_GC_NEW_OUT="$SIDJ"
sj "$T/s.asleep.json" '[{"alias":"wa-worker-remote-2","template":"wa-worker-remote","state":"asleep","closed":false}]'; export FAKE_SESSIONS="$T/s.asleep.json"
r=$(O wa-worker-remote-2); eq "wake (a sessão já existia): NÃO guarda id — a vigia é só da sessão nova" "$r $(ord)$(skv)" "rc=0 gc:list bd:update gc:wake gc:nudge -"

# --- falha ao abrir / acordar / avisar: desfaz, fecha a sessão (tocou nela) e confirma ---
reset; cp "$T/b.ap2.json" "$T/state.json"; export FAKE_GC_NEW_RC=1
r=$(O wa-worker-remote-2)
eq "session new falhou: fecha a sessão (pode ter nascido), solta a bead, confirma — devolve 1" "$r $(ord)$(stt)" "rc=1 gc:list bd:update gc:new gc:close bd:update bd:show $FREE"
hasgc 'session|close|wa-worker-remote-2' && ok "o close leva o alias" || fail "close: $(cat "$T/gccalls")"
hasbd "$(UPD wa-worker-remote-2)" && ok "e a bead é solta com a escrita guardada" || fail "update: $(cat "$T/bdcalls")"
grep -q 'não abriu (rc=1)' "$T/err" && ok "o aviso diz o rc" || fail "aviso: $(cat "$T/err")"
eq "falha rápida (rc 1) não gasta o orçamento de spawn" "$(slow)" "0"
reset; cp "$T/b.ap2.json" "$T/state.json"; export FAKE_GC_NEW_RC=124
r=$(O wa-worker-remote-2)
eq "session new estourou o prazo (124): desfaz e devolve 1" "$r $(stt)" "rc=1 $FREE"
eq "o prazo estourado GASTA o orçamento de spawn do sweep (a flag chega ao shell de quem chama)" "$(slow)" "1"
grep -q 'estourou o prazo: ela pode ter nascido' "$T/err" && ok "o aviso diz que a sessão pode ter nascido" || fail "aviso 124: $(cat "$T/err")"
reset; cp "$T/b.ap2.json" "$T/state.json"; export FAKE_SESSIONS="$T/s.asleep.json" FAKE_GC_WAKE_RC=1
r=$(O wa-worker-remote-2)
eq "wake falhou: fecha, solta, confirma — devolve 1" "$r $(ord)$(stt)" "rc=1 gc:list bd:update gc:wake gc:close bd:update bd:show $FREE"
reset; cp "$T/b.ap2.json" "$T/state.json"; export FAKE_SESSIONS="$T/s.asleep.json" FAKE_GC_WAKE_RC=124
r=$(O wa-worker-remote-2); eq "wake estourou o prazo: gasta o orçamento" "$r $(slow)" "rc=1 1"
reset; cp "$T/b.ap2.json" "$T/state.json"; export FAKE_GC_NUDGE_RC=1
r=$(O wa-worker-remote-2)
eq "o aviso (nudge) falhou: a sessão abriu mas ninguém avisou — fecha, solta, confirma, devolve 1" "$r $(ord)$(stt)" "rc=1 gc:list bd:update gc:new gc:nudge gc:close bd:update bd:show $FREE"
grep -q 'o aviso falhou (rc=1)' "$T/err" && ok "o aviso diz que foi o nudge" || fail "aviso nudge: $(cat "$T/err")"
reset; cp "$T/b.ap2.json" "$T/state.json"; export FAKE_GC_NUDGE_RC=124
# ga-f69xz88: o aviso estourado (rc 124) numa sessão NOVA não desfaz mais: a bead já é do alias e o worker a acha (a garantia é a atribuição, não o aviso: o corte pode vir antes de ele enfileirar). O nudge continua sem gastar o orçamento de spawn lento (só o `session new|wake` gasta).
r=$(O wa-worker-remote-2); eq "nudge com rc 124 numa sessão nova: «aviso atrasado» — a bead FICA com o alias e o nudge não gasta o orçamento de spawn lento" "$r $(stt) $(slow)" "rc=0 in_progress,wa-worker-remote-2,wa-worker-remote-2 0"
reset; cp "$T/b.ap2.json" "$T/state.json"; export FAKE_GC_NEW_RC=1 FAKE_GC_CLOSE_RC=1
r=$(O wa-worker-remote-2)
eq "o close também falha: avisa alto e solta a bead mesmo assim — devolve 1" "$r $(stt)" "rc=1 $FREE"
grep -q 'não consegui fechar a sessão wa-worker-remote-2' "$T/err" && ok "o aviso do close que falhou existe" || fail "aviso close: $(cat "$T/err")"

# --- desfazer que não se confirma = 2 (segura) ---
reset; cp "$T/b.ap2.json" "$T/state.json"; export FAKE_GC_NEW_RC=1 FAKE_BD_UPDATE_MODE=noop
r=$(O wa-worker-remote-2); eq "o update sai 0 e não muda nada (a bead segue do alias): devolve 2" "$r $(stt)" "rc=2 $AP2"
grep -q 'não se confirmou' "$T/err" && ok "o aviso diz que o desfazer não se confirmou" || fail "aviso: $(cat "$T/err")"
reset; cp "$T/b.ap2.json" "$T/state.json"; export FAKE_GC_NEW_RC=1 FAKE_BD_UPDATE_MODE=partial
r=$(O wa-worker-remote-2); eq "o update só soltou o dono (status e marca ficaram): devolve 2" "$r $(stt)" "rc=2 in_progress,-,wa-worker-remote-2"
reset; cp "$T/b.ap2.json" "$T/state.json"; export FAKE_GC_NEW_RC=1 FAKE_BD_UPDATE_MODE=keepstatus
r=$(O wa-worker-remote-2); eq "dono e marca soltos mas o status ficou in_progress (bead presa fora da fila): devolve 2" "$r $(stt)" "rc=2 in_progress,-,-"
reset; cp "$T/b.ap2.json" "$T/state.json"; export FAKE_GC_NEW_RC=1 FAKE_BD_UPDATE_MODE=keepmark
r=$(O wa-worker-remote-2); eq "dono e status soltos mas a marca ficou (o slot seguiria contado): devolve 2" "$r $(stt)" "rc=2 open,-,wa-worker-remote-2"
reset; cp "$T/b.ap2.json" "$T/state.json"; export FAKE_GC_NEW_RC=1 FAKE_BD_UPDATE_RC=1
r=$(O wa-worker-remote-2); eq "o update falha: devolve 2" "$r $(stt)" "rc=2 $AP2"
reset; cp "$T/b.ap2.json" "$T/state.json"; export FAKE_GC_NEW_RC=1 FAKE_BD_SHOW_FAIL_FROM=1
r=$(O wa-worker-remote-2); eq "a releitura de confirmação falha: NÃO é 'livre' — devolve 2" "$r" "rc=2"
grep -q 'não consegui ler' "$T/err" && ok "o aviso diz que não conseguiu ler" || fail "aviso leitura: $(cat "$T/err")"
reset; cp "$T/b.foreign.json" "$T/state.json"; export FAKE_GC_NEW_RC=1
r=$(O wa-worker-remote-2); eq "a bead passou a ser de OUTRO dono: o update guardado não a pisa e devolve 2" "$r $(stt)" "rc=2 in_progress,mila-wa,-"
reset; mkb "$T/b.other-id.json" in_progress wa-worker-remote-2 wa-worker-remote-2 "Título X" wa-zzzzz; cp "$T/b.other-id.json" "$T/state.json"; export FAKE_GC_NEW_RC=1
r=$(O wa-worker-remote-2); eq "a releitura de confirmação devolve a bead de OUTRO id: não confirma, devolve 2" "$r" "rc=2"

# --- genérica de verdade: a bead de PS pelo nó usa as mesmas peças (outro template, outro alias, outra chave) ---
reset; mkb "$T/b.ps.json" in_progress ps-worker-remote-1 ps-worker-remote-1 "Titulo PS" "$ID" pilot.ps_node_alias; cp "$T/b.ps.json" "$T/state.json"
H _pilot_node_remote_open ps-worker-remote ps-worker-remote-1 "$ID" "$ST" "Titulo PS" pilot.ps_node_alias > "$T/r"; r=$(cat "$T/r")
hasgc 'session|new|ps-worker-remote|--alias|ps-worker-remote-1|--no-attach|--title-hint|build wa-abc12: Titulo PS|--json' && eq "outro template e alias: session new ps-worker-remote --alias ps-worker-remote-1" "$r" "rc=0" || fail "ps new: $(cat "$T/gccalls") / $r"
reset; mkb "$T/b.ps.json" in_progress ps-worker-remote-1 ps-worker-remote-1 "Titulo PS" "$ID" pilot.ps_node_alias; cp "$T/b.ps.json" "$T/state.json"; export FAKE_GC_NEW_RC=1
H _pilot_node_remote_open ps-worker-remote ps-worker-remote-1 "$ID" "$ST" "Titulo PS" pilot.ps_node_alias > "$T/r"; r=$(cat "$T/r")
hasbd "$(UPD ps-worker-remote-1 pilot.ps_node_alias)" && eq "o desfazer solta a CHAVE que veio por argumento (pilot.ps_node_alias) e confirma por ela" "$r $(jq -r '[.status, (.assignee // "-"), (.metadata["pilot.ps_node_alias"] // "-")] | join(",")' "$T/state.json")" "rc=1 open,-,-" || fail "ps rollback: $(cat "$T/bdcalls") / $r"
reset; mkb "$T/b.ps.json" in_progress ps-worker-remote-1 ps-worker-remote-1 "Titulo PS" "$ID" pilot.ps_node_alias; cp "$T/b.ps.json" "$T/state.json"
sj "$T/s.ps.json" '[{"alias":"ps-worker-remote-1","template":"ps-worker-remote","state":"asleep"}]'; export FAKE_SESSIONS="$T/s.ps.json"
H _pilot_node_remote_open ps-worker-remote ps-worker-remote-1 "$ID" "$ST" "Titulo PS" pilot.ps_node_alias > "$T/r"; r=$(cat "$T/r")
eq "outro template dormindo: acorda o alias dele" "$r $(ord)" "rc=0 gc:list bd:update gc:wake gc:nudge "

# ═════════════════════════════════════════════════════════════════════════════════════════════════════════════
echo
echo "=== C. _pilot_wa_node_open (só abre para a cara exata do que o apply escreve) ==="
for n in 1 2 3 4 5 6 7 8 9; do
  reset; cp "$T/b.ap$n.json" "$T/state.json"
  r=$(W); eq "apply escolheu wa-worker-remote-$n: abre a sessão DESSE alias (nada de alias fixo)" "$r $(ord)" "rc=0 bd:show gc:list bd:update gc:new gc:nudge "
  hasgc "session|new|wa-worker-remote|--alias|wa-worker-remote-$n|--no-attach|--title-hint|build wa-abc12: Título X|--json" || fail "alias $n: $(cat "$T/gccalls")"
done
eq "o gancho relê a bead UMA vez, na loja certa" "$(hasbd "|-C|$ST|show|$ID|--json" && nshow)" "1"
for spec in \
  'livre|open||' \
  'dono-outro|in_progress|mila-wa|mila-wa' \
  'alias-0|in_progress|wa-worker-remote-0|wa-worker-remote-0' \
  'alias-10|in_progress|wa-worker-remote-10|wa-worker-remote-10' \
  'alias-sem-numero|in_progress|wa-worker-remote|wa-worker-remote' \
  'alias-traco|in_progress|wa-worker-remote-|wa-worker-remote-' \
  'alias-2x|in_progress|wa-worker-remote-2x|wa-worker-remote-2x' \
  'alias-wa-worker|in_progress|wa-worker-2|wa-worker-2' \
  'marca-diferente|in_progress|wa-worker-remote-2|wa-worker-remote-3' \
  'marca-vazia|in_progress|wa-worker-remote-2|' \
  'status-open|open|wa-worker-remote-2|wa-worker-remote-2' \
  'status-blocked|blocked|wa-worker-remote-2|wa-worker-remote-2' \
  'status-closed|closed|wa-worker-remote-2|wa-worker-remote-2'; do
  nm="${spec%%|*}"; rest="${spec#*|}"; s_="${rest%%|*}"; rest="${rest#*|}"; a_="${rest%%|*}"; m_="${rest#*|}"
  reset; mkb "$T/state.json" "$s_" "$a_" "$m_"; before="$(stt)"
  r=$(W)
  eq "estado '$nm' não é o que o apply escreve: devolve 2, sem sessão e SEM escrever" "$r $(ord)$(nupd) $(stt)" "rc=2 bd:show 0 $before"
done
reset; export FAKE_BD_SHOW_FAIL_FROM=1; r=$(W)
eq "bd falhou na releitura: 2, sem sessão e sem desfazer" "$r $(ord)" "rc=2 bd:show "
grep -q 'não consegui reler' "$T/err" && ok "bd falhou: o aviso diz que não conseguiu reler" || fail "aviso: $(cat "$T/err")"
for nm in outro-id sem-status lixo nulo; do
  reset
  case "$nm" in
    outro-id) mkb "$T/state.json" in_progress wa-worker-remote-2 wa-worker-remote-2 "Título X" wa-zzzzz ;;
    sem-status) jq -n --arg id "$ID" '{id:$id,assignee:"wa-worker-remote-2",metadata:{"pilot.wa_node_alias":"wa-worker-remote-2"}}' > "$T/state.json" ;;
    lixo) echo 'isto não é json' > "$T/state.json" ;;
    nulo) echo 'null' > "$T/state.json" ;;
  esac
  r=$(W); eq "leitura '$nm' não é a bead pedida: 2 e nada escrito" "$r $(ord)$(nupd)" "rc=2 bd:show 0"
  grep -q 'não consegui reler' "$T/err" && ok "leitura '$nm': o aviso diz que não conseguiu reler" || fail "leitura '$nm': aviso: $(cat "$T/err")"
done
# título: sem CR, LF e "|" (a linha lida é separada por "|"), e sem comer a barra invertida
reset; mkb "$T/state.json" in_progress wa-worker-remote-2 wa-worker-remote-2 "$(printf 'a|b\nc\rd')"
r=$(W); hasgc 'session|new|wa-worker-remote|--alias|wa-worker-remote-2|--no-attach|--title-hint|build wa-abc12: a b c d|--json' && eq "título com '|', LF e CR vira espaços na dica da sessão" "$r" "rc=0" || fail "título: $(cat "$T/gccalls")"
reset; mkb "$T/state.json" in_progress wa-worker-remote-2 wa-worker-remote-2 'C:\temp\novo'
r=$(W); hasgc 'session|new|wa-worker-remote|--alias|wa-worker-remote-2|--no-attach|--title-hint|build wa-abc12: C:\temp\novo|--json' && eq "título com barra invertida chega inteiro (read -r)" "$r" "rc=0" || fail "título barra: $(cat "$T/gccalls")"
reset; mkb "$T/state.json" in_progress wa-worker-remote-2 wa-worker-remote-2 ""
r=$(W); hasgc 'session|new|wa-worker-remote|--alias|wa-worker-remote-2|--no-attach|--title-hint|build wa-abc12: |--json' && eq "título vazio: abre do mesmo jeito" "$r" "rc=0" || fail "título vazio: $(cat "$T/gccalls")"
reset; mkb "$T/state.json" in_progress wa-worker-remote-2 wa-worker-remote-2 '*  $(x)  `y`'
r=$(W); hasgc 'session|new|wa-worker-remote|--alias|wa-worker-remote-2|--no-attach|--title-hint|build wa-abc12: *  $(x)  `y`|--json' && eq "título com glob e substituição de comando chega como texto" "$r" "rc=0" || fail "título glob: $(cat "$T/gccalls")"
# a falha de abrir, pelo gancho do WA, desfaz com a chave do WA
reset; cp "$T/b.ap3.json" "$T/state.json"; export FAKE_GC_NEW_RC=1
r=$(W); hasbd "$(UPD wa-worker-remote-3)" && eq "falha ao abrir: o gancho do WA desfaz com a chave pilot.wa_node_alias" "$r $(stt)" "rc=1 $FREE" || fail "desfaz WA: $(cat "$T/bdcalls") / $r"

# ═════════════════════════════════════════════════════════════════════════════════════════════════════════════
echo
echo "=== D. o decide inteiro em modo pilot ==="
reset; pilot 3; r=$(D label 0)
eq "label + pilot, script rc 0: lê, escreve (script), relê, abre e avisa — devolve 0" "$r $(ord)" "rc=0 bd:show script:apply bd:show gc:list bd:update gc:new gc:nudge "
eq "o apply recebe a base e o AMBIENTE: pilot e 3 slots" "$(cat "$T/calls")" "apply $ID --store $ST --basis label | SPAWN=pilot SLOTS=3"
hasgc 'session|new|wa-worker-remote|--alias|wa-worker-remote-2|--no-attach|--title-hint|build wa-abc12: Título X|--json' && ok "a sessão é a do alias que o script escolheu" || fail "new: $(cat "$T/gccalls")"
eq "o gancho do modo pilot NÃO escreve na bead além do pré-voo (só o script escreveu; o pré-voo só tira a chave velha da sessão)" "$(nupd_w) $(stt)" "0 $AP2"
jq -e 'select(.mode=="label" and .rc==0 and .spawn=="pilot" and .slots==3)' "$T/city/.gc/wa-node-route.jsonl" >/dev/null 2>&1 && ok "a linha de sombra diz spawn=pilot e slots=3" || fail "jsonl: $(cat "$T/city/.gc/wa-node-route.jsonl" 2>/dev/null)"
reset; pilot 5; export FAKE_BEAD2="$T/b.ap4.json"; r=$(D auto 0)
eq "auto + pilot: base 'any', 5 slots, alias -4" "$r $(cat "$T/calls")" "rc=0 apply $ID --store $ST --basis any | SPAWN=pilot SLOTS=5"
hasgc 'session|new|wa-worker-remote|--alias|wa-worker-remote-4|--no-attach|--title-hint|build wa-abc12: Título X|--json' && ok "alias -4 aberto" || fail "alias 4: $(cat "$T/gccalls")"
reset; pilot 3; export FAKE_BEAD2="$T/b.ap2.json" FAKE_SESSIONS="$T/s.asleep.json"; r=$(D label 0)
eq "alias dormindo: o gancho ACORDA em vez de abrir outra" "$r $(ord)" "rc=0 bd:show script:apply bd:show gc:list bd:update gc:wake gc:nudge "
# ga-31u0zl7 (gate-fix 1): o veto de rótulo vale no modo pilot (o de produção) e ANTES de qualquer escrita ou sessão: a bead que o worker devolveu (node:never) só é relida — nada de apply, de gc nem de update
reset; pilot 3; jq '. + {labels:["story:approved","node:never"]}' "$T/b.free.json" > "$T/state.json"; r=$(D label 0)
eq "pilot + bead com node:never: 1, só relê (nem o apply, nem o gc, nem escrita na bead)" "$r|$(ord)|$(nupd)" "rc=1|bd:show |0"
reset; pilot 3; jq '. + {labels:["story:approved"]}' "$T/b.free.json" > "$T/state.json"; r=$(D label 0)
eq "pilot + bead com outro rótulo (controle): o caminho de sempre, 0 e abre a sessão" "$r $(ord)" "rc=0 bd:show script:apply bd:show gc:list bd:update gc:new gc:nudge "

# o modo é do ambiente: o script sempre recebe a decisão do gancho
reset; export PILOT_WA_NODE_SLOTS=5; r=$(D label 0)
eq "pool (SPAWN ausente) com SLOTS=5: o script recebe pool/1; o gancho não chama o gc" "$r $(cat "$T/calls") $(ord)" "rc=0 apply $ID --store $ST --basis label | SPAWN=pool SLOTS=1 bd:show script:apply "
jq -e 'select(.spawn=="pool" and .slots==1)' "$T/city/.gc/wa-node-route.jsonl" >/dev/null 2>&1 && ok "e a linha de sombra diz pool/1" || fail "jsonl pool: $(cat "$T/city/.gc/wa-node-route.jsonl" 2>/dev/null)"
for v in Pilot on 1 pool; do
  reset; export PILOT_WA_NODE_SPAWN="$v" PILOT_WA_NODE_SLOTS=4; r=$(D label 0)
  eq "SPAWN='$v': pool/1, sem gc" "$r $(cat "$T/calls") $(ord)" "rc=0 apply $ID --store $ST --basis label | SPAWN=pool SLOTS=1 bd:show script:apply "
done
for v in 0 10 abc "3 "; do
  reset; export PILOT_WA_NODE_SPAWN=pilot PILOT_WA_NODE_SLOTS="$v"; r=$(D label 0)
  eq "pilot com SLOTS='$v': o script recebe 1 slot" "$(cat "$T/calls")" "apply $ID --store $ST --basis label | SPAWN=pilot SLOTS=1"
done
reset; export PILOT_WA_NODE_SPAWN=pilot; r=$(D label 0); eq "pilot sem SLOTS: 1 slot" "$(cat "$T/calls")" "apply $ID --store $ST --basis label | SPAWN=pilot SLOTS=1"

# o script não escreveu: nada de sessão, nada de desfazer
for c in 1 2 10 11 12 99 125 126 127; do
  reset; pilot 3; r=$(D label $c)
  eq "pilot, script rc $c (nada escrito): devolve 1, sem sessão e sem escrita" "$r $(ord)$(stt)" "rc=1 bd:show script:apply $FREE"
done
# a sessão não abriu: desfeito e confirmado → 1; não confirmado → 2
reset; pilot 3; export FAKE_GC_NEW_RC=1; r=$(D label 0)
eq "pilot, session new falhou: desfaz, confirma, devolve 1 (a bead segue no mini)" "$r $(ord)$(stt)" "rc=1 bd:show script:apply bd:show gc:list bd:update gc:new gc:close bd:update bd:show $FREE"
jq -e 'select(.rc==0 and .spawn=="pilot")' "$T/city/.gc/wa-node-route.jsonl" >/dev/null 2>&1 && ok "a linha de sombra foi gravada (o apply deu 0)" || fail "jsonl: $(cat "$T/city/.gc/wa-node-route.jsonl" 2>/dev/null)"
reset; pilot 3; export FAKE_GC_NUDGE_RC=1; r=$(D label 0)
eq "pilot, o aviso falhou: desfaz e devolve 1" "$r $(stt)" "rc=1 $FREE"
reset; pilot 3; export FAKE_GC_NEW_RC=1 FAKE_BD_UPDATE_MODE=noop; r=$(D label 0)
eq "pilot, desfazer não confirmado: devolve 2 (segura — a bead pode estar com o alias)" "$r $(stt)" "rc=2 $AP2"
reset; pilot 3; export FAKE_GC_NEW_RC=124; r=$(D label 0)
eq "pilot, session new com prazo estourado: desfaz (1) e o orçamento de spawn do sweep fica gasto" "$r $(slow)" "rc=1 1"
reset; pilot 1; sj "$T/s.busy.json" '[{"alias":"wa-worker-remote-2","template":"wa-worker-remote","state":"active"}]'; export FAKE_SESSIONS="$T/s.busy.json"; r=$(D label 0)
eq "pilot (1 slot), o alias que o script escolheu está ocupado: não abre, desfaz, devolve 1 — UM apply só (sem outro alias a tentar)" "$r $(ord)$(stt)" "rc=1 bd:show script:apply bd:show gc:list bd:update bd:show $FREE"
reset; pilot 3; export FAKE_GC_LIST_RC=1; r=$(D label 0)
eq "pilot, lista de sessões ilegível: desfaz e devolve 1" "$r $(stt)" "rc=1 $FREE"
# o apply "deu 0" mas a bead não está com a cara do apply
reset; pilot 3; export FAKE_BEAD2="$T/b.foreign.json"; r=$(D label 0)
eq "pilot, o apply deu 0 mas a bead é de outro dono: devolve 2, sem sessão e SEM escrever" "$r $(ord)$(stt)" "rc=2 bd:show script:apply bd:show in_progress,mila-wa,-"
reset; pilot 3; export FAKE_BEAD2="$T/b.free.json"; r=$(D label 0)
eq "pilot, o apply deu 0 mas a bead continua livre: devolve 2, sem sessão" "$r $(ord)" "rc=2 bd:show script:apply bd:show "
reset; pilot 3; export FAKE_BD_SHOW_FAIL_FROM=2; r=$(D label 0)
eq "pilot, não consegui reler depois do apply: devolve 2, sem sessão e sem desfazer" "$r $(ord)$(nupd)" "rc=2 bd:show script:apply bd:show 0"

# orçamento de spawn: só no modo pilot, só na escrita real
reset; pilot 3; export PRE_SLOW=1; r=$(D label 0)
eq "pilot com o orçamento de spawn já gasto: devolve 1 e NADA é escrito (o script nem roda)" "$r $(ord)" "rc=1 bd:show "
grep -q 'orçamento de spawn' "$T/err" && ok "o log diz que foi o orçamento" || fail "log orçamento: $(cat "$T/err")"
[ ! -e "$T/city/.gc/wa-node-route.jsonl" ] && ok "sem linha de sombra (nada foi tentado)" || fail "jsonl existe: $(cat "$T/city/.gc/wa-node-route.jsonl")"
reset; export PRE_SLOW=1; r=$(D label 0)
eq "pool com o orçamento gasto: o pool segue como sempre (o script roda e devolve 0)" "$r $(ord)" "rc=0 bd:show script:apply "
reset; pilot 3; export PRE_SLOW=1; r=$(D label 0 1)
eq "pilot + orçamento gasto + dry-run: o apply --dry-run roda (não escreve nada)" "$r $(cat "$T/calls")" "rc=1 apply $ID --store $ST --basis label --dry-run | SPAWN=pilot SLOTS=3"

# dry-run
reset; pilot 3; r=$(D label 0 1)
eq "pilot + DRY_RUN=1: 'apply --dry-run' COM o ambiente, sem gc e sem escrita, devolve 1" "$r $(cat "$T/calls") $(ord)$(stt)" "rc=1 apply $ID --store $ST --basis label --dry-run | SPAWN=pilot SLOTS=3 bd:show script:apply $FREE"
reset; pilot 3; r=$(D auto 0 1)
eq "auto + pilot + DRY_RUN=1: base 'any'" "$(cat "$T/calls")" "apply $ID --store $ST --basis any --dry-run | SPAWN=pilot SLOTS=3"
# shadow e off
reset; pilot 4; r=$(D shadow 0)
eq "shadow + pilot: só 'check', nunca abre sessão, devolve 1" "$r $(ord)" "rc=1 script:check "
jq -e 'select(.mode=="shadow" and .spawn=="pilot" and .slots==4)' "$T/city/.gc/wa-node-route.jsonl" >/dev/null 2>&1 && ok "a sombra registra spawn=pilot e slots=4" || fail "jsonl shadow: $(cat "$T/city/.gc/wa-node-route.jsonl" 2>/dev/null)"
reset; pilot 4; r=$(D off 0); eq "off + pilot: nada roda" "$r $(ord)" "rc=1 "
reset; pilot 4; r=$(H _pilot_wa_node_decide "$ID" "$ST" wa-worker); eq "variável de rota ausente + pilot: nada roda" "$r $(ord)" "rc=1 "

# ═════════════════════════════════════════════════════════════════════════════════════════════════════════════
echo
echo "=== D2. ga-2hd02v.3.26: alias que ganhou sessão viva entre o apply e o gancho → refaz o apply SEM ele (limitado) · a reserva do nó do P0/P1 ==="
# medido 31/10 09:47: o apply escolheu wa-worker-remote-1 («ociosa reaproveitada») e ~19 s depois a lista do gancho o viu «busy»: o gancho desfazia e a bead voltava ao mini sem tentar outro alias
BUSY2='[{"alias":"wa-worker-remote-2","template":"wa-worker-remote","state":"active"}]'
sj "$T/s.busy.json" "$BUSY2"
napply() { grep -c '^apply' "$T/calls" || true; }
BUSYW() { reset; cp "$T/b.ap2.json" "$T/state.json"; export FAKE_SESSIONS="$T/s.busy.json"; }
for k in 1 2 3; do jq -c --argjson p "$k" '.priority=$p' "$T/b.free.json" > "$T/b.free.p$k.json"; done   # a bead livre com prioridade 1, 2 e 3 (a classe vem do JSON que o decide relê)
B1="$(cat "$T/b.free.p1.json")"; B2="$(cat "$T/b.free.p2.json")"
OK3="bd:show script:apply bd:show gc:list bd:update bd:show script:apply bd:show gc:list bd:update gc:new gc:nudge "
reset; pilot 3; export FAKE_SESSIONS="$T/s.busy.json" FAKE_BEAD2_SKIP="$T/b.ap3.json"; r=$(D label 0)
eq "pilot 3 slots, alias 2 ocupado, o script acha o 3: desfaz o 2, refaz o apply sem ele e abre o 3 — devolve 0" "$r $(ord)$(stt)" "rc=0 ${OK3}in_progress,wa-worker-remote-3,wa-worker-remote-3"
eq "o 2º apply leva o pulo (WA_NODE_SKIP_ALIASES) e o 1º não" "$(cat "$T/calls")" "apply $ID --store $ST --basis label | SPAWN=pilot SLOTS=3
apply $ID --store $ST --basis label | SPAWN=pilot SLOTS=3 SKIP=[ wa-worker-remote-2]"
hasgc 'session|new|wa-worker-remote|--alias|wa-worker-remote-3|--no-attach|--title-hint|build wa-abc12: Título X|--json' && ok "a sessão aberta é a do alias 3" || fail "new: $(cat "$T/gccalls")"
[ "$(jq -s 'map(select(.event=="pilot-node-route")) | map(.skip // "-") | join("|")' -r "$T/city/.gc/wa-node-route.jsonl" 2>/dev/null)" = "-| wa-worker-remote-2" ] && ok "a linha de sombra do apply refeito guarda o pulo (skip)" || fail "jsonl: $(cat "$T/city/.gc/wa-node-route.jsonl" 2>/dev/null)"
grep -q 'refaço o apply sem ele (tentativa 1 de 2' "$T/err" && ok "o log diz a tentativa e o alias pulado" || fail "log: $(cat "$T/err")"
# o teto: min(SLOTS-1, 2) novas tentativas; SLOTS=1 (padrão) nenhuma
for sl in 1 2 3 9; do
  want=$(( sl > 3 ? 3 : sl )); [ "$sl" = 1 ] && want=1
  reset; pilot "$sl"; export FAKE_SESSIONS="$T/s.busy.json"; r=$(D label 0)
  eq "SLOTS=$sl, o script SEMPRE devolve o alias ocupado: $want apply(s) e devolve 1 (bead livre de novo)" "$r $(napply) $(stt)" "rc=1 $want $FREE"
done
# só o alias ocupado refaz o apply: lista ilegível, aviso que falha e decisão que não é do alias NÃO têm segunda tentativa
reset; pilot 3; export FAKE_GC_LIST_RC=1 FAKE_BEAD2_SKIP="$T/b.ap3.json"; r=$(D label 0)
eq "lista de sessões ilegível: UM apply, desfaz e devolve 1 (outro alias não conserta a lista)" "$r $(napply) $(stt)" "rc=1 1 $FREE"
reset; pilot 3; export FAKE_GC_NUDGE_RC=1 FAKE_BEAD2_SKIP="$T/b.ap3.json"; r=$(D label 0)
eq "o aviso falhou (rc 1): UM apply, desfaz e devolve 1" "$r $(napply) $(stt)" "rc=1 1 $FREE"
reset; pilot 3; export FAKE_GC_NUDGE_RC=124 FAKE_BEAD2_SKIP="$T/b.ap3.json"; r=$(D label 0)
# ga-f69xz88: idem acima, pelo caminho do pilot — rc 124 do aviso numa sessão nova: UM apply, a bead FICA com o alias e devolve 0 (rc 1 do aviso, acima, segue desfazendo)
eq "o aviso atrasou por prazo (rc 124) numa sessão nova: UM apply, a bead FICA com o alias e devolve 0" "$r $(napply) $(stt)" "rc=0 1 in_progress,wa-worker-remote-2,wa-worker-remote-2"
reset; pilot 3; export FAKE_GC_NEW_RC=1 FAKE_BEAD2_SKIP="$T/b.ap3.json"; r=$(D label 0)
eq "session new falhou: UM apply, desfaz e devolve 1" "$r $(napply) $(stt)" "rc=1 1 $FREE"
# desfazer NÃO confirmado = 2 (a bead pode estar com o alias): nunca refaz o apply
reset; pilot 3; export FAKE_SESSIONS="$T/s.busy.json" FAKE_BD_UPDATE_MODE=noop FAKE_BEAD2_SKIP="$T/b.ap3.json"; r=$(D label 0)
eq "alias ocupado e desfazer não confirmado: devolve 2, UM apply e a bead fica como o apply a deixou" "$r $(napply) $(stt)" "rc=2 1 $AP2"
# o apply refeito: sem alias livre (12) → 1 e a bead livre; resultado incerto (13) → settle e 2
reset; pilot 3; export FAKE_SESSIONS="$T/s.busy.json" FAKE_RC_SKIP=12; r=$(D label 0)
eq "apply refeito sem alias livre (rc 12): devolve 1, 2 applies, bead livre (segue no mini)" "$r $(napply) $(stt)" "rc=1 2 $FREE"
reset; pilot 3; export FAKE_SESSIONS="$T/s.busy.json" FAKE_RC_SKIP=13 FAKE_APPLY_WRITES=1 FAKE_BEAD2_SKIP="$T/b.ap3.json"; r=$(D label 0)
eq "apply refeito com resultado incerto (rc 13) que ESCREVEU: devolve 2 e o settle desfaz o que tem a cara do apply" "$r $(napply) $(stt)" "rc=2 2 $FREE"
reset; pilot 3; export FAKE_SESSIONS="$T/s.busy.json" FAKE_RC_SKIP=7; r=$(D label 0)
eq "apply refeito com rc fora da tabela (7, nada rodou): devolve 1, bead livre" "$r $(napply) $(stt)" "rc=1 2 $FREE"
# orçamento de spawn gasto no meio: não refaz
BUSYW; export PWN_SLOTS=3 PRE_SLOW=1 FAKE_BEAD2_SKIP="$T/b.ap3.json"; r=$(W)
eq "o orçamento de spawn do sweep já gasto: alias ocupado desfaz e devolve 1, mas NÃO refaz o apply (0 applies)" "$r $(napply) $(stt)" "rc=1 0 $FREE"
BUSYW; export PWN_SLOTS=3 FAKE_BEAD2_SKIP="$T/b.ap3.json"; r=$(W)
eq "(contraprova) o mesmo sem o orçamento gasto: refaz o apply e abre o -3" "$r $(napply) $(stt)" "rc=0 1 in_progress,wa-worker-remote-3,wa-worker-remote-3"
# o despacho já parado (_PILOT_HALT: o orçamento de tempo do sweep estourou): alias ocupado desfaz e devolve 1, mas não refaz o apply — o sweep acabou para os candidatos
BUSYW; export PWN_SLOTS=3 _PILOT_HALT=time-budget FAKE_BEAD2_SKIP="$T/b.ap3.json"; r=$(W)
eq "o despacho do sweep já parado (_PILOT_HALT): alias ocupado desfaz e devolve 1, mas NÃO refaz o apply (0 applies)" "$r $(napply) $(stt)" "rc=1 0 $FREE"
# o alias que a peça devolve como ocupado tem de ter a forma wa-worker-remote-<1-9> ANTES de entrar na lista de pulos (vira variável de ambiente do script). A peça de verdade só devolve o alias que recebeu, já validado; o falso devolve lixo
BUSYW; export PWN_SLOTS=3 FAKE_BEAD2_SKIP="$T/b.ap3.json" PRE_EVAL='_pilot_node_remote_open() { _PNR_FAIL=busy; _PNR_FAIL_ALIAS="lixo; wa-worker-remote-2"; return 1; }'; r=$(W)
eq "a peça devolve «busy» com um alias que não é wa-worker-remote-<1-9>: NÃO refaz o apply (0 applies) e devolve 1" "$r $(napply)" "rc=1 0"
BUSYW; export PWN_SLOTS=3 FAKE_BEAD2_SKIP="$T/b.ap3.json" PRE_EVAL='_pilot_node_remote_open() { if [ -e "${T_PNR}.done" ]; then return 0; fi; : > "${T_PNR}.done"; _PNR_FAIL=busy; _PNR_FAIL_ALIAS=wa-worker-remote-2; return 1; }'; r=$(W)
eq "(contraprova) o mesmo falso com o alias na forma certa (falha na 1ª abertura, abre na 2ª): refaz o apply (1 apply) e devolve 0" "$r $(napply)" "rc=0 1"
# o motivo da falha de abertura (_PNR_FAIL / _PNR_FAIL_ALIAS) é zerado na entrada: o que sobrou de outra chamada nunca vira «busy»
pnr() { tr -d ' \n' < "$T/pnr" 2>/dev/null || true; }
reset; cp "$T/b.ap2.json" "$T/state.json"; export PRE_EVAL='_PNR_FAIL=busy; _PNR_FAIL_ALIAS=wa-worker-remote-9'; r=$(O wa-worker-remote-2)
eq "abertura que deu certo zera o motivo que sobrou de uma chamada anterior (vazio, vazio)" "$r $(pnr)" "rc=0 |"
BUSYW; r=$(O wa-worker-remote-2)
eq "alias ocupado: o motivo é «busy» e o alias é o que foi tentado" "$r $(pnr)" "rc=1 busy|wa-worker-remote-2"
reset; cp "$T/b.ap2.json" "$T/state.json"; export FAKE_GC_LIST_RC=1; r=$(O wa-worker-remote-2)
eq "lista de sessões ilegível: o motivo é «other» (não é do alias)" "$r $(pnr)" "rc=1 other|wa-worker-remote-2"
# o apply refeito: toda a tabela do rc incerto (prazo, sinais) segura (2) e desfaz o que tem a cara do apply; os rc de «nada rodou» (125-127, 10, 11) e o 12 deixam a bead livre (1)
for c in 124 137 143 129 130 139 255; do
  reset; pilot 3; export FAKE_SESSIONS="$T/s.busy.json" FAKE_RC_SKIP=$c FAKE_APPLY_WRITES=1 FAKE_BEAD2_SKIP="$T/b.ap3.json"; r=$(D label 0)
  eq "apply refeito com rc $c (incerto) que ESCREVEU: devolve 2, o settle desfaz (bead livre)" "$r $(napply) $(stt)" "rc=2 2 $FREE"
done
for c in 10 11 125 126 127; do
  reset; pilot 3; export FAKE_SESSIONS="$T/s.busy.json" FAKE_RC_SKIP=$c; r=$(D label 0)
  eq "apply refeito com rc $c (nada rodou/recusou): devolve 1, bead livre, sem settle" "$r $(napply) $(stt) $(nupd)" "rc=1 2 $FREE 1"
done
# ── a reserva do nó (o gancho do P0/P1 falhou): W = _pilot_wa_node_open direto, com o contexto da reserva ──
rsv() { tr -d ' \n' < "$T/rsv" 2>/dev/null || true; }
BUSYW; export PRE_PASS=1 PWN_BJ="$B1"; r=$(W)
eq "passada de WA + P1 + sessão do nó não abriu (busy, rc 1): o nó fica reservado para ela" "$r $(rsv)" "rc=1 $ID"
BUSYW; export PRE_PASS=1 PWN_BJ="$B2"; r=$(W)
eq "passada de WA + P2: a falha dela NÃO reserva o nó" "$r $(rsv)" "rc=1 "
BUSYW; export PRE_NODEONLY=1 PWN_BJ="$B1"; r=$(W)
eq "passada só-nó do disk floor + P1: reserva" "$r $(rsv)" "rc=1 $ID"
BUSYW; export PWN_BJ="$B1"; r=$(W)
eq "FORA das passadas + P1 + rc 1 (desfeito): NÃO reserva (o P0/P1 cai no pool do mini)" "$r $(rsv)" "rc=1 "
BUSYW; export PWN_BJ="$B1" FAKE_BD_UPDATE_MODE=noop; r=$(W)
eq "FORA das passadas + P1 + rc 2 (desfazer não confirmado, a bead pode estar com o nó): reserva" "$r $(rsv)" "rc=2 $ID"
BUSYW; export PRE_PASS=1 PWN_BJ="$B1" PILOT_WA_NODE_RESERVE=0; r=$(W)
eq "PILOT_WA_NODE_RESERVE=0: nada é reservado" "$r $(rsv)" "rc=1 "
BUSYW; export PRE_PASS=1 PWN_BJ=""; r=$(W)
eq "sem a cópia da bead (decide não releu): a classe não se lê, NÃO reserva" "$r $(rsv)" "rc=1 "
BUSYW; export PRE_PASS=1 PWN_BJ="isto não é json"; r=$(W)
eq "cópia da bead ilegível: NÃO reserva" "$r $(rsv)" "rc=1 "
grep -q 'classe de prioridade dela não se lê' "$T/err" && ok "e AVISA que não reservou (classe ilegível nunca segura trabalho)" || fail "aviso: $(cat "$T/err")"
reset; cp "$T/b.ap2.json" "$T/state.json"; export PRE_PASS=1 PWN_BJ="$B1" PRE_RSV=" $ID "; r=$(W)
eq "a bead que ficou com o nó (rc 0) sai da reserva" "$r $(rsv)" "rc=0 "
# o decide: a P2+ não toma o nó enquanto há reserva; o P0/P1 segue
reset; pilot 3; cp "$T/b.free.p2.json" "$T/state.json"; export PRE_RSV=" wa-outro "; r=$(D label 0)
eq "decide com reserva em pé + P2: NÃO vai ao nó, nada escrito, o apply nem roda (devolve 1)" "$r $(napply) $(stt)" "rc=1 0 open,-,-"
grep -q 'o nó está reservado para o P0/P1' "$T/err" && ok "o log diz de quem é a reserva" || fail "log da reserva: $(cat "$T/err")"
reset; pilot 3; cp "$T/b.free.p1.json" "$T/state.json"; export PRE_RSV=" wa-outro "; r=$(D label 0)
eq "decide com reserva em pé + P1: segue ao nó normalmente" "$r $(napply)" "rc=0 1"
reset; pilot 3; cp "$T/b.free.json" "$T/state.json"; export PRE_RSV=" wa-outro "; r=$(D label 0)
eq "decide com reserva em pé + bead SEM prioridade legível: NÃO é segurada (classe ilegível nunca segura), com aviso" "$r $(napply)" "rc=0 1"
reset; pilot 3; cp "$T/b.free.p2.json" "$T/state.json"; export PRE_RSV=" wa-outro " PILOT_WA_NODE_RESERVE=0; r=$(D label 0)
eq "decide com a reserva desligada (=0): a P2 segue ao nó" "$r $(napply)" "rc=0 1"
# o apply de resultado incerto reserva sempre (rc 2 segura), mesmo fora das passadas
reset; pilot 3; cp "$T/b.free.p1.json" "$T/state.json"; export FAKE_APPLY_WRITES=1; r=$(D label 13)
eq "decide, apply rc 13 + P1: devolve 2 e reserva o nó" "$r $(rsv)" "rc=2 $ID"
reset; pilot 3; cp "$T/b.free.p2.json" "$T/state.json"; export FAKE_APPLY_WRITES=1; r=$(D label 13)
eq "decide, apply rc 13 + P2: devolve 2 e NÃO reserva" "$r $(rsv)" "rc=2 "
reset; pilot 3; cp "$T/b.free.p1.json" "$T/state.json"; export FAKE_APPLY_WRITES=1; r=$(D label 143)
eq "decide, apply morto por sinal (143) + P1: devolve 2 e reserva" "$r $(rsv)" "rc=2 $ID"
# 143 e 137 caem no ramo de cima da tabela; o resto de 128+n (129, 130, 139, 255) é o ramo do sinal — que também reserva
for c in 129 130 139 255; do
  reset; pilot 3; cp "$T/b.free.p1.json" "$T/state.json"; export FAKE_APPLY_WRITES=1; r=$(D label $c)
  eq "decide, apply morto por sinal ($c, ramo do 128+n) + P1: devolve 2 e reserva" "$r $(rsv)" "rc=2 $ID"
done
reset; pilot 3; cp "$T/b.free.p2.json" "$T/state.json"; export FAKE_APPLY_WRITES=1; r=$(D label 130)
eq "decide, apply morto por sinal (130) + P2: devolve 2 e NÃO reserva" "$r $(rsv)" "rc=2 "

# ═════════════════════════════════════════════════════════════════════════════════════════════════════════════
echo
echo "=== E. _pilot_wa_node_settle (rc incerto do apply) ==="
# uma escrita que pode ter pegado sem ninguém para abrir a sessão: no modo pilot o gancho desfaz o que tem a cara do apply; o decide devolve 2 de qualquer jeito
for c in 13 124 137 143 129 130 131 139 141 255; do
  reset; pilot 3; export FAKE_APPLY_WRITES=1; r=$(D label $c)
  eq "pilot, script rc $c com a escrita feita: desfaz (sem sessão) e devolve 2" "$r $(ord)$(stt)" "rc=2 bd:show script:apply bd:show bd:update bd:show $FREE"
done
hasbd "$(UPD wa-worker-remote-2)" && ok "o desfazer do settle é a escrita guardada pela chave do WA" || fail "settle update: $(cat "$T/bdcalls")"
grep -q 'ficou com o alias wa-worker-remote-2 depois de um apply incerto' "$T/err" && ok "o aviso diz o que foi desfeito" || fail "settle aviso: $(cat "$T/err")"
reset; pilot 3; export FAKE_APPLY_WRITES=1; r=$(D auto 13)
eq "auto: o settle também roda" "$r $(stt)" "rc=2 $FREE"
for c in 13 124 130; do
  reset; pilot 3; export FAKE_APPLY_WRITES=0; r=$(D label $c)
  eq "pilot, rc $c e a escrita NÃO pegou: devolve 2 e não escreve nada" "$r $(ord)$(stt)" "rc=2 bd:show script:apply bd:show $FREE"
done
for spec in \
  'dono-outro|b.foreign' \
  'marca-diferente|b.mark3' \
  'status-open|b.open2' \
  'alias-0|b.a0' \
  'alias-10|b.a10' \
  'alias-sem-numero|b.asn'; do
  nm="${spec%%|*}"; f_="${spec#*|}"
  case "$f_" in
    b.mark3) mkb "$T/b.mark3.json" in_progress wa-worker-remote-2 wa-worker-remote-3 ;;
    b.open2) mkb "$T/b.open2.json" open wa-worker-remote-2 wa-worker-remote-2 ;;
    b.a0)    mkb "$T/b.a0.json" in_progress wa-worker-remote-0 wa-worker-remote-0 ;;
    b.a10)   mkb "$T/b.a10.json" in_progress wa-worker-remote-10 wa-worker-remote-10 ;;
    b.asn)   mkb "$T/b.asn.json" in_progress wa-worker-remote wa-worker-remote ;;
  esac
  reset; pilot 3; export FAKE_APPLY_WRITES=1 FAKE_BEAD2="$T/$f_.json"; r=$(D label 13)
  after="$(jq -r '[.status, (.assignee // "-"), (.metadata["pilot.wa_node_alias"] // "-")] | join(",")' "$T/$f_.json")"
  eq "pilot, rc 13 e a bead está assim: '$nm' (não é a cara do apply) — não toca, devolve 2" "$r $(nupd) $(stt)" "rc=2 0 $after"
done
reset; pilot 3; export FAKE_APPLY_WRITES=1 FAKE_BD_SHOW_FAIL_FROM=2; r=$(D label 13)
eq "pilot, rc 13 e a releitura do settle falha: não escreve, devolve 2" "$r $(nupd)" "rc=2 0"
reset; pilot 3; export FAKE_APPLY_WRITES=1 FAKE_BD_UPDATE_MODE=noop; r=$(D label 13)
eq "pilot, rc 13 e o desfazer não se confirma: só avisa, devolve 2 do mesmo jeito" "$r $(stt)" "rc=2 $AP2"
grep -q 'não se confirmou' "$T/err" && ok "e o aviso diz que não se confirmou" || fail "settle noop aviso: $(cat "$T/err")"
reset; pilot 3; export FAKE_APPLY_WRITES=1 FAKE_BEAD2="$T/b.ap1.json"; r=$(D label 13)
hasbd "$(UPD wa-worker-remote-1)" && ok "o alias vem da bead, não de uma constante (-1)" || fail "settle alias: $(cat "$T/bdcalls")"
# modo pool: o settle não faz nada (a rota é do pool)
for sp in "" pool; do
  reset; export FAKE_APPLY_WRITES=1 FAKE_BEAD2="$T/b.ap1.json"; [ -z "$sp" ] || export PILOT_WA_NODE_SPAWN="$sp"; r=$(D label 13)
  eq "modo pool (SPAWN='${sp:-ausente}'), rc 13 com a escrita feita: devolve 2 e NÃO desfaz (a rota é do pool)" "$r $(ord)$(stt)" "rc=2 bd:show script:apply in_progress,wa-worker-remote-1,wa-worker-remote-1"
done
# rc que significam "nada rodou/nada escrito" não chamam o settle
for c in 1 2 10 11 12 125 126 127; do
  reset; pilot 3; export FAKE_APPLY_WRITES=1; r=$(D label $c)
  eq "pilot, rc $c: devolve 1 e não chama o settle" "$r $(ord)" "rc=1 bd:show script:apply "
done

# ═════════════════════════════════════════════════════════════════════════════════════════════════════════════
echo
echo "=== F. a fiação e as peças genéricas ==="
[ "$(grep -c '_pilot_wa_node_open "\$_id" "\$_store"' "$DISPATCHER")" = 1 ] && ok "_pilot_wa_node_open é chamada em um lugar só (o decide)" || fail "chamadas de _pilot_wa_node_open: $(grep -c '_pilot_wa_node_open "\$_id"' "$DISPATCHER")"
[ "$(grep -c '_pilot_node_remote_open wa-worker-remote ' "$DISPATCHER")" = 1 ] && ok "o gancho do WA chama a peça genérica uma vez, com o template" || fail "chamadas da peça genérica"
for f in _pilot_node_remote_open _pilot_node_remote_rollback; do
  body="$(fn_of "$f" | grep -v '^ *#')"
  printf '%s' "$body" | grep -qE 'wa-|wa_node|PILOT_WA' && fail "$f cita WA no código (a peça tem de ser genérica: template, alias e chave entram por argumento)" || ok "$f não cita WA no código (genérica)"
done
bash -n "$DISPATCHER" && ok "bash -n do pilot-dispatcher.sh" || fail "bash -n do pilot-dispatcher.sh"
# ga-2hd02v.3.12: os DOIS chamadores (WA e PS) optam pelo reaproveitamento da sessão ociosa; a peça sem o 7º argumento não reaproveita
[ "$(grep -c '_pilot_node_remote_open wa-worker-remote "\$_PWR_ALIAS" "\$_wo_id" "\$_wo_store" "\$_PWR_TITLE" pilot.wa_node_alias "\$(_pilot_node_idle_secs)" whatsapp_automation ||' "$DISPATCHER")" = 1 ] && ok "o gancho do WA passa a quietude mínima (7º) e o rig whatsapp_automation (8º) à peça" || fail "WA não passa a quietude mínima e o rig"
[ "$(grep -c '_pilot_node_remote_open ps-worker-remote "\$_PWR_ALIAS" "\$_po_id" "\$_po_store" "\$_PWR_TITLE" pilot.wa_node_alias "\$(_pilot_node_idle_secs)" property_scrapers ||' "$DISPATCHER")" = 1 ] && ok "o gancho do PS passa a quietude mínima (7º) e o rig property_scrapers (8º) à peça" || fail "PS não passa a quietude mínima e o rig"
# o CONTRATO com o script: a leitura "esta sessão está ociosa?" mora em dois lugares (o script escolhe o alias, a peça confere). O trecho que decide a quietude tem de ser LITERALMENTE o mesmo nos dois.
WAND="$(cd "$SELF_DIR/../../.." && pwd)/scripts/wa-node-dispatch.sh"
CONTRACT='select((.last_active | type) == "string") | select(((.last_active | sub("\\.[0-9]+Z$"; "Z") | try fromdateiso8601 catch null) as $ts | (($ts | type) == "number") and (($now - $ts) >= $idle)))'
[ -f "$WAND" ] || fail "contrato: $WAND não existe"
grep -qF -- "$CONTRACT" "$WAND" && ok "contrato: o script usa o trecho de quietude combinado" || fail "contrato: o script mudou o trecho de quietude"
grep -qF -- "$CONTRACT" "$DISPATCHER" && ok "contrato: a peça usa o MESMO trecho de quietude" || fail "contrato: a peça mudou o trecho de quietude (o script e a peça têm de concordar)"
[ "$(grep -c 'WA_NODE_IDLE_SECS:-300' "$WAND")" = 1 ] && [ "$(grep -c 'WA_NODE_IDLE_SECS:-300' "$DISPATCHER")" = 1 ] && ok "contrato: o mesmo padrão (300 s) nos dois" || fail "contrato: o padrão de WA_NODE_IDLE_SECS difere"

# ═════════════════════════════════════════════════════════════════════════════════════════════════════════════
MUTATOR="$SELF_DIR/pilot-dispatcher.wa-node-spawn.mutants.py"
if [ -z "${WA_NODE_SPAWN_SELFTEST_FILE:-}" ]; then
  echo
  echo "=== G0. o mutador não inventa mutante ==="
  # origem ausente, origem sem o trecho que o mutante quebra, nome que não existe → rc ≠ 0 e NADA escrito no destino: um destino vazio ou igual ao original passaria por "morto" ou por "sobreviveu" à toa
  mut_recusa() { # mut_recusa <descrição> <origem> <nome>
    rm -f "$T/mut.recusa.sh"
    if python3 -I "$MUTATOR" "$2" "$T/mut.recusa.sh" "$3" > /dev/null 2>&1; then fail "mutador, $1: saiu 0, tinha de recusar"
    elif [ -e "$T/mut.recusa.sh" ]; then fail "mutador, $1: recusou mas deixou o destino escrito"
    else ok "mutador, $1: recusa (rc ≠ 0) e não escreve o destino"; fi
  }
  : > "$T/fonte-vazia.sh"
  MUT_UM="$(python3 -I "$MUTATOR" --list 2>/dev/null | head -n 1)"
  if [ -z "$MUT_UM" ]; then fail "o mutador não listou nome nenhum: sem ele não há como provar a recusa"
  else
    mut_recusa "origem ausente" "$T/nao-existe.sh" "$MUT_UM"
    mut_recusa "origem sem o trecho a quebrar" "$T/fonte-vazia.sh" "$MUT_UM"
    mut_recusa "nome que não existe" "$DISPATCHER" "nao-existe-esse-mutante"
  fi
fi

if [ -z "${WA_NODE_SPAWN_SELFTEST_FILE:-}" ] && [ -z "${WA_NODE_SPAWN_ST_NOMUT:-}" ]; then
  echo
  echo "=== G. mutantes (cada um tem de derrubar o selftest) ==="
  # o mutador mora em arquivo próprio. ausente/ilegível (python falha) → `fail`; vazio (lista sem nomes) ou com menos que o piso de hoje (140) → `fail` também: tirar um mutante tem de ser decisão visível, nunca "todos mortos" por lista curta
  MUT_LIST="$(python3 -I "$MUTATOR" --list)" || { fail "o mutador não carregou"; MUT_LIST=""; }
  [ "$(echo "$MUT_LIST" | wc -w | tr -d ' ')" -ge 140 ] || fail "o mutador listou menos de 140 mutantes ($(echo "$MUT_LIST" | wc -w | tr -d ' '))"
  run_mut() { # run_mut <nome> — escreve $T/res.<nome>: morto | SOBREVIVEU | ERRO
    local n="$1"
    if ! python3 -I "$MUTATOR" "$DISPATCHER" "$T/mut.$n.sh" "$n" > "$T/res.$n.apply" 2>&1; then echo ERRO > "$T/res.$n"; return; fi
    if ! bash -n "$T/mut.$n.sh" 2>>"$T/res.$n.apply"; then echo ERRO > "$T/res.$n"; return; fi
    if WA_NODE_SPAWN_SELFTEST_FILE="$T/mut.$n.sh" bash "$SELF" > "$T/res.$n.out" 2>&1; then echo SOBREVIVEU > "$T/res.$n"; else echo morto > "$T/res.$n"; fi
  }
  JOBS="${WA_NODE_SPAWN_ST_JOBS:-4}"
  i=0
  for n in $MUT_LIST; do
    run_mut "$n" &
    i=$((i+1))
    if [ $((i % JOBS)) -eq 0 ]; then wait; fi
  done
  wait
  for n in $MUT_LIST; do
    case "$(cat "$T/res.$n" 2>/dev/null)" in
      morto) ok "mutante $n morto" ;;
      ERRO) fail "mutante $n: não consegui aplicar ou o resultado não é bash válido ($(tr '\n' ' ' < "$T/res.$n.apply"))" ;;
      *) fail "mutante $n SOBREVIVEU" ;;
    esac
  done
  echo "  ($(echo "$MUT_LIST" | wc -w | tr -d ' ') mutantes)"
fi

echo
TOTAL=$((PASS+FAIL))
echo "$PASS/$TOTAL ok"
if [ "$FAIL" = 0 ]; then echo "SELFTEST OK"; exit 0; fi
echo "SELFTEST FAIL ($FAIL)"
exit 1
