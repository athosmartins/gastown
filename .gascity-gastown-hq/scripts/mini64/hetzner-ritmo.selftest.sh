#!/usr/bin/env bash
# hetzner-ritmo.selftest.sh — hetzner-ritmo.sh (ga-ke5w2ie.9, Mini64 fatia 9). NADA aqui toca um repo real: cada cenário monta repos git de mentira (git fast-import, datas e autores
# escolhidos) numa pasta temporária. Blocos: R ritmo (mediana, id distinto por dia, dia parado conta 0, parcela do nó, vários repos) · N não-sei (ponta velha, repo que não abre, janela curta,
# base vazia: nunca viram SEGUROU) · U uso errado · C compatibilidade com o bash 3.2 do macOS (checagem estática: o gate roda selftest no mini).
# RITMO_BASH = o bash que roda o script (no nó, um 3.2.57); RITMO_SH = o script (a bateria de mutantes aponta para uma cópia quebrada).
set -uo pipefail
export LC_ALL=C GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SCRIPT="${RITMO_SH:-$HERE/hetzner-ritmo.sh}"; RBASH="${RITMO_BASH:-bash}"
PASS=0; FAIL=0; ok() { PASS=$((PASS+1)); printf '  ok: %s\n' "$1"; }; bad() { FAIL=$((FAIL+1)); printf '  BAD: %s\n     %s\n' "$1" "${2:-}"; }
TMP="$(mktemp -d)"; trap 'rm -rf "$TMP"' EXIT
command -v git >/dev/null 2>&1 || { echo "hetzner-ritmo.selftest: sem git no PATH"; exit 2; }

# epoch das 12:00Z de AAAA-MM-DD, só com awk (o date de GNU e o de BSD não concordam)
epoch12() { printf '%s\n' "$1" | awk '
  function jdn(y, m, d,   a, yy, mm) { a = int((14 - m) / 12); yy = y + 4800 - a; mm = m + 12 * a - 3
    return d + int((153 * mm + 2) / 5) + 365 * yy + int(yy / 4) - int(yy / 100) + int(yy / 400) - 32045 }
  { printf "%d\n", (jdn(substr($0, 1, 4) + 0, substr($0, 6, 2) + 0, substr($0, 9, 2) + 0) - 2440588) * 86400 + 43200 }'; }

# um repo de mentira: new_repo <nome> abre o fluxo; fc <nome> <data> <email> <assunto> acrescenta um commit; close_repo <nome> cria o repo com tudo
new_repo() { : > "$TMP/$1.stream"; N_MARK=0; }
fc() {   # <repo> <AAAA-MM-DD> <email> <assunto>
  local ts; ts="$(epoch12 "$2")"; N_MARK=$((N_MARK + 1))
  { printf 'commit refs/heads/main\nmark :%s\nauthor X <%s> %s +0000\ncommitter X <%s> %s +0000\ndata %s\n%s\n' "$N_MARK" "$3" "$ts" "$3" "$ts" "$((${#4} + 0))" "$4"; } >> "$TMP/$1.stream"
}
close_repo() { rm -rf "$TMP/$1"; git init -q -b main "$TMP/$1" && ( cd "$TMP/$1" && git fast-import --quiet < "$TMP/$1.stream" ); }
# dias <repo> <de> <ate> <beads por dia> <prefixo do e-mail> [<prefixo da bead>]: N beads por dia no intervalo, cada uma com um commit (ou o repete 3x se o sexto argumento é «tres»)
dias() {   # <repo> <de> <ate> <n> <email> [<rep>]
  local r="$1" d="$2" fim="$3" n="$4" em="$5" rep="${6:-1}" i k cur
  cur="$d"
  while :; do
    i=1; while [ "$i" -le "$n" ]; do k=1; while [ "$k" -le "$rep" ]; do fc "$r" "$cur" "$em" "feat(ga-$cur-$i): item $k"; k=$((k+1)); done; i=$((i+1)); done
    [ "$cur" = "$fim" ] && break
    cur="$(proximo_dia "$cur")"
  done
}
proximo_dia() { printf '%s\n' "$1" | awk '
  function jdn(y, m, d,   a, yy, mm) { a = int((14 - m) / 12); yy = y + 4800 - a; mm = m + 12 * a - 3
    return d + int((153 * mm + 2) / 5) + 365 * yy + int(yy / 4) - int(yy / 100) + int(yy / 400) - 32045 }
  function ymd(j,   a, b, c, d, e, m) { a = j + 32044; b = int((4 * a + 3) / 146097); c = a - int(146097 * b / 4); d = int((4 * c + 3) / 1461); e = c - int(1461 * d / 4); m = int((5 * e + 2) / 153)
    return sprintf("%04d-%02d-%02d", 100 * b + d - 4800 + int(m / 10), m + 3 - 12 * int(m / 10), e - int((153 * m + 2) / 5) + 1) }
  { print ymd(jdn(substr($0, 1, 4) + 0, substr($0, 6, 2) + 0, substr($0, 9, 2) + 0) + 1) }'; }

BASE="2026-11-18:2026-12-01"; TESTE="2026-12-09:2026-12-15"
run() { OUT="$("$RBASH" "$SCRIPT" "$@" 2>&1)"; RC=$?; }
chk() { local d="$1" want="$2" a w=""; shift 2; [ "$RC" = "$want" ] || w="rc=$RC (queria $want)"
  for a in "$@"; do case "$a" in +*) case "$OUT" in *"${a#+}"*) ;; *) w="$w; falta «${a#+}»" ;; esac ;; -*) case "$OUT" in *"${a#-}"*) w="$w; sobrou «${a#-}»" ;; esac ;; esac; done
  if [ -z "$w" ]; then ok "$d"; else bad "$d: $w" "$(printf '%s' "$OUT" | head -c 500)"; fi; }

echo "== R: o ritmo =="
new_repo r1; dias r1 2026-11-18 2026-12-01 4 dog-aaa@gastown.local; dias r1 2026-12-09 2026-12-15 4 dog-bbb@gastown.local; close_repo r1
run --base "$BASE" --teste "$TESTE" --repo "$TMP/r1" --ref main
chk "R1 mesma entrega nas duas janelas (4/dia): SEGUROU, rc 0, razão 100%" 0 "+RITMO: SEGUROU" "+razão teste/base pela mediana: 100%" "+(14 dias): mediana 4.0" "+(7 dias): mediana 4.0"
new_repo r2; dias r2 2026-11-18 2026-12-01 4 dog-aaa@gastown.local; dias r2 2026-12-09 2026-12-15 3 dog-bbb@gastown.local; close_repo r2
run --base "$BASE" --teste "$TESTE" --repo "$TMP/r2" --ref main
chk "R2 teste com 3/dia contra 4/dia (75%): NAO-SEGUROU, rc 1" 1 "+RITMO: NAO-SEGUROU" "+razão teste/base pela mediana: 75%" "-RITMO: SEGUROU"
run --base "$BASE" --teste "$TESTE" --repo "$TMP/r2" --ref main --minimo-pct 70
chk "R2b o mesmo com --minimo-pct 70: SEGUROU (o limite vem do argumento)" 0 "+RITMO: SEGUROU" "+(mínimo 70%)"
run --base "$BASE" --teste "$TESTE" --repo "$TMP/r2" --ref main --minimo-pct 75
chk "R2c exatamente no limite (75% >= 75%): SEGUROU" 0 "+RITMO: SEGUROU"
new_repo r3; dias r3 2026-11-18 2026-12-01 2 dog-aaa@gastown.local 3; dias r3 2026-12-09 2026-12-15 2 dog-bbb@gastown.local 1; close_repo r3
run --base "$BASE" --teste "$TESTE" --repo "$TMP/r3" --ref main
chk "R3 bead com 3 commits no mesmo dia conta UMA vez (2 beads/dia, não 6): SEGUROU a 100%" 0 "+(14 dias): mediana 2.0" "+total 28 " "+RITMO: SEGUROU"
new_repo r4; dias r4 2026-11-18 2026-12-01 3 dog-aaa@gastown.local; fc r4 2026-11-20 x@y "Merge branch 'a' into b"; fc r4 2026-11-21 x@y "chore: sem id"; fc r4 2026-11-22 x@y "Revert \"feat(ga-x): coisa\""; dias r4 2026-12-09 2026-12-15 3 dog-bbb@gastown.local; close_repo r4
run --base "$BASE" --teste "$TESTE" --repo "$TMP/r4" --ref main
chk "R4 merge, chore sem id e revert não contam como bead: ficam em «commits sem id» e a mediana segue 3" 0 "+(14 dias): mediana 3.0" "+commits sem id de bead 3" "+RITMO: SEGUROU"
new_repo r5; dias r5 2026-11-18 2026-12-01 3 dog-aaa@gastown.local; fc r5 2026-11-25 dog-aaa@gastown.local "feat(ga-pico-1): pico"; i=1; while [ "$i" -le 97 ]; do fc r5 2026-11-25 dog-aaa@gastown.local "feat(ga-pico-x$i): pico"; i=$((i+1)); done; dias r5 2026-12-09 2026-12-15 3 dog-bbb@gastown.local; close_repo r5
run --base "$BASE" --teste "$TESTE" --repo "$TMP/r5" --ref main
chk "R5 um dia de pico (100 beads) não move a mediana: base 3, teste 3, SEGUROU (a média da base seria 10)" 0 "+(14 dias): mediana 3.0" "+RITMO: SEGUROU"
new_repo r6; dias r6 2026-11-18 2026-12-01 4 dog-aaa@gastown.local; dias r6 2026-12-09 2026-12-11 10 dog-bbb@gastown.local; dias r6 2026-12-15 2026-12-15 1 dog-bbb@gastown.local; close_repo r6
run --base "$BASE" --teste "$TESTE" --repo "$TMP/r6" --ref main
chk "R6 dia parado conta 0: 4 dias com 10 e 3 sem nada = mediana 0 no teste, NAO-SEGUROU (média 4,3 enganaria)" 1 "+RITMO: NAO-SEGUROU" "+(7 dias): mediana 1.0" "+razão teste/base pela mediana: 25%"
new_repo r7; dias r7 2026-11-18 2026-12-01 4 dog-remote-xyz@gastown.invalid; dias r7 2026-12-09 2026-12-15 4 dog-local@gastown.local; close_repo r7
run --base "$BASE" --teste "$TESTE" --repo "$TMP/r7" --ref main
chk "R7 parcela do nó: base toda de autor -remote- = 100%; teste toda local = 0%" 0 "+construídos pelo nó 56 (100%)" "+construídos pelo nó 0 (0%)"
new_repo r8a; dias r8a 2026-11-18 2026-12-01 2 dog-aaa@gastown.local; dias r8a 2026-12-09 2026-12-15 2 dog-aaa@gastown.local; close_repo r8a
new_repo r8b; dias r8b 2026-11-18 2026-12-01 1 wa-aaa@gastown.local; dias r8b 2026-12-09 2026-12-15 1 wa-aaa@gastown.local; close_repo r8b
run --base "$BASE" --teste "$TESTE" --repo "$TMP/r8a" --repo "$TMP/r8b" --ref main
chk "R8 dois repos somam no mesmo dia (2 + 1 = 3 por dia), com as duas pontas no cabeçalho" 0 "+(14 dias): mediana 3.0" "+2 repo(s)" "+r8a=2026-12-15" "+r8b=2026-12-15" "+RITMO: SEGUROU"

echo "== N: não sei nunca vira segurou =="
new_repo n1; dias n1 2026-11-18 2026-12-01 4 dog-aaa@gastown.local; dias n1 2026-12-09 2026-12-12 4 dog-bbb@gastown.local; close_repo n1
run --base "$BASE" --teste "$TESTE" --repo "$TMP/n1" --ref main
chk "N1 ponta do repo (12/12) 3 dias antes do fim da janela (15/12), tolerância 2: NAO-SEI, rc 3, manda dar git fetch" 3 "+NAO-SEI" "+git fetch" "+RITMO: NAO-SEI" "-RITMO: SEGUROU"
run --base "$BASE" --teste "$TESTE" --repo "$TMP/n1" --ref main --tolerancia-ponta 3
chk "N1b com --tolerancia-ponta 3 a mesma ponta passa a janela" 0 "+RITMO: SEGUROU"
run --base "$BASE" --teste "$TESTE" --repo "$TMP/r1" --repo "$TMP/nao-existe" --ref main
chk "N2 um dos repos não abre: NAO-SEI (medir só um dos rigs daria um ritmo menor em silêncio)" 3 "+NAO-SEI" "+nao-existe" "+RITMO: NAO-SEI"
run --base "$BASE" --teste "$TESTE" --repo "$TMP/r1" --ref origin/main
chk "N3 ref que não existe no repo: NAO-SEI" 3 "+NAO-SEI" "+origin/main" "+RITMO: NAO-SEI"
run --base 2026-11-28:2026-12-01 --teste "$TESTE" --repo "$TMP/r1" --ref main
chk "N4 janela base de 4 dias (< --min-dias 5): NAO-SEI" 3 "+menos de 5 dias" "+RITMO: NAO-SEI"
new_repo n5; dias n5 2026-12-09 2026-12-15 4 dog-bbb@gastown.local; close_repo n5
run --base "$BASE" --teste "$TESTE" --repo "$TMP/n5" --ref main
chk "N5 base sem nenhuma entrega com id: NAO-SEI (formato do assunto mudou ou repo errado), nunca divisão por zero" 3 "+base não tem nenhuma entrega" "+RITMO: NAO-SEI"
new_repo n6; fc n6 2026-11-18 a@b "chore: x"; dias n6 2026-11-19 2026-12-01 1 dog-aaa@gastown.local; dias n6 2026-12-09 2026-12-15 1 dog-bbb@gastown.local; close_repo n6
HOME="$TMP/home-sem-nada" GC_CITY_PATH="$TMP/nao-e-repo" run --base "$BASE" --teste "$TESTE" --ref main
chk "N6 sem --repo e sem repo da cidade: NAO-SEI (não cai em «medi o que achei»)" 3 "+NAO-SEI" "+não achei o repo da cidade"

# N7: o tip e o pai dele abrem (git log -1 funciona) mas a leitura da janela falha porque o commit raiz sumiu (clone parcial ou corrompido): NAO-SEI, nunca «poucos commits»
rm -rf "$TMP/n7"; git init -q -b main "$TMP/n7"
( cd "$TMP/n7" && for d in 2026-12-13 2026-12-14 2026-12-15; do GIT_AUTHOR_DATE="${d}T12:00:00+0000" GIT_COMMITTER_DATE="${d}T12:00:00+0000" git -c user.name=x -c user.email=x@y commit -q --allow-empty -m "feat(ga-$d): x"; done
  h="$(git rev-parse main~2)"; rm -f ".git/objects/$(printf '%s' "$h" | cut -c1-2)/$(printf '%s' "$h" | cut -c3-)" )
run --base "$BASE" --teste "$TESTE" --repo "$TMP/n7" --ref main
chk "N7 histórico com o commit raiz ausente (o tip abre, a janela não lê): NAO-SEI, rc 3" 3 "+NAO-SEI" "+git log main falhou" "+RITMO: NAO-SEI"
# N8: a base TEM entregas, mas em menos da metade dos dias: mediana 0, razão sem sentido
new_repo n8; fc n8 2026-11-20 dog-aaa@gastown.local "feat(ga-n8-1): x"; fc n8 2026-11-25 dog-aaa@gastown.local "feat(ga-n8-2): x"; fc n8 2026-11-30 dog-aaa@gastown.local "feat(ga-n8-3): x"; dias n8 2026-12-09 2026-12-15 4 dog-bbb@gastown.local; close_repo n8
run --base "$BASE" --teste "$TESTE" --repo "$TMP/n8" --ref main
chk "N8 base com entrega em só 3 de 14 dias (mediana 0): NAO-SEI, não SEGUROU por divisão por zero" 3 "+mediana da base é zero" "+RITMO: NAO-SEI" "-RITMO: SEGUROU"

echo "== U: uso errado (rc 2, nada lido) =="
run --base "$BASE" --repo "$TMP/r1"; chk "U1 sem --teste" 2 "+faltam --base e --teste"
run --base 18/11:01/12 --teste "$TESTE" --repo "$TMP/r1"; chk "U2 janela em formato errado" 2 "+fora do formato"
run --base 2026-02-30:2026-03-05 --teste "$TESTE" --repo "$TMP/r1"; chk "U3 data que não existe (30/02)" 2 "+não existe no calendário"
run --base 2026-12-01:2026-11-18 --teste "$TESTE" --repo "$TMP/r1"; chk "U4 janela que termina antes de começar" 2 "+termina antes de começar"
run --base 2026-11-18:2026-12-10 --teste "$TESTE" --repo "$TMP/r1"; chk "U5 janelas que se sobrepõem" 2 "+se sobrepõem"
run --base "$BASE" --teste "$TESTE" --minimo-pct abc --repo "$TMP/r1"; chk "U6 --minimo-pct que não é número" 2 "+números inteiros"
run --base "$BASE" --teste "$TESTE" --minimo-pct 0 --repo "$TMP/r1"; chk "U7 --minimo-pct 0 (aprovaria qualquer coisa)" 2 "+entre 1 e 200"
run --base "$BASE" --teste "$TESTE" --coisa; chk "U8 opção desconhecida" 2 "+opção desconhecida"
run --help; chk "U9 --help imprime o cabeçalho e sai 0" 0 "+O QUE MEDE" "+RC  0 SEGUROU"

echo "== C: o bash 3.2 do macOS (o gate roda este selftest no mini) =="
# construtos que só existem do bash 4 em diante, ou que o 3.2 trata diferente, procurados no TEXTO do script (comentários fora)
PROIB='declare[[:space:]]+-A|mapfile|readarray|\$\{[A-Za-z_0-9]+(,,|\^\^|@[QPAEKa])|&>>|\|&|\[\[[[:space:]]+-v|coproc|local[[:space:]]+-n|declare[[:space:]]+-g|printf[[:space:]]+-v[[:space:]]|;&|;;&|read[[:space:]]+-N|wait[[:space:]]+-n|date[[:space:]]+-d|date[[:space:]]+--date|sed[[:space:]]+-i[[:space:]]'
if grep -v -E '^[[:space:]]*#' "$SCRIPT" | grep -E -n "$PROIB" >/dev/null 2>&1; then bad "C1 o script usa construto de bash 4+ ou de GNU" "$(grep -v -E '^[[:space:]]*#' "$SCRIPT" | grep -E -n "$PROIB" | head -3)"; else ok "C1 nenhum construto de bash 4+ nem de GNU (declare -A, mapfile, \${x,,}, &>>, |&, date -d, sed -i...)"; fi
if grep -v -E '^[[:space:]]*#' "$SCRIPT" | grep -E -n '\$\{[A-Za-z_0-9]+\[@\]\}|\$\{[A-Za-z_0-9]+\[\*\]\}' >/dev/null 2>&1; then bad "C2 expansão de array (vazio sob set -u é erro no 3.2)" "$(grep -n '\[@\]' "$SCRIPT" | head -2)"; else ok "C2 sem expansão de array"; fi

echo; echo "hetzner-ritmo.selftest: $PASS ok, $FAIL BAD"
[ "$FAIL" -eq 0 ]
