#!/usr/bin/env bash
# motherduck-inventario.selftest.sh — testa scripts/mini64/motherduck-inventario.py (ga-ke5w2ie.13) numa árvore de MENTIRA: nada real é lido, rede e MotherDuck nem entram.
#
# ## Contents
#   Árvore plantada · Seções · Como rodar
#
# ÁRVORE   14 arquivos de texto com sinal ou isca (conexão, token, menção, teste, doc, plist, config, changelog, anotação de tipo, classe Tailwind, latin-1, md: solto),
#          1 binário, 1 link, 1 repo aninhado, node_modules; a contagem esperada de cada categoria vem do que está plantado aqui, não do script.
# SEÇÕES   contagem · falsos positivos · só leitura · tsv · catraca · não apurado · limite de tamanho · marcador nuvem-por-desenho · uso · sintaxe
# COMO RODAR  bash scripts/mini64/motherduck-inventario.selftest.sh   ·   MDINV_ST_SUT=<arquivo> · MDINV_ST_PY=<python3> · MDINV_ST_B32=<bash 3.2: confere o -n>
set -uo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
SUT="${MDINV_ST_SUT:-$HERE/motherduck-inventario.py}"
PY="$(command -v "${MDINV_ST_PY:-python3}")" || { echo "FATAL: python3 não encontrado"; exit 1; }
[ -f "$SUT" ] || { echo "FATAL: motherduck-inventario.py não encontrado em $SUT"; exit 1; }
W="$(mktemp -d "${TMPDIR:-/tmp}/mdinv-selftest.XXXXXX")" || { echo "FATAL: mktemp"; exit 1; }
case "$W" in */mdinv-selftest.??????) ;; *) echo "FATAL: diretório de trabalho estranho: $W"; exit 1 ;; esac
trap 'chmod -R u+rwx "$W" 2>/dev/null; rm -rf "$W"' EXIT
PASS=0; FAIL=0; OUT=""; ERR=""; RC=0
ok()   { PASS=$((PASS+1)); printf 'ok   - %s\n' "$1"; }
nope() { FAIL=$((FAIL+1)); printf 'FAIL - %s\n' "$1"; [ -n "$OUT" ] && printf '%s\n' "$OUT" | sed 's/^/        | /' | tail -n 24; [ -n "$ERR" ] && printf '%s\n' "$ERR" | sed 's/^/        ! /' | tail -n 6; return 0; }
eq()    { if [ "$1" = "$2" ]; then ok "$3"; else nope "$3 (obtido '$1', esperado '$2')"; fi; }
has()   { case "$1" in *"$2"*) ok "$3" ;; *) nope "$3 (faltou: $2)" ;; esac; }
hasnt() { case "$1" in *"$2"*) nope "$3 (não devia ter: $2)" ;; *) ok "$3" ;; esac; }
section() { printf '\n== %s\n' "$1"; }
run() { OUT="$("$PY" -I "$SUT" "$@" 2> "$W/err")"; RC=$?; ERR="$(cat "$W/err")"; }
row() { printf '%-10s %8d %6d %9d %6d' "$@"; }
ROOT=""; mk() { local p="$ROOT/$1"; shift; mkdir -p "$(dirname "$p")" && printf '%s\n' "$@" > "$p"; }

T="$W/t"; ROOT="$T"
mk lib/db.py 'con = duckdb.connect(f"md:{DB}?motherduck_token={tok}")' 'con.execute("INSERT INTO t VALUES (1)")'
mk scripts/leitor.py "con = duckdb.connect('md:real_estate')" 'con.execute("SELECT 1")'
mk scripts/cofre.py 'tok = subprocess.check_output(["secret", "motherduck-token"])' 'con.execute("create or replace table t as select 1")'
mk scripts/cita.py '# manda para o MotherDuck de noite'
mk tests/test_x.py 'duckdb.connect("md:x")' 'con.execute("DELETE FROM t")'
mk docs/a.md 'Use `md:real_estate` para ligar ao MotherDuck.'
mk scripts/tipo.py 'def f(md: Path): pass'
mk web/pagina.html '<div class="md:flex">oi</div>'
mk launchd/com.x.plist '<key>MOTHERDUCK_TOKEN</key>'
mk lib/mds.d/c.json '{"fonte": "MotherDuck"}'
mk changelog.d/x.json '{"nota": "MotherDuck"}'
mk cfg/baseline.yaml 'banco: "md:real_estate"'
mk cfg/solto.yaml 'fonte: md:real_estate?motherduck_token=abc'
printf 'motherduck\0\1\2' > "$T/dados.bin"; ln -s lib/db.py "$T/link.py"; printf '# caf\351\n' > "$T/scripts/latin1.py"
mk aninhado/.git 'gitdir: /x'; mk aninhado/dup.py "con = duckdb.connect('md:real_estate')"
mk node_modules/pkg/x.js "var c = 'md:real_estate';"
antes="$(cd "$T" && { find . | LC_ALL=C sort; find . -type f | LC_ALL=C sort | xargs cksum; })"

section "contagem"
run --raiz "t=$T" --tsv "$W/a.tsv"
eq "$RC" 0 "rc 0 com tudo legível"
has "$OUT" "varridos 14 · binários 1 · grandes 0 (não varridos) · links 1 · repos aninhados 1 (pulados) · NÃO LIDOS 0" "cabeçalho conta o que varreu (inclui latin-1 e yaml sem sinal), o que pulou e os não lidos"
has "$OUT" "$(row codigo 2 1 1 4)" "código: 2 conexão, 1 token, 1 menciona"
has "$OUT" "$(row teste 1 0 0 1)" "teste fica à parte (a conexão do teste não é viva)"
has "$OUT" "$(row launchd 0 1 0 1)" "plist: token"
has "$OUT" "$(row config 1 1 1 3)" "config: a conexão entre aspas, o md: solto (só token) e a menção do json"
has "$OUT" "$(row doc 0 0 1 1)" "doc: md: em crase NÃO é conexão, a palavra é menção"
has "$OUT" "$(row changelog 0 0 1 1)" "changelog à parte"
has "$OUT" "escritor provável (código com conexão/token e DML): 2 de 3" "escritor: o INSERT e o CREATE OR REPLACE; o DELETE do teste e o leitor não"
has "$OUT" "bancos nas strings de conexão (arquivos): real_estate=2, x=1" "nomes de banco; a f-string com chaves não dá nome"
has "$OUT" "TOTAL: conexão md: viva (código+config+launchd) 3 · escritor provável 2 · raízes não apuradas 0 de 1" "total conta só o que é vivo"
has "$OUT" "veredito: completo (rc 0)" "veredito completo"

section "falsos positivos e pulados"
tsv="$(cat "$W/a.tsv")"
hasnt "$tsv" "scripts/tipo.py" "anotação (md: Path) não conta"
hasnt "$tsv" "web/pagina.html" "classe Tailwind não conta"
has "$tsv" "$(printf 't\tconfig\ttoken\tn\t-\tcfg/solto.yaml')" "md: sem aspa colada (limite documentado) só conta como token"
hasnt "$tsv" "aninhado/dup.py" "repo aninhado é pulado (o código repetido não conta duas vezes)"
hasnt "$tsv" "node_modules" "node_modules é podado"
hasnt "$tsv" "dados.bin" "binário não vira sinal"
hasnt "$tsv" "link.py" "link simbólico não conta em dobro"

section "só leitura"
depois="$(cd "$T" && { find . | LC_ALL=C sort; find . -type f | LC_ALL=C sort | xargs cksum; })"
eq "$depois" "$antes" "a árvore varrida ficou idêntica (nomes e cksum)"

section "tsv"
eq "$(wc -l < "$W/a.tsv" | tr -d ' ')" 12 "1 cabeçalho + 11 arquivos com sinal"
eq "$(sed -n 1p "$W/a.tsv")" "$(printf 'raiz\tcategoria\tsinal\tescritor\tbancos\tcaminho')" "cabeçalho do tsv"
eq "$(sed -n 2p "$W/a.tsv")" "$(printf 't\tcodigo\tconexao\ts\t-\tlib/db.py')" "1ª linha: ordem categoria, sinal, caminho; escritor s"
has "$tsv" "$(printf 't\tcodigo\tconexao\tn\treal_estate\tscripts/leitor.py')" "banco da conexão no tsv"
has "$tsv" "$(printf 't\tcodigo\ttoken\ts\t-\tscripts/cofre.py')" "token com escrita marca s"
run --raiz "t=$T" --tsv "$W/b.tsv"
eq "$(cmp -s "$W/a.tsv" "$W/b.tsv" && echo igual)" igual "duas rodadas dão o mesmo tsv"

section "catraca"
run --raiz "t=$T" --teto-conexao 3; eq "$RC" 0 "teto = viva (3): passa"
run --raiz "t=$T" --teto-conexao 2; eq "$RC" 1 "teto 2 < 3: rc 1"; has "$OUT" "veredito: CATRACA estourada, 3 > teto 2 (rc 1)" "a mensagem diz os dois números"
run --raiz "t=$T" --teto-conexao 0; eq "$RC" 1 "teto 0 também reprova"

section "não apurado (rc 3)"
run --raiz "t=$T" --raiz "nada=$W/nao-existe"
eq "$RC" 3 "raiz inexistente: rc 3"
has "$OUT" "== nada ($W/nao-existe): NÃO APURADO — não é uma pasta" "diz qual raiz"
has "$OUT" "raízes não apuradas 1 de 2" "o total conta a raiz que faltou"
has "$OUT" "== t (" "a outra raiz continua sendo relatada"
run --raiz "arq=$T/lib/db.py"; eq "$RC" 3 "raiz que é arquivo: rc 3"
run --raiz "t=$T" --tsv "$W/sem-pasta/out.tsv"; eq "$RC" 3 "tsv que não grava: rc 3"; has "$ERR" "NÃO APURADO: não gravei" "o erro vai ao stderr"
ROOT="$W/u"; mk scripts/ok.py '# MotherDuck'; mk scripts/trancado.py "con = duckdb.connect('md:real_estate')"; mk scripts/fechada/z.py '# MotherDuck'
chmod 000 "$W/u/scripts/trancado.py" "$W/u/scripts/fechada"
if [ -r "$W/u/scripts/trancado.py" ]; then echo "skip - rodando como root: chmod 000 não impede a leitura"; else
  run --raiz "u=$W/u"; eq "$RC" 3 "arquivo e pasta ilegíveis: rc 3"
  has "$OUT" "NÃO LIDOS 2" "conta os dois"
  has "$OUT" "NÃO APURADO: " "lista quais"
  run --raiz "u=$W/u" --teto-conexao 99; eq "$RC" 3 "com catraca passando, o 3 vence"
  run --raiz "u=$W/u" --teto-conexao 0; eq "$RC" 3 "com catraca estourada, o 3 vence o 1"
fi
chmod -R u+rwx "$W/u"

section "limite de tamanho"
ROOT="$W/g"; mk grande.py "con = duckdb.connect('md:real_estate')  # linha comprida o bastante para passar do teto"; mk pequeno.py '# MotherDuck'
MD_INV_MAX_BYTES=60 run --raiz "g=$W/g"
has "$OUT" "grandes 1 (não varridos)" "arquivo acima do teto é contado à parte"
has "$OUT" "$(row codigo 0 0 1 1)" "e a conexão dele NÃO vira «sem sinal» nem conexão: só o pequeno entra"

section "marcador nuvem-por-desenho (ga-ke5w2ie.13.3.7.1)"
ROOT="$W/n"
RAZAO='confere o ESTADO ATUAL da nuvem: a réplica daria ok sobre dado velho'
mk scripts/fica.py "# md-inventario: nuvem-por-desenho — $RAZAO" "con = duckdb.connect('md:real_estate')"
mk scripts/fica.js "// md-inventario: nuvem-por-desenho - $RAZAO" "const c = 'md:real_estate';"
mk scripts/curto.py '# md-inventario: nuvem-por-desenho — curto' "con = duckdb.connect('md:real_estate')"
mk scripts/fim_de_linha.py "con = duckdb.connect('md:real_estate')  # md-inventario: nuvem-por-desenho — $RAZAO"
mk scripts/sem.py "con = duckdb.connect('md:real_estate')"
mk scripts/so_token.py "# md-inventario: nuvem-por-desenho — $RAZAO" 'tok = subprocess.check_output(["secret", "motherduck-token"])'
mk tests/test_fica.py "# md-inventario: nuvem-por-desenho — $RAZAO" "duckdb.connect('md:x')"
mk docs/n.md "Marque com \`# md-inventario: nuvem-por-desenho — $RAZAO\` o que fica."
run --raiz "n=$W/n" --tsv "$W/n.tsv" --teto-conexao 3
eq "$RC" 0 "teto 3 = só as 3 conexões que seguem na conta (sem.py, curto.py, fim_de_linha.py): passa"
has "$OUT" "$(row codigo 3 1 0 4)" "código: o marcador com razão sai da coluna conexão; o sem razão, o de fim de linha e o sem marcador ficam; o só-token fica token"
has "$OUT" "$(row teste 1 0 0 1)" "marcador em teste não muda nada"
has "$OUT" "ficam no MotherDuck por desenho (marcador nuvem-por-desenho, fora da catraca): 2 — scripts/fica.js, scripts/fica.py" "linha própria: quem ficou de fora da conta (hífen simples também vale)"
has "$OUT" "AVISO: marcador nuvem-por-desenho SEM razão de 20+ caracteres (o arquivo continua na catraca): scripts/curto.py, scripts/fim_de_linha.py" "razão curta e marcador fora de linha própria avisam, e não tiram da conta"
has "$OUT" "TOTAL: conexão md: viva (código+config+launchd) 3 ·" "o total vivo não conta o marcado"
tsvn="$(cat "$W/n.tsv")"
has "$tsvn" "$(printf 'n\tcodigo\tnuvem\tn\treal_estate\tscripts/fica.py')" "tsv: sinal nuvem, escritor n"
has "$tsvn" "$(printf 'n\tcodigo\tconexao\tn\treal_estate\tscripts/curto.py')" "tsv: o de razão curta segue conexao"
has "$tsvn" "$(printf 'n\tcodigo\ttoken\tn\t-\tscripts/so_token.py')" "tsv: marcador sem conexão não isenta: segue token"
run --raiz "n=$W/n" --teto-conexao 2
eq "$RC" 1 "teto 2 < 3: o marcado não deixa a catraca folgar além do que a razão paga"
run --raiz "t=$T"
has "$OUT" "ficam no MotherDuck por desenho (marcador nuvem-por-desenho, fora da catraca): 0" "sem marcador: a linha diz 0"
hasnt "$OUT" "AVISO: marcador" "e não avisa nada"

section "uso (rc 2)"
run; eq "$RC" 2 "sem --raiz"
run --raiz sem-igual; eq "$RC" 2 "--raiz sem ="
run --raiz "a b=$T"; eq "$RC" 2 "nome com espaço"
run --raiz "a=$T" --raiz "a=$W"; eq "$RC" 2 "nome repetido"
run --raiz "t=$T" --tsv "$T/out.tsv"; eq "$RC" 2 "--tsv dentro da raiz"
run --raiz "t=$T" --teto-conexao -1; eq "$RC" 2 "teto negativo"
run --raiz "t=$T" --teto-conexao abc; eq "$RC" 2 "teto que não é número"
run --raiz "t=$T" --nao-existe; eq "$RC" 2 "flag desconhecida"
MD_INV_MAX_BYTES=abc run --raiz "t=$T"; eq "$RC" 2 "MD_INV_MAX_BYTES inválido"
MD_INV_MAX_BYTES=0 run --raiz "t=$T"; eq "$RC" 2 "MD_INV_MAX_BYTES zero também"

section "sintaxe"
eq "$("$PY" -I -c 'import ast,sys; ast.parse(open(sys.argv[1]).read()); print("ok")' "$SUT")" ok "o script é python válido"
eq "$(bash -n "$0" 2>&1; echo "rc=$?")" "rc=0" "bash -n deste selftest"
if [ -n "${MDINV_ST_B32:-}" ]; then eq "$("$MDINV_ST_B32" -n "$0" 2>&1; echo "rc=$?")" "rc=0" "bash 3.2 -n deste selftest"; fi

printf '\n%d ok, %d falha(s)\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
