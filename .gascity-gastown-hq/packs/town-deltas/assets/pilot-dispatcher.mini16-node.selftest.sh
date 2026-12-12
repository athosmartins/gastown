#!/usr/bin/env bash
# pilot-dispatcher.mini16-node.selftest.sh — testes do «mini 16 primeiro» do Pilot (ga-svly3kb.2.2.2).
#
# A cadeia é 16 → Hetzner → mini 64, atrás da bandeira $GC_CITY/.gc/pilot-remote-mini16.on (nasce AUSENTE). Quem classifica, consulta o oráculo e escreve é scripts/mini16-node-dispatch.sh (selftest próprio); o dog
# pergunta ao oráculo scripts/mini16-node-capacity.py (selftest próprio). A sessão do alias é aberta pelo PILOT, com as peças genéricas do modo pilot do WA (_pilot_node_remote_open/_rollback, provadas em
# pilot-dispatcher.wa-node-spawn.selftest.sh). Aqui se prova o que é do 16: a bead de WA e o dog (alias dog-remote-mini16-N, sombra do node-first).
#
# As funções são as REAIS (extraídas palavra por palavra do pilot-dispatcher.sh); bd, gc, os despachantes e o oráculo são falsos, o bd com estado.
#   A. a bandeira: ausente = off (nada é perguntado), legível = on, ilegível (pasta sem acesso, link quebrado, arquivo sem leitura) = o 16 FORA com UM aviso.
#   B. _pilot_mini16_node_try: mapa de rc do despachante, DRY_RUN, orçamento de spawn, resfriamento, base label|any, só wa-*.
#   C. abrir e desfazer a sessão: só a cara exata do apply (wa-worker-remote-mini16-1..3); o alias do Hetzner e o do MBP nunca valem.
#   D. a fiação em _pilot_wa_node_decide: o 16 antes do Hetzner (0 → sem Hetzner · 1 → Hetzner · 2 → segura), bandeira off = só o Hetzner, shadow nunca chama o 16; e o rc do apply que o decide DEIXA em _PWN_APPLY_RC, que é por onde
#       a passada de WA decide (o 0 e o 2 do 16 deixam o rc do apply dele; o 1 nunca vaza o rc do 16 para o Hetzner). Dentro da própria passada isso é provado em pilot-dispatcher.wa-node-pass.selftest.sh, seção (8b).
#   D2. a passada só-nó (disk floor): a sonda do 16 só roda com o Hetzner cheio, a bandeira on, sem resfriamento e sem orçamento de spawn gasto (os mesmos nãos do gancho), e nunca escreve.
#   E. o dog: o oráculo do 16 (node só com effective e free inteiros > 0 e o template certo), o alias dog-remote-mini16-<n>, a sessão nova do template certo, o Hetzner como 2ª chance, a sombra, e o braço REAL de dispatch_one (o trecho extraído) que lê _PNF_HOST e _PNF_RESULT.
#   F. o resfriamento: grava, expira, nunca encurta, ilegível = o 16 fora COM aviso (arquivo sem inteiro, link quebrado, fim a mais de 1 dia); o cool_set avisa o que não consegue gravar.
#   G. as constantes no arquivo: a vigia do failed-create, o resfriamento do failed-create, o teto 3, a bandeira.
#   H. mutantes: cada quebra tem de derrubar este selftest. Cada um roda o arquivo inteiro e para no 1º FAIL.
#
# Run:  bash packs/town-deltas/assets/pilot-dispatcher.mini16-node.selftest.sh   (MINI16_NODE_SKIP_MUTANTS=1 pula a seção H, dos mutantes)
# Exit 0 iff tudo passa. Saída: linhas ok/FAIL, "N/N ok", "SELFTEST OK". Bash 3.2 (macOS) basta.

set -uo pipefail

SELF="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/$(basename "${BASH_SOURCE[0]}")"
SELF_DIR="$(dirname "$SELF")"
DISPATCHER="${MINI16_NODE_SELFTEST_FILE:-$SELF_DIR/pilot-dispatcher.sh}"

PASS=0
FAIL=0
ok()   { echo "  ok   $*"; PASS=$((PASS+1)); }
# Rodando como mutante (MINI16_NODE_SELFTEST_FILE) o primeiro FAIL já diz "morto": sai na hora.
fail() { echo "  FAIL $*"; FAIL=$((FAIL+1)); [ -z "${MINI16_NODE_SELFTEST_FILE:-}" ] || exit 1; }
eq() { if [ "$2" = "$3" ]; then ok "$1"; else fail "$1 — obtido '$2', esperado '$3'"; fi; }   # eq <descrição> <obtido> <esperado>

[ -f "$DISPATCHER" ] || { echo "FATAL: $DISPATCHER não existe" >&2; exit 2; }
fn_of() { awk -v n="$1" '$0 ~ "^"n"\\(\\)"{f=1} f{print} f&&/^}$/{exit}' "$DISPATCHER"; }
FNS=""
for _f in _pilot_wa_node_decide _pilot_node_only_wa_pre _pilot_node_only_wa_route_on _pilot_mini16_flag_state _pilot_mini16_flag_on _pilot_mini16_node_try _pilot_mini16_node_open _pilot_mini16_node_settle _pilot_mini16_dog_first _pilot_mini16_cooling _pilot_mini16_cool_set \
          _pilot_node_pick_alias _pilot_node_host_state _pilot_node_first_dispatch _pilot_node_first_rollback _pilot_node_first_hetzner_retry _pilot_node_first_shadow _pilot_node_first_veto _pilot_wa_node_read _pilot_node_remote_open _pilot_node_remote_rollback \
          _pilot_node_idle_secs _pilot_slow_spawn_budget_spent _pilot_note_spawn_timing _pilot_wa_node_spawn_mode gc_json_or_unknown; do
  _b="$(fn_of "$_f")"
  [ -n "$_b" ] || { echo "FATAL: $_f() não está em $DISPATCHER" >&2; exit 2; }
  FNS="$FNS"$'\n'"$_b"
done
# as variáveis de estado que as funções leem (declaradas no arquivo, fora das funções)
GLOBALS="$(grep -E '^(_PNW_PROBES|_PM16_APPLY_RC|_PM16_DOG_OUT|_PM16_DOG_EFF|_PM16_FLAG_WARNED|_PNF_VERDICT|_PNF_EFFECTIVE|_PNF_HOST|_PNF_RESULT|_PNF_ALIAS|_PNF_ALIAS_STATE)=' "$DISPATCHER" | sed 's/[[:space:]]*#.*$//')"

T="$(mktemp -d "${TMPDIR:-/tmp}/mini16-pilot.XXXXXX")" || exit 2
trap 'chmod -R u+rwx "$T" 2>/dev/null; rm -rf "$T"' EXIT
mkdir -p "$T/scripts" "$T/city/.gc/state" "$T/bin"
export FAKE_STATE="$T/state.json" FAKE_BD_LOG="$T/bdcalls" FAKE_GC_LOG="$T/gccalls" FAKE_ORDER="$T/order" FAKE_M16_LOG="$T/m16calls" FAKE_HZ_LOG="$T/hzcalls" FAKE_ORACLE_LOG="$T/oraclecalls" FAKE_HZORACLE_LOG="$T/hzoraclecalls"

# mini16-node-dispatch.sh falso: anota os argumentos; no apply de verdade "escreve" (copia FAKE_BEAD2 para o estado) se o rc for 0.
cat > "$T/scripts/mini16-node-dispatch.sh" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$FAKE_M16_LOG"
echo "m16:${1:-}" >> "$FAKE_ORDER"
if [ "${1:-}" = apply ]; then
  dry=0; for a in "$@"; do [ "$a" = --dry-run ] && dry=1; done
  w="${FAKE_APPLY_WRITES:-}"; [ -n "$w" ] || { [ "${FAKE_RC:-0}" = 0 ] && w=1 || w=0; }
  if [ "$dry" = 0 ] && [ "$w" = 1 ]; then cp "$FAKE_BEAD2" "$FAKE_STATE"; fi
fi
echo "${FAKE_OUT:-fake}"
exit "${FAKE_RC:-0}"
EOF
chmod +x "$T/scripts/mini16-node-dispatch.sh"
# o despachante do Hetzner: anota e sai com FAKE_HZ_RC
cat > "$T/scripts/wa-node-dispatch.sh" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$FAKE_HZ_LOG"
echo "hz:${1:-}" >> "$FAKE_ORDER"
echo "hz-fake"
exit "${FAKE_HZ_RC:-12}"
EOF
chmod +x "$T/scripts/wa-node-dispatch.sh"
# oráculo do 16 falso: chamado como `python3 -I <script> --json verdict --template dog-remote-mini16`; devolve FAKE_ORACLE_OUT com o rc FAKE_ORACLE_RC
cat > "$T/scripts/mini16-node-capacity.py" <<'EOF'
import os, sys
open(os.environ["FAKE_ORACLE_LOG"], "a").write(" ".join(sys.argv[1:]) + "\n")
sys.stdout.write(os.environ.get("FAKE_ORACLE_OUT", ""))
sys.exit(int(os.environ.get("FAKE_ORACLE_RC", "0")))
EOF
# oráculo do Hetzner falso
cat > "$T/scripts/hetzner-capacity.py" <<'EOF'
import os, sys
open(os.environ["FAKE_HZORACLE_LOG"], "a").write(" ".join(sys.argv[1:]) + "\n")
sys.stdout.write(os.environ.get("FAKE_HZORACLE_OUT", ""))
sys.exit(int(os.environ.get("FAKE_HZORACLE_RC", "0")))
EOF

# bd falso COM ESTADO: `bd -C <loja> show <id> --json` e `bd -C <loja> update <id> [--if-assignee X] [--assignee Y] [--status S] [--unset-metadata K] -q`.
cat > "$T/bin/bd" <<'EOF'
#!/usr/bin/env bash
j=""; for x in "$@"; do j="$j|$x"; done
printf '%s\n' "$j" >> "$FAKE_BD_LOG"
[ "${1:-}" = -C ] || exit 64
verb="${3:-}"
echo "bd:$verb" >> "$FAKE_ORDER"
case "$verb" in
  show)
    [ -z "${FAKE_BD_SHOW_FAIL:-}" ] || exit 1
    [ -z "${FAKE_BD_SHOW_EMPTY:-}" ] || exit 0
    printf '['; cat "$FAKE_STATE"; printf ']\n'; exit 0 ;;
  update)
    shift 4
    ifa="__none__"; asg="__keep__"; st=""; um=""
    while [ $# -gt 0 ]; do
      case "$1" in
        --if-assignee) ifa="$2"; shift 2 ;;
        --assignee) asg="$2"; shift 2 ;;
        --status) st="$2"; shift 2 ;;
        --unset-metadata) um="$2"; shift 2 ;;
        *) shift ;;
      esac
    done
    cur=$(jq -r '.assignee // ""' "$FAKE_STATE" 2>/dev/null) || exit 1
    if [ "$ifa" != "__none__" ] && [ "$cur" != "$ifa" ]; then exit 1; fi
    f='.'
    [ "$asg" != "__keep__" ] && f="$f | (if \$a == \"\" then del(.assignee) else .assignee = \$a end)"
    [ -n "$st" ] && f="$f | .status = \$s"
    [ -n "$um" ] && f="$f | del(.metadata[\$m])"
    jq --arg a "$asg" --arg s "$st" --arg m "$um" "$f" "$FAKE_STATE" > "$FAKE_STATE.new" && mv "$FAKE_STATE.new" "$FAKE_STATE"
    exit 0 ;;
esac
exit 64
EOF
chmod +x "$T/bin/bd"
# gc falso: `gc --city C session list --json` devolve $FAKE_SESSIONS; new/wake/close/nudge saem com o rc do knob. Anota cada chamada.
cat > "$T/bin/gc" <<'EOF'
#!/usr/bin/env bash
j=""; for x in "$@"; do j="$j|$x"; done
printf '%s\n' "$j" >> "$FAKE_GC_LOG"
[ "${1:-}" = --city ] && [ "${3:-}" = session ] || exit 64
verb="${4:-}"
echo "gc:$verb" >> "$FAKE_ORDER"
empty='{"sessions":[]}'
case "$verb" in
  list) [ "${FAKE_GC_LIST_RC:-0}" = 0 ] || exit "$FAKE_GC_LIST_RC"; printf '%s' "${FAKE_SESSIONS:-$empty}"; exit 0 ;;
  new) [ "${FAKE_GC_NEW_RC:-0}" = 0 ] && echo '{"session_id":"ga-wispnew1"}'; exit "${FAKE_GC_NEW_RC:-0}" ;;
  wake) exit 0 ;;
  close) exit "${FAKE_GC_CLOSE_RC:-0}" ;;
  nudge) exit "${FAKE_GC_NUDGE_RC:-0}" ;;
esac
exit 64
EOF
chmod +x "$T/bin/gc"
export PATH="$T/bin:$PATH"

PRELUDE='warn(){ echo "WARN $*" >&2; }
log(){ echo "LOG $*" >&2; }
timeout(){ shift; "$@"; }
_pilot_node_reserved_for(){ return 1; }
_pilot_node_reserve_set(){ echo "reserve:$*" >> "$FAKE_ORDER"; return 0; }
_pilot_node_reserve_clear(){ echo "clear:$*" >> "$FAKE_ORDER"; return 0; }
_pilot_wa_node_settle(){ echo "hz-settle" >> "$FAKE_ORDER"; return 0; }
_pilot_wa_node_open(){ echo "hz-open" >> "$FAKE_ORDER"; return "${FAKE_HZ_OPEN_RC:-0}"; }
_pilot_node_p2_hold_for(){ return 1; }'

ID=wa-abc12
ST=/x/whatsapp_automation
# mkb <arquivo> <status> <dono> <marca> [título] [id] [rota] — a bead falsa no formato de `bd show` (o bd omite dono, marca e rota vazios)
mkb() {
  jq -n --arg id "${6:-$ID}" --arg s "$2" --arg a "$3" --arg m "$4" --arg t "${5-Título X}" --arg r "${7:-}" \
    '{id:$id,status:$s,title:$t,labels:[],metadata:((if $m=="" then {} else {"pilot.wa_node_alias":$m} end) + (if $r=="" then {} else {"gc.routed_to":$r} end))} + (if $a=="" then {} else {assignee:$a} end)' > "$1"
}
mkb "$T/b.free.json" open "" ""
mkb "$T/b.m1.json" in_progress wa-worker-remote-mini16-1 wa-worker-remote-mini16-1
mkb "$T/b.m3.json" in_progress wa-worker-remote-mini16-3 wa-worker-remote-mini16-3
mkb "$T/b.m4.json" in_progress wa-worker-remote-mini16-4 wa-worker-remote-mini16-4
mkb "$T/b.hz1.json" in_progress wa-worker-remote-1 wa-worker-remote-1
mkb "$T/b.mbp1.json" in_progress wa-worker-remote-mbp-1 wa-worker-remote-mbp-1
mkb "$T/b.m1nomark.json" in_progress wa-worker-remote-mini16-1 ""
mkb "$T/b.m1open.json" open wa-worker-remote-mini16-1 wa-worker-remote-mini16-1
mkb "$T/b.m1other.json" in_progress wa-worker-remote-mini16-1 wa-worker-remote-mini16-2
mkb "$T/b.nodeowned.json" in_progress wa-worker-remote-mini16-1 wa-worker-remote-mini16-1

FLAG="$T/city/.gc/pilot-remote-mini16.on"
COOL="$T/city/.gc/state/pilot-mini16-cool-until"
reset() {
  chmod -R u+rwx "$T/city" 2>/dev/null || true
  : > "$T/bdcalls"; : > "$T/gccalls"; : > "$T/err"; : > "$T/order"; : > "$T/m16calls"; : > "$T/hzcalls"; : > "$T/oraclecalls"; : > "$T/hzoraclecalls"
  rm -f "$T/city/.gc/mini16-node-route.jsonl" "$FLAG" "$COOL"; rm -rf "$T/city/.gc/flagdir"
  cp "$T/b.free.json" "$T/state.json"
  # ga-l5rikzn: o despacho do dog só escreve com o host do nó DE PÉ (resposta recente do provider em <cidade>/.gc/runtime/session-ssh/<host>/lr/cache.json); aqui os dois hosts estão de pé.
  # O que acontece com o host fora / sem prova mora em pilot-dispatcher.node-host-down.selftest.sh.
  for _h in hetzner mini16; do mkdir -p "$T/city/.gc/runtime/session-ssh/$_h/lr"; printf 'g' > "$T/city/.gc/runtime/session-ssh/$_h/lr/gen"; jq -n --argjson t "$(jq -n 'now - 1')" '{gen:"g", ts:$t, live:[]}' > "$T/city/.gc/runtime/session-ssh/$_h/lr/cache.json"; done
  unset FAKE_BD_SHOW_FAIL FAKE_BD_SHOW_EMPTY FAKE_GC_LIST_RC FAKE_GC_NEW_RC FAKE_GC_CLOSE_RC FAKE_GC_NUDGE_RC FAKE_APPLY_WRITES FAKE_RC FAKE_OUT FAKE_SESSIONS FAKE_HZ_RC FAKE_HZ_OPEN_RC \
        FAKE_ORACLE_OUT FAKE_ORACLE_RC FAKE_HZORACLE_OUT FAKE_HZORACLE_RC PRE_SLOW DRY_RUN PILOT_MINI16_FLAG_FILE PILOT_WA_NODE_ROUTE PILOT_NODE_FIRST PILOT_WA_NODE_SPAWN PRE_HOST PRE_ELIG
  export FAKE_BEAD2="$T/b.m1.json"
}
flag_on() { : > "$FLAG"; }
# H <função> <args…> — roda a função REAL (extraída) num shell novo, com os falsos no PATH; imprime só "rc=N".
H() {
  GC_CITY="$T/city" PILOT_MINI16_NODE_SCRIPTS="$T/scripts" PILOT_WA_NODE_SCRIPTS="$T/scripts" PILOT_MINI16_CAPACITY_BIN="$T/scripts/mini16-node-capacity.py" PILOT_NODE_CAPACITY_BIN="$T/scripts/hetzner-capacity.py" \
  PILOT_NODE_FIRST_LOG="$T/city/.gc/node-first.jsonl" PILOT_NODE_FIRST_VETO_LABELS="node:never needs:engine-window exec:manual" \
    bash -c "$PRELUDE"$'\n'"$FNS"$'\n'"$GLOBALS"$'\n''_PILOT_SLOW_SPAWN_SEEN="${PRE_SLOW:-0}"; "$@"; echo "rc=$?"' _ "$@" 2>>"$T/err" | tail -1
}
# HV <script> — como H, mas roda uma STRING de script (eval) e imprime a saída inteira (para as globais de saída)
HV() {
  GC_CITY="$T/city" PILOT_MINI16_NODE_SCRIPTS="$T/scripts" PILOT_WA_NODE_SCRIPTS="$T/scripts" PILOT_MINI16_CAPACITY_BIN="$T/scripts/mini16-node-capacity.py" PILOT_NODE_CAPACITY_BIN="$T/scripts/hetzner-capacity.py" \
  PILOT_NODE_FIRST_LOG="$T/city/.gc/node-first.jsonl" PILOT_NODE_FIRST_VETO_LABELS="node:never needs:engine-window exec:manual" \
    bash -c "$PRELUDE"$'\n'"$FNS"$'\n'"$GLOBALS"$'\n''_PILOT_SLOW_SPAWN_SEEN="${PRE_SLOW:-0}"; eval "$1"' _ "$1" 2>>"$T/err"
}
ord()   { tr '\n' ' ' < "$T/order"; }
stt()   { jq -r '[.status, (.assignee // "-"), (.metadata["pilot.wa_node_alias"] // "-")] | join(",")' "$T/state.json"; }
nm16()  { wc -l < "$T/m16calls" | tr -d ' '; }
nhz()   { wc -l < "$T/hzcalls" | tr -d ' '; }
nbd()   { wc -l < "$T/bdcalls" | tr -d ' '; }
ngc()   { wc -l < "$T/gccalls" | tr -d ' '; }
norc()  { wc -l < "$T/oraclecalls" | tr -d ' '; }
nhzo()  { wc -l < "$T/hzoraclecalls" | tr -d ' '; }
nupd()  { grep -c '|update|' "$T/bdcalls" | tr -d ' '; }
jsonl() { cat "$T/city/.gc/mini16-node-route.jsonl" 2>/dev/null; }
FREE="open,-,-"
M1="in_progress,wa-worker-remote-mini16-1,wa-worker-remote-mini16-1"

echo "pilot-dispatcher.mini16-node.selftest — ga-svly3kb.2.2.2"

echo; echo "=== A. a bandeira ==="
reset; out=$(GC_CITY="$T/city" bash -c "$FNS"$'\n''_pilot_mini16_flag_state'); eq "sem o arquivo: off" "$out" "off"
reset; flag_on; out=$(GC_CITY="$T/city" bash -c "$FNS"$'\n''_pilot_mini16_flag_state'); eq "arquivo existe e se lê: on" "$out" "on"
reset; out=$(GC_CITY= bash -c "$FNS"$'\n''_pilot_mini16_flag_state'); eq "GC_CITY vazio (o caminho não se monta): unreadable" "$out" "unreadable"
reset; out=$(GC_CITY="$T/nao-existe" bash -c "$FNS"$'\n''_pilot_mini16_flag_state'); eq "pasta .gc que não existe: unreadable (não deu para ver; nunca off)" "$out" "unreadable"
reset; ln -s "$T/alvo-que-nao-existe" "$FLAG"; out=$(GC_CITY="$T/city" bash -c "$FNS"$'\n''_pilot_mini16_flag_state'); eq "link quebrado: unreadable" "$out" "unreadable"; rm -f "$FLAG"
reset; flag_on; chmod 000 "$FLAG"; out=$(GC_CITY="$T/city" bash -c "$FNS"$'\n''_pilot_mini16_flag_state'); chmod 600 "$FLAG"
if [ "$(id -u)" = 0 ]; then ok "arquivo sem leitura: pulado (root lê tudo)"; else eq "arquivo que existe e não se lê: unreadable" "$out" "unreadable"; fi
reset; mkdir "$T/city/.gc/flagdir"; : > "$T/city/.gc/flagdir/f.on"; chmod 000 "$T/city/.gc/flagdir"; out=$(PILOT_MINI16_FLAG_FILE="$T/city/.gc/flagdir/f.on" GC_CITY="$T/city" bash -c "$FNS"$'\n''_pilot_mini16_flag_state'); chmod 700 "$T/city/.gc/flagdir"
if [ "$(id -u)" = 0 ]; then ok "pasta sem acesso: pulado (root)"; else eq "pasta da bandeira sem acesso: unreadable" "$out" "unreadable"; fi
reset; : > "$T/flag.alt"; out=$(PILOT_MINI16_FLAG_FILE="$T/flag.alt" GC_CITY="$T/city" bash -c "$FNS"$'\n''_pilot_mini16_flag_state'); eq "PILOT_MINI16_FLAG_FILE troca o caminho: on" "$out" "on"
reset; out=$(PILOT_MINI16_FLAG_FILE="$T/city/.gc/flagdir/f.on" GC_CITY="$T/city" bash -c "$FNS"$'\n''_pilot_mini16_flag_state'); eq "caminho trocado que não existe numa pasta que não existe: unreadable" "$out" "unreadable"
reset; r=$(H _pilot_mini16_flag_on); eq "_flag_on com a bandeira off: 1, em silêncio" "$r $(wc -c < "$T/err" | tr -d ' ')" "rc=1 0"
reset; r=$(PILOT_MINI16_FLAG_FILE="$T/city/.gc/flagdir/f.on" H _pilot_mini16_flag_on); eq "_flag_on com a bandeira ilegível: 1" "$r" "rc=1"; grep -q 'NÃO se lê' "$T/err" && ok "...e o aviso diz que a bandeira não se lê" || fail "aviso: $(cat "$T/err")"
reset; flag_on; r=$(H _pilot_mini16_flag_on); eq "_flag_on com a bandeira on: 0" "$r" "rc=0"

echo; echo "=== B. _pilot_mini16_node_try ==="
T1() { H _pilot_mini16_node_try "${ID_ARG-$ID}" "$ST" "${BASIS-any}"; }
reset; r=$(T1); eq "bandeira off: 1, nenhum script e nenhum bd" "$r $(nm16) $(nbd) $(ngc)" "rc=1 0 0 0"
reset; flag_on; r=$(ID_ARG=ps-abc12 T1); eq "id que não é wa-*: 1, nada chamado" "$r $(nm16) $(nbd)" "rc=1 0 0"
reset; flag_on; mv "$T/scripts/mini16-node-dispatch.sh" "$T/scripts/x.sh"; r=$(T1); mv "$T/scripts/x.sh" "$T/scripts/mini16-node-dispatch.sh"
eq "despachante ausente: 1 (a cadeia segue)" "$r" "rc=1"; grep -q 'não está executável' "$T/err" && ok "...com o aviso" || fail "aviso: $(cat "$T/err")"
reset; flag_on; r=$(T1); eq "apply rc 0 + bead com a cara do apply: sessão aberta (gc session new wa-worker-remote-mini16), 0" "$r $(stt)" "rc=0 $M1"
grep -q 'session|new|wa-worker-remote-mini16|--alias|wa-worker-remote-mini16-1|--no-attach' "$T/gccalls" && ok "o template da sessão é wa-worker-remote-mini16 e o alias o do apply" || fail "gc: $(cat "$T/gccalls")"
grep -q 'session|nudge|wa-worker-remote-mini16-1' "$T/gccalls" && ok "e o alias é avisado" || fail "sem nudge: $(cat "$T/gccalls")"
grep -q -- '--basis any' "$T/m16calls" && grep -q -- "--store $ST" "$T/m16calls" && ok "o despachante recebeu --store e --basis any" || fail "args: $(cat "$T/m16calls")"
jsonl | jq -e '.event == "pilot-mini16-route" and .bead == "wa-abc12" and .rc == 0' >/dev/null 2>&1 && ok "a decisão vai para mini16-node-route.jsonl" || fail "jsonl: $(jsonl)"
reset; flag_on; r=$(BASIS=label T1); grep -q -- '--basis label' "$T/m16calls" && ok "base label chega ao despachante" || fail "basis label: $(cat "$T/m16calls")"
reset; flag_on; r=$(BASIS=qualquer T1); grep -q -- '--basis any' "$T/m16calls" && ok "base desconhecida vira any (nunca repassa texto livre)" || fail "basis livre: $(cat "$T/m16calls")"
for rc in 10 11 12 14 2 1 125 126 127; do
  reset; flag_on; r=$(FAKE_RC=$rc T1); eq "apply rc $rc: nada escrito, 1 (a cadeia segue para o Hetzner), sem sessão" "$r $(stt) $(ngc)" "rc=1 $FREE 0"
done
for rc in 13 124 137 143 129 139 255; do
  reset; flag_on; r=$(FAKE_RC=$rc FAKE_APPLY_WRITES=1 T1); eq "apply rc $rc (escrita incerta, que PEGOU): desfaz o que tem a cara do apply, 2 (segura), sem sessão" "$r $(stt) $(ngc)" "rc=2 $FREE 0"
done
reset; flag_on; r=$(FAKE_RC=13 FAKE_APPLY_WRITES=0 T1); eq "apply rc 13 que NÃO escreveu: 2 (segura) e nada a desfazer" "$r $(stt) $(nupd)" "rc=2 $FREE 0"
reset; flag_on; r=$(DRY_RUN=1 T1); eq "DRY_RUN: roda apply --dry-run, 1, nada escrito, nenhuma sessão" "$r $(stt) $(ngc)" "rc=1 $FREE 0"; grep -q -- '--dry-run' "$T/m16calls" && ok "e a chamada tem --dry-run" || fail "dry: $(cat "$T/m16calls")"
grep -q 'WOULD route' "$T/err" && ok "...o log diz WOULD" || true
reset; flag_on; r=$(PRE_SLOW=1 T1); eq "orçamento de spawn gasto: 1, o despachante nem é chamado (o apply escreveria sem poder abrir a sessão)" "$r $(nm16)" "rc=1 0"
reset; flag_on; echo $(( $(date +%s) + 600 )) > "$COOL"; r=$(T1); eq "rota esfriando: 1, nada chamado" "$r $(nm16) $(nbd)" "rc=1 0 0"
reset; flag_on; echo $(( $(date +%s) - 5 )) > "$COOL"; r=$(T1); eq "resfriamento vencido: a rota volta" "$r" "rc=0"
reset; flag_on; echo "isso nao e numero" > "$COOL"; r=$(T1); eq "arquivo de resfriamento ilegível: o 16 fica FORA (1), com aviso" "$r $(nm16)" "rc=1 0"; grep -q 'não tem um inteiro legível' "$T/err" && ok "...e o aviso diz qual arquivo apagar" || fail "aviso: $(cat "$T/err")"
# depois do apply a bead tem de ter a cara exata; senão a sessão NÃO abre e nada é desfeito
reset; flag_on; export FAKE_BEAD2="$T/b.hz1.json"; r=$(T1); eq "apply rc 0 mas dono do Hetzner (wa-worker-remote-1): 2, sem sessão e sem desfazer" "$r $(ngc)" "rc=2 0"
reset; flag_on; export FAKE_BEAD2="$T/b.mbp1.json"; r=$(T1); eq "apply rc 0 mas dono do MBP: 2, sem sessão" "$r $(ngc)" "rc=2 0"
reset; flag_on; export FAKE_BEAD2="$T/b.m4.json"; r=$(T1); eq "apply rc 0 mas alias -mini16-4 (o teto é 3): 2, sem sessão" "$r $(ngc)" "rc=2 0"
reset; flag_on; export FAKE_BEAD2="$T/b.m1nomark.json"; r=$(T1); eq "apply rc 0 mas SEM a marca: 2, sem sessão" "$r $(ngc)" "rc=2 0"
reset; flag_on; export FAKE_BEAD2="$T/b.m1other.json"; r=$(T1); eq "apply rc 0 mas marca de OUTRO alias: 2, sem sessão" "$r $(ngc)" "rc=2 0"
reset; flag_on; export FAKE_BEAD2="$T/b.m1open.json"; r=$(T1); eq "apply rc 0 mas status open: 2, sem sessão" "$r $(ngc)" "rc=2 0"
reset; flag_on; r=$(FAKE_BD_SHOW_FAIL=1 T1); eq "a releitura falha (bd show): 2, sem sessão e sem desfazer" "$r $(ngc)" "rc=2 0"
reset; flag_on; r=$(FAKE_BD_SHOW_EMPTY=1 T1); eq "a releitura volta vazia: 2" "$r $(ngc)" "rc=2 0"
# a sessão que não abre: o despacho é desfeito e CONFIRMADO (1 = a cadeia segue); o desfazer que não confirma = 2
reset; flag_on; r=$(FAKE_GC_NEW_RC=1 T1); eq "gc session new falha: desfaz (bead livre), 1" "$r $(stt)" "rc=1 $FREE"
reset; flag_on; r=$(FAKE_GC_NUDGE_RC=1 T1); eq "o aviso falha: desfaz (bead livre), 1" "$r $(stt)" "rc=1 $FREE"
reset; flag_on; r=$(FAKE_GC_NEW_RC=1 FAKE_BD_SHOW_FAIL=2 T1); eq "a sessão falha E a releitura do desfazer falha: não confirmou, 2 (segura)" "$r" "rc=2"
reset; flag_on; export FAKE_SESSIONS='{"sessions":[{"alias":"wa-worker-remote-mini16-1","template":"wa-worker-remote-mini16","state":"asleep"}]}'; r=$(T1)
eq "alias com sessão DORMINDO: acorda (gc session wake), não cria outra" "$r $(grep -c 'session|wake|wa-worker-remote-mini16-1' "$T/gccalls") $(grep -c 'session|new' "$T/gccalls")" "rc=0 1 0"
reset; flag_on; export FAKE_SESSIONS='{"sessions":[{"alias":"wa-worker-remote-mini16-1","template":"wa-worker-remote-mini16","state":"active","last_active":"2026-12-06T12:00:00Z"}]}'; r=$(T1)
eq "alias com sessão VIVA (sem prova de ociosa): busy, desfaz, 1" "$r $(stt)" "rc=1 $FREE"

echo; echo "=== D. a fiação em _pilot_wa_node_decide ==="
DEC() { H _pilot_wa_node_decide "$ID" "$ST" "${TGT-wa-worker}"; }
reset; r=$(PILOT_WA_NODE_ROUTE=auto FAKE_HZ_RC=12 DEC); eq "bandeira AUSENTE: só o Hetzner é perguntado (o 16 nem é chamado), 1" "$r $(nm16) $(nhz)" "rc=1 0 1"
reset; flag_on; r=$(PILOT_WA_NODE_ROUTE=auto FAKE_HZ_RC=0 FAKE_RC=0 DEC); eq "bandeira ligada, o 16 leva: 0 e o Hetzner NUNCA é chamado" "$r $(nm16) $(nhz) $(stt)" "rc=0 1 0 $M1"
reset; flag_on; r=$(PILOT_WA_NODE_ROUTE=auto FAKE_RC=12 FAKE_HZ_RC=0 DEC); eq "o 16 sem vaga (rc 12): segue para o Hetzner, que leva (0); ordem 16 → Hetzner" "$r $(nm16) $(nhz)" "rc=0 1 1"
ord | grep -q 'm16:apply.*hz:apply' && ok "a ordem das chamadas é 16 → Hetzner" || fail "ordem: $(ord)"
reset; flag_on; r=$(PILOT_WA_NODE_ROUTE=auto FAKE_RC=12 FAKE_HZ_RC=12 DEC); eq "o 16 sem vaga e o Hetzner cheio: 1 (segue no mini 64), os dois consultados" "$r $(nm16) $(nhz)" "rc=1 1 1"
reset; flag_on; r=$(PILOT_WA_NODE_ROUTE=auto FAKE_RC=11 FAKE_HZ_RC=12 DEC); eq "o 16 não soube decidir (rc 11): segue para o Hetzner" "$r $(nm16) $(nhz)" "rc=1 1 1"
reset; flag_on; r=$(PILOT_WA_NODE_ROUTE=auto FAKE_RC=13 FAKE_APPLY_WRITES=1 FAKE_HZ_RC=0 DEC); eq "o 16 com escrita incerta (13): 2 (segura) e o Hetzner NUNCA é chamado por cima" "$r $(nm16) $(nhz)" "rc=2 1 0"
ord | grep -q 'reserve:' && ok "...e o nó fica reservado para o P0/P1 (o mesmo que o Hetzner faz no rc incerto)" || fail "sem reserva: $(ord)"
# gate-fix 1: a passada de WA age sobre _PWN_APPLY_RC e não sobre o rc do decide. O 2 do 16 tem de deixar nele o rc do apply (fora da tabela 10/11/12/14 = «a escrita pode ter acontecido»: a passada PARA e retém a bead), nunca vazio («nada chegou ao apply»: ela SEGUE despachando)
DV() { HV "${1:-:}"$'\n'"PILOT_WA_NODE_ROUTE=auto; x=0; _pilot_wa_node_decide $ID $ST wa-worker || x=\$?; echo \"ret=\$x apply_rc=\${_PWN_APPLY_RC-<ausente>}\"" | tail -1; }
reset; flag_on; r=$(FAKE_RC=13 FAKE_APPLY_WRITES=1 FAKE_HZ_RC=0 DV); eq "o 16 com escrita incerta (13) que PEGOU: o decide devolve 2 e deixa _PWN_APPLY_RC=13, o rc do apply" "$r" "ret=2 apply_rc=13"
reset; flag_on; r=$(FAKE_RC=137 FAKE_APPLY_WRITES=0 DV); eq "o 16 morto por sinal (137): 2 e _PWN_APPLY_RC=137" "$r" "ret=2 apply_rc=137"
reset; flag_on; export FAKE_BEAD2="$T/b.hz1.json"; r=$(DV); eq "o 16 escreve (apply 0) mas a bead não tem a cara do apply (o open devolve 2): 2 e _PWN_APPLY_RC=0, que a passada também lê como «pode ter escrito»" "$r" "ret=2 apply_rc=0"
reset; flag_on; r=$(DV); eq "o 16 leva (apply 0, sessão aberta): 0 e _PWN_APPLY_RC=0, como o gancho do Hetzner deixa" "$r" "ret=0 apply_rc=0"
ord | grep -q 'clear:wa-abc12' && ok "...e a reserva do nó sai dessa bead (o mesmo que _pilot_wa_node_open faz no rc 0 do Hetzner)" || fail "sem clear: $(ord)"
# o rc do 16 que NÃO é terminal não vaza: com a cadeia seguindo, o rc é o do Hetzner; o Hetzner que nem é perguntado deixa VAZIO (um 12 do 16 lido como «nó cheio» pararia a passada sem o Hetzner ter sido consultado)
reset; flag_on; r=$(FAKE_RC=11 FAKE_HZ_RC=12 DV); eq "o 16 diz 11 e o Hetzner diz 12: _PWN_APPLY_RC é o do Hetzner (12)" "$r" "ret=1 apply_rc=12"
reset; flag_on; mv "$T/scripts/wa-node-dispatch.sh" "$T/scripts/x.sh"; r=$(FAKE_RC=12 DV); mv "$T/scripts/x.sh" "$T/scripts/wa-node-dispatch.sh"; eq "o 16 diz 12 e o Hetzner nem roda (script ausente): _PWN_APPLY_RC fica VAZIO — o 12 do 16 não é «nó cheio»" "$r" "ret=1 apply_rc="
reset; flag_on; r=$(DV '_pilot_mini16_node_try() { _PM16_APPLY_RC=""; return 2; }'); eq "try que devolve 2 SEM rc de apply (não deveria): _PWN_APPLY_RC=13 (incerto), nunca vazio" "$r" "ret=2 apply_rc=13"
reset; flag_on; r=$(PILOT_WA_NODE_ROUTE=shadow FAKE_RC=0 FAKE_HZ_RC=12 DEC); eq "modo shadow: o 16 NUNCA é chamado (o shadow não escreve)" "$r $(nm16)" "rc=1 0"
reset; flag_on; r=$(PILOT_WA_NODE_ROUTE=off FAKE_RC=0 DEC); eq "rota do nó off: nada é chamado, nem o 16" "$r $(nm16) $(nhz)" "rc=1 0 0"
reset; flag_on; r=$(PILOT_WA_NODE_ROUTE=auto TGT=ps-worker DEC); eq "alvo que não é wa-worker: 1, nada chamado" "$r $(nm16) $(nhz)" "rc=1 0 0"
reset; flag_on; r=$(PILOT_WA_NODE_ROUTE=label FAKE_RC=0 FAKE_HZ_RC=12 DEC); grep -q -- '--basis label' "$T/m16calls" && ok "rota label: o 16 recebe --basis label (a mesma base do Hetzner)" || fail "basis: $(cat "$T/m16calls")"
reset; flag_on; cp "$T/b.nodeowned.json" "$T/state.json"; r=$(PILOT_WA_NODE_ROUTE=auto DEC); eq "bead que JÁ é do 16: o decide devolve 2 antes de qualquer despachante" "$r $(nm16) $(nhz)" "rc=2 0 0"
reset; flag_on; r=$(PILOT_WA_NODE_ROUTE=auto FAKE_BD_SHOW_FAIL=1 DEC); eq "bead que não se lê: 2 (nem o 16 nem o Hetzner)" "$r $(nm16) $(nhz)" "rc=2 0 0"
reset; flag_on; jq '.labels = ["node:never"]' "$T/state.json" > "$T/s.n" && mv "$T/s.n" "$T/state.json"; r=$(PILOT_WA_NODE_ROUTE=auto DEC); eq "bead com node:never (veto): 1 e NEM o 16 é perguntado" "$r $(nm16) $(nhz)" "rc=1 0 0"
reset; r=$(PILOT_MINI16_FLAG_FILE="$T/city/.gc/flagdir/f.on" PILOT_WA_NODE_ROUTE=auto FAKE_HZ_RC=12 DEC); eq "bandeira que não existe e a pasta dela também: o 16 nem é perguntado (a guarda inline vê off), o Hetzner sim" "$r $(nm16) $(nhz)" "rc=1 0 1"

echo; echo "=== D2. a passada só-nó (disk floor) também sonda o 16 ==="
CAND='{"id":"wa-abc12","labels":[],"metadata":{}}'
NP() { H _pilot_node_only_wa_pre "$CAND"; }
reset; r=$(PILOT_WA_NODE_ROUTE=auto FAKE_HZ_RC=12 NP); eq "bandeira AUSENTE, Hetzner cheio (12): NÃO é candidata e o 16 nem é sondado" "$r $(nm16) $(nhz)" "rc=1 0 1"
reset; flag_on; r=$(PILOT_WA_NODE_ROUTE=auto FAKE_HZ_RC=0 NP); eq "bandeira ligada, Hetzner levaria (0): candidata, e o 16 NÃO é sondado" "$r $(nm16) $(nhz)" "rc=0 0 1"
reset; flag_on; r=$(PILOT_WA_NODE_ROUTE=auto FAKE_HZ_RC=12 FAKE_RC=0 NP); eq "bandeira ligada, Hetzner cheio e o 16 levaria (0): candidata" "$r $(nm16) $(nhz)" "rc=0 1 1"
ord | grep -q 'hz:apply.*m16:apply' && ok "a ordem da sonda é Hetzner → 16 (só responde «algum nó levaria?»)" || fail "ordem: $(ord)"
grep -q -- '--dry-run' "$T/m16calls" && grep -q -- '--basis any' "$T/m16calls" && ok "a sonda do 16 é apply --dry-run com a base (nunca escreve)" || fail "args: $(cat "$T/m16calls")"
[ "$(nupd)" = 0 ] && ok "e nenhuma escrita em bead" || fail "escreveu: $(cat "$T/bdcalls")"
reset; flag_on; r=$(PILOT_WA_NODE_ROUTE=auto FAKE_HZ_RC=12 FAKE_RC=12 NP); eq "bandeira ligada, nenhum dos dois levaria: NÃO é candidata" "$r $(nm16) $(nhz)" "rc=1 1 1"
reset; flag_on; r=$(PILOT_WA_NODE_ROUTE=auto FAKE_HZ_RC=12 FAKE_RC=11 NP); eq "o 16 não soube dizer (11): NÃO é candidata" "$r" "rc=1"
reset; flag_on; mv "$T/scripts/mini16-node-dispatch.sh" "$T/scripts/x.sh"; r=$(PILOT_WA_NODE_ROUTE=auto FAKE_HZ_RC=12 NP); mv "$T/scripts/x.sh" "$T/scripts/mini16-node-dispatch.sh"; eq "despachante do 16 ausente: NÃO é candidata" "$r" "rc=1"
reset; flag_on; r=$(PILOT_WA_NODE_ROUTE=auto DRY_RUN=1 FAKE_HZ_RC=12 FAKE_RC=0 NP); eq "DRY_RUN: a passada só-nó nem liga (route_on é falso): nada sondado" "$r $(nm16) $(nhz)" "rc=1 0 0"
# gate-fix 1: a sonda do 16 tem de dar os MESMOS nãos que o gancho (resfriamento, orçamento de spawn); senão a candidata é claimada, o gancho pula o 16, o Hetzner está cheio e a claim solta: as 5 escritas por bead que a pré-sonda existe para poupar
reset; flag_on; echo $(( $(date +%s) + 600 )) > "$COOL"; r=$(PILOT_WA_NODE_ROUTE=auto FAKE_HZ_RC=12 FAKE_RC=0 NP); eq "16 em resfriamento e Hetzner cheio: NÃO é candidata e o 16 nem é sondado" "$r $(nm16) $(nhz)" "rc=1 0 1"
reset; flag_on; r=$(PRE_SLOW=1 PILOT_WA_NODE_ROUTE=auto FAKE_HZ_RC=12 FAKE_RC=0 NP); eq "orçamento de spawn gasto e Hetzner cheio: NÃO é candidata e o 16 nem é sondado" "$r $(nm16) $(nhz)" "rc=1 0 1"
reset; flag_on; echo "isso nao e numero" > "$COOL"; r=$(PILOT_WA_NODE_ROUTE=auto FAKE_HZ_RC=12 FAKE_RC=0 NP); eq "arquivo de resfriamento ilegível: NÃO é candidata e o 16 não é sondado (não sei = fora)" "$r $(nm16)" "rc=1 0"
reset; flag_on; echo $(( $(date +%s) - 5 )) > "$COOL"; r=$(PILOT_WA_NODE_ROUTE=auto FAKE_HZ_RC=12 FAKE_RC=0 NP); eq "resfriamento vencido (controle): candidata e o 16 é sondado" "$r $(nm16) $(nhz)" "rc=0 1 1"

echo; echo "=== E. o dog ==="
OR_NODE='{"verdict":"node","reason":"ok","free":2,"effective":2,"template":"dog-remote-mini16","host_cap":3,"live":0}'
DF() { H _pilot_mini16_dog_first; }
reset; r=$(FAKE_ORACLE_OUT="$OR_NODE" DF); eq "bandeira off: 1, o oráculo nem é chamado" "$r $(norc)" "rc=1 0"
reset; flag_on; r=$(FAKE_ORACLE_OUT="$OR_NODE" DF); eq "bandeira on + oráculo node (effective 2, free 2): 0" "$r $(norc)" "rc=0 1"
grep -q -- '--json verdict --template dog-remote-mini16' "$T/oraclecalls" && ok "o oráculo é perguntado pelo template do dog" || fail "args: $(cat "$T/oraclecalls")"
reset; flag_on; out=$(FAKE_ORACLE_OUT="$OR_NODE" HV '_pilot_mini16_dog_first; echo "EFF=$_PM16_DOG_EFF"' | tail -1); eq "_PM16_DOG_EFF recebe o effective" "$out" "EFF=2"
reset; flag_on; r=$(FAKE_ORACLE_OUT='{"verdict":"local","reason":"sem_vaga"}' FAKE_ORACLE_RC=1 DF); eq "oráculo local (rc 1): 1, e a recusa limpa NÃO avisa" "$r $(grep -c WARN "$T/err")" "rc=1 0"
for tc in 'node-sem-effective|{"verdict":"node","free":2,"template":"dog-remote-mini16"}|0' 'effective-zero|{"verdict":"node","free":1,"effective":0,"template":"dog-remote-mini16"}|0' 'free-zero|{"verdict":"node","free":0,"effective":2,"template":"dog-remote-mini16"}|0' \
            'effective-texto|{"verdict":"node","free":1,"effective":"dois","template":"dog-remote-mini16"}|0' 'effective-negativo|{"verdict":"node","free":1,"effective":-1,"template":"dog-remote-mini16"}|0' \
            'template-trocado|{"verdict":"node","free":1,"effective":1,"template":"wa-worker-remote-mini16"}|0' 'sem-template|{"verdict":"node","free":1,"effective":1}|0' 'node-com-rc1|{"verdict":"node","free":1,"effective":1,"template":"dog-remote-mini16"}|1' \
            'unknown|{"verdict":"unknown","reason":"gate_prazo"}|2' 'json-ruim|isto nao e json|0' 'vazio||0' 'rc-fora-do-contrato|{"verdict":"node","free":1,"effective":1,"template":"dog-remote-mini16"}|7'; do
  nm="${tc%%|*}"; rest="${tc#*|}"; out="${rest%|*}"; rc="${rest##*|}"
  reset; flag_on; r=$(FAKE_ORACLE_OUT="$out" FAKE_ORACLE_RC="$rc" DF); eq "oráculo '$nm': NUNCA vira node (1)" "$r" "rc=1"
done
reset; flag_on; r=$(FAKE_ORACLE_OUT='{"verdict":"unknown","reason":"x"}' FAKE_ORACLE_RC=2 DF); grep -q 'não soube dizer' "$T/err" && ok "unknown AVISA (o oráculo foi consultado e não soube)" || fail "sem aviso: $(cat "$T/err")"
reset; flag_on; echo $(( $(date +%s) + 600 )) > "$COOL"; r=$(FAKE_ORACLE_OUT="$OR_NODE" DF); eq "16 esfriando: 1, o oráculo nem é chamado" "$r $(norc)" "rc=1 0"
reset; flag_on; mv "$T/scripts/mini16-node-capacity.py" "$T/scripts/x.py"; r=$(FAKE_ORACLE_OUT="$OR_NODE" DF); mv "$T/scripts/x.py" "$T/scripts/mini16-node-capacity.py"; eq "oráculo ausente: 1 com aviso" "$r" "rc=1"
# ---- o alias e o template do dog
sessions_json() { jq -nc --argjson rows "$1" '{sessions: $rows}'; }
PA() { HV "_PNF_HOST=\"${PRE_HOST-}\"; _pilot_node_pick_alias \"$1\"; echo \"pick=\$? alias=\${_PNF_ALIAS:-} state=\${_PNF_ALIAS_STATE:-}\"" | tail -1; }
reset; r=$(PRE_HOST=mini16 PA 2); eq "host mini16, nenhuma sessão: dog-remote-mini16-1 (new)" "$r" "pick=0 alias=dog-remote-mini16-1 state=new"
reset; export FAKE_SESSIONS="$(sessions_json '[{"alias":"dog-remote-mini16-1","template":"dog-remote-mini16","state":"active"}]')"; r=$(PRE_HOST=mini16 PA 2); eq "host mini16, o 1 ocupado: dog-remote-mini16-2" "$r" "pick=0 alias=dog-remote-mini16-2 state=new"
reset; export FAKE_SESSIONS="$(sessions_json '[{"alias":"dog-remote-mini16-1","template":"dog-remote-mini16","state":"active"},{"alias":"dog-remote-mini16-2","template":"dog-remote-mini16","state":"active"}]')"; r=$(PRE_HOST=mini16 PA 2); eq "host mini16, effective 2 e 2 vivas: sem alias (teto cheio)" "$r" "pick=1 alias= state="
reset; export FAKE_SESSIONS="$(sessions_json '[{"alias":"dog-remote-1","template":"dog-remote","state":"active"},{"alias":"dog-remote-2","template":"dog-remote","state":"active"}]')"; r=$(PRE_HOST=mini16 PA 1); eq "host mini16: dogs do HETZNER (dog-remote) não contam nas vagas do 16" "$r" "pick=0 alias=dog-remote-mini16-1 state=new"
reset; export FAKE_SESSIONS="$(sessions_json '[{"alias":"dog-remote-mini16-1","template":"dog-remote-mini16","state":"active"}]')"; r=$(PRE_HOST= PA 2); eq "host VAZIO (Hetzner): as sessões do 16 não contam e o alias é dog-remote-1" "$r" "pick=0 alias=dog-remote-1 state=new"
reset; export FAKE_SESSIONS="$(sessions_json '[{"alias":"dog-remote-mini16-1","template":"dog-remote-mini16","state":"asleep"}]')"; r=$(PRE_HOST=mini16 PA 1); eq "host mini16, alias dormindo: acorda (asleep)" "$r" "pick=0 alias=dog-remote-mini16-1 state=asleep"
reset; export FAKE_SESSIONS="$(sessions_json '[{"alias":"dog-remote-mini16-1","template":"gastown.dog","state":"active"}]')"; r=$(PRE_HOST=mini16 PA 2); eq "host mini16, alias preso por sessão de OUTRO template: nunca é escolhido (-2)" "$r" "pick=0 alias=dog-remote-mini16-2 state=new"
reset; r=$(PRE_HOST=qualquer PA 2); eq "host com valor desconhecido: o de sempre (dog-remote-1)" "$r" "pick=0 alias=dog-remote-1 state=new"
# ---- o despacho do dog: o template da sessão nova
ND() { HV "_PNF_HOST=\"${PRE_HOST-}\"; _pilot_node_first_dispatch story-1 /x/city 'Titulo' \"$1\"; echo \"res=\$_PNF_RESULT alias=\$_PNF_ALIAS\"" | tail -1; }
cp "$T/b.free.json" "$T/state.json"
reset; r=$(PRE_HOST=mini16 ND 2); eq "dispatch com host mini16: res=node alias=dog-remote-mini16-1" "$r" "res=node alias=dog-remote-mini16-1"
grep -q 'session|new|dog-remote-mini16|--alias|dog-remote-mini16-1|--no-attach' "$T/gccalls" && ok "gc session new dog-remote-mini16 --alias dog-remote-mini16-1" || fail "gc: $(cat "$T/gccalls")"
grep -q 'update|story-1|--assignee|dog-remote-mini16-1|--status|in_progress' "$T/bdcalls" && ok "a bead é atribuída ao alias do 16" || fail "bd: $(cat "$T/bdcalls")"
reset; r=$(PRE_HOST= ND 2); eq "dispatch com host vazio: res=node alias=dog-remote-1 (o Hetzner, byte a byte o de antes)" "$r" "res=node alias=dog-remote-1"
grep -q 'session|new|dog-remote|--alias|dog-remote-1|--no-attach' "$T/gccalls" && ok "gc session new dog-remote --alias dog-remote-1" || fail "gc: $(cat "$T/gccalls")"
reset; r=$(PRE_HOST=mini16 FAKE_GC_NEW_RC=1 ND 2); eq "a sessão do 16 não abre: desfeito e confirmado, res=mini" "$r $(stt)" "res=mini alias= $FREE"
# ---- o Hetzner como 2ª chance
RT() { HV "_PNF_HOST=mini16; _pilot_node_first_hetzner_retry story-1 /x/city 'Titulo'; echo \"res=\${_PNF_RESULT:-} alias=\${_PNF_ALIAS:-} host=\${_PNF_HOST:-}\"" | tail -1; }
reset; r=$(FAKE_HZORACLE_OUT='{"verdict":"node","effective":2,"free":2}' RT); eq "retry: o Hetzner diz node: despacha ao dog-remote-1 com o host zerado" "$r" "res=node alias=dog-remote-1 host="
reset; r=$(FAKE_HZORACLE_OUT='{"verdict":"local","reason":"sem_vaga"}' FAKE_HZORACLE_RC=1 RT); eq "retry: o Hetzner também não serve: nada escrito (res vazio)" "$r $(nupd) $(ngc)" "res= alias= host=mini16 0 0"
reset; r=$(FAKE_HZORACLE_OUT='{"verdict":"node"}' RT); eq "retry: node sem effective: não despacha" "$r $(nupd)" "res= alias= host=mini16 0"
reset; r=$(FAKE_HZORACLE_OUT='' FAKE_HZORACLE_RC=0 RT); eq "retry: oráculo sem saída: não despacha" "$r $(nupd)" "res= alias= host=mini16 0"
reset; r=$(FAKE_HZORACLE_OUT='{"verdict":"node","effective":2}' FAKE_HZORACLE_RC=1 RT); eq "retry: node com rc 1 (contradição): não despacha" "$r $(nupd)" "res= alias= host=mini16 0"
# ---- a sombra em `on`: o 16 primeiro, o Hetzner depois
SH() { HV "PILOT_NODE_FIRST=on; _pilot_node_first_shadow story-1 gastown.dog 0 ''; echo \"v=\$_PNF_VERDICT eff=\$_PNF_EFFECTIVE host=\$_PNF_HOST\"" | tail -1; }
HZ_NODE='{"verdict":"node","effective":4,"free":4,"reason":"ok"}'
reset; r=$(FAKE_HZORACLE_OUT="$HZ_NODE" SH); eq "bandeira off: o veredito é o do Hetzner (host vazio) e o 16 nem é perguntado" "$r $(norc) $(nhzo)" "v=node eff=4 host= 0 1"
reset; flag_on; r=$(FAKE_ORACLE_OUT="$OR_NODE" FAKE_HZORACLE_OUT="$HZ_NODE" SH); eq "bandeira on e o 16 diz node: veredito node, effective 2, host mini16 — e o Hetzner NÃO é consultado" "$r $(norc) $(nhzo)" "v=node eff=2 host=mini16 1 0"
reset; flag_on; r=$(FAKE_ORACLE_OUT='{"verdict":"local","reason":"sem_vaga"}' FAKE_ORACLE_RC=1 FAKE_HZORACLE_OUT="$HZ_NODE" SH); eq "bandeira on e o 16 sem vaga: cai no Hetzner (effective 4, host vazio)" "$r $(norc) $(nhzo)" "v=node eff=4 host= 1 1"
reset; flag_on; r=$(FAKE_ORACLE_OUT='nao json' FAKE_HZORACLE_OUT="$HZ_NODE" SH); eq "bandeira on e o 16 ilegível: cai no Hetzner" "$r" "v=node eff=4 host="
reset; flag_on; r=$(FAKE_ORACLE_OUT="$OR_NODE" FAKE_HZORACLE_OUT='{"verdict":"local"}' FAKE_HZORACLE_RC=1 SH); eq "o 16 diz node: o 'local' do Hetzner não conta" "$r" "v=node eff=2 host=mini16"
reset; flag_on; r=$(HV "PILOT_NODE_FIRST=shadow; _pilot_node_first_shadow story-1 gastown.dog 0 ''; echo \"v=\$_PNF_VERDICT host=\$_PNF_HOST\"" | tail -1); eq "modo shadow: o 16 nunca é perguntado e não há veredito" "$r $(norc)" "v= host= 0"
reset; flag_on; r=$(FAKE_ORACLE_OUT="$OR_NODE" HV "PILOT_NODE_FIRST=on; _pilot_node_first_shadow story-1 gastown.dog 0 'node:never'; echo \"v=\$_PNF_VERDICT host=\$_PNF_HOST\"" | tail -1); eq "bead com veto (node:never): local, o 16 NÃO é perguntado" "$r $(norc)" "v=local host= 0"
# ---- o braço do dog em dispatch_one (o trecho REAL, extraído do dispatcher): a prova passa pelo ramo que lê _PNF_RESULT e _PNF_HOST, não só pelas funções soltas
ARM_SRC="$(awk '/^  _PNF_RESULT=""; _PNF_ALIAS=""$/{f=1} f{print} f&&/^  fi$/{exit}' "$DISPATCHER")"
[ -n "$ARM_SRC" ] || { echo "FATAL: o braço do nó primeiro não está em dispatch_one" >&2; exit 2; }
AR() { HV "dispatch_one() { $ARM_SRC"$'\n'"  return 0; }; DRY_RUN=0; PILOT_NODE_FIRST=on; STORY_ID=story-1; STORY_BEAD_CITY=/x/city; STORY_TITLE=Titulo; _PNF_VERDICT=node; _PNF_EFFECTIVE=2; _PNF_HOST=\"${PRE_HOST-}\"; dispatch_one; echo \"ret=\$? res=\$_PNF_RESULT alias=\${_PNF_ALIAS:-} dr=\${DISPATCH_RESULT:-}\"" | tail -1; }
HZ2='{"verdict":"node","effective":2,"free":2}'
S16FULL="$(sessions_json '[{"alias":"dog-remote-mini16-1","template":"dog-remote-mini16","state":"active"},{"alias":"dog-remote-mini16-2","template":"dog-remote-mini16","state":"active"}]')"
reset; r=$(PRE_HOST=mini16 FAKE_HZORACLE_OUT="$HZ2" AR); eq "braço: o 16 leva a bead (dog-remote-mini16-1) e o Hetzner nem é consultado" "$r $(nhzo)" "ret=0 res=node alias=dog-remote-mini16-1 dr= 0"
reset; export FAKE_SESSIONS="$S16FULL"; r=$(PRE_HOST=mini16 FAKE_HZORACLE_OUT="$HZ2" AR); eq "braço: o 16 escolhido sem alias livre → o Hetzner leva a bead (2ª chance, dog-remote-1)" "$r $(nhzo)" "ret=0 res=node alias=dog-remote-1 dr= 1"
reset; export FAKE_SESSIONS="$S16FULL"; r=$(PRE_HOST=mini16 FAKE_HZORACLE_OUT='{"verdict":"local","reason":"sem_vaga"}' FAKE_HZORACLE_RC=1 AR); eq "braço: o 16 cheio e o Hetzner sem vaga: res=mini e nada escrito na bead" "$r $(nhzo) $(nupd)" "ret=0 res=mini alias= dr= 1 0"
reset; r=$(PRE_HOST=mini16 FAKE_GC_NEW_RC=1 FAKE_BD_SHOW_FAIL=1 FAKE_HZORACLE_OUT="$HZ2" AR); eq "braço: a sessão do 16 não abre e o desfazer não se confirma (stuck): aborta e o Hetzner NÃO é consultado por cima" "$r $(nhzo)" "ret=1 res=stuck alias=dog-remote-mini16-1 dr=node_rollback_unconfirmed 0"
reset; export FAKE_SESSIONS="$(sessions_json '[{"alias":"dog-remote-1","template":"dog-remote","state":"active"},{"alias":"dog-remote-2","template":"dog-remote","state":"active"}]')"; r=$(PRE_HOST= FAKE_HZORACLE_OUT="$HZ2" AR); eq "braço: veredito do Hetzner sem alias livre: res=mini e o oráculo NÃO é perguntado de novo (a 2ª chance é só de quem foi ao 16)" "$r $(nhzo)" "ret=0 res=mini alias= dr= 0"

echo; echo "=== F. o resfriamento ==="
CS() { H _pilot_mini16_cool_set "$1"; }
reset; r=$(CS 60); eq "cool_set 60 grava o arquivo (rc 0)" "$r $([ -s "$COOL" ] && echo gravou)" "rc=0 gravou"
v=$(cat "$COOL"); now=$(date +%s); [ "$v" -ge $((now + 55)) ] && [ "$v" -le $((now + 65)) ] && ok "o fim é agora + 60" || fail "valor: $v (agora $now)"
r=$(H _pilot_mini16_cooling); eq "cooling logo depois: esfriando (0)" "$r" "rc=0"
reset; echo $(( $(date +%s) + 3000 )) > "$COOL"; before=$(cat "$COOL"); r=$(CS 60); eq "nunca ENCURTA um resfriamento que já vale mais (rc 0, arquivo igual)" "$r $([ "$(cat "$COOL")" = "$before" ] && echo igual)" "rc=0 igual"
reset; r=$(CS 0); eq "0 s desliga (rc 0, nada gravado)" "$r $([ -e "$COOL" ] && echo gravou || echo nada)" "rc=0 nada"
for bad in "" abc -5 1.5 "12 "; do reset; r=$(CS "$bad"); eq "cool_set '$bad' (ilegível): 1, nada gravado" "$r $([ -e "$COOL" ] && echo gravou || echo nada)" "rc=1 nada"; done
reset; r=$(H _pilot_mini16_cooling); eq "sem arquivo: não esfria (1)" "$r" "rc=1"
reset; echo $(( $(date +%s) - 1 )) > "$COOL"; r=$(H _pilot_mini16_cooling); eq "arquivo vencido: não esfria (1)" "$r" "rc=1"
reset; : > "$COOL"; r=$(H _pilot_mini16_cooling); eq "arquivo vazio: esfria (0) COM aviso — o inerte" "$r $(grep -c 'não tem um inteiro legível' "$T/err")" "rc=0 1"
reset; echo 1234567890123 > "$COOL"; r=$(H _pilot_mini16_cooling); eq "inteiro de 13 dígitos (não vem da vigia): esfria (0)" "$r" "rc=0"
# gate-fix 1: «não sei» nunca lê como «nunca esfriou»: o link quebrado e o fim a mais de 1 dia à frente esfriam COM aviso (o 16 fica fora e o log diz o que apagar); um fim abaixo desse limiar esfria em silêncio
reset; ln -s "$T/alvo-que-nao-existe" "$COOL"; r=$(H _pilot_mini16_cooling); eq "link quebrado no lugar do arquivo: esfria (0) COM aviso" "$r $(grep -c 'não consigo consultar' "$T/err")" "rc=0 1"; rm -f "$COOL"
reset; echo $(( $(date +%s) + 200000 )) > "$COOL"; r=$(H _pilot_mini16_cooling); eq "fim a mais de 1 dia à frente (a vigia grava agora + 30 min por padrão): esfria (0) COM aviso" "$r $(grep -c 'mais de 1 dia' "$T/err")" "rc=0 1"
reset; echo $(( $(date +%s) + 3000 )) > "$COOL"; r=$(H _pilot_mini16_cooling); eq "fim a 50 min (abaixo do limiar de 1 dia): esfria (0) SEM aviso" "$r $(wc -c < "$T/err" | tr -d ' ')" "rc=0 0"
reset; r=$(CS abc); eq "cool_set 'abc': 1 COM aviso (a promessa do comentário da função)" "$r $(grep -c 'não é um inteiro' "$T/err")" "rc=1 1"
reset; r=$(CS 1234567890); eq "cool_set com 10 dígitos (PILOT_MINI16_COOL_SECS passa pela sanitização do chamador): 1, nada gravado, COM aviso" "$r $([ -e "$COOL" ] && echo gravou || echo nada) $(grep -c 'mais de 9 dígitos' "$T/err")" "rc=1 nada 1"
reset; r=$(CS ""); eq "cool_set vazio: 1 em silêncio" "$r $(wc -c < "$T/err" | tr -d ' ')" "rc=1 0"

echo; echo "=== G. as constantes e a fiação no arquivo ==="
PILOT="$DISPATCHER"
grep -q 'test("^(wa|ps)-worker-remote(-mbp|-mini16)?-\[0-9\]+\$")' "$PILOT" && ok "a vigia do failed-create reconhece o alias -mini16-N" || fail "regex da vigia sem mini16"
grep -q 'wa-worker-remote-mini16-\*)' "$PILOT" && ok "o failed-create esfria a rota do 16" || fail "sem o resfriamento do 16 no failed-create"
n_open=$(grep -c 'wa-worker-remote-mini16-\[1-3\]' "$PILOT"); [ "${n_open:-0}" -ge 2 ] && ok "os padrões de alias do 16 (abrir e desfazer: $n_open) vão até 3" || fail "padrões de alias do 16: $n_open"
grep -q 'pilot-remote-mini16.on' "$PILOT" && ok "a bandeira é .gc/pilot-remote-mini16.on" || fail "bandeira"

echo "---"; echo "$PASS/$((PASS+FAIL)) ok"
[ "$FAIL" -eq 0 ] || { echo "SELFTEST FALHOU ($FAIL)"; exit 1; }
[ -z "${MINI16_NODE_SELFTEST_FILE:-}" ] || exit 0
[ -z "${MINI16_NODE_SKIP_MUTANTS:-}" ] || { echo "SELFTEST OK (sem os mutantes: MINI16_NODE_SKIP_MUTANTS)"; exit 0; }

# ---- H. mutantes
echo; echo "=== H. mutantes: cada quebra tem de derrubar este selftest ==="
MUTDIR="$T/mut"; mkdir -p "$MUTDIR"
mutate() { # mutate <nome> <trecho original (1ª ocorrência única)> <trecho novo>
  local name="$1" old="$2" new="$3"
  python3 -I - "$DISPATCHER" "$MUTDIR/$name.sh" "$old" "$new" <<'PYEOF' || { fail "mutante $name: o trecho original não existe (o Pilot mudou? atualize o mutante)"; return; }
import sys
src = open(sys.argv[1], encoding="utf-8").read()
old, new = sys.argv[3], sys.argv[4]
if src.count(old) != 1:
    sys.exit(1)
open(sys.argv[2], "w", encoding="utf-8").write(src.replace(old, new))
PYEOF
  if MINI16_NODE_SELFTEST_FILE="$MUTDIR/$name.sh" bash "$SELF" >/dev/null 2>&1; then fail "mutante $name SOBREVIVEU"; else ok "mutante $name morreu"; fi
}
mutate flag-ausente-liga      '    off) return 1 ;;
  esac
  if [ "${_PM16_FLAG_WARNED:-0}" != 1 ]' '    off) return 0 ;;
  esac
  if [ "${_PM16_FLAG_WARNED:-0}" != 1 ]'
mutate flag-ilegivel-liga     'if [ "${_PM16_FLAG_WARNED:-0}" != 1 ]; then _PM16_FLAG_WARNED=1; warn "ga-svly3kb.2.2.2: a bandeira do mini 16 NÃO se lê (${PILOT_MINI16_FLAG_FILE:-$GC_CITY/.gc/pilot-remote-mini16.on}) — o 16 fica FORA e a cadeia segue para o Hetzner"; fi
  return 1' 'if [ "${_PM16_FLAG_WARNED:-0}" != 1 ]; then _PM16_FLAG_WARNED=1; warn "a bandeira do mini 16 NÃO se lê"; fi
  return 0'
mutate pasta-ilegivel-off     'if [ -z "$_d" ] || [ ! -d "$_d" ] || [ ! -x "$_d" ]; then printf '"'"'unreadable'"'"'; return 0; fi' 'if [ -z "$_d" ] || [ ! -d "$_d" ] || [ ! -x "$_d" ]; then printf '"'"'off'"'"'; return 0; fi'
mutate link-quebrado-off      'if [ -L "$_f" ] && [ ! -e "$_f" ]; then printf '"'"'unreadable'"'"'; return 0; fi' 'if [ -L "$_f" ] && [ ! -e "$_f" ]; then printf '"'"'off'"'"'; return 0; fi'
mutate rc10-escreve-2         '    *) return 1 ;;
  esac
  # o apply só escreveu (dono + marca); a sessão do alias é do gancho: 0 aberta e avisada · 1 desfeito e confirmado (segue o Hetzner) · 2 segura' '    *) return 2 ;;
  esac
  # o apply só escreveu (dono + marca); a sessão do alias é do gancho: 0 aberta e avisada · 1 desfeito e confirmado (segue o Hetzner) · 2 segura'
mutate rc13-vira-1            '13|124|137|143) warn "mini16-node: $_id — resultado da escrita desconhecido (rc=$_rc); não despacho esta varredura"; _pilot_mini16_node_settle "$_id" "$_store"; return 2 ;;' '13|124|137|143) warn "mini16-node: $_id — resultado da escrita desconhecido (rc=$_rc); não despacho esta varredura"; _pilot_mini16_node_settle "$_id" "$_store"; return 1 ;;'
mutate rc13-sem-desfazer      '13|124|137|143) warn "mini16-node: $_id — resultado da escrita desconhecido (rc=$_rc); não despacho esta varredura"; _pilot_mini16_node_settle "$_id" "$_store"; return 2 ;;' '13|124|137|143) warn "mini16-node: $_id — resultado da escrita desconhecido (rc=$_rc); não despacho esta varredura"; return 2 ;;'
mutate sinal-vira-1           '12[89]|1[3-9][0-9]|2[0-4][0-9]|25[0-5]) warn "mini16-node: $_id — o despachante morreu por sinal (rc=$_rc); a escrita pode ter acontecido; não despacho esta varredura"; _pilot_mini16_node_settle "$_id" "$_store"; return 2 ;;' '12[89]|1[3-9][0-9]|2[0-4][0-9]|25[0-5]) return 1 ;;'
mutate dry-run-escreve        'if [ "${DRY_RUN:-0}" = "1" ]; then
    _out=$(timeout "${PILOT_MINI16_NODE_TIMEOUT:-90}" "$_dir/mini16-node-dispatch.sh" apply "$_id" --store "$_store" --basis "$_basis" --dry-run' 'if [ "${DRY_RUN:-0}" = "9" ]; then
    _out=$(timeout "${PILOT_MINI16_NODE_TIMEOUT:-90}" "$_dir/mini16-node-dispatch.sh" apply "$_id" --store "$_store" --basis "$_basis" --dry-run'
mutate orcamento-ignorado     'if _pilot_slow_spawn_budget_spent; then
    log "  ga-svly3kb.2.2.2: $_id não vai ao 16 agora' 'if false; then
    log "  ga-svly3kb.2.2.2: $_id não vai ao 16 agora'
mutate resfriamento-ignorado  '  if _pilot_mini16_cooling; then
    log "  ga-svly3kb.2.2.2: $_id não vai ao 16 — a rota do 16 está em resfriamento' '  if false; then
    log "  ga-svly3kb.2.2.2: $_id não vai ao 16 — a rota do 16 está em resfriamento'
mutate base-livre-passa       'case "$_basis" in label) ;; *) _basis=any ;; esac' ':'
mutate so-wa-vale             'case "$_id" in wa-*) ;; *) return 1 ;; esac
  case "$_basis" in' 'case "$_id" in *) ;; esac
  case "$_basis" in'
mutate alias-do-hetzner-abre  'wa-worker-remote-mini16-[1-3]) ;;
    *) warn "mini16-node: $_mo_id depois do apply está com dono' 'wa-worker-remote-mini16-[1-3]|wa-worker-remote-[1-9]) ;;
    *) warn "mini16-node: $_mo_id depois do apply está com dono'
mutate alias-ate-4            'wa-worker-remote-mini16-[1-3]) ;;
    *) warn "mini16-node: $_mo_id depois do apply está com dono' 'wa-worker-remote-mini16-[1-4]) ;;
    *) warn "mini16-node: $_mo_id depois do apply está com dono'
mutate marca-ignorada         'if [ "$_PWR_STATUS" != in_progress ] || [ "$_PWR_MARK" != "$_PWR_ALIAS" ]; then
    warn "mini16-node: $_mo_id depois do apply está com marca' 'if false; then
    warn "mini16-node: $_mo_id depois do apply está com marca'
mutate template-do-hetzner    '_pilot_node_remote_open wa-worker-remote-mini16 "$_PWR_ALIAS"' '_pilot_node_remote_open wa-worker-remote "$_PWR_ALIAS"'
mutate decide-sem-o-16        '    _PM16_RC=0
    if [ "$_mode" = label ]' '    _PM16_RC=1
    if false && [ "$_mode" = label ]'
mutate decide-16-rc2-segue    '      2) _PWN_APPLY_RC="${_PM16_APPLY_RC:-13}"; _pilot_node_reserve_set "$_bj" "$_id" "mini16 apply rc=${_PM16_APPLY_RC:-?} (resultado incerto)" 2; return 2 ;;' '      2) : ;;'
mutate decide-16-rc0-segue    '      0) _PWN_APPLY_RC="${_PM16_APPLY_RC:-}"; _pilot_node_reserve_clear "$_id"; return 0 ;;' '      0) : ;;'
mutate decide-16-rc2-sem-rc   '      2) _PWN_APPLY_RC="${_PM16_APPLY_RC:-13}"; _pilot_node_reserve_set' '      2) _pilot_node_reserve_set'
mutate decide-16-rc2-sem-13   '_PWN_APPLY_RC="${_PM16_APPLY_RC:-13}"' '_PWN_APPLY_RC="${_PM16_APPLY_RC:-}"'
mutate decide-16-rc0-sem-rc   '      0) _PWN_APPLY_RC="${_PM16_APPLY_RC:-}"; _pilot_node_reserve_clear' '      0) _pilot_node_reserve_clear'
mutate decide-16-rc0-sem-clear '; _pilot_node_reserve_clear "$_id"; return 0 ;;' '; return 0 ;;'
mutate decide-16-rc-vaza-no-1 '    case "$_PM16_RC" in
      0) _PWN_APPLY_RC=' '    _PWN_APPLY_RC="${_PM16_APPLY_RC:-}"
    case "$_PM16_RC" in
      0) _PWN_APPLY_RC='
mutate decide-shadow-chama    'if [ "$_mode" != shadow ] && { [ -e "${PILOT_MINI16_FLAG_FILE' 'if true && { [ -e "${PILOT_MINI16_FLAG_FILE'
mutate dog-aceita-sem-effective '    '"''"'|:*|*:|*[!0-9:]*|0*|*:0*) warn "mini16-node: o oráculo do 16 disse node sem effective/free' '    '"''"'|NUNCA) warn "mini16-node: o oráculo do 16 disse node sem effective/free'
mutate dog-aceita-outro-template '  [ "$_tpl" = dog-remote-mini16 ] || {' '  true || {'
mutate dog-aceita-rc-errado   '    node:0) ;;
    local:1)' '    node:0|node:1) ;;
    local:1)'
mutate dog-local-vira-node    '    local:1) log "  node-first (on): o 16 não serve' '    local:1) _PM16_DOG_OUT="$_out"; return 0; log "  node-first (on): o 16 não serve'
mutate pick-ignora-host       '  [ "${_PNF_HOST:-}" != mini16 ] || _pk_tpl="dog-remote-mini16"' '  :'
mutate dispatch-ignora-host   '  [ "${_PNF_HOST:-}" != mini16 ] || _nd_tpl="dog-remote-mini16"' '  :'
mutate retry-sem-oraculo      '  if [ "$_hr_v:$_hr_rc" != "node:0" ]; then' '  if false; then'
mutate retry-mantem-host      '  _PNF_HOST=""
  _pilot_node_first_dispatch "$1" "$2" "$3" "$_hr_eff"' '  _pilot_node_first_dispatch "$1" "$2" "$3" "$_hr_eff"'
mutate sombra-16-nao-vence    '_nf_v="node"; _nf_rc=0; _nf_out="$_PM16_DOG_OUT"; _nf_eff="$_PM16_DOG_EFF"; _nf_why="mini16"; _PNF_HOST="mini16"' '_nf_v="node"; _nf_rc=0; _nf_out="$_PM16_DOG_OUT"; _nf_eff="$_PM16_DOG_EFF"; _nf_why="mini16"'
mutate sombra-so-on           'if [ -z "$_nf_v" ] && [ "$PILOT_NODE_FIRST" = "on" ] && { [ -e' 'if [ -z "$_nf_v" ] && { [ -e'
mutate braco-retry-nao-chamado '    if [ "${_PNF_HOST:-}" = "mini16" ] && [ "$_PNF_RESULT" = "mini" ]; then' '    if false; then'
mutate braco-retry-sem-host   '[ "${_PNF_HOST:-}" = "mini16" ] && [ "$_PNF_RESULT" = "mini" ]; then' '[ "$_PNF_RESULT" = "mini" ]; then'
mutate braco-retry-em-stuck   '[ "${_PNF_HOST:-}" = "mini16" ] && [ "$_PNF_RESULT" = "mini" ]; then' '[ "${_PNF_HOST:-}" = "mini16" ] && [ "$_PNF_RESULT" != "node" ]; then'
mutate cool-encurta           '  _until=$((_now + 10#$_s))
  if [ -e "$_file" ]; then { IFS= read -r _cur < "$_file"; } 2>/dev/null || true; fi
  case "$_cur" in '"''"'|*[!0-9]*) ;; *) if [ "${#_cur}" -le 12 ] && [ "$((10#$_cur))" -ge "$_until" ]; then return 0; fi ;; esac' '  _until=$((_now + 10#$_s))
  if [ -e "$_file" ]; then { IFS= read -r _cur < "$_file"; } 2>/dev/null || true; fi
  case "$_cur" in '"''"'|*[!0-9]*) ;; *) if false; then return 0; fi ;; esac'
mutate cool-ilegivel-livre    '    if [ "${_PM16C_WARNED:-0}" != 1 ]; then _PM16C_WARNED=1; warn "ga-svly3kb.2.2.2: $_c_file existe e não tem um inteiro legível — não sei se a rota do 16 está esfriando; o 16 fica FORA até apagar esse arquivo"; fi
    return 0' '    if [ "${_PM16C_WARNED:-0}" != 1 ]; then _PM16C_WARNED=1; warn "ga-svly3kb.2.2.2: $_c_file existe e não tem um inteiro legível — não sei se a rota do 16 está esfriando; o 16 fica FORA até apagar esse arquivo"; fi
    return 1'
mutate cool-sempre-livre      'o 16 fica FORA; se o valor está errado, apague o arquivo"
  fi
  [ "$((10#$_c_until))" -gt "$_c_now" ]
}' 'o 16 fica FORA; se o valor está errado, apague o arquivo"
  fi
  return 1
}'
mutate sonda-so-no-sem-16     '      _rc=0
      timeout "${PILOT_MINI16_NODE_TIMEOUT:-90}" "$_dir/mini16-node-dispatch.sh" apply "$_id" --basis "$_basis" --dry-run >/dev/null 2>&1 || _rc=$?' '      _rc=1'
mutate sonda-so-no-16-sempre  '  if [ "$_rc" != 0 ] && { [ -e "${PILOT_MINI16_FLAG_FILE' '  if true && { [ -e "${PILOT_MINI16_FLAG_FILE'
mutate sonda-so-no-flag-off   'pilot-remote-mini16.on}" ]; } && _pilot_mini16_flag_on && ! _pilot_mini16_cooling && ! _pilot_slow_spawn_budget_spent; then
    _dir="${PILOT_MINI16_NODE_SCRIPTS' 'pilot-remote-mini16.on}" ]; } || true; then
    _dir="${PILOT_MINI16_NODE_SCRIPTS'
mutate sonda-sem-resfriamento '&& _pilot_mini16_flag_on && ! _pilot_mini16_cooling && ! _pilot_slow_spawn_budget_spent; then' '&& _pilot_mini16_flag_on && ! _pilot_slow_spawn_budget_spent; then'
mutate sonda-sem-orcamento    '&& _pilot_mini16_flag_on && ! _pilot_mini16_cooling && ! _pilot_slow_spawn_budget_spent; then' '&& _pilot_mini16_flag_on && ! _pilot_mini16_cooling; then'
mutate cooling-link-livre     'if [ -L "$_c_file" ] || { [ -d "${_c_file%/*}" ]' 'if false || { [ -d "${_c_file%/*}" ]'
mutate cooling-sem-aviso-dia  '-gt $((_c_now + 86400)) ] && [ "${_PM16C_WARNED:-0}" != 1 ]; then' '-gt $((_c_now + 86400000000)) ] && [ "${_PM16C_WARNED:-0}" != 1 ]; then'
mutate cool-set-mudo-inteiro  'warn "ga-svly3kb.2.2.2: o tempo de resfriamento '"'"'$_s'"'"' não é um inteiro — a rota do 16 NÃO foi esfriada"; return 1 ;; esac' 'return 1 ;; esac'
mutate cool-set-mudo-digitos  '[ "${#_s}" -le 9 ] || { warn "ga-svly3kb.2.2.2: o tempo de resfriamento '"'"'$_s'"'"' tem mais de 9 dígitos — a rota do 16 NÃO foi esfriada"; return 1; }' '[ "${#_s}" -le 9 ] || return 1'
mutate failed-create-sem-mini16 'test("^(wa|ps)-worker-remote(-mbp|-mini16)?-[0-9]+$")' 'test("^(wa|ps)-worker-remote(-mbp)?-[0-9]+$")'
mutate failed-create-nao-esfria '    wa-worker-remote-mini16-*)' '    wa-worker-remote-mini16-NUNCA-*)'
echo "---"; echo "$PASS/$((PASS+FAIL)) ok (com os mutantes)"
[ "$FAIL" -eq 0 ] && echo "SELFTEST OK" || { echo "SELFTEST FALHOU ($FAIL)"; exit 1; }
