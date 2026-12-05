#!/usr/bin/env bash
# prod-tests/gascity/story-ga-9m8pn3b.3.sh — prod test da ga-9m8pn3b.3: os scripts do HQ que leem session_key/resume_* de `gc session list --json`
# forçam a leitura direta (GC_NO_API=1) e tratam o campo AUSENTE como "não sei", antes da troca para o engine com #8712/#8713.
#
# Contents
#   O que verifica · O que não verifica · Por que é seguro rodar · O que é aviso e não falha
#
# O QUE VERIFICA (nos arquivos IMPLANTADOS, não numa cópia): os 7 scripts da bead (transcript-reaper.sh, scratchpad-reaper.sh, claude_home_trim.py,
#   ram_owner_lib.py, crew-session-dedup.py, disk-recovery-swap-cut.sh, gc-session-list-cached.sh) existem, parseiam e têm linha de código com GC_NO_API=1 (nos .sh, na linha do
#   `session list`; comentário não conta); os selftests de SEIS deles passam contra a árvore viva (o do swap-cut não: ver abaixo), com os casos novos (leitura direta forçada; linha sem session_key = não sei → nada é
#   apagado, suspenso nem fechado); e UMA leitura viva: `GC_NO_API=1 gc session list --json` ainda devolve linhas com session_key no gc que roda de verdade.
# O QUE NÃO VERIFICA — e não diz que verifica: a bateria inteira do disk-recovery-swap-cut.selftest.sh (10 a 15 min sob carga, medido em 05/12: fora do prazo de um prod test;
#   aqui só se confere o arquivo implantado, a sintaxe e o GC_NO_API nas duas chamadas) e o comportamento do engine NOVO (#8712/#8713) — ele ainda não está
#   instalado. A prova de que sem a variável a linha vem fina está nos fakes dos selftests (gc de mentira que age como a rota da API).
# POR QUE É SEGURO RODAR: os selftests usam stubs e diretórios temporários; a leitura viva é SÓ leitura (`gc session list`). Nada é apagado, suspenso, fechado
#   nem reiniciado.
# O QUE É AVISO E NÃO FALHA: a leitura viva que não responde no prazo (carga alta do mini) — a falta de resposta não diz nada sobre a variável; os scripts
#   abortam sozinhos quando a lista não vem (esse é o desenho).
#
# Chamado por run.sh depois do deploy (STORY_ID=ga-9m8pn3b.3). Sai 0 se passar.
set -uo pipefail

CITY="${GC_CITY_PATH:-/Users/athos/gt/.gascity-gastown-hq}"
SCRIPTS="$CITY/scripts"
BASH32=/bin/bash
TMPS=()
cleanup() { local d; for d in "${TMPS[@]+"${TMPS[@]}"}"; do [[ -n "$d" && -d "$d" ]] && { find "$d" -mindepth 1 -delete 2>/dev/null; rmdir "$d" 2>/dev/null; }; done; }
trap cleanup EXIT
log()  { echo "[prod-test:gascity ga-9m8pn3b.3] $*"; }
warn() { echo "[prod-test:gascity ga-9m8pn3b.3] AVISO: $*"; }
fail() { echo "[prod-test:gascity ga-9m8pn3b.3] FAIL: $*" >&2; exit 1; }
[[ -x "$BASH32" ]] || fail "$BASH32 não executa — não dá para checar a sintaxe no interpretador de verdade"

# ── 1. os 7 arquivos implantados: existem, parseiam, carregam GC_NO_API=1 ─────────────────────────────────────────────────────────────────────────────
SH_FILES=(transcript-reaper.sh scratchpad-reaper.sh disk-recovery-swap-cut.sh gc-session-list-cached.sh)
PY_FILES=(claude_home_trim.py ram_owner_lib.py crew-session-dedup.py)
for f in "${SH_FILES[@]}" "${PY_FILES[@]}"; do [[ -f "$SCRIPTS/$f" ]] || fail "arquivo implantado ausente: $SCRIPTS/$f"; done
for f in "${SH_FILES[@]}"; do "$BASH32" -n "$SCRIPTS/$f" || fail "$f não parseia sob $BASH32"; done
for f in "${PY_FILES[@]}"; do python3 -I -c 'import ast,sys; ast.parse(open(sys.argv[1]).read())' "$SCRIPTS/$f" || fail "$f não parseia no python3"; done
# a chamada do `session list` carrega a variável: contagem por arquivo (o swap-cut e o scratchpad-reaper têm duas chamadas; os demais uma). Só conta linha de CÓDIGO: comentário que cita
# GC_NO_API=1 não é chamada (o revisor do gate tirou a chamada e o teste passava pelo comentário). Nos .sh a variável tem de estar na MESMA linha do `session list`; nos .py a linha
# de código que a passa ao subprocess (a chamada em si, e o que a lista sem session_key faz, quem prova é o selftest do próprio script, rodado abaixo, menos o do swap-cut).
want_calls() { # <arquivo> <mínimo de linhas de código que passam GC_NO_API=1>
  local f="$1" min="$2" n
  case "$f" in
    *.sh) n="$(grep -vE '^[[:space:]]*#' "$SCRIPTS/$f" | grep -E 'GC_NO_API=1' | grep -cE 'session list')" ;;
    *)    n="$(grep -vE '^[[:space:]]*#' "$SCRIPTS/$f" | grep -cE 'GC_NO_API="1"')" ;;
  esac
  [[ "$n" =~ ^[0-9]+$ ]] || fail "$f: não consegui contar as chamadas com GC_NO_API=1"
  [[ "$n" -ge "$min" ]] || fail "$f: esperava >= $min linha(s) de CÓDIGO com GC_NO_API=1, achei $n — a chamada do 'session list' voltaria à rota da API (sem session_key)"
}
want_calls transcript-reaper.sh 1; want_calls scratchpad-reaper.sh 2; want_calls disk-recovery-swap-cut.sh 2; want_calls gc-session-list-cached.sh 1
want_calls claude_home_trim.py 1; want_calls ram_owner_lib.py 1; want_calls crew-session-dedup.py 1
log "7 scripts implantados: parseiam e têm linha de código com GC_NO_API=1 (nos .sh, na linha do session list) ✓"

# ── 2. selftests contra a árvore viva, em paralelo (sob carga o conjunto leva minutos em fila) ─────────────────────────────────────────────────────────
OUTD="$(mktemp -d "${TMPDIR:-/tmp}/9m8pn3b-prod.XXXXXX")"; TMPS+=("$OUTD")
declare -a NAMES=() PIDS=()
start() { # <rótulo> <comando...>
  local label="$1"; shift
  NAMES+=("$label"); ( timeout 600 "$@" > "$OUTD/${#NAMES[@]}.out" 2>&1; echo $? > "$OUTD/${#NAMES[@]}.rc" ) &
  PIDS+=("$!")
}
start "gc-session-list-cached (casos do GC_NO_API)"      "$BASH32" "$SCRIPTS/gc-session-list-cached-swr.selftest.sh"
start "transcript-reaper (lista sem session_key aborta)"  "$BASH32" "$SCRIPTS/transcript-reaper.selftest.sh"
start "scratchpad-reaper (lista sem session_key aborta)"  "$BASH32" "$SCRIPTS/scratchpad-reaper.selftest.sh"
start "claude_home_trim (leitura direta forçada)"         "$BASH32" "$SCRIPTS/claude_home_trim.selftest.sh"
start "ram_owner_lib via ram-owner-sampler"               "$BASH32" "$SCRIPTS/ram-owner-sampler.selftest.sh"
start "crew-session-dedup (pytest)"                       python3 -m pytest -v -p no:cacheprovider "$SCRIPTS/test_crew_session_dedup.py"
for p in "${PIDS[@]}"; do wait "$p" 2>/dev/null; done
for i in "${!NAMES[@]}"; do
  n=$((i + 1)); rc="$(cat "$OUTD/$n.rc" 2>/dev/null || echo '?')"
  [[ "$rc" == 0 ]] || { tail -25 "$OUTD/$n.out" >&2; fail "${NAMES[$i]}: selftest saiu rc=$rc contra a árvore viva"; }
  log "${NAMES[$i]}: ok ✓"
done
# cada selftest tem de ter rodado os casos novos desta bead (um selftest que parou antes deles sairia 0 do mesmo jeito se o laço fosse cortado)
grep -q 'ga-9m8pn3b.3' "$OUTD/1.out" || fail "o selftest do gc-session-list-cached não rodou a seção da ga-9m8pn3b.3"
grep -q 'ga-9m8pn3b.3: GC_NO_API=1 forces the direct read' "$OUTD/2.out" || fail "o selftest do transcript-reaper não rodou a seção da ga-9m8pn3b.3"
grep -q 'live_keys (ga-9m8pn3b.3)' "$OUTD/3.out" || fail "o selftest do scratchpad-reaper não rodou os casos da ga-9m8pn3b.3"
grep -q 'GC_NO_API=1 (direct read' "$OUTD/4.out" || fail "o selftest do claude_home_trim não rodou o caso da ga-9m8pn3b.3"
grep -q 'ga-9m8pn3b.3' "$OUTD/5.out" || fail "o selftest do ram-owner-sampler não rodou a seção da ga-9m8pn3b.3"
for t in test_the_session_list_is_read_with_gc_no_api_set test_rows_without_session_key_or_resume_fields_decide_the_same_and_say_unknown test_a_thin_row_in_a_healthy_singleton_group_closes_nothing; do
  grep -q "$t PASSED" "$OUTD/6.out" || fail "o pytest do crew-session-dedup não aprovou $t"
done
log "os selftests rodaram os casos novos desta bead ✓"

# ── 3. uma leitura viva: com GC_NO_API=1 o gc de verdade ainda devolve linhas COM session_key ────────────────────────────────────────────────────────
GC_BIN="${GC_BIN:-gc}"
# vazio → fail (uma lista vazia numa cidade com sessões rodando não existe); falhou/ilegível/sem resposta no prazo → aviso (não prova nada sobre a variável)
if live="$(GC_NO_API=1 timeout 120 "$GC_BIN" session list --json 2>/dev/null)" && [[ -n "$live" ]]; then
  res="$(printf '%s' "$live" | python3 -I -c 'import json,sys
d = json.load(sys.stdin)
rows = d["sessions"]
print("%d %d" % (len(rows), sum(1 for r in rows if isinstance(r, dict) and r.get("session_key"))))' 2>/dev/null)" || res=""
  if [[ -z "$res" ]]; then warn "leitura viva: a resposta do gc não é {\"sessions\": [...]} — não confirmo a variável"
  else
    rows="${res%% *}"; keyed="${res##* }"
    [[ "$rows" -ge 1 ]] || fail "leitura viva com GC_NO_API=1 devolveu 0 sessões numa cidade em que este próprio teste roda"
    [[ "$keyed" -ge 1 ]] || fail "leitura viva com GC_NO_API=1: $rows linha(s) e NENHUMA com session_key — a leitura direta não está sendo forçada"
    log "leitura viva com GC_NO_API=1: $rows sessões, $keyed com session_key ✓"
  fi
else warn "leitura viva: 'gc session list --json' não respondeu em 120 s (ou falhou) — nada a concluir sobre a variável"; fi

log "PASS"
exit 0
