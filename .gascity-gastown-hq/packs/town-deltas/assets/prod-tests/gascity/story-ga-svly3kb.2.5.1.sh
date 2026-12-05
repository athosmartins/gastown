#!/usr/bin/env bash
# prod-tests/gascity/story-ga-svly3kb.2.5.1.sh — prod test da ga-svly3kb.2.5.1: a rodada noturna dos selftests do hq no mini 64 não copia mais o repositório inteiro a cada noite
# (a cópia estourava 900 s de madrugada: `clone-falhou` em 05/12 04:07); lê os objetos de uma cópia persistente atualizada só pelo delta.
#
# Contents
#   O que verifica · O que não verifica · Por que é seguro rodar · O que é aviso e não falha
#
# O QUE VERIFICA (nos arquivos IMPLANTADOS, não numa cópia): o motor, o wrapper e os três selftests existem e parseiam; eles passam contra a árvore viva, em paralelo:
#   o que reproduz o defeito (a árvore da rodada sem objeto próprio; a segunda rodada não clona o repositório de novo), o das garantias da cópia persistente (isolação, cópia quebrada,
#   repositório de produção fora do ar, `semear`) e a seção S4c do selftest do motor (a árvore emprestando objetos de fora do scratch, a semeadura e o clone da árvore que falham); e a
#   disposição da cópia viva, se já existe.
# O QUE NÃO VERIFICA — e não diz que verifica: o selftest do motor INTEIRO (326 verificações, ~9 min no mini sob carga: estouraria o prazo de um prod test; só a seção S4c roda aqui, e uma
#   passada filtrada não prova o arquivo todo) e que a PRÓXIMA rodada noturna passa. A aceitação da bead é a da ga-svly3kb.2.5 (3 rodadas noturnas seguidas sem clone-falhou, lidas no
#   `clone_s` e no desfecho do resumo); este teste só prova o mecanismo, com um repositório de mentira. O tempo da semeadura real depende da carga do mini e não é medido aqui.
# POR QUE É SEGURO RODAR: os selftests usam repositórios e estados temporários. A única escrita viva é a semeadura da cópia persistente em <cidade>/.gc/hq-selftests-mini64/repo-cache.git
#   (o estado do próprio motor, fora do scratch), em segundo plano, sob taskpolicy -b, atrás da trava do motor e do piso de disco do motor; ela nunca roda selftest nem toca o `~/gt`.
# O QUE É AVISO E NÃO FALHA: a semeadura que não pôde ser disparada aqui (sem taskpolicy, trava ocupada por uma rodada viva): a primeira rodada noturna semeia sozinha, com prazo de 3600 s.
#
# Chamado por run.sh depois do deploy (STORY_ID=ga-svly3kb.2.5.1). Sai 0 se passar.
set -uo pipefail

CITY="${GC_CITY_PATH:-/Users/athos/gt/.gascity-gastown-hq}"
M64="$CITY/scripts/mini64"
BASH32=/bin/bash
TMPS=()
cleanup() { local d; for d in "${TMPS[@]+"${TMPS[@]}"}"; do [[ -n "$d" && -d "$d" ]] && { find "$d" -mindepth 1 -delete 2>/dev/null; rmdir "$d" 2>/dev/null; }; done; }
trap cleanup EXIT
log()  { echo "[prod-test:gascity ga-svly3kb.2.5.1] $*"; }
warn() { echo "[prod-test:gascity ga-svly3kb.2.5.1] AVISO: $*"; }
fail() { echo "[prod-test:gascity ga-svly3kb.2.5.1] FAIL: $*" >&2; exit 1; }
[[ -x "$BASH32" ]] || fail "$BASH32 não executa — não dá para checar a sintaxe no interpretador de verdade"

ENGINE="$M64/hq-selftests-64.py"; WRAP="$M64/hq-selftests-64.sh"
T_CLONE="$M64/hq-selftests-64-clone.selftest.sh"; T_CACHE="$M64/hq-selftests-64-cache.selftest.sh"; T_ENGINE="$M64/hq-selftests-64.selftest.sh"
for f in "$ENGINE" "$WRAP" "$T_CLONE" "$T_CACHE" "$T_ENGINE"; do [[ -f "$f" ]] || fail "arquivo implantado ausente: $f"; done
python3 -I -c 'import ast,sys; ast.parse(open(sys.argv[1]).read())' "$ENGINE" || fail "o motor não parseia no python3"
for f in "$WRAP" "$T_CLONE" "$T_CACHE" "$T_ENGINE"; do "$BASH32" -n "$f" || fail "$f não parseia sob $BASH32"; done
grep -q 'def preparar_cache' "$ENGINE" && grep -q 'clone", "--shared"' "$ENGINE" || fail "o motor implantado não tem a cópia persistente (preparar_cache / clone --shared)"
log "motor, wrapper e três selftests implantados: parseiam; o motor tem a cópia persistente ✓"

# ── os três selftests contra a árvore viva, em paralelo ───────────────────────────────────────────────────────────────────────────────────────────────
OUTD="$(mktemp -d "${TMPDIR:-/tmp}/svly3kb-prod.XXXXXX")"; TMPS+=("$OUTD")
declare -a NAMES=() PIDS=() MINS=()
start() { # <rótulo> <mínimo de verificações ok> <comando...>
  local label="$1" min="$2"; shift 2
  NAMES+=("$label"); MINS+=("$min"); local n="${#NAMES[@]}"
  ( timeout 900 "$@" > "$OUTD/$n.out" 2>&1; echo $? > "$OUTD/$n.rc" ) &
  PIDS+=("$!")
}
start "reprodução do defeito (hq-selftests-64-clone)"       9   "$BASH32" "$T_CLONE"
start "garantias da cópia persistente (hq-selftests-64-cache)" 30 "$BASH32" "$T_CACHE"
start "motor, seção S4c (a árvore, a cópia, os desfechos de clone)" 25 env HQ64_SECOES=S4c "$BASH32" "$T_ENGINE"
for p in "${PIDS[@]}"; do wait "$p" 2>/dev/null; done
for i in "${!NAMES[@]}"; do
  n=$((i + 1)); rc="$(cat "$OUTD/$n.rc" 2>/dev/null || echo '?')"
  [[ "$rc" == 0 ]] || { tail -25 "$OUTD/$n.out" >&2; fail "${NAMES[$i]}: saiu rc=$rc contra a árvore viva"; }
  # a linha final é "N ok, M FAIL" nos selftests novos e "== N ok, M BAD" no do motor
  line="$(grep -E '^(== )?[0-9]+ ok, [0-9]+ (FAIL|BAD)$' "$OUTD/$n.out" | tail -1)"
  [[ -n "$line" ]] || { tail -10 "$OUTD/$n.out" >&2; fail "${NAMES[$i]}: sem a linha final 'N ok, 0 FAIL' (ou '== N ok, 0 BAD')"; }
  okn="${line#== }"; okn="${okn%% ok,*}"; failn="${line##*, }"; failn="${failn%% *}"
  [[ "$failn" == 0 && "$okn" -ge "${MINS[$i]}" ]] || fail "${NAMES[$i]}: '$line' (esperado 0 FAIL e pelo menos ${MINS[$i]} verificações)"
  log "${NAMES[$i]}: $line ✓"
done

# ── a cópia viva: se não existe, dispara a semeadura em segundo plano (a primeira noite então só leva o delta) ───────────────────────────────────────────────
STATE="${HQ64_STATE:-$CITY/.gc/hq-selftests-mini64}"
if [[ -f "$STATE/repo-cache.git/HEAD" ]]; then
  log "a cópia persistente viva já existe ($STATE/repo-cache.git): a próxima rodada leva só o delta ✓"
elif [[ -x /usr/sbin/taskpolicy ]]; then
  SEM_LOG="$CITY/.gc/logs/hq-selftests-mini64-semear.out"
  mkdir -p "$CITY/.gc/logs" 2>/dev/null
  nohup /usr/sbin/taskpolicy -b python3 "$ENGINE" semear > "$SEM_LOG" 2>&1 < /dev/null &
  log "a cópia persistente viva ainda não existe: semeadura disparada em segundo plano (pid $!, log $SEM_LOG); sem ela a primeira rodada noturna semeia sozinha (prazo 3600 s)"
else
  warn "sem taskpolicy executável aqui: não disparei a semeadura da cópia viva; a primeira rodada noturna semeia sozinha (prazo 3600 s)"
fi

log "PASS"
exit 0
