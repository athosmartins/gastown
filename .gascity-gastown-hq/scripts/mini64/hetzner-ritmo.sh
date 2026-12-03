#!/bin/bash
# hetzner-ritmo.sh — o «ritmo segurou?» do cancelamento do Hetzner (ga-ke5w2ie.9, Mini64 fatia 9). SÓ LEITURA: lê o git local, não grava nada e não fala com a rede.
#
# Contents: o que mede · uso · saída e rc · o que não é medido
#
# O QUE MEDE  Beads entregues por dia = ids distintos no assunto dos commits do origin/main (`tipo(<bead>): ...`) de cada repo da cidade, por dia da data do commit (%cs). Compara duas janelas:
#   --base   a janela de referência (os 14 dias antes do corte, com o nó ligado) e --teste a janela do ensaio de cancelamento (nó sem receber trabalho). O ritmo de cada janela é a MEDIANA
#   diária (dia sem entrega conta 0): fim de semana e dia de manutenção não puxam o número. «Segurou» = mediana do teste >= --minimo-pct (padrão 90) da mediana da base.
#   Também diz quanto da entrega o nó construiu (autor do commit com «-remote-» no nome da sessão): é o que sai da conta quando o nó sai.
# USO  hetzner-ritmo.sh --base AAAA-MM-DD:AAAA-MM-DD --teste AAAA-MM-DD:AAAA-MM-DD [--minimo-pct 90] [--min-dias 5] [--tolerancia-ponta 2] [--ref origin/main] [--repo DIR]...
#   Sem --repo: o repo da cidade ($GC_CITY_PATH), $HOME/gt/whatsapp_automation e $HOME/gt/property_scrapers; QUALQUER um que não abra é rc 3 (medir só dois dos três rigs daria um ritmo
#   menor sem avisar). Faça `git fetch` em cada repo antes: o script lê o que está no disco e recusa (rc 3) uma ponta do --ref mais de --tolerancia-ponta dias (padrão 2) antes do fim da janela.
# RC  0 SEGUROU · 1 NAO-SEGUROU · 3 NAO-SEI (repo ilegível, ponta velha, janela curta ou sem base: nunca vira SEGUROU) · 2 uso errado
# NÃO MEDE  qualidade (revert, gate-fix e commit sem id contam à parte ou não contam), nem o custo, nem a fila do gate: é o número do «ritmo» da decisão do Athos de 25/11, e só.
set -uo pipefail
export LC_ALL=C

say() { printf '%s\n' "$*"; }
die() { printf 'hetzner-ritmo: %s\n' "$*" >&2; exit 2; }
nao_sei() { printf 'hetzner-ritmo: NAO-SEI: %s\n' "$*"; printf 'RITMO: NAO-SEI\n'; exit 3; }

BASE=""; TESTE=""; MINPCT=90; MINDIAS=5; TOL=2; REF="origin/main"; REPOS=""
while [ $# -gt 0 ]; do
  case "$1" in
    --base) [ $# -ge 2 ] || die "--base precisa de AAAA-MM-DD:AAAA-MM-DD"; BASE="$2"; shift 2 ;;
    --teste) [ $# -ge 2 ] || die "--teste precisa de AAAA-MM-DD:AAAA-MM-DD"; TESTE="$2"; shift 2 ;;
    --minimo-pct) [ $# -ge 2 ] || die "--minimo-pct precisa de um número"; MINPCT="$2"; shift 2 ;;
    --min-dias) [ $# -ge 2 ] || die "--min-dias precisa de um número"; MINDIAS="$2"; shift 2 ;;
    --tolerancia-ponta) [ $# -ge 2 ] || die "--tolerancia-ponta precisa de um número"; TOL="$2"; shift 2 ;;
    --ref) [ $# -ge 2 ] || die "--ref precisa de um nome"; REF="$2"; shift 2 ;;
    --repo) [ $# -ge 2 ] || die "--repo precisa de um diretório"; REPOS="$REPOS$2
"; shift 2 ;;
    -h|--help) sed -n '2,/^set -uo pipefail/p' "$0" | sed '$d' | sed 's/^# \{0,1\}//'; exit 0 ;;
    *) die "opção desconhecida: $1" ;;
  esac
done

JANELA_RE='^[0-9]{4}-[0-9]{2}-[0-9]{2}:[0-9]{4}-[0-9]{2}-[0-9]{2}$'
[ -n "$BASE" ] && [ -n "$TESTE" ] || die "faltam --base e --teste"
printf '%s\n%s\n' "$BASE" "$TESTE" | grep -E -q -v "$JANELA_RE" && die "janela fora do formato AAAA-MM-DD:AAAA-MM-DD ($BASE / $TESTE)"
case "$MINPCT:$MINDIAS:$TOL" in *[!0-9:]*|:*|*::*|*:) die "--minimo-pct, --min-dias e --tolerancia-ponta são números inteiros" ;; esac
[ "$MINPCT" -ge 1 ] && [ "$MINPCT" -le 200 ] || die "--minimo-pct entre 1 e 200"
[ "$MINDIAS" -ge 1 ] || die "--min-dias >= 1"
BDE="${BASE%%:*}"; BATE="${BASE##*:}"; TDE="${TESTE%%:*}"; TATE="${TESTE##*:}"
# data de calendário que existe? o awk converte para número de dia e volta: 2026-02-30 não volta igual
datas_ok() { printf '%s\n' "$@" | awk '
  function jdn(y, m, d,   a, yy, mm) { a = int((14 - m) / 12); yy = y + 4800 - a; mm = m + 12 * a - 3
    return d + int((153 * mm + 2) / 5) + 365 * yy + int(yy / 4) - int(yy / 100) + int(yy / 400) - 32045 }
  { y = substr($0, 1, 4) + 0; m = substr($0, 6, 2) + 0; d = substr($0, 9, 2) + 0
    if (m < 1 || m > 12 || d < 1) { bad = 1; next }
    j = jdn(y, m, d); nm = (m == 12) ? jdn(y + 1, 1, 1) : jdn(y, m + 1, 1)
    if (j >= nm) bad = 1 }
  END { exit bad }'; }
datas_ok "$BDE" "$BATE" "$TDE" "$TATE" || die "data que não existe no calendário ($BASE / $TESTE)"
[ "$BDE" \< "$BATE" ] || [ "$BDE" = "$BATE" ] || die "a janela base termina antes de começar ($BASE)"
[ "$TDE" \< "$TATE" ] || [ "$TDE" = "$TATE" ] || die "a janela teste termina antes de começar ($TESTE)"
# as janelas não podem se tocar: o mesmo dia contado nas duas esconderia uma queda
if ! [ "$BATE" \< "$TDE" ] && ! [ "$TATE" \< "$BDE" ]; then die "as janelas base e teste se sobrepõem ($BASE / $TESTE)"; fi

if [ -z "$REPOS" ]; then
  CITY="${GC_CITY_PATH:-${HOME:-}/gt/.gascity-gastown-hq}"
  # vazio (a cidade não está num repo) → rc 3; falhou/ilegível → rc 3 também, nunca «medi só dois rigs»
  RAIZ="$(git -C "$CITY" rev-parse --show-toplevel 2>/dev/null)" && [ -n "$RAIZ" ] || nao_sei "não achei o repo da cidade a partir de $CITY (GC_CITY_PATH?)"
  REPOS="$RAIZ
${HOME:-}/gt/whatsapp_automation
${HOME:-}/gt/property_scrapers
"
fi

# a primeira data que interessa, menos 2 dias de folga para o fuso do commit: o awk confere o dia exato de cada commit
MENOR="$BDE"; [ "$TDE" \< "$MENOR" ] && MENOR="$TDE"
MAIOR="$BATE"; [ "$MAIOR" \< "$TATE" ] && MAIOR="$TATE"
SINCE="$(printf '%s\n' "$MENOR" | awk '
  function jdn(y, m, d,   a, yy, mm) { a = int((14 - m) / 12); yy = y + 4800 - a; mm = m + 12 * a - 3
    return d + int((153 * mm + 2) / 5) + 365 * yy + int(yy / 4) - int(yy / 100) + int(yy / 400) - 32045 }
  function ymd(j,   a, b, c, d, e, m) { a = j + 32044; b = int((4 * a + 3) / 146097); c = a - int(146097 * b / 4); d = int((4 * c + 3) / 1461); e = c - int(1461 * d / 4); m = int((5 * e + 2) / 153)
    return sprintf("%04d-%02d-%02d", 100 * b + d - 4800 + int(m / 10), m + 3 - 12 * int(m / 10), e - int((153 * m + 2) / 5) + 1) }
  { print ymd(jdn(substr($0, 1, 4) + 0, substr($0, 6, 2) + 0, substr($0, 9, 2) + 0) - 2) }')"
[ -n "$SINCE" ] || nao_sei "não consegui calcular o começo da leitura a partir de $MENOR"

TMP="$(mktemp -d 2>/dev/null)" && [ -d "$TMP" ] || die "mktemp falhou: sem onde juntar os commits"
trap 'rm -rf "$TMP"' EXIT
: > "$TMP/commits.tsv"
NREPOS=0; PONTAS=""
while IFS= read -r repo; do
  [ -n "$repo" ] || continue
  NREPOS=$((NREPOS + 1))
  # vazio (nenhum commit na janela) → o awk conta zero; falhou (não é repo, ref ausente) → rc 3, nunca «zero commits»
  git -C "$repo" rev-parse --is-inside-work-tree >/dev/null 2>&1 || git -C "$repo" rev-parse --git-dir >/dev/null 2>&1 || nao_sei "$repo não é um repo git legível"
  PONTA="$(git -C "$repo" log -1 --format=%cs "$REF" 2>/dev/null)" && [ -n "$PONTA" ] || nao_sei "$repo: não achei $REF (git fetch?)"
  # ponta velha → o `git fetch` não rodou: «não entregaram nada» e «não busquei» não se distinguem
  VELHA="$(printf '%s %s %s\n' "$PONTA" "$MAIOR" "$TOL" | awk '
    function jdn(y, m, d,   a, yy, mm) { a = int((14 - m) / 12); yy = y + 4800 - a; mm = m + 12 * a - 3
      return d + int((153 * mm + 2) / 5) + 365 * yy + int(yy / 4) - int(yy / 100) + int(yy / 400) - 32045 }
    function dj(s) { return jdn(substr(s, 1, 4) + 0, substr(s, 6, 2) + 0, substr(s, 9, 2) + 0) }
    { print (dj($2) - dj($1) > $3) ? "velha" : "ok" }')"
  [ "$VELHA" = ok ] || nao_sei "$repo: a ponta de $REF é de $PONTA, mais de $TOL dia(s) antes do fim da janela ($MAIOR): rode git fetch lá e repita"
  git -C "$repo" log "$REF" --since="$SINCE" --pretty='format:%cs%x09%ae%x09%s' > "$TMP/um.tsv" 2>"$TMP/err" || nao_sei "$repo: git log $REF falhou ($(head -c 200 "$TMP/err"))"
  awk -F'\t' -v r="$(basename "$repo")" 'NF >= 3 { print r "\t" $0 }' "$TMP/um.tsv" >> "$TMP/commits.tsv"
  PONTAS="$PONTAS $(basename "$repo")=$PONTA"
done <<EOF
$REPOS
EOF
[ "$NREPOS" -gt 0 ] || nao_sei "nenhum repo para medir"

say "hetzner-ritmo: ref $REF · $NREPOS repo(s) · pontas:$PONTAS"
awk -F'\t' -v bde="$BDE" -v bate="$BATE" -v tde="$TDE" -v tate="$TATE" -v minpct="$MINPCT" -v mindias="$MINDIAS" '
  function jdn(y, m, d,   a, yy, mm) { a = int((14 - m) / 12); yy = y + 4800 - a; mm = m + 12 * a - 3
    return d + int((153 * mm + 2) / 5) + 365 * yy + int(yy / 4) - int(yy / 100) + int(yy / 400) - 32045 }
  function dj(s) { return jdn(substr(s, 1, 4) + 0, substr(s, 6, 2) + 0, substr(s, 9, 2) + 0) }
  # o id da bead é o que vem entre parênteses logo depois do tipo: feat(ga-xxx): ... · sem isso o commit conta à parte (merge, revert sem id, chore solto)
  function idbead(s,   p) { if (match(s, /^[A-Za-z]+\([A-Za-z0-9._-]+\)/)) { p = index(s, "("); return substr(s, p + 1, RLENGTH - p - 1) } return "" }
  function janela(w, de, ate,   n, i, j, t, m, soma, tmp, k, no) {
    n = dj(ate) - dj(de) + 1; soma = 0
    for (i = 1; i <= n; i++) { v[i] = cnt[w, dj(de) + i - 1] + 0; soma += v[i] }
    for (i = 2; i <= n; i++) { t = v[i]; j = i - 1; while (j >= 1 && v[j] > t) { v[j + 1] = v[j]; j-- } v[j + 1] = t }
    m = (n % 2) ? v[(n + 1) / 2] : (v[n / 2] + v[n / 2 + 1]) / 2
    no = 0; for (k in noKey) if (substr(k, 1, 1) == w) no++
    dias[w] = n; total[w] = soma; med[w] = m; media[w] = soma / n; nonode[w] = no
    printf "janela %s %s..%s (%d dias): mediana %.1f beads/dia · média %.1f · total %d · construídos pelo nó %d (%.0f%%) · commits sem id de bead %d\n",
      (w == "b" ? "base " : "teste"), de, ate, n, m, soma / n, soma, no, (soma ? 100 * no / soma : 0), semid[w] + 0
  }
  { d = $2; w = ""
    if (d >= bde && d <= bate) w = "b"; else if (d >= tde && d <= tate) w = "t"
    if (w == "") next
    id = idbead($4)
    if (id == "") { semid[w]++; next }
    # o repo entra na chave: a mesma bead nunca está em dois repos, e um id igual em dois rigs seria duas beads
    k = w SUBSEP d SUBSEP $1 SUBSEP id
    if (!(k in seen)) { seen[k] = 1; cnt[w, dj(d)]++ }
    if ($3 ~ /-remote-/) noKey[k] = 1
  }
  END {
    janela("b", bde, bate); janela("t", tde, tate)
    if (dias["b"] < mindias || dias["t"] < mindias) { printf "NAO-SEI: janela com menos de %d dias (base %d, teste %d)\n", mindias, dias["b"], dias["t"]; print "RITMO: NAO-SEI"; exit 3 }
    if (total["b"] == 0) { print "NAO-SEI: a base não tem nenhuma entrega com id de bead: o formato do assunto mudou ou os repos estão errados"; print "RITMO: NAO-SEI"; exit 3 }
    if (med["b"] == 0) { print "NAO-SEI: a mediana da base é zero: não há razão a calcular (janela de base com mais de metade dos dias parados?)"; print "RITMO: NAO-SEI"; exit 3 }
    razao = 100 * med["t"] / med["b"]
    printf "razão teste/base pela mediana: %.0f%% (mínimo %d%%)\n", razao, minpct
    if (razao >= minpct) { print "RITMO: SEGUROU"; exit 0 }
    print "RITMO: NAO-SEGUROU"; exit 1
  }
' "$TMP/commits.tsv"
