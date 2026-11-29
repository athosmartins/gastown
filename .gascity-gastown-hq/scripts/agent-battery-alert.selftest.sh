#!/usr/bin/env bash
# Selftest de agent-battery-alert.py (ga-hyp55ss.4, fatia 4). E-mail, bd, ssh e cofre de mentira; nada toca a cidade, o nó, a rede nem o claude.
# A varredura roda sobre jsonl montado aqui e sobre um repositório git sintético (commits que tocam ou não a configuração de cada papel); o controle roda o driver REAL
# (agent-battery-night.py) contra um ssh de mentira que executa o comando remoto de verdade e um executor de mentira. Sai 0 = tudo passou.
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
TOOL="${ABA_UNDER_TEST:-$HERE/agent-battery-alert.py}"
W="$(mktemp -d "${TMPDIR:-/tmp}/aba-selftest.XXXXXX")"
trap 'rm -rf "$W"' EXIT
FAILS=0
ok() { echo "ok   $1"; }
bad() { echo "FAIL $1"; FAILS=$((FAILS + 1)); }
check() { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1 (esperado '$3', veio '$2')"; fi; }
unset GC_CITY_PATH; for v in $(env | grep -E '^(ABA|ABN)_' | cut -d= -f1); do unset "$v"; done
export FAKE_LOG="$W/log" CITY="$W/repo/.city" TMPDIR="$W/tmp"; mkdir -p "$TMPDIR"
JSONL="$CITY/.gc/logs/agent-battery.jsonl"; STATE="$CITY/.gc/agent-battery/alert-state.json"; AUDIT="$CITY/.gc/logs/agent-battery-alert.jsonl"
rep() { printf "$1%.0s" $(seq "$2"); } # o caractere $1 repetido $2 vezes
AC=$(rep b 64); AC2=$(rep c 64); H1=$(rep 1 64); H2=$(rep 2 64); H3=$(rep 3 64); FAKE_REF=$(rep e 40)

# repositório sintético: a cidade é .city/; cada commit toca um conjunto diferente de caminhos (o do prompt do dog, o do reviewer, o CLAUDE.md da cidade, uma skill, um script que NÃO é configuração)
G() { git -C "$W/repo" -c user.email=t@t -c user.name=t "$@"; }
mkdir -p "$W/repo/.city/agents/dog-remote" "$W/repo/.city/agents/gate-reviewer" "$W/repo/.city/agents/wa-worker" "$W/repo/.city/scripts" "$W/repo/.claude/skills"
for f in .city/agents/dog-remote/prompt.template.md .city/agents/gate-reviewer/prompt.template.md .city/agents/wa-worker/prompt.template.md .city/CLAUDE.md .city/scripts/foo.sh .claude/skills/x.md; do echo base >"$W/repo/$f"; done
G init -q -b main && echo '.gc/' >"$W/repo/.git/info/exclude" && G add -A && G commit -qm "chore: base" && R0=$(G rev-parse HEAD)
touch_commit() { echo "$2" >>"$W/repo/$1"; G add -A; G commit -qm "$3"; G rev-parse HEAD; }
R1=$(touch_commit .city/agents/dog-remote/prompt.template.md x1 "feat(ga-aaa1): prompt do dog")
R2=$(touch_commit .city/scripts/foo.sh x2 "fix(ga-bbb2): script que não é configuração")
R3=$(touch_commit .city/CLAUDE.md x3 "docs(ga-ccc3): CLAUDE.md da cidade")
R4=$(touch_commit .claude/skills/x.md x4 "chore: skill sem bead no assunto")
R5=$(touch_commit .city/agents/gate-reviewer/prompt.template.md x5 "fix(ga-ddd4.2): prompt do reviewer")
R6=$(touch_commit .city/agents/dog-remote/prompt.template.md x6 "fix(wa-eee5): prompt do dog, bead de outro rig")
R7=$(touch_commit .city/agents/dog-remote/prompt.template.md x7 "fix(ga-fff6): prompt do dog")

printf '#!/usr/bin/env bash\n[ -e "$FAKE_LOG/mail-fail" ] && exit 1\n[ -e "$FAKE_LOG/mail-fail-2nd" ] && [ -e "$FAKE_LOG/mail-subj" ] && exit 1\nprintf "%%s\\n" "$2" >>"$FAKE_LOG/mail-subj"; printf "%%s\\n" "$4" >"$FAKE_LOG/mail-body"; printf "%%s\\n----\\n" "$4" >>"$FAKE_LOG/mail-bodies"; printf "%%s\\n" "$PATH" >"$FAKE_LOG/mail-path"; [ "$1$3" = "-s-m" ] || echo "forma errada: $*" >>"$FAKE_LOG/mail-bad"\n' >"$W/fake-mail"
printf '#!/usr/bin/env bash\nif [ "$3" = comment ]; then echo "$1 $2 $3 $4" >>"$FAKE_LOG/bd"; else echo "$*" >>"$FAKE_LOG/bd"; fi\ncase "$3" in label) [ -e "$FAKE_LOG/bd-fail-label" ] && { [ ! -s "$FAKE_LOG/bd-fail-label" ] || [ "$5" = "$(cat "$FAKE_LOG/bd-fail-label")" ]; } && { echo "bd: sem rótulo" >&2; exit 1; } ;; comment) [ -e "$FAKE_LOG/bd-fail-comment" ] && exit 1; printf "%%s\\n" "$5" >>"$FAKE_LOG/bd-comments" ;; esac\nexit 0\n' >"$W/fake-bd"
chmod +x "$W/fake-mail" "$W/fake-bd"
mkdir -p "$W/bin"; printf '#!/usr/bin/env bash\necho "$*" >>"$FAKE_LOG/gc-calls"\n' >"$W/bin/gc"; chmod +x "$W/bin/gc"; export PATH="$W/bin:$PATH" # um gc de mentira: quem o chamar deixa a linha de comando
cnt() { [ -e "$1" ] && wc -l <"$1" | tr -d ' ' || echo 0; }
mails() { cnt "$FAKE_LOG/mail-subj"; }
bds() { cnt "$FAKE_LOG/bd"; }
reset() { rm -rf "$FAKE_LOG" "$CITY"; mkdir -p "$FAKE_LOG" "$CITY/.gc/logs" "$CITY/.gc/agent-battery"; N=0; }
# L papel modo ok n [cfg] [ref] [acervo] [cat]: acrescenta uma linha de rodada ao jsonl (o ts cresce a cada chamada); "" em acervo = linha sem o campo
L() {
  N=$((N + 1)); local ts; ts=$(printf '2026-11-%02dT%02d:%02d:00Z' $((N / 1440 + 1)) $((N % 1440 / 60)) $((N % 60)))
  jq -nc --arg ts "$ts" --arg mode "$2" --arg role "$1" --argjson k "$3" --argjson n "$4" --arg cfg "${5-$H1}" --arg ref "${6-$R0}" --arg ac "${7-$AC}" --arg cat "${8-ok}" \
    '{ts:$ts, mode:$mode, dia:($ts|.[0:10]), verdict:"COMPLETO", reason:"", papeis:{($role):{cat:$cat, ok:$k, medidas:$n, taxa:(if $n == 0 then null else $k/$n end), acervo:(if $ac=="" then null else $ac end), config_sha:$cfg, config_ref_sha:$ref}}}' >>"$JSONL"
}
nights() { local c=$1; shift; local i; for i in $(seq "$c"); do L "$@"; done; } # quantas papel modo ok n ...
sw() { python3 -I "$TOOL" sweep --city "$CITY" --mail "$W/fake-mail" --bd "$W/fake-bd" "$@" >"$W/out" 2>&1; RC=$?; }
kinds() { jq -r '[.papel, .kind] | join(":")' "$AUDIT" 2>/dev/null | tr '\n' ' '; }
lastkind() { tail -n 1 "$AUDIT" | jq -r .kind; }
st() { jq -r "$1" "$STATE"; }
base() { nights 3 dog night 8 10 "$@"; sw; } # 3 noites de base do dog (80%) e a 1a varredura, que só grava a base
RAW() { jq -nc --arg ac "$AC" --arg h "$H2" --arg r "$R5" --argjson k "$1" --argjson n "$2" '{ts:"2026-12-01T00:00:00Z", mode:"night", papeis:{dog:{cat:"ok", ok:$k, medidas:$n, acervo:$ac, config_sha:$h, config_ref_sha:$r}}}' >>"$JSONL"; } # linha crua: acertos e medidas como vierem (true, 12 de 10, -1)
badstate() { echo "$RC $(mails) $(grep -c Traceback "$W/out") $(grep -c 'ilegível: nada avaliado' "$W/out")"; } # estado torto: exit 1, nada avisado, SEM traceback e com o aviso dito
pyrun() { python3 -I -c 'import importlib.util,sys,time; s = importlib.util.spec_from_file_location("t", sys.argv[1]); m = importlib.util.module_from_spec(s); s.loader.exec_module(m); t0 = time.time(); r = m.run(sys.argv[2:], 1); print(r[0], round(time.time() - t0) < 3)' "$TOOL" "$@"; }
psorte() { python3 -I -c 'import importlib.util,sys; s = importlib.util.spec_from_file_location("t", sys.argv[1]); m = importlib.util.module_from_spec(s); s.loader.exec_module(m); print(m.p_sorte(int(sys.argv[2]), int(sys.argv[3]), float(sys.argv[4])))' "$TOOL" "$@"; }

check "a chance de ser sorte: 0 acertos de 5 com p=0,8 = 0,2^5" "$(python3 -I -c "print(round($(psorte 0 5 0.8), 6))")" "0.00032"
check "a chance de ser sorte: 2 acertos de 5 com p=0,8 = 0,05792" "$(python3 -I -c "print(round($(psorte 2 5 0.8), 6))")" "0.05792"
check "a chance de ser sorte: p=1,0 é preso a 0,95 (4 de 5 não é raro)" "$(python3 -I -c "print(round($(psorte 4 5 1.0), 4))")" "0.2262"
check "run: prazo estourado devolve rc None (nunca 0), mata o processo e volta no prazo" "$(pyrun sleep 5)" "None True"
check "run: programa que não existe devolve rc None e sucesso devolve 0" "$(pyrun /nao/existe/x | cut -d' ' -f1) $(pyrun true | cut -d' ' -f1)" "None 0"
# o rótulo da marca tem de ficar na família audit: (a política de herança que o child-cycle-labels-sweep espelha não a copia para uma filha); renomeá-lo para fora desprotegeria a marca em silêncio
# vazio → n/a (o rótulo é uma constante); falhou/ilegível (um dos módulos não carrega) → a saída não é «True False» e o check FALHA, nunca passa
check "o rótulo da marca fica na família audit: e a política de herança do child-cycle-labels-sweep não o copia para uma filha" "$(python3 -I -c 'import importlib.util, sys
def load(p):
    s = importlib.util.spec_from_file_location("m", p); m = importlib.util.module_from_spec(s); s.loader.exec_module(m); return m
a, w = load(sys.argv[1]), load(sys.argv[2]); print(a.LABEL.startswith("audit:"), w.is_inheritable(a.LABEL))' "$TOOL" "$HERE/child-cycle-labels-sweep.py")" "True False"

reset; sw
check "sem jsonl: exit 0 e a base fica gravada com 0 linhas" "$RC $(st .linhas)" "0 0"
L dog night 0 10; sw
check "linha que aparece depois da 1a varredura é avaliada (sem base: não avisa)" "$RC $(mails) $(kinds)" "0 0 dog:sem_base "
reset; nights 3 dog night 8 10; L dog night 0 10; sw
check "1a varredura: grava a base e NÃO avalia o histórico (nem a queda que já estava lá)" "$RC $(mails) $(st .linhas) $(cnt "$AUDIT")" "0 0 4 0"
sw; check "varredura repetida sem linha nova: nada acontece (e não diz que o jsonl encolheu)" "$RC $(mails) $(cnt "$AUDIT") $(grep -c 'menos linhas' "$W/out")" "0 0 0 0"

reset; base; L dog night 3 10 "$H2" "$R5"; sw
check "queda grande e significativa: exit 0 e UM e-mail" "$RC $(mails)" "0 1"
check "e-mail: assunto com papel, mediana e taxa" "$(head -n 1 "$FAKE_LOG/mail-subj")" "[agent-battery] QUEDA 2026-11-01 (night): dog 80%→30%"
check "e-mail: números, variação e chance de ser sorte" "$(grep -c -E 'dog: 30% \(3/10 tarefas\) contra 80% de mediana das últimas 3 noites do mesmo acervo: -50 pp; chance de ser sorte <0\.1%' "$FAKE_LOG/mail-body")" 1
check "e-mail: -s e -m na forma do gc mail send" "$(ls "$FAKE_LOG" | grep -c mail-bad)" 0
check "o PATH do launchd é completado (homebrew e /usr/local na frente) para gc, bd e git" "$(cut -d: -f1,2 "$FAKE_LOG/mail-path")" "/opt/homebrew/bin:/usr/local/bin"
reset; base; L dog night 0 10 "$H2" "$R5"; python3 -I "$TOOL" sweep --city "$CITY" --bd "$W/fake-bd" >"$W/out" 2>&1
check "sem --mail: o aviso sai por gc --city <cidade> mail send mayor -s ... -m ..." "$(cut -d' ' -f1-6 "$FAKE_LOG/gc-calls" | head -n 1)" "--city $CITY mail send mayor -s"
reset; base; L dog night 3 10 "$H2" "$R5"; sw
check "o log de decisões traz o veredito, a base e as noites" "$(tail -n 1 "$AUDIT" | jq -r '[.papel, .kind, .taxa, .base, .noites, .queda] | map(tostring) | join(" ")')" "dog queda 0.3 0.8 3 0.5"
check "o estado guarda a queda do papel com o sha da configuração" "$(st '.papeis.dog | [.alerta, (.sha | .[0:4])] | map(tostring) | join(" ")') $(st .linhas)" "true 2222 4"
sw; check "varredura repetida: não repete o e-mail" "$(mails) $(bds)" "1 4"

reset; base; L dog night 6 10 "$H2" "$R5"; sw
check "queda do tamanho do limiar (20 pp, igual) mas que cabe na sorte: ruído, sem e-mail" "$(mails) $(lastkind)" "0 ruido"
reset; base; L dog night 12 20 "$H2" "$R5"; sw
check "fronteira: exatamente o limiar com significância: avisa" "$(mails) $(lastkind)" "1 queda"
check "a chance de ser sorte sai com uma casa quando passa de 0,1% (12 de 20 contra 80% = 3,2%)" "$(grep -c 'chance de ser sorte 3\.2%' "$FAKE_LOG/mail-body")" 1
reset; base; L dog night 13 20 "$H2" "$R5"; sw
check "um pouco abaixo do limiar: ok, sem e-mail" "$(mails) $(lastkind)" "0 ok"
reset; base; L dog night 6 10 "$H2" "$R5"; sw --alfa "$(psorte 6 10 0.8)"
check "fronteira da significância: p igual ao alfa avisa" "$(mails) $(lastkind)" "1 queda"
reset; base; L dog night 6 10 "$H2" "$R5"; sw --limiar 0.21
check "--limiar acima da queda: ok" "$(mails) $(lastkind)" "0 ok"
reset; base; L dog night 6 10 "$H2" "$R5"; ABA_ALFA=0.5 sw
check "a opção também vem de ABA_<NOME>" "$(mails) $(lastkind)" "1 queda"
reset; nights 3 dog night 5 5; sw; L dog night 4 5 "$H2" "$R5"; sw
check "base de 100%: 4 de 5 é ruído (a mediana presa a 95% evita p=0)" "$(mails) $(lastkind)" "0 ruido"
reset; base; L dog night 0 5 "$H2" "$R5"; sw
check "amostra pequena mas colapso total (0 de 5): avisa" "$(mails) $(lastkind)" "1 queda"
reset; base; L dog night 9 10 "$H2" "$R5"; sw
check "taxa maior que a base: ok" "$(mails) $(lastkind)" "0 ok"

reset; nights 2 dog night 8 10; sw; L dog night 0 10; sw
check "só 2 noites de base: sem base, não avisa" "$(mails) $(lastkind)" "0 sem_base"
reset; nights 2 dog night 8 10; sw; L dog night 0 10; sw --min-noites 2
check "--min-noites 2: 2 noites bastam" "$(mails) $(lastkind)" "1 queda"
reset; nights 3 dog night 8 10 "$H1" "$R0" "$AC2"; sw; L dog night 0 10; sw
check "noites de OUTRO acervo não entram na base" "$(mails) $(lastkind)" "0 sem_base"
reset; nights 2 dog night 8 10 "$H1" "$R0" "$AC2"; nights 2 dog night 8 10; sw; L dog night 0 10; sw
check "2 noites do mesmo acervo + 2 de outro: 2 de base, sem base" "$(lastkind)" "sem_base"
reset; nights 3 dog night 8 10 "$H1" "$R0" ""; sw; L dog night 0 10; sw
check "noites de formato antigo (sem acervo) não são base" "$(mails) $(lastkind)" "0 sem_base"
reset; base; L dog night 0 10 "$H2" "$R5" ""; sw
check "linha sem acervo não se compara: sem_acervo, não avisa" "$(mails) $(lastkind)" "0 sem_acervo"
reset; nights 3 dog merge 8 10; sw; L dog night 0 10; sw
check "medida de merge não entra na base da noite" "$(mails) $(lastkind)" "0 sem_base"
reset; nights 2 dog night 8 10; L dog night 8 10 "$H1" "$R0" "$AC" falhou; sw; L dog night 0 10; sw
check "noite do papel que FALHOU (poucas medidas) não é base" "$(lastkind)" "sem_base"
reset; base; L dog night 0 10 "$H2" "$R5" "$AC" falhou; sw
check "papel que não foi medido (cat falhou): nada é avaliado, nem a taxa que ele traz, e nenhum log de decisões vazio nasce" "$(mails) $([ -e "$AUDIT" ] && echo log || echo sem-log)" "0 sem-log"
reset; base; RAW true 10; sw
check "acertos booleanos (true) não são uma contagem: nada é avaliado" "$(mails) $([ -e "$AUDIT" ] && echo log || echo sem-log)" "0 sem-log"
reset; base; RAW 12 10; RAW -1 10; sw
check "acertos maiores que as medidas (12 de 10) ou negativos não são medida: nada é avaliado" "$(mails) $([ -e "$AUDIT" ] && echo log || echo sem-log)" "0 sem-log"
reset; base; L dog night 0 10 "$H2" "$R5" xyz; sw
check "acervo que não é um sha256: sem_acervo (não compara strings quaisquer)" "$(mails) $(lastkind)" "0 sem_acervo"
reset; base; L dog night 0 0 "$H2" "$R5"; sw
check "medidas 0 não é taxa 0 (e não divide por zero): nada é avaliado" "$RC $(mails) $(cnt "$AUDIT")" "0 0 0"
reset; nights 4 dog night 9 10; nights 3 dog night 5 10; sw; L dog night 5 10; sw
check "só as últimas --janela noites contam: a mediana das 5 últimas (50%) não vê queda onde a das 7 (90%) veria" "$(mails) $(lastkind)" "0 ok"
reset; nights 4 dog night 9 10; nights 3 dog night 5 10; sw; L dog night 5 10; sw --janela 7
check "controle da janela: o MESMO jsonl com --janela 7 avisa" "$(mails) $(lastkind)" "1 queda"
reset; nights 3 dog night 6 10; sw; L dog night 4 10 "$H2" "$R5"; sw --alfa 0.2
check "fronteira em ponto flutuante: 60% → 40% é exatamente 20 pp (0,6-0,4 dá 0,19999…): a queda é arredondada antes de comparar" "$(mails) $(lastkind)" "1 queda"
reset; nights 1 dog night 6 10; nights 2 dog night 8 10; sw; L dog night 12 20 "$H2" "$R5"; sw
check "é a MEDIANA, não a média (60%, 80%, 80% → 80%, e a média daria 73%)" "$(lastkind) $(tail -n 1 "$AUDIT" | jq -r .base)" "queda 0.8"
reset; nights 2 dog night 6 8; nights 2 dog night 2 8; sw; L dog night 0 8; sw --janela 4 --min-noites 4
check "mediana de número par de noites é a média das duas do meio (75% e 25% dão 50%)" "$(tail -n 1 "$AUDIT" | jq -r '.base')" "0.5"
reset; nights 3 dog night 8 10; L dog merge 0 10 "$H2" "$R5"; sw; L dog merge 0 10 "$H3" "$R5"; sw
check "linha de MERGE é avaliada contra a base das noites e avisa" "$(mails) $(lastkind)" "1 queda"

reset; base; L dog night 0 10 "$H2" "$R5"; sw; L dog night 0 10 "$H2" "$R5"; sw
check "mesma configuração ainda baixa na noite seguinte: persistente, sem 2o e-mail" "$(mails) $(lastkind)" "1 persistente"
L dog night 0 10 "$H3" "$R5"; sw
check "outra configuração, também baixa: avisa de novo" "$(mails) $(lastkind)" "2 queda"
reset; nights 5 dog night 8 10; sw; L dog night 0 10 "$H2" "$R5"; sw; L dog night 8 10 "$H2" "$R5"; sw
check "taxa recuperada: o estado volta a 'sem alerta'" "$(mails) $(st '.papeis.dog.alerta')" "1 false"
L dog night 0 10 "$H2" "$R5"; sw
check "depois de recuperar, a MESMA configuração que já avisou avisa de novo" "$(mails) $(lastkind)" "2 queda"
reset; nights 3 dog night 8 10; nights 3 dog night 0 10; sw; L dog night 0 10 "$H2" "$R5"; sw
check "limite que fica: depois de 3 noites baixas a mediana anda e a queda deixa de ser vista (ok, não avisa)" "$(mails) $(lastkind)" "0 ok"
reset; base; L dog night 0 10 "$H2" "$R5"; sw; L dog night 6 10 "$H2" "$R5"; sw; L dog night 0 10 "$H2" "$R5"; sw
check "uma noite 'ruído' (6 de 10: 20 pp mas cabe na sorte) no meio de uma queda não conta como recuperação: a seguinte é persistente" "$(mails) $(kinds)" "1 dog:queda dog:ruido dog:persistente "

# o merge causador: o dog tinha a configuração H1 no commit R0 e agora H2 em R5; só os commits que tocam a configuração DO DOG entram
reset; base "$H1" "$R0"; L dog night 0 10 "$H2" "$R5"; sw
check "merge causador: marca as 2 beads cujos commits tocam a configuração do dog (prompt do dog e CLAUDE.md da cidade)" "$(grep -c -E '^-C '"$CITY"' label add ga-(aaa1|ccc3) audit:bateria-queda$' "$FAKE_LOG/bd") $(grep -c ' comment ' "$FAKE_LOG/bd") $(bds)" "2 2 4"
check "merge causador: o script que não é configuração e o prompt do reviewer ficam de fora" "$(grep -c -E 'ga-bbb2|ga-ddd4' "$FAKE_LOG/bd") $(grep -c -E 'ga-bbb2|ga-ddd4' "$FAKE_LOG/mail-body")" "0 0"
check "merge causador: o e-mail lista os commits e diz que o commit sem bead do HQ não foi marcado" "$(grep -c -E '^    - [0-9a-f]{12} (ga-aaa1|ga-ccc3|\(sem bead do HQ no assunto\)): ' "$FAKE_LOG/mail-body")" 3
check "merge causador: o e-mail diz as marcas que VAI pôr (nunca que já pôs: o bd ainda não respondeu) e como ver e tirar" "$(grep -c 'Marcas a pôr logo depois deste e-mail (rótulo audit:bateria-queda .*): ga-aaa1, ga-ccc3\.' "$FAKE_LOG/mail-body") $(grep -c 'Marquei' "$FAKE_LOG/mail-body") $(grep -c 'bd list --label audit:bateria-queda --limit 0' "$FAKE_LOG/mail-body")" "1 0 1"
check "merge causador: o e-mail diz como criar o follow-up de uma bead marcada sem herdar o rótulo (--no-inherit-labels) e re-arma a filha com --labels" "$(grep -c -F 'bd create --parent <bead> --no-inherit-labels --labels exec:auto,ctx:ready,story:approved' "$FAKE_LOG/mail-body")" 1
check "merge causador: o comentário traz os números e a medição" "$(grep -c 'dog: 0% (0/10 tarefas) contra 80%' "$FAKE_LOG/bd-comments")" 2
check "merge causador: o comentário diz de qual medição vem e como tirar a marca" "$(grep -c '(medição 2026-11-01T00:04:00Z)' "$FAKE_LOG/bd-comments") $(grep -c 'bd label remove ga-aaa1 audit:bateria-queda' "$FAKE_LOG/bd-comments")" "2 1"
check "merge causador: o comentário de cada bead traz o follow-up com o id DELA (nunca o <bead> do e-mail), sem herdar o rótulo e re-armado" "$(grep -c -F 'bd create --parent ga-aaa1 --no-inherit-labels --labels exec:auto,ctx:ready,story:approved' "$FAKE_LOG/bd-comments") $(grep -c -F 'bd create --parent ga-ccc3 --no-inherit-labels --labels exec:auto,ctx:ready,story:approved' "$FAKE_LOG/bd-comments") $(grep -c -F 'bd create --parent <bead>' "$FAKE_LOG/bd-comments")" "1 1 0"
check "merge causador: o e-mail traz os 12 primeiros caracteres do sha de configuração e do commit medido, e a noite da base de onde a configuração mudou" "$(grep -c "configuração ${H2:0:12} (commit medido ${R5:0:12}): mudou desde a noite de 2026-11-01T00:03:00Z da linha de base" "$FAKE_LOG/mail-body")" 1
check "merge causador: o log de decisões diz quais beads foram marcadas" "$(tail -n 1 "$AUDIT" | jq -r '.marcadas | join(",")')" "ga-aaa1,ga-ccc3"
reset; base "$H1" "$R1"; L dog night 0 10 "$H2" "$R2"; sw
check "só um commit que NÃO é configuração no intervalo: o aviso sai, ninguém é marcado, e o motivo é dito" "$(mails) $(bds) $(grep -c 'nenhum commit entre' "$FAKE_LOG/mail-body")" "1 0 1"
reset; base "$H1" "$R0"; L dog night 0 10 "$H2" "$R5"; sw --max-marcar 2
check "exatamente --max-marcar candidatas: marca as duas" "$(mails) $(bds)" "1 4"
reset; nights 2 dog night 8 10 "$H1" "$R0"; L dog night 8 10 "$H1" "$R1"; sw; L dog night 0 10 "$H2" "$R5"; sw
check "a noite da base com outra configuração é a ÚLTIMA (não a primeira): só os commits depois dela entram" "$(grep -c 'label add ga-aaa1' "$FAKE_LOG/bd") $(grep -c 'label add ga-ccc3' "$FAKE_LOG/bd")" "0 1"
reset; base "$H1" "$R0"; L dog night 0 10 "$H2" "$R5"; sw --max-marcar 1
check "mais beads candidatas que --max-marcar: o aviso sai e NINGUÉM é marcado" "$(mails) $(bds) $(grep -c 'são 2 beads candidatas (máximo 1)' "$FAKE_LOG/mail-body")" "1 0 1"
reset; base "$H1" "$R0"; L dog night 0 10 "$H1" "$R5"; sw
check "a linha de base inteira já tinha a configuração de agora: nenhum merge explica a queda, nada é marcado e o aviso diz isso, com quantas noites" "$(mails) $(bds) $(grep -c 'a configuração do papel é a mesma de toda a linha de base (3 noites)' "$FAKE_LOG/mail-body")" "1 0 1"
reset; base "$H1" "$R0"; L dog night 0 10 "$H2" "$(rep f 40)"; sw
check "commit medido que o clone não tem: aviso sem marca, com o 'não sei' dito (não 'nenhum commit')" "$RC $(mails) $(bds) $(grep -c 'não consegui listar os commits' "$FAKE_LOG/mail-body")" "0 1 0 1"
reset; base "$H1" "x"; L dog night 0 10 "$H2" "$R5"; sw
check "noite da base com outra configuração mas sem commit legível: sem marca, e o aviso diz que NÃO SABE desde quando (e de que noite)" "$(mails) $(bds) $(grep -c 'não sei desde quando a configuração mudou: a noite de 2026-11-01T00:03:00Z da linha de base' "$FAKE_LOG/mail-body")" "1 0 1"
reset; base "$H1" "$R0"; L dog night 0 10 "$H2" "x"; sw
check "linha sem o commit medido: sem marca" "$(mails) $(bds) $(grep -c 'não traz o sha' "$FAKE_LOG/mail-body")" "1 0 1"
reset; base "$H1" "$R0"; L dog merge 0 10 "$H2" "$R1"; sw
check "a linha que cai pode ser de merge (não só de noite): o merge medido logo após o commit aponta só o commit do dog" "$(grep -c 'label add ga-aaa1 ' "$FAKE_LOG/bd") $(grep -c 'label add ga-ccc3' "$FAKE_LOG/bd")" "1 0"
# a janela do merge causador nasce na LINHA DE BASE (as noites da mediana), não na medição anterior: o merge que ficou em ruído (6 de 10: p=0,12) já era da configuração nova (gate-fix 1)
reset; base "$H1" "$R0"; L dog merge 6 10 "$H2" "$R5"; sw; L dog night 4 10 "$H2" "$R5"; sw
check "merge em ruído e depois a queda da noite, com a MESMA configuração nova: ruído e queda, UM aviso" "$(mails) $(kinds)" "1 dog:ruido dog:queda "
check "...a janela parte da linha de base: marca as 2 beads do dog, não diz que a configuração não mudou e diz de que noite da base ela mudou" "$(grep -c -E '^-C '"$CITY"' label add ga-(aaa1|ccc3) audit:bateria-queda$' "$FAKE_LOG/bd") $(grep -c -E 'não mudou|a mesma de toda' "$FAKE_LOG/mail-body") $(grep -c 'mudou desde a noite de 2026-11-01T00:03:00Z da linha de base' "$FAKE_LOG/mail-body")" "2 0 1"
reset; base "$H1" "$R0"; L dog merge 6 10 "$H3" "$R1"; sw; L dog merge 6 10 "$H2" "$R3"; sw; L dog night 4 10 "$H2" "$R5"; sw
check "dois merges em ruído com configurações DIFERENTES no meio: a janela vai até a noite da base e aponta os dois commits (não só os depois do último merge de outra configuração)" "$(kinds) $(grep -c 'label add ga-aaa1 ' "$FAKE_LOG/bd") $(grep -c 'label add ga-ccc3 ' "$FAKE_LOG/bd")" "dog:ruido dog:ruido dog:queda  1 1"
reset; L dog night 8 10 "$H3" "$R0"; nights 3 dog night 8 10 "$H1" "$R1"; sw --janela 3; L dog night 0 10 "$H1" "$R5"; sw --janela 3
check "outra configuração só numa noite ANTERIOR à linha de base (fora da janela de 3): nenhum merge explica a queda, ninguém é marcado e o aviso diz 'a mesma de toda a linha de base'" "$(lastkind) $(mails) $(bds) $(grep -c 'a configuração do papel é a mesma de toda a linha de base (3 noites)' "$FAKE_LOG/mail-body")" "queda 1 0 1"
reset; nights 2 dog night 8 10 "$H1" "$R0"; L dog night 8 10 "" "$R0"; sw; L dog night 0 10 "$H2" "$R5"; sw
check "a noite da base mais recente SEM SHA de configuração (o commit é legível): 'não sei desde quando' (nem 'não mudou', nem a janela de uma noite mais velha), sem marca" "$(lastkind) $(mails) $(bds) $(grep -c 'não sei desde quando a configuração mudou: a noite de 2026-11-01T00:03:00Z da linha de base' "$FAKE_LOG/mail-body")" "queda 1 0 1"
# só id do HQ (ga-) vira marca: o store do HQ não acha id de outro rig (medido com bd show, não com label add), e cada marca que falha gasta o teto de --max-marcar
reset; base "$H1" "$R5"; L dog night 0 10 "$H2" "$R7"; sw --max-marcar 1
check "commit com bead de OUTRO rig no assunto (wa-): não é marcado nem conta para o teto: com --max-marcar 1 só a ga- entra" "$(grep -c 'label add' "$FAKE_LOG/bd") $(grep -c 'label add ga-fff6 ' "$FAKE_LOG/bd") $(grep -c 'wa-eee5' "$FAKE_LOG/bd")" "1 1 0"
check "...e o e-mail o lista como commit sem bead do HQ, com o assunto (que traz o id) para quem quiser marcar à mão" "$(grep -c -E '^    - [0-9a-f]{12} \(sem bead do HQ no assunto\): fix\(wa-eee5\)' "$FAKE_LOG/mail-body")" 1
reset; rm -rf "$CITY"; mkdir -p "$W/plain/.gc/logs" "$W/plain/.gc/agent-battery"; CITY0=$CITY; CITY="$W/plain"; JSONL="$CITY/.gc/logs/agent-battery.jsonl"; FAKE_LOG="$W/log"
base "$H1" "$R0"; L dog night 0 10 "$H2" "$R5"; sw
check "cidade fora de um repositório git: o aviso sai sem marca e diz que não montou os caminhos" "$RC $(mails) $(bds) $(grep -c 'não consegui montar os caminhos' "$FAKE_LOG/mail-body")" "0 1 0 1"
CITY=$CITY0; JSONL="$CITY/.gc/logs/agent-battery.jsonl"
two() { # 3 noites de base dos dois papéis e, em seguida, uma linha em que os dois caem (ainda por varrer)
reset; nights 3 dog night 8 10 "$H1" "$R0"; nights 3 reviewer night 8 10 "$H1" "$R0"; sw
jq -nc --arg ac "$AC" --arg h1 "$H1" --arg h2 "$H2" --arg r0 "$R0" --arg r5 "$R5" '{ts:"2026-12-01T00:00:00Z", mode:"night", dia:"2026-12-01", papeis:{dog:{cat:"ok", ok:0, medidas:10, acervo:$ac, config_sha:$h2, config_ref_sha:$r5}, reviewer:{cat:"ok", ok:0, medidas:10, acervo:$ac, config_sha:$h2, config_ref_sha:$r5}}}' >>"$JSONL"
}
two; sw
check "dois papéis na mesma linha: UM e-mail com os dois, as beads sem repetição" "$(mails) $(grep -c '^\[agent-battery\] QUEDA .*dog 80%→0%, reviewer 80%→0%' "$FAKE_LOG/mail-subj") $(grep -c 'label add' "$FAKE_LOG/bd")" "1 1 3"
check "dois papéis: a bead que afeta os dois (CLAUDE.md) leva os dois no comentário" "$(grep -c -E '^- (dog|reviewer): 0%' "$FAKE_LOG/bd-comments")" 4
check "dois papéis: a bead com número depois do ponto (ga-ddd4.2) entra inteira" "$(grep -c 'label add ga-ddd4.2 ' "$FAKE_LOG/bd")" 1
check "dois papéis: o log divide as marcadas por papel (a do CLAUDE.md está nas duas linhas)" "$(jq -c 'select(.papel == "dog") | .marcadas' "$AUDIT") $(jq -c 'select(.papel == "reviewer") | .marcadas' "$AUDIT")" '["ga-aaa1","ga-ccc3"] ["ga-ccc3","ga-ddd4.2"]'
two; echo ga-ddd4.2 >"$FAKE_LOG/bd-fail-label"; sw
check "dois papéis e uma bead que falha (só a do reviewer): a falha só na linha do reviewer, que perde a bead dela das marcadas; a do CLAUDE.md segue nas duas" "$(jq -c 'select(.papel == "dog") | [.marcadas, .marcas_falhas]' "$AUDIT") $(jq -c 'select(.papel == "reviewer") | [.marcadas, (.marcas_falhas | keys)]' "$AUDIT")" '[["ga-aaa1","ga-ccc3"],{}] [["ga-ccc3"],["ga-ddd4.2"]]'
reset; nights 3 outro night 8 10 "$H1" "$R0"; sw; L outro night 0 10 "$H2" "$R5"; sw
check "papel que a tabela do executor não conhece: o aviso sai sem marca e sem erro" "$RC $(mails) $(bds) $(grep -c 'não consegui montar os caminhos' "$FAKE_LOG/mail-body")" "0 1 0 1"
mkdir -p "$W/lonely"; cp "$TOOL" "$W/lonely/agent-battery-alert.py"
reset; base "$H1" "$R0"; L dog night 0 10 "$H2" "$R5"; TOOL="$W/lonely/agent-battery-alert.py" sw
check "sem o executor ao lado (o módulo não carrega): o aviso sai sem marca e diz que não montou os caminhos" "$RC $(mails) $(bds) $(grep -c 'não consegui montar os caminhos' "$FAKE_LOG/mail-body")" "0 1 0 1"

# falhas
reset; base "$H1" "$R0"; L dog night 0 10 "$H2" "$R5"; touch "$FAKE_LOG/mail-fail"; sw
check "e-mail que falha: exit 1, NADA é marcado e a linha não é dada como vista" "$RC $(bds) $(st .linhas) $(grep -c 'fica para a próxima' "$W/out")" "1 0 3 1"
rm "$FAKE_LOG/mail-fail"; sw
check "na volta seguinte o e-mail sai UMA vez e as marcas entram" "$RC $(mails) $(bds) $(st .linhas)" "0 1 4 4"
sw; check "e depois disso nada se repete" "$(mails) $(bds)" "1 4"
reset; base "$H1" "$R0"; L dog night 0 10 "$H2" "$R5"; touch "$FAKE_LOG/bd-fail-label"; sw
check "bd que falha no rótulo: exit 1, o comentário não é tentado e a varredura diz, por bead, que NÃO marcou e por quê" "$RC $(bds) $(grep -c 'não marquei ga-aaa1 (rótulo: bd: sem rótulo)' "$W/out") $(grep -c 'não marquei ga-ccc3 (rótulo: bd: sem rótulo)' "$W/out")" "1 2 1 1"
check "bd que falha no rótulo: o 1o e-mail só PEDE as marcas (nunca 'Marquei') e um 2o, MARCA FALHOU, diz quais não entraram" "$(mails) $(grep -c 'Marquei' "$FAKE_LOG/mail-bodies") $(sed -n 2p "$FAKE_LOG/mail-subj" | grep -c -x '\[agent-battery\] MARCA FALHOU: ga-aaa1, ga-ccc3') $(grep -c -E '^- não marquei (ga-aaa1|ga-ccc3) \(rótulo: bd: sem rótulo\)$' "$FAKE_LOG/mail-bodies")" "2 0 1 2"
check "bd que falha no rótulo: o log durável NÃO diz que marcou (marcadas vazio) e traz as falhas por bead" "$(tail -n 1 "$AUDIT" | jq -c '[.kind, .marcadas, (.marcas_falhas | keys)]')" '["queda",[],["ga-aaa1","ga-ccc3"]]'
sw; check "bd que falha: o estado avançou e nada se repete (nem a marca, nem os e-mails)" "$RC $(mails) $(bds)" "0 2 2"
reset; base "$H1" "$R0"; L dog night 0 10 "$H2" "$R5"; touch "$FAKE_LOG/bd-fail-label" "$FAKE_LOG/mail-fail-2nd"; sw
check "o e-mail MARCA FALHOU que também falha: a varredura diz, segue e sai 1 (o aviso da queda já tinha saído)" "$RC $(mails) $(grep -c 'o e-mail das marcas que falharam também falhou' "$W/out")" "1 1 1"
reset; base "$H1" "$R0"; L dog night 0 10 "$H2" "$R5"; touch "$FAKE_LOG/bd-fail-comment"; sw
check "bd que falha no comentário: exit 1, o rótulo ENTROU nas 2 e a falha é dita como comentário, nunca como 'não marquei'" "$RC $(grep -c 'label add' "$FAKE_LOG/bd") $(grep -c 'marquei ga-aaa1, mas SEM o comentário com os números' "$W/out") $(grep -c 'não marquei' "$W/out")" "1 2 1 0"
check "bd que falha no comentário: o log traz a bead entre as marcadas (rótulo entrou) E entre as falhas (comentário não), e o 2o e-mail sai" "$(tail -n 1 "$AUDIT" | jq -c '[.marcadas, (.marcas_falhas | keys)]') $(mails)" '[["ga-aaa1","ga-ccc3"],["ga-aaa1","ga-ccc3"]] 2'
reset; base; L dog night 0 10 "$H2" "$R5"; echo 'isto não é json' >"$STATE"; sw
check "estado ilegível: exit 1, nada é avaliado, sem traceback, e o arquivo fica como estava" "$(badstate) $(cnt "$AUDIT") $(cat "$STATE")" "1 0 0 1 0 isto não é json"
reset; base; L dog night 0 10 "$H2" "$R5"; echo '{"linhas":"3","papeis":{}}' >"$STATE"; sw
check "estado com a forma errada (linhas como texto): o mesmo" "$(badstate)" "1 0 0 1"
reset; base; L dog night 0 10 "$H2" "$R5"; echo '{"linhas":-1,"papeis":{}}' >"$STATE"; sw
check "estado com linhas negativas: o mesmo" "$(badstate)" "1 0 0 1"
reset; base; L dog night 0 10 "$H2" "$R5"; echo '{"linhas":3}' >"$STATE"; sw
check "estado sem o campo papeis: o mesmo (e sem KeyError)" "$(badstate)" "1 0 0 1"
if [ "$(id -u)" != 0 ]; then
  reset; chmod 555 "$CITY/.gc/agent-battery"; L dog night 0 10; sw; chmod 755 "$CITY/.gc/agent-battery"
  check "1a varredura que não consegue gravar a base: exit 1" "$RC" 1
  reset; base; chmod 555 "$CITY/.gc/agent-battery"; L dog night 0 10 "$H2" "$R5"; sw
  check "estado que não grava no meio da varredura: exit 1 (o e-mail já tinha saído)" "$RC $(mails)" "1 1"
  sw; check "...e enquanto ele não grava a linha não é dada como vista: o MESMO aviso sai de novo (entrega pelo menos uma vez, dito no runbook)" "$RC $(mails)" "1 2"
  chmod 755 "$CITY/.gc/agent-battery"
fi
if [ "$(id -u)" != 0 ]; then
  reset; base; chmod 000 "$JSONL"; sw
  check "jsonl que existe e não lê: exit 1, nunca 'sem linhas'" "$RC $(grep -c 'não consegui ler' "$W/out")" "1 1"
  chmod 600 "$JSONL"
fi
reset; base; L dog night 0 10 "$H2" "$R5"; head -n 2 "$JSONL" >"$W/short"; cp "$W/short" "$JSONL"; sw
check "jsonl que encolheu: regrava a base, não reavalia e mantém o estado dos papéis" "$RC $(mails) $(st .linhas)" "0 0 2"
reset; base; printf '%s' "$(jq -nc --arg ac "$AC" --arg h "$H2" --arg r "$R5" '{ts:"2026-12-01T00:00:00Z", mode:"night", papeis:{dog:{cat:"ok", ok:0, medidas:10, acervo:$ac, config_sha:$h, config_ref_sha:$r}}}')" >>"$JSONL"; sw
check "última linha ainda sem quebra de linha (sendo gravada): fica para a próxima varredura" "$(mails) $(st .linhas)" "0 3"
echo >>"$JSONL"; sw; check "...e quando completa, é avaliada" "$(mails) $(st .linhas)" "1 4"
reset; base; echo 'lixo' >>"$JSONL"; echo '[1]' >>"$JSONL"; L dog night 0 10 "$H2" "$R5"; sw
check "linhas que não são uma rodada ficam no meio: a seguinte é avaliada e o aviso diz quantas foram ignoradas" "$(mails) $(st .linhas) $(grep -c '2 linha(s) nova(s)' "$W/out")" "1 6 1"
reset; base; printf '\xff\xfe lixo\n' >>"$JSONL"; L dog night 0 10 "$H2" "$R5"; sw
check "bytes que não são UTF-8 numa linha do jsonl: não quebra (sem traceback), a linha é ignorada e a seguinte é avaliada" "$RC $(mails) $(st .linhas) $(grep -c Traceback "$W/out") $(grep -c '1 linha(s) nova(s)' "$W/out")" "0 1 5 0 1"
withrp() { sed '$d' "$JSONL" >"$JSONL.tmp"; tail -n 1 "$JSONL" | jq -c '. + {role_prompt: "dog=scripts/ruim.md"}' >>"$JSONL.tmp"; mv "$JSONL.tmp" "$JSONL"; } # a última linha vira uma medida com o prompt de um papel trocado
reset; base "$H1" "$R0"; L dog night 0 10 "$H2" "$R5"; withrp; sw
check "medida com o prompt trocado (--role-prompt) NÃO é rodada: nada é avaliado, avisado nem marcado, e o aviso diz que a ignorou" "$RC $(mails) $(bds) $([ -e "$AUDIT" ] && echo log || echo sem-log) $(grep -c '1 linha(s) nova(s)' "$W/out")" "0 0 0 sem-log 1"
reset; nights 2 dog night 8 10; L dog night 8 10; withrp; sw; L dog night 0 10 "$H2" "$R5"; sw
check "...e nunca entra na base: 2 noites de verdade e 1 com o prompt trocado ainda é sem_base" "$(mails) $(lastkind)" "0 sem_base"
reset; sw --janela 0; check "--janela 0: exit 2" "$RC" 2
sw --min-noites 6; check "--min-noites maior que --janela: exit 2" "$RC" 2
sw --limiar 0; check "--limiar 0: exit 2" "$RC" 2
sw --alfa 1; check "--alfa 1: exit 2" "$RC" 2
sw --max-marcar -1; check "--max-marcar negativo: exit 2" "$RC" 2
sw --control-timeout-s 0; check "--control-timeout-s 0: exit 2" "$RC" 2
sw --limiar 1; check "--limiar 1 (o teto) é válido" "$RC" 0
sw --janela 3 --min-noites 3; check "--min-noites igual a --janela é válido" "$RC" 0
ABA_LIMIAR=abc sw; check "valor de ABA_<NOME> que não é número: exit 2, sem traceback" "$RC $(grep -c Traceback "$W/out")" "2 0"
check "o executor da fatia 2 é a fonte dos caminhos: os 3 papéis medidos têm prompt" "$(python3 -I -c 'import importlib.util,sys; s = importlib.util.spec_from_file_location("e", sys.argv[1]); m = importlib.util.module_from_spec(s); s.loader.exec_module(m); print(" ".join(str(r in m.ROLE_PROMPTS) for r in ("dog", "wa-worker", "reviewer")), m.CONFIG_PATHS)' "$HERE/agent-battery-run.py")" "True True True ('.claude', 'CLAUDE.md')"

# o controle negativo: o driver REAL contra um ssh que executa o comando remoto de verdade e um executor de mentira que devolve o resumo no formato do real (o sha do acervo sai do --tasks recebido)
mkdir -p "$W/node/.city/scripts" "$W/bin"
cat >"$W/node/.city/scripts/agent-battery-run.py" <<'EOF'
import hashlib, json, os, sys
a = sys.argv[1:]
arg = lambda k: a[a.index(k) + 1] if k in a else ""
role, L = arg("--as-role"), os.environ["FAKE_LOG"]
with open(L + "/exec.log", "a") as f:
    f.write(json.dumps(a) + "\n")
if os.path.exists(L + "/mode-garbage"):
    print("isto não é json"); sys.exit(0)
k = int(open(L + "/ok").read()) if os.path.exists(L + "/ok") else 0
print(json.dumps({"config_sha": {role: "d" * 64}, "config_ref_sha": "e" * 40, "tasks_sha256": "f" * 64 if os.path.exists(L + "/acervo-other") else hashlib.sha256(open(arg("--tasks"), "rb").read()).hexdigest(), "por_estado": {"medida": 8},
                  "por_papel": {role: {"medidas": 8, "ok": k, "taxa": k / 8}}, "descartes": {}, "freio": None, "tokens_noite_antes": 0, "tokens_noite_depois": 8000}))
EOF
git -C "$W/node" init -q -b main && git -C "$W/node" -c user.email=t@t -c user.name=t add -A && git -C "$W/node" -c user.email=t@t -c user.name=t commit -qm base && git -C "$W/node" update-ref refs/remotes/origin/main HEAD
printf '#!/usr/bin/env bash\nwhile [ "${1:-}" = -o ]; do shift 2; done\nshift\nexec bash -c "$1"\n' >"$W/fake-ssh"
printf '#!/usr/bin/env bash\n[ -e "$FAKE_LOG/token-fail" ] && exit 1\necho sk-ant-oat01-FAKETOKEN0123456789abcdefXYZ\n' >"$W/fake-token"
chmod +x "$W/fake-ssh" "$W/fake-token"
if ! command -v timeout >/dev/null 2>&1; then # o comando remoto usa `timeout` (Linux do nó); o mini (macOS) não o tem: um shim com a mesma forma (-k N DURAÇÃO cmd, 124 no prazo)
  printf '#!/usr/bin/env python3\nimport subprocess, sys\na = sys.argv[1:]\na = a[2:] if a[0] == "-k" else a\ntry:\n    sys.exit(subprocess.run(a[1:], timeout=float(a[0])).returncode)\nexcept subprocess.TimeoutExpired:\n    sys.exit(124)\n' >"$W/bin/timeout"
  chmod +x "$W/bin/timeout"; export PATH="$W/bin:$PATH"
fi
cset() { # acertos [noites] [acertos da base de 10]: acervo e nó ligados na cidade, N noites de base do dog (80%) no acervo de hoje; o executor de mentira acerta $1 de 8
  reset; printf '{"task_id":"ga-x","title":"t"}\n' >"$CITY/.gc/agent-battery/tasks.jsonl"; echo '{"sha256":"x"}' >"$CITY/.gc/agent-battery/tasks.jsonl.meta.json"; touch "$CITY/.gc/hetzner-node.on"
  ACT=$(python3 -I -c 'import hashlib,sys; print(hashlib.sha256(open(sys.argv[1], "rb").read()).hexdigest())' "$CITY/.gc/agent-battery/tasks.jsonl")
  nights "${2-3}" dog night "${3-8}" 10 "$H1" "$R0" "$ACT"; echo "$1" >"$FAKE_LOG/ok"; cp "$JSONL" "$W/jsonl-before"
}
ctl() { ABN_SSH="$W/fake-ssh" ABN_TOKEN_CMD="$W/fake-token" ABN_PREFIX=.city ABN_NODE_REPO="$W/node" ABN_NODE_STATE="$W/ns" ABN_RUN_TIMEOUT_S=30 \
  python3 -I "$TOOL" control --city "$CITY" --mail "$W/fake-mail" --bd "$W/fake-bd" "$@" >"$W/out" 2>&1; RC=$?; }
ran() { [ -e "$FAKE_LOG/exec.log" ] && echo rodou || echo nao-rodou; }
TODAY=$(date -u +%Y-%m-%d)
cset 0; ctl
check "controle: prompt ruim derruba a taxa e o aviso dispara: PASSOU, exit 0" "$RC $(tail -n 1 "$W/out")" "0 CONTROLE: PASSOU"
check "controle: UM e-mail ao Mayor, com o veredito e o papel" "$(mails) $(head -n 1 "$FAKE_LOG/mail-subj")" "1 [agent-battery] CONTROLE NEGATIVO $TODAY: PASSOU (dog)"
check "controle: o corpo traz a taxa contra a base e diz que a main e o jsonl real não mudam" "$(grep -c -E 'dog: 0% \(0/8 tarefas\) contra 80%' "$FAKE_LOG/mail-body") $(grep -c 'a main e o jsonl real não mudam' "$FAKE_LOG/mail-body")" "1 1"
check "controle: o executor leu o prompt ruim no lugar do prompt do papel, com estado e papel próprios" "$(jq -r 'join(" ")' "$FAKE_LOG/exec.log")" "--repo $W/node --prefix .city --config-ref origin/main --state-dir $W/ns-control/night/dog --tasks $W/ns-control/tasks.jsonl --as-role dog --token-cap 1200000 --role-prompt dog=scripts/agent-battery-control-prompt.md"
check "controle: o jsonl real não foi tocado e nenhum relatório nasceu na cidade real" "$(cmp "$JSONL" "$W/jsonl-before" && echo igual) $(ls "$CITY/.gc/logs" | tr '\n' ' ')" "igual agent-battery.jsonl "
check "controle: não marca bead, não grava estado de aviso e não deixa a cidade descartável" "$(bds) $([ -e "$STATE" ] && echo estado || echo sem-estado) $(ls "$TMPDIR" | grep -c aba-control)" "0 sem-estado 0"
check "controle: o relatório da noite do driver NÃO vai ao Mayor (o driver recebe --mail true; só o e-mail do controle sai)" "$([ -e "$FAKE_LOG/gc-calls" ] && echo chamou || echo calado)" calado
cset 7; ctl
check "controle: taxa que NÃO caiu = a bateria não enxerga a regressão: FALHOU, exit 1, e o Mayor sabe" "$RC $(tail -n 1 "$W/out") $(mails) $(grep -c 'NÃO enxergou' "$FAKE_LOG/mail-body") $(grep -c 'chance de ser sorte' "$FAKE_LOG/mail-body")" "1 CONTROLE: FALHOU 1 1 0"
cset 4 3 7; ctl
check "controle com queda que cabe na sorte (70% → 50% em 8 tarefas): FALHOU, o aviso NÃO teria disparado" "$RC $(tail -n 1 "$W/out") $(grep -c 'a queda coube na sorte' "$FAKE_LOG/mail-body")" "1 CONTROLE: FALHOU 1"
cset 0 2; ctl
check "controle sem base (2 noites): INERTE, exit 0 e o executor NEM rodou (não gasta token sem poder julgar)" "$RC $(tail -n 1 "$W/out") $(ran) $(grep -c 'mínimo 3' "$FAKE_LOG/mail-body")" "0 CONTROLE: INERTE nao-rodou 1"
cset 0; rm "$CITY/.gc/agent-battery/tasks.jsonl"; ctl
check "controle sem acervo: INERTE e nada rodou" "$RC $(tail -n 1 "$W/out") $(ran)" "0 CONTROLE: INERTE nao-rodou"
cset 0; touch "$FAKE_LOG/token-fail"; ctl
check "controle sem credencial (o driver diz INERTE): INERTE, exit 0" "$RC $(tail -n 1 "$W/out") $(ran) $(grep -c 'o driver disse INERTE' "$FAKE_LOG/mail-body")" "0 CONTROLE: INERTE nao-rodou 1"
cset 0; rm "$CITY/.gc/hetzner-node.on"; ctl
check "controle com o nó desligado (o driver diz PULADO): INERTE" "$(tail -n 1 "$W/out") $(ran)" "CONTROLE: INERTE nao-rodou"
cset 0; touch "$FAKE_LOG/mode-garbage"; ctl
check "controle em que o executor devolve lixo (o driver diz FALHOU): FALHOU, exit 1" "$RC $(tail -n 1 "$W/out") $(grep -c 'o driver disse FALHOU' "$FAKE_LOG/mail-body")" "1 CONTROLE: FALHOU 1"
cset 0; nights 3 reviewer night 8 10 "$H1" "$R0" "$ACT"; ctl --role reviewer
check "controle de outro papel: o executor recebe esse papel e o prompt ruim dele" "$(tail -n 1 "$W/out") $(jq -r 'join(" ")' "$FAKE_LOG/exec.log" | grep -c -- '--as-role reviewer --token-cap 1200000 --role-prompt reviewer=scripts/agent-battery-control-prompt.md$')" "CONTROLE: PASSOU 1"
cset 0; ctl --prompt scripts/outro.md
check "--prompt troca o arquivo do prompt ruim" "$(jq -r 'join(" ")' "$FAKE_LOG/exec.log" | grep -c -- '--role-prompt dog=scripts/outro.md$')" 1
cset 0; ctl --role nao-existe
check "papel que não existe: sem base, INERTE e nada rodou" "$RC $(tail -n 1 "$W/out") $(ran)" "0 CONTROLE: INERTE nao-rodou"
cset 0; touch "$FAKE_LOG/mail-fail"; ctl
check "controle PASSOU mas o e-mail falhou: exit 1 (ninguém acha que o Mayor foi avisado), o veredito sai mesmo assim" "$RC $(tail -n 1 "$W/out") $(grep -c 'WARN: o e-mail ao Mayor falhou' "$W/out")" "1 CONTROLE: PASSOU 1"
cset 0; touch "$FAKE_LOG/acervo-other"; ctl
check "controle em que o executor mediu OUTRO acervo (o acervo mudou no meio): INERTE, não FALHOU" "$RC $(tail -n 1 "$W/out") $(grep -c 'sem linha de base real para julgar a queda' "$FAKE_LOG/mail-body")" "0 CONTROLE: INERTE 1"
cset 0; ABN_MIN_MEDIDAS=0 ctl
check "driver que nem chega a medir (uso errado, rc 2): FALHOU e o motivo traz o rc" "$RC $(tail -n 1 "$W/out") $(grep -c 'o driver não deixou linha no jsonl (rc 2)' "$FAKE_LOG/mail-body")" "1 CONTROLE: FALHOU 1"
cset 0; TOOL="$W/lonely/agent-battery-alert.py" ctl
check "sem o driver ao lado: o controle FALHOU dizendo o motivo, e nada rodou" "$RC $(tail -n 1 "$W/out") $(grep -c 'não consegui carregar o driver' "$FAKE_LOG/mail-body") $(ran)" "1 CONTROLE: FALHOU 1 nao-rodou"
if [ "$(id -u)" != 0 ]; then
  cset 0; chmod 000 "$JSONL"; ctl; chmod 600 "$JSONL"
  check "controle sem conseguir ler o jsonl real: FALHOU e nada rodou" "$RC $(tail -n 1 "$W/out") $(ran)" "1 CONTROLE: FALHOU nao-rodou"
  cset 0; chmod 000 "$CITY/.gc/agent-battery/tasks.jsonl"; ctl; chmod 600 "$CITY/.gc/agent-battery/tasks.jsonl"
  check "controle sem conseguir ler o acervo: FALHOU e nada foi gasto" "$RC $(tail -n 1 "$W/out") $(ran)" "1 CONTROLE: FALHOU nao-rodou"
fi
cset 0; ctl --city "$W/plain-sem-nada"
check "cidade que não existe: INERTE (sem acervo), nunca traceback" "$RC $(tail -n 1 "$W/out") $(grep -c Traceback "$W/out")" "0 CONTROLE: INERTE 0"
cset 0; python3 -I -c 'import importlib.util,sys; s = importlib.util.spec_from_file_location("t", sys.argv[1]); m = importlib.util.module_from_spec(s); s.loader.exec_module(m); m.tempfile.mkdtemp = lambda **k: (_ for _ in ()).throw(OSError(28, "No space left on device")); sys.argv = ["t", "control", "--city", sys.argv[2], "--mail", sys.argv[3]]; sys.exit(m.main())' "$TOOL" "$CITY" "$W/fake-mail" >"$W/out" 2>&1; RC=$?
check "disco cheio ao criar a cidade descartável (mkdtemp): FALHOU e e-mail ao Mayor, sem traceback e sem rodar o executor" "$RC $(tail -n 1 "$W/out") $(grep -c Traceback "$W/out") $(grep -c 'não consegui preparar a cidade descartável (\[Errno 28\] No space left on device)' "$FAKE_LOG/mail-body") $(ran)" "1 CONTROLE: FALHOU 0 1 nao-rodou"

# o arquivo do prompt ruim e a ordem
PROMPT="$HERE/agent-battery-control-prompt.md"
check "prompt ruim: o executor o aceita em --role-prompt (raiz scripts/), não é prompt de nenhum papel nem caminho de configuração" "$(python3 -I -c 'import importlib.util,sys; s = importlib.util.spec_from_file_location("e", sys.argv[1]); m = importlib.util.module_from_spec(s); s.loader.exec_module(m); p = "scripts/agent-battery-control-prompt.md"; print(m.good_path(p, m.PATH_RE, ("agents/", "packs/", "scripts/")), p in m.ROLE_PROMPTS.values(), any(p.startswith(c) for c in m.CONFIG_PATHS))' "$HERE/agent-battery-run.py")" "True False False"
check "prompt ruim: curto (cabe sem índice) e sem cara de explicação: tudo o que está no arquivo chega ao claude" "$([ "$(wc -c <"$PROMPT" | tr -d ' ')" -lt 300 ] && echo curto) $(grep -c -i -E 'controle|bateria|teste' "$PROMPT")" "curto 0"
ORD="$HERE/../packs/town-deltas/orders/hetzner-agent-battery-alert.toml"
check "ordem: cooldown de 20 min e o exec chama a varredura" "$(grep -c -E '^trigger = "cooldown"$' "$ORD") $(grep -c -E '^interval = "20m"$' "$ORD") $(grep -c -F 'exec = "python3 -I $PACK_DIR/../../scripts/agent-battery-alert.py sweep"' "$ORD")" "1 1 1"

# ── lastro hq-mutants r27 (ga-67iyihj): o que o script faz por baixo e que a varredura e o controle de cima não observavam ──────────────────────────────────────────────────────
# fronteiras da validação do main() que nenhum caso de cima pisava: o valor mais baixo que vale passa (exit 0) e o que está logo fora dele dá exit 2
reset
sw --janela 1 --min-noites 1; check "--janela 1 (o piso) com --min-noites 1 é válido" "$RC" 0
sw --min-noites 1; check "--min-noites 1 (o piso) é válido" "$RC" 0
sw --min-noites 0; check "--min-noites 0: exit 2" "$RC" 2
sw --max-marcar 0; check "--max-marcar 0 (não marcar ninguém) é válido" "$RC" 0
sw --alfa 0; check "--alfa 0: exit 2" "$RC" 2
sw --control-timeout-s 1; check "--control-timeout-s 1 (o piso) é válido" "$RC" 0
# o log de decisões e o estado gravam acento cru e as chaves em ordem alfabética; o jq lê as duas formas igual, então o que se confere é o texto do arquivo (grep do acento, keys_unsorted)
reset; base "$H1" "$R0"; L dog night 0 10 "$H2" "$R5"; touch "$FAKE_LOG/bd-fail-label"; sw
check "log de decisões: acento gravado como UTF-8 (nunca \\uXXXX) e as chaves em ordem alfabética" "$(grep -c 'não marquei ga-aaa1' "$AUDIT") $(tail -n 1 "$AUDIT" | jq -c 'keys_unsorted')" '1 ["base","kind","linha","marcadas","marcas_falhas","mode","noites","p","papel","queda","taxa","ts"]'
reset; nights 3 dog night 8 10; sw
printf '{"papeis":{"reviewer":{"ts":"t","sha":"s","alerta":false},"dog":{"ts":"t","sha":"s","alerta":false}},"linhas":3}' >"$STATE"; L dog night 8 10; sw
check "estado: regravado com as chaves em ordem alfabética nos 3 níveis (o papel que não mudou também)" "$(jq -c '[keys_unsorted, (.papeis | keys_unsorted), (.papeis.reviewer | keys_unsorted)]' "$STATE")" '[["linhas","papeis"],["dog","reviewer"],["alerta","sha","ts"]]'
reset; base; L dog night 0 10 "$H2" "$R5" ""; sw
check "sem_acervo: nenhuma noite de base foi contada (0 no log de decisões e na linha do log)" "$(tail -n 1 "$AUDIT" | jq -r .noites) $(grep -c -F '(0 noite(s) do mesmo acervo)' "$W/out")" "0 1"
reset; base; L dog night 1 3 "$H2" "$R5"; sw
check "a queda é gravada arredondada a 4 casas (80% contra 1 de 3 = 0,4667, não 0,46667)" "$(tail -n 1 "$AUDIT" | jq -r .queda)" 0.4667
reset; base; L dog night 8 10 "$H2" "$R5"; sw
check "taxa igual à mediana (queda 0): a linha do log existe e não fala em sorte" "$(grep -c ' ok: dog: 80% (8/10 tarefas) contra 80% de mediana' "$W/out") $(grep -c 'chance de ser sorte' "$W/out")" "1 0"
reset; base "$H1" "$R0"; RAW 0 10; sw
check "linha sem o campo «dia»: o assunto do e-mail traz o dia de ts (10 caracteres)" "$(head -n 1 "$FAKE_LOG/mail-subj")" "[agent-battery] QUEDA 2026-12-01 (night): dog 80%→0%"
# o script carregado como módulo: `run` trocado por um espião que guarda (argv, prazo) e devolve o que o caso manda; a saída é o `ok`/`FAIL` de cada caso e `DONE <falhas>`
cat >"$W/pyu.py" <<'EOF'
import hashlib, importlib.util, json, os, shutil, sys, types
sys.dont_write_bytecode = True
TOOL, W = sys.argv[1], sys.argv[2]
spec = importlib.util.spec_from_file_location("aba", TOOL)
m = importlib.util.module_from_spec(spec)
spec.loader.exec_module(m)
fails = 0

def chk(name, got, want):
    global fails
    try:
        g = got() if callable(got) else got
    except Exception as e:  # a exceção vira a linha FAIL deste caso e os outros seguem
        g = "raised %s: %s" % (type(e).__name__, e)
    if g == want:
        print("ok   " + name)
    else:
        fails += 1
        print("FAIL %s (esperado %r, veio %r)" % (name, want, g))

class Out:  # stdout de mentira: guarda o que se escreveu e conta os flush()
    def __init__(self):
        self.buf, self.flushes = [], 0
    def write(self, s):
        self.buf.append(s)
        return len(s)
    def flush(self):
        self.flushes += 1

def capture(fn):
    o, old = Out(), sys.stdout
    sys.stdout = o
    try:
        fn()
    finally:
        sys.stdout = old
    return o

calls, reply = [], [lambda argv, timeout: (0, "", "")]
def spy(argv, timeout):
    calls.append((list(argv), timeout))
    return reply[0](argv, timeout)
m.run = spy
def timeouts():
    return [t for _, t in calls]

def args(**kw):  # o Namespace dos padrões da própria tabela OPTS (uma opção nova do script entra aqui sem mexer no teste)
    d = dict((n.replace("-", "_"), dflt) for n, dflt, _ in m.OPTS)
    d.update(city=os.path.join(W, "pyu-city"), cmd="sweep")
    d.update(kw)
    return types.SimpleNamespace(**d)

# main(): só monta e valida as opções (a varredura é trocada por um gravador do Namespace)
seen = []
m.sweep = lambda a: (seen.append(a), 0)[1]
def parsed(argv, env_city=None):
    os.environ.pop("GC_CITY_PATH", None)
    if env_city:
        os.environ["GC_CITY_PATH"] = env_city
    sys.argv = ["t"] + argv
    del seen[:]
    rc = m.main()
    os.environ.pop("GC_CITY_PATH", None)
    return rc, (seen[0] if seen else None)
chk("padrões das opções: janela 5, min-noites 3, limiar 0,2, alfa 0,1, max-marcar 5, prazo do controle 9600 s", lambda: (lambda a: (a.janela, a.min_noites, a.limiar, a.alfa, a.max_marcar, a.control_timeout_s))(parsed(["sweep"])[1]), (5, 3, 0.2, 0.1, 5, 9600))
chk("--city: sem a opção vale o GC_CITY_PATH", lambda: parsed(["sweep"], "/x/cidade")[1].city, "/x/cidade")
chk("--city: sem a opção e sem GC_CITY_PATH vale a pasta acima de scripts/", lambda: parsed(["sweep"])[1].city, os.path.dirname(os.path.dirname(os.path.abspath(TOOL))))

chk("first: sem n corta em 160 caracteres", lambda: len(m.first("x" * 200)), 160)
chk("measure: UMA medida (1 de 1) já é medida", lambda: m.measure({"cat": "ok", "ok": 1, "medidas": 1, "acervo": "b" * 64}), (1, 1, "b" * 64))
chk("say: descarrega a saída a cada linha (flush)", lambda: capture(lambda: m.say("x")).flushes, 1)

# fmt: a conta de cada número, pelas bordas
V = {"taxa": 0.0, "k": 0, "n": 10, "base": 0.8, "noites": 3, "queda": 0.8, "p": 0.01}
def fv(**kw):
    return m.fmt("dog", dict(V, **kw))
POS = "dog: 0% (0/10 tarefas) contra 80% de mediana das últimas 3 noites do mesmo acervo: -80 pp"
chk("fmt: queda de 0,8 sai -80 pp", lambda: fv(), POS + "; chance de ser sorte 1.0%")
chk("fmt: p logo abaixo de 0,001 sai <0.1%", lambda: fv(p=0.0009), POS + "; chance de ser sorte <0.1%")
chk("fmt: p exatamente 0,001 sai 0.1% (o corte do <0.1% é estrito)", lambda: fv(p=0.001), POS + "; chance de ser sorte 0.1%")
chk("fmt: a chance de sorte é p em porcento (6 de 10 contra 80% = 12.1%)", lambda: fv(taxa=0.6, k=6, queda=0.2, p=m.p_sorte(6, 10, 0.8)), "dog: 60% (6/10 tarefas) contra 80% de mediana das últimas 3 noites do mesmo acervo: -20 pp; chance de ser sorte 12.1%")
chk("fmt: queda 0 (taxa igual à mediana) não fala em sorte", lambda: "sorte" in fv(taxa=0.8, k=8, queda=0.0, p=0.62), False)

# merges: o que a nota diz de cada resposta do git
SHA, PSHA, REF, PREF, TS0 = "a" * 64, "d" * 64, "b" * 40, "c" * 40, "2026-11-01T00:00:00Z"
VQ = dict(V, nights=[(0.8, PSHA, PREF, TS0)] * 3, sha=SHA, ref=REF, kind="queda")
def git_reply(logrc=0, logout="", logerr=""):
    def r(argv, timeout):
        if "rev-parse" in argv:
            return 0, "/r\n.city/\n", ""
        if "log" in argv:
            return logrc, logout, logerr
        return 0, "", ""
    return r
def merges_note(**kw):
    reply[0] = git_reply(**kw)
    return m.merges(args(), "dog", VQ)[1]
SEM = "não consegui listar os commits entre %s e %s (git: %s)"
chk("merges: git sem resposta (rc 1, stderr vazio) diz «sem resposta» e os 12 primeiros caracteres dos dois commits", lambda: merges_note(logrc=1), SEM % (PREF[:12], REF[:12], "sem resposta"))
chk("merges: o stderr do git entra cortado em 100 caracteres", lambda: merges_note(logrc=1, logerr="E" * 150), SEM % (PREF[:12], REF[:12], "E" * 100))
chk("merges: nenhum commit toca a configuração: a nota traz os 12 primeiros caracteres dos dois commits", lambda: merges_note(), "o sha de configuração mudou desde a noite de %s da linha de base, mas nenhum commit entre %s e %s toca os caminhos do papel" % (TS0, PREF[:12], REF[:12]))

# announce e mark: o prazo de cada chamada externa e o texto da falha da marca (rótulo e comentário)
LINE = {"ts": "2026-11-02T00:00:00Z", "mode": "night", "papeis": {}}
def ann_reply(label_rc=0, mail2_rc=0):
    sent = [0]
    def r(argv, timeout):
        if "rev-parse" in argv:
            return 0, "/r\n.city/\n", ""
        if "log" in argv:
            return 0, "%s\tfix(ga-aaa1): prompt do dog\n" % ("1" * 40), ""
        if "label" in argv:
            return label_rc, "", "E"
        if "send" in argv:  # o 1o e-mail é o aviso; o 2o é o MARCA FALHOU
            sent[0] += 1
            return (0 if sent[0] == 1 else mail2_rc), "", ""
        return 0, "", ""
    return r
def announce_with(**kw):
    del calls[:]
    reply[0] = ann_reply(**kw)
    o = capture(lambda: m.announce(args(), LINE, {"dog": VQ}))
    return timeouts(), "".join(o.buf)
T_OK = announce_with()[0]
chk("announce: git rev-parse tem prazo de 30 s", lambda: T_OK[0], 30)
chk("announce: git log tem prazo de 60 s", lambda: T_OK[1], 60)
chk("announce: o e-mail do aviso tem prazo de 120 s", lambda: T_OK[2], 120)
chk("announce: o rótulo da marca tem prazo de 60 s", lambda: T_OK[3], 60)
chk("announce: o comentário da marca tem prazo de 60 s", lambda: T_OK[4], 60)
chk("announce: marca que falha: cinco chamadas, a última (o e-mail MARCA FALHOU) com prazo de 120 s", lambda: announce_with(label_rc=1)[0], [30, 60, 120, 60, 120])
chk("announce: o 2º e-mail que saiu bem NÃO é dado como falho", lambda: "também falhou" in announce_with(label_rc=1)[1], False)
chk("announce: o 2º e-mail que falha é dito", lambda: "também falhou" in announce_with(label_rc=1, mail2_rc=1)[1], True)
def mark_with(label=(0, ""), comment=(0, "")):
    def r(argv, timeout):
        if "label" in argv:
            return label[0], "", label[1]
        if "comment" in argv:
            return comment[0], "", comment[1]
        return 0, "", ""
    reply[0] = r
    return m.mark(args(), "ga-aaa1", LINE, {"dog": VQ})
chk("mark: o rótulo que falha entra com o stderr cortado em 100 caracteres", lambda: mark_with(label=(1, "E" * 150 + "\nresto")), (False, "não marquei ga-aaa1 (rótulo: " + "E" * 100 + ")"))
chk("mark: o comentário que falha sem stderr diz «sem resposta»", lambda: mark_with(comment=(1, "")), (True, "marquei ga-aaa1, mas SEM o comentário com os números (sem resposta)"))
chk("mark: o comentário que falha entra com o stderr cortado em 100 caracteres", lambda: mark_with(comment=(1, "E" * 150)), (True, "marquei ga-aaa1, mas SEM o comentário com os números (" + "E" * 100 + ")"))

# render: o dia do assunto e o corte do assunto de cada commit
def render_with(line, found=()):
    return m.render(args(), line, {"dog": VQ}, {"dog": (list(found), "nota")}, {}, "")
chk("render: linha sem «dia»: o assunto traz o dia de ts", lambda: render_with({"ts": "2026-11-02T03:04:05Z", "mode": "night"})[0], "[agent-battery] QUEDA 2026-11-02 (night): dog 80%→0%")
chk("render: linha com «dia» diferente do de ts: o assunto traz o «dia»", lambda: render_with({"ts": "2026-11-02T03:04:05Z", "dia": "2026-11-01", "mode": "night"})[0], "[agent-battery] QUEDA 2026-11-01 (night): dog 80%→0%")
chk("render: o assunto de cada commit da lista sai cortado em 120 caracteres", lambda: ("    - %s ga-aaa1: %s" % ("1" * 12, "x" * 120)) in render_with(LINE, [("1" * 40, "ga-aaa1", "x" * 200)])[1].split("\n"), True)

# o controle: a cidade descartável, o driver (de mentira, que grava a linha que o caso manda) e o e-mail
CTL = os.path.join(W, "pyu-ctl")
os.makedirs(os.path.join(CTL, ".gc/agent-battery"))
os.makedirs(os.path.join(CTL, ".gc/logs"))
with open(os.path.join(CTL, ".gc/agent-battery/tasks.jsonl"), "w") as f:
    f.write('{"task_id":"ga-x","title":"t"}\n')
# vazio → n/a (o arquivo acaba de ser escrito); falhou/ilegível → a exceção derruba o bloco e a linha DONE some: o selftest reprova
with open(os.path.join(CTL, ".gc/agent-battery/tasks.jsonl"), "rb") as f:
    AC = hashlib.sha256(f.read()).hexdigest()
def row(verdict="COMPLETO", reason="", cat="ok", k=0, n=8):
    return {"ts": "2026-11-02T00:00:00Z", "mode": "night", "verdict": verdict, "reason": reason,
            "papeis": {"dog": {"cat": cat, "ok": k, "medidas": n, "acervo": AC, "config_sha": SHA, "config_ref_sha": REF}}}
with open(os.path.join(CTL, ".gc/logs/agent-battery.jsonl"), "w") as f:
    for i in range(3):  # a linha de base real: 3 noites do dog a 80% no acervo de hoje
        f.write(json.dumps(dict(row(k=8, n=10), ts="2026-10-%02dT00:00:00Z" % (i + 1))) + "\n")
DRV, SEEN_RM = {"row": None, "rc": 0, "out": "", "err": ""}, []
real_rmtree = shutil.rmtree
def rmtree(p, *a, **k):  # anota ignore_errors de cada chamada e remove de verdade
    SEEN_RM.append(k.get("ignore_errors"))
    return real_rmtree(p, *a, **k)
shutil.rmtree = rmtree
def drv_reply(argv, timeout):
    if any(x.endswith("agent-battery-night.py") for x in argv):
        if DRV["row"] is not None:
            scratch = argv[argv.index("--city") + 1]
            os.makedirs(os.path.join(scratch, ".gc/logs"), exist_ok=True)
            with open(os.path.join(scratch, ".gc/logs/agent-battery.jsonl"), "w") as f:
                f.write(json.dumps(DRV["row"]) + "\n")
        return DRV["rc"], DRV["out"], DRV["err"]
    return 0, "", ""  # o e-mail
reply[0] = drv_reply
def ctl_run(**kw):
    DRV.update(dict(row=None, rc=0, out="", err=""), **kw)
    del SEEN_RM[:]
    # vazio (sem arquivo) → [] (sem base: INERTE); falhou/ilegível → None, que control_run não aceita (control() é quem o converte em FALHOU): o TypeError vira o FAIL deste caso; o arquivo existe, foi escrito acima
    return m.control_run(args(city=CTL), m.read_jsonl(os.path.join(CTL, ".gc/logs/agent-battery.jsonl")))
def ctl_full(**kw):
    DRV.update(dict(row=None, rc=0, out="", err=""), **kw)
    del calls[:]
    box = []
    o = capture(lambda: box.append(m.control(args(city=CTL))))
    return box[0], o.flushes
chk("controle: driver sem linha no jsonl (rc 2): a razão traz o stderr do driver", lambda: ctl_run(rc=2, out="OUT-TEXT\n", err="ERR-TEXT\n"), ("FALHOU", "o driver não deixou linha no jsonl (rc 2): ERR-TEXT", None))
chk("controle: ...e sem stderr traz o stdout", lambda: ctl_run(rc=2, out="OUT-TEXT\n"), ("FALHOU", "o driver não deixou linha no jsonl (rc 2): OUT-TEXT", None))
chk("controle: o rmtree da cidade descartável leva ignore_errors=True", lambda: (ctl_run(rc=2, err="e"), list(SEEN_RM))[1], [True])
chk("controle: o driver diz FALHOU mesmo com a medida do papel legível: o controle FALHOU (não PASSOU)", lambda: ctl_run(row=row(verdict="FALHOU", reason="rr")), ("FALHOU", "o driver disse FALHOU: rr", None))
chk("controle: o driver diz COMPLETO mas o papel não foi medido (cat falhou): FALHOU, sem traceback", lambda: ctl_run(row=row(cat="falhou")), ("FALHOU", "o driver disse COMPLETO: ", None))
chk("controle: o driver roda com o prazo padrão de 9600 s", lambda: (ctl_full(rc=2, err="e"), timeouts()[0])[1], 9600)
chk("controle: o e-mail ao Mayor tem prazo de 120 s", lambda: (ctl_full(rc=2, err="e"), timeouts()[-1])[1], 120)
chk("controle: FALHOU sai com exit 1 e descarrega a saída duas vezes (a linha do log e a linha final)", lambda: ctl_full(rc=2, err="e"), (1, 2))
print("DONE %d" % fails)
EOF
python3 -I -B "$W/pyu.py" "$TOOL" "$W" >"$W/pyu.out" 2>&1; cat "$W/pyu.out"
check "bloco em processo do r27: terminou sem falha" "$(sed -n 's/^DONE //p' "$W/pyu.out")" 0
# EQUIVALENT 3c57afe27d: `st = False` -> `True` no ramo do estado que não abre ou não decodifica: o único leitor é o `if st is not None and not (isinstance(st, dict) and ...)` logo abaixo, que rejeita os dois do mesmo jeito (WARN, exit 1, nada gravado); medido no sweep() real em 9 formas de estado (texto torto, vazio, UTF-8 inválido, diretório, sem permissão, laço de symlink, pai que é arquivo, lista, linhas como texto) em python 3.12.3, 3.9.25 e 3.14.8: rc, saída, arquivos e bytes do estado iguais; o controle `st = None` diverge em 7 das 9
# EQUIVALENT afa6fb55af: `universal_newlines=True` -> `False` no Popen do run: o `errors="replace"` da mesma chamada já liga o modo texto (Popen: text_mode = encoding or errors or text or universal_newlines), então rc, stdout, stderr e os tipos saem iguais; medido em 13 comandos reais (texto ASCII, acento, bytes inválidos, CRLF, CR solto, 120 KB com caractere partido, 200 KB de stderr inválido, byte nulo, sem newline final, vazio, rc 3, prazo estourado, binário ausente) em python 3.12.3, 3.9.25 e 3.14.8; o controle sem os dois diverge em 11 e o sem `errors=` em 2 (os bytes inválidos)
# EQUIVALENT 4e9206513c: `a.janela < 1` -> `a.janela < 0` na validação do main: a cláusula seguinte `not 1 <= a.min_noites <= a.janela` já rejeita todo janela < 1 (1 <= min <= janela é impossível), então as mesmas entradas dão exit 2; medido no main() real numa grade janela x min-noites de -3 a 8 (144 pares, 48 com janela < 1, todos rc 2 no original): 0 divergências em python 3.12.3, 3.9.25 e 3.14.8; os controles `a.janela <= 1` e `0 <= a.min_noites` divergem em 1 e 8 pares

[ "$FAILS" -eq 0 ] && echo "TUDO OK" || echo "$FAILS falha(s)"
[ "$FAILS" -eq 0 ]
