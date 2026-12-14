#!/usr/bin/env bash
# gate-auto-unblock-triagem.selftest.sh — o BUG da ga-eoic236, reproduzido (teste travado por repro-lock).
#
# O bug: trava técnica (gate:needs-human:technical, disjuntor de 3 tentativas) caía em R5, que só COMENTAVA
# «Escalando ao Mayor», de novo a cada 6 h (até 11x por bead), e ninguém agia: 768 mails «Decisão pendente»
# sem leitor. R5 não produzia TRABALHO que um dog pudesse pegar (o probe do pool exclui bead com
# gate:needs-human* / next-action:*, então a bead travada não pode ser a própria unidade de trabalho).
# O esperado: R5 abre UMA bead de triagem roteada ao pool dog (gc.routed_to=gastown.dog), avisa a bead
# travada UMA vez apontando para ela, e não reescala ao Mayor enquanto a triagem estiver aberta.
#
# Hermético: bd/git são shims dirigidos por fixture; nenhum bead real é lido ou mutado.
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SCRIPT="$HERE/gate-auto-unblock.sh"
PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); printf '   ✓ %s\n' "$1"; }
bad() { FAIL=$((FAIL+1)); printf '   ✗ %s\n     %s\n' "$1" "${2:-}"; }

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

BIN="$TMP/bin"; mkdir -p "$BIN"
. "$HERE/selftest-sandbox-path.lib.sh" || { echo "FATAL: cannot source $HERE/selftest-sandbox-path.lib.sh" >&2; exit 2; }
sandbox_path_init "$TMP" jq flock || exit 2
export PATH="$SANDBOX_PATH"

# bd falso: `bd -C <rig> <subcmd> ...` (subcomando SEMPRE em $3). list devolve list.json (a lista inteira da
# loja, que também serve de «triagens abertas» quando a fixture põe uma lá); create grava o argv e imprime o id.
cat > "$BIN/bd" <<'SH'
#!/usr/bin/env bash
FX="${FX_DIR:?}"
case "${3:-}" in
  list)    cat "$FX/list.json" 2>/dev/null || echo '[]'; exit 0 ;;
  show)
    for a in "$@"; do [ "$a" = "--include-comments" ] && { cat "$FX/show.${4:-}.full.json"; exit 0; }; done
    cat "$FX/show.${4:-}.json"; exit 0 ;;
  label)   [ "${4:-}" = "remove" ] && printf '%s %s\n' "${5:-}" "${6:-}" >> "$FX/removed.log"; exit 0 ;;
  comment) printf '%s\t%s\n' "${4:-}" "${@: -1}" >> "$FX/comments.log"; exit 0 ;;
  create)  [ -f "$FX/create_fail" ] && exit 1
           N="$(( $(cat "$FX/n_created" 2>/dev/null || echo 0) + 1 ))"; echo "$N" > "$FX/n_created"
           printf '%s\n' "$*" >> "$FX/created.log"; echo "ga-tri$N"; exit 0 ;;
esac
exit 0
SH
printf '#!/usr/bin/env bash\nexit 0\n' > "$BIN/git"
chmod +x "$BIN/bd" "$BIN/git"

# setup <id> <labels-json> [extra-list-json-items]
setup() {
  FX="$TMP/fx.$1"; rm -rf "$FX"; mkdir -p "$FX"; export FX_DIR="$FX"
  printf '[{"id":"%s","status":"open","labels":%s,"comments_omitted":true}]\n' "$1" "$2" > "$FX/show.$1.json"
  printf '[{"id":"%s","status":"open","labels":%s,"comments":[]}]\n' "$1" "$2" > "$FX/show.$1.full.json"
  printf '[{"id":"%s","status":"open","labels":%s}%s]\n' "$1" "$2" "${3:-}" > "$FX/list.json"
  : > "$FX/removed.log"; : > "$FX/comments.log"; : > "$FX/created.log"
}
run() {
  rm -rf "$TMP/.gc/runtime/gate-auto-unblock-r5-alerted"   # cada caso começa sem carimbo de cooldown
  GC_CITY_PATH="$TMP" WA_RIG="$TMP/none-wa" PS_RIG="$TMP/none-ps" \
  GATE_AUTO_UNBLOCK_LOG="$TMP/log" GATE_AUTO_UNBLOCK_LOCK="$TMP/gate-auto-unblock.lock" \
  BD=bd GIT=git bash "$SCRIPT" 2>&1
}

echo "gate-auto-unblock triagem técnica (ga-eoic236) selftest"

# ── 1. a trava técnica de 3 tentativas vira trabalho de dog, não 11 comentários ao Mayor ──
setup ga-tec '["gate:needs-human:technical","gate:fix-attempt:3","story:approved"]'
OUT="$(run)"
CREATED="$(cat "$FX/created.log")"; COMMENTS="$(cut -f2 "$FX/comments.log")"
# here-string, não «printf | grep -q»: sob pipefail o grep -q que sai no 1º match faz o printf levar SIGPIPE (rc 141) e a asserção oscila (ga-eoic236)
N_CREATED="$(cat "$FX/n_created" 2>/dev/null || echo 0)"
if [ "$N_CREATED" -eq 1 ] && grep -q 'gc.routed_to' <<<"$CREATED" \
   && grep -q 'gastown.dog' <<<"$CREATED" && grep -q 'ga-tec' <<<"$CREATED"; then
  ok "R5 técnico sem dono: abre UMA bead de triagem roteada a gastown.dog, ligada à bead travada"
else
  bad "R5 técnico sem dono: deveria abrir UMA triagem (gc.routed_to=gastown.dog, alvo ga-tec); só comentava ao Mayor" "created=[$CREATED] out=$OUT"
fi
if grep -q 'ga-tri1' <<<"$COMMENTS" && ! grep -q 'Escalando ao Mayor' <<<"$COMMENTS"; then
  ok "R5 técnico sem dono: a bead travada recebe UM aviso apontando a triagem, sem «Escalando ao Mayor»"
else
  bad "R5 técnico sem dono: o comentário deveria apontar a triagem ga-tri1 e NÃO escalar ao Mayor" "comments=[$COMMENTS]"
fi

# ── 2. triagem já aberta para o alvo: nada de nova triagem nem de Mayor, mesmo com o cooldown vencido ──
OPEN='{"id":"ga-tri9","status":"open","labels":["triagem-tecnica"],"metadata":{"triagem.alvo":"ga-tec","gc.routed_to":"gastown.dog"}}'
setup ga-tec '["gate:needs-human:technical","gate:fix-attempt:3","story:approved"]' ",$OPEN"
OUT="$(run)"
CREATED="$(cat "$FX/created.log")"; COMMENTS="$(cut -f2 "$FX/comments.log")"
if [ -z "$CREATED" ] && ! grep -q 'Escalando ao Mayor' <<<"$COMMENTS"; then
  ok "triagem já aberta para o alvo: não abre outra e não reescala ao Mayor"
else
  bad "triagem já aberta (ga-tri9) para ga-tec: deveria ficar quieto (idempotente), não criar outra nem reescalar" "created=[$CREATED] comments=[$COMMENTS]"
fi

echo "──"; echo "passou: $PASS  falhou: $FAIL"
[ "$FAIL" -eq 0 ]
