#!/usr/bin/env bash
# pilot-dispatcher.hex-domain-mention.selftest.sh — ga-flvi4w4
#
# A WA bead that only MENTIONS a Hex notebook must not be classified as the hex domain.
#
# Incident (wa-hpr4gm.9, 17-20/11): a launchd-timeout rollout bead (plain repo work, a git diff, nothing Hex-native)
# listed "dispara notebook do Hex" twice among per-job properties. bead_domain()'s hex clause (ga-pp00f) matched
# `notebook.{0,10}\bhex\b` and returned "hex". The hex domain is pinned to its persistent owner
# (rig_domain_requires_persistent_owner) and the wa-worker slots are excluded for it (rig_domain_exclude), so the pool
# could never take the bead. The bead's comments show 14 "Pilot dispatched builder 'batista-wa'" between 17/11 19:31Z
# and 20/11 18:26Z; the crew refused for scope four times (it was working on Traço BIM). Each time the bead came back
# free, the Pilot pinned it to the same crew again, and the crew built it on 20/11 (its WIP comment is 18:45Z, 18
# minutes after the 14th dispatch).
#
# The comment above the hex clause called this misroute "cheap to notice/bounce". It was not: the pin has no pool
# fallback and a refusal label parks the bead only until someone releases it. Precision wins over recall here. A
# Hex-native bead the classifier misses goes to the pool once, the pool worker refuses it (pool:refused:hex-native-*),
# and that label is itself a hex signal on the pass after the release.
#
# What this file pins (the bead's own decision table, one derived value per case: does the Pilot pin the bead to a
# persistent owner? Not WHO the owner is: that is the Mayor's mapping and has its own scenarios in the main selftest):
#   A  common beads that only mention a Hex notebook         -> no pin (normal pool rotation)
#   B  Hex-native beads that the narrower rule must still catch  -> pin
#   S  the explicit Hex vocabulary counts anywhere in the text    -> pin
#   N  each "no git form" phrase makes a notebook mention count    -> pin
#   C  controls: colour code, label overrides, a no-git phrase alone, unreadable input
#
# Harness: cuts the REAL functions out of pilot-dispatcher.sh (the awk idiom of the main selftest) and runs them on
# synthetic bead JSON. No bd, gc, Dolt or network: jq and grep only. HEX_DOMAIN_SUT=<file> runs the same cases against
# another copy of the dispatcher (A/B against `git show HEAD:<file>`, mutants). Exit 0 iff every case holds. The last
# line is always `RESULTADO falhas=N de M: <ids>`.

set -uo pipefail

SELF_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
DISPATCHER="${HEX_DOMAIN_SUT:-$SELF_DIR/pilot-dispatcher.sh}"

if [ ! -f "$DISPATCHER" ]; then
  echo "FATAL: dispatcher not found at $DISPATCHER" >&2
  exit 2
fi

extract_fn() {
  awk -v n="$1" '$0 ~ "^"n"\\(\\) *\\{" {f=1} f {print} f && /^}$/ {exit}' "$DISPATCHER"
}

for _fn in bead_domain rig_domain_owner rig_domain_requires_persistent_owner; do
  _body="$(extract_fn "$_fn")"
  if [ -z "$_body" ]; then
    echo "FATAL: $_fn() not found in $DISPATCHER (renamed/removed?)" >&2
    exit 2
  fi
  eval "$_body"
done

CASES=0
FAILS=0
FAILED_IDS=""

note_fail() { # $1=id $2=what was seen
  FAILS=$((FAILS+1))
  FAILED_IDS="${FAILED_IDS:+$FAILED_IDS,}$1"
  echo "  ✗ $1 $2"
}

mkbead() { # $1=title $2=description $3=labels json (default [])
  jq -nc --arg t "$1" --arg d "$2" --argjson l "${3:-[]}" \
    '{id:"tt-fx", title:$t, description:$d, labels:$l, priority:2, issue_type:"task", metadata:{"story.rig":"whatsapp_automation"}}'
}

# The dispatch gate for a WA bead, as dispatch_one composes it: a persistent owner is pinned only when the domain has a
# mapped owner AND rig_domain_requires_persistent_owner says yes. Prints yes|no.
pins() { # $1=bead json
  local dom owner
  dom="$(bead_domain "$1")"
  owner="$(rig_domain_owner whatsapp_automation "$dom")"
  if [ -n "$owner" ] && rig_domain_requires_persistent_owner whatsapp_automation "$dom"; then
    echo yes
  else
    echo no
  fi
}

expect_pin() { # $1=id $2=yes|no $3=bead json $4=note
  local got
  CASES=$((CASES+1))
  got="$(pins "$3")"
  if [ "$got" = "$2" ]; then
    echo "  ✓ $1 pin=$got${4:+ ($4)}"
  else
    note_fail "$1" "pin=$got want=$2 domain=$(bead_domain "$3")${4:+ ($4)}"
  fi
}

echo "── A. common beads that only MENTION a Hex notebook: no pin ──"
# wa-hpr4gm.9 shape: the mention is a job property in a checklist.
expect_pin A1 no "$(mkbead \
  'timeout na grade noturna: lote 6 do rollout (lista-base 55 → ~25; sem medida, decisão de desenho e a ronda noturna)' \
  'Lote 6 do rollout de timeout dos jobs do launchd. Para cada job, antes de fixar o limite: ele PAGA, dirige aparelho ou Chrome, move arquivo no Drive ou dispara notebook do Hex? Então o limite é soft. Exemplo da lista: cpfs-cnpjs-unicos-weekly-trigger (mediana 641 s, máx 900 s; dispara notebook do Hex: soft). Entrega: branch crew/wa-worker/<bead>, gate-done.')" \
  'wa-hpr4gm.9 shape'
# wa-gq3fk shape: the notebook is cited to say it is NOT the cause.
expect_pin A2 no "$(mkbead \
  'documentos_unicos e ~60 fontes pbh_* paradas há dias em sync_state.db' \
  'O coletor parou: kv_state.stale_seconds passa de 250000 sem mudar desde abril. O notebook Hex em si não é editado nem publicado desde 02/04, então a causa não está nele; o conserto é no coletor Python do repo.')" \
  'wa-gq3fk shape'
# Traço BIM beads cite the old Hex notebook as a reference for what the importer must reproduce.
expect_pin A3 no "$(mkbead \
  'Traço BIM: curvas de nível de 1 m na importação do terreno e no DXF' \
  'Hoje o DXF sai sem curva de metro em metro; antes isso vinha do notebook Hex «MDS e Declividade Curva1m», que serve só de referência. O importador do Traço BIM precisa gerar as mesmas curvas no modelo.')" \
  'Traço BIM reference shape'
# English spelling of the same mention.
expect_pin A4 no "$(mkbead \
  'retry do job noturno de consolidação' \
  'O job noturno dispara o Hex notebook de consolidação e espera; o retry fica no wrapper do job, no repo.')" \
  'Hex notebook, English order'
# A missing or null title leaves nothing to corroborate the mention with (the no-git phrases are the other way): no pin.
expect_pin A5 no '{"id":"tt-fx","description":"dispara notebook do Hex: soft","labels":[]}' 'no title field'
expect_pin A6 no '{"id":"tt-fx","title":null,"description":"dispara notebook do Hex: soft","labels":[]}' 'title null'
# "Hex" in the title must be the WORD: hexagonal, hexadecimal and the like corroborate nothing.
expect_pin A7 no "$(mkbead \
  'Mapa hexagonal de cobertura do relatório semanal' \
  'O notebook Hex só serve de referência para as faixas; o mapa novo é gerado no repo.')" \
  'hexagonal is not Hex'
# The title read itself failing (jq exits non-zero for that one filter) is "cannot tell", never a pin.
_A8_BEAD="$(mkbead 'retry do job noturno de consolidação' 'O job noturno dispara notebook do Hex e espera; o retry fica no wrapper do job, no repo.')"
jq() { # shadows jq for bead_domain's title-only read (the filter that is exactly (.title // "")); everything else passes through
  local _a
  for _a in "$@"; do [ "$_a" = '(.title // "")' ] && return 5; done
  command jq "$@"
}
expect_pin A8 no "$_A8_BEAD" 'the title read fails'
unset -f jq

echo "── B. Hex-native beads the narrower rule must still catch: pin ──"
# Weak mention + the title is about Hex.
expect_pin B1 yes "$(mkbead \
  "Owner Consolidator (Hex): 'Download files' busca por NOME no Drive, sem retry" \
  "O passo 'Download files' do notebook Hex Owner Consolidator falha quando o arquivo é renomeado.")" \
  'weak mention + Hex in the title'
# The ga-pp00f fixture of the main selftest, verbatim.
expect_pin B2 yes "$(mkbead \
  'celula Hex dedup: normaliza data sem format=mixed' \
  'a celula de notebook Hex que decide qual proprietario fica usa pd.to_datetime(errors=coerce) sem format=mixed')" \
  'ga-pp00f fixture'
# The "célula ... Hex" spelling is the only notebook mention here (no "notebook" next to Hex).
LC_ALL=C expect_pin B3 yes "$(mkbead \
  "Hex: status 'anunciado não captado' fica grudado em unidade sem anúncio" \
  'Investigar a célula no Hex e onde o status é congelado.')" \
  'célula no Hex + Hex in the title, LC_ALL=C'

echo "── N. a notebook mention counts when the text says the deliverable has no git form ──"
NOGIT_TITLE='Dedup de proprietário decide quem fica com pd.to_datetime sem format'
expect_pin N1 yes "$(mkbead "$NOGIT_TITLE" 'o codigo e uma celula de notebook Hex (cloud-side).')" 'cloud-side'
expect_pin N6 yes "$(mkbead "$NOGIT_TITLE" 'o codigo e uma celula de notebook Hex — nao ha copia no repo.')" 'wa-nr5b1 wording: nao ha copia no repo, no accents'
expect_pin N2 yes "$(mkbead "$NOGIT_TITLE" 'Isto aqui é 100% Hex-notebook + Google Sheets, sem diff de git, então não passa pelo gate.')" 'sem diff de git'
expect_pin N3 yes "$(mkbead "$NOGIT_TITLE" 'A correção mora no notebook Hex (no git diff to push).')" 'no git diff'
# The accented phrases run under LC_ALL=C, the locale of the launchd job (no LANG/LC_*): a bracket class such as [ãa]
# would be two loose bytes there (ga-a9zz5y), the alternations in the code are not.
LC_ALL=C expect_pin N4 yes "$(mkbead "$NOGIT_TITLE" 'A correção mora no notebook Hex; não há cópia no repo para editar.')" 'não há cópia no repo, LC_ALL=C'
expect_pin N5 yes "$(mkbead "$NOGIT_TITLE" 'A correção mora no notebook Hex e sem cópia no repo.')" 'sem cópia no repo'
LC_ALL=C expect_pin N7 yes "$(mkbead "$NOGIT_TITLE" 'A correção mora no notebook Hex; NÃO HÁ CÓPIA NO REPO para editar.')" 'upper-case accents, LC_ALL=C'

echo "── S. the explicit Hex vocabulary counts anywhere in the text: pin ──"
S_TITLE='Ajustar a cobertura do relatório semanal'
expect_pin S1 yes "$(mkbead "$S_TITLE" 'hex run list <projeto> mostra a rodada KILLED; hex run cancel antes de repetir.')" 'hex run'
expect_pin S2 yes "$(mkbead 'Auto-detectado: job falhou: MEGA DATA SET Constructor' 'ERRORED em 2026-10-25 https://app.hex.tech/ws/app/abc')" 'hex.tech link'
expect_pin S3 yes "$(mkbead "$S_TITLE" 'a causa está no notebook Hex' '["pool:refused:hex-native-no-git-diff"]')" 'hex-native refusal label'
expect_pin S4 yes "$(mkbead "$S_TITLE" 'aplicar a correção com hex cell update na célula certa')" 'hex cell'
_n=0
for _w in 'hex-monitor' 'hex-api' 'hex project' 'hex schedule' 'hex publish' 'hex draft'; do
  _n=$((_n+1))
  expect_pin "S5.$_n" yes "$(mkbead "$S_TITLE" "passo 2: usar $_w para reaplicar a mudança")" "$_w"
done

echo "── C. controls ──"
# A bare colour-code "hex" is not the domain (ga-pp00f control).
expect_pin C1 no "$(mkbead 'muda a cor do botao pra #FF5733 (hex) no painel' 'trocar o valor hex da cor do botão no css do painel')" 'colour code'
# The label override stays the escape hatch, in both directions.
_A1_TITLE='timeout na grade noturna: lote 6 do rollout'
_A1_DESC='o limite é soft quando o job dispara notebook do Hex'
expect_pin C2 yes "$(mkbead "$_A1_TITLE" "$_A1_DESC" '["domain:hex"]')" 'domain:hex label forces the pin'
expect_pin C3 no "$(mkbead 'Dedup de proprietário' 'o codigo e uma celula de notebook Hex (cloud-side)' '["domain:data"]')" 'domain:data label wins over a Hex-native text'
# A no-git phrase alone must not trigger hex: it only corroborates a notebook mention.
expect_pin C4 no "$(mkbead 'sync cloud-side do calendário' 'sem diff de git: tudo roda no servidor do provedor; não há cópia no repo.')" 'no-git phrase without any Hex mention'
# Unreadable input: no domain, no pin.
expect_pin C5 no 'isto nao e json' 'not JSON'
# The word Hex in the title alone is not a notebook mention either: it only corroborates one.
expect_pin C6 no "$(mkbead 'Hex: ajustar a cor do gráfico do relatório' 'ajuste visual no css do relatório; sem notebook algum envolvido.')" 'Hex in the title, no notebook mention'

echo "── G. drift-guard: the production gate still composes the functions this file composes ──"
CASES=$((CASES+1))
if grep -E 'rig_domain_requires_persistent_owner "\$STORY_RIG" "\$_DOMAIN"' "$DISPATCHER" >/dev/null \
   && grep -E '_PREFER=\$\(rig_domain_owner +"\$STORY_RIG" "\$_DOMAIN"\)' "$DISPATCHER" >/dev/null; then
  echo "  ✓ G1 dispatch_one still gates the pin on rig_domain_owner + rig_domain_requires_persistent_owner"
else
  note_fail G1 'dispatch_one no longer composes rig_domain_owner and rig_domain_requires_persistent_owner as this file assumes'
fi

echo
echo "RESULTADO falhas=$FAILS de $CASES: ${FAILED_IDS:--}"
[ "$FAILS" -eq 0 ]
