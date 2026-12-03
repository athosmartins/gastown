#!/usr/bin/env bash
# motherduck-replica.selftest.sh — testa scripts/mini64/motherduck-replica.py (ga-ke5w2ie.13.1) com DuckDB REAL em arquivos de mentira: a «nuvem» é um arquivo local; MotherDuck, token e rede nem entram.
#
# ## Contents
#   Fixture · Seções · Como rodar
#
# FIXTURE   origem com 6 tabelas: s1.t (1000 linhas), s1.vazia (0), s1."Nome Estranho" (1; coluna "Col X"), s1.exotica (1; enum, lista, struct, decimal), s2.u (50; colunas i e x), rfb.grande (200).
# SEÇÕES    R rodar · D diferente (réplica adulterada) · N não apurado · P publicação e proteções · E/V medidas e --tsv · T token · U uso · X funções internas
#           A descrição de cada teste diz a QUEBRA que ele pega (o que passaria a falhar se o script errasse daquele jeito).
# COMO RODAR  bash scripts/mini64/motherduck-replica.selftest.sh   ·   MDREP_ST_SUT=<arquivo> · MDREP_ST_PY=<python com duckdb>
set -uo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
SUT="${MDREP_ST_SUT:-$HERE/motherduck-replica.py}"
[ -f "$SUT" ] || { echo "FATAL: motherduck-replica.py não encontrado em $SUT"; exit 1; }
# o python do teste TEM de importar duckdb (o python3 do nó e o de um mini limpo não têm): MDREP_ST_PY manda; sem ele, o primeiro candidato que importa. Nenhum = falha, nunca «pulado».
acha_py() {
  local c
  if [ -n "${MDREP_ST_PY:-}" ]; then
    "$MDREP_ST_PY" -I -c 'import duckdb' >/dev/null 2>&1 && command -v "$MDREP_ST_PY"
    return
  fi
  for c in python3 "$HOME/gt/whatsapp_automation/venv/bin/python" /Users/athos/gt/whatsapp_automation/venv/bin/python "$HOME/gt-remote/venv-wa/bin/python" "$HOME/gt-remote/venv-ps/bin/python"; do
    command -v "$c" >/dev/null 2>&1 || continue
    "$c" -I -c 'import duckdb' >/dev/null 2>&1 && { command -v "$c"; return 0; }
  done
  return 1
}
PY="$(acha_py)" || { echo "FATAL: nenhum python com duckdb (MDREP_ST_PY=${MDREP_ST_PY:-<vazio>}; tentei python3, a venv do WA do mini e as venvs do nó). Aponte MDREP_ST_PY=<python com duckdb>"; exit 1; }
W="$(mktemp -d "${TMPDIR:-/tmp}/mdrep-selftest.XXXXXX")" || { echo "FATAL: mktemp"; exit 1; }
case "$W" in */mdrep-selftest.??????) ;; *) echo "FATAL: diretório de trabalho estranho: $W"; exit 1 ;; esac
trap 'chmod -R u+rwx "$W" 2>/dev/null; rm -rf "$W"' EXIT
PASS=0; FAIL=0; OUT=""; ERR=""; RC=0; RUNENV=""
ok()   { PASS=$((PASS+1)); printf 'ok   - %s\n' "$1"; }
nope() { FAIL=$((FAIL+1)); printf 'FAIL - %s\n' "$1"; [ -n "$OUT" ] && printf '%s\n' "$OUT" | sed 's/^/        | /' | tail -n 24; [ -n "$ERR" ] && printf '%s\n' "$ERR" | sed 's/^/        ! /' | tail -n 6; return 0; }
eq()    { if [ "$1" = "$2" ]; then ok "$3"; else nope "$3 (obtido '$1', esperado '$2')"; fi; }
has()   { case "$1" in *"$2"*) ok "$3" ;; *) nope "$3 (faltou: $2)" ;; esac; }
hasnt() { case "$1" in *"$2"*) nope "$3 (não devia ter: $2)" ;; *) ok "$3" ;; esac; }
section() { printf '\n== %s\n' "$1"; }
# RUNENV = variáveis (VAR=valor, sem espaço) para UMA rodada
run() { OUT="$(env $RUNENV "$PY" -I "$SUT" "$@" 2> "$W/err")"; RC=$?; ERR="$(cat "$W/err")"; }
veredito() { printf '%s\n' "$OUT" | sed -n 's/^REPLICA: \([A-Z-]*\).*/\1/p'; }
# na <descrição>: rc 3 E veredito NAO-APURADO (rc 1 é «não bate»; um traceback do Python também sai com 1)
na() { if [ "$RC" = 3 ] && [ "$(veredito)" = NAO-APURADO ]; then ok "$1: rc 3, NAO-APURADO"; else nope "$1: rc 3 e NAO-APURADO (obtido rc $RC, '$(veredito)')"; fi; }
# uso <descrição> <trecho do stderr>: rc 2 pela validação do script (não pelo «unrecognized arguments» do argparse, que passaria por engano)
uso() { case "$ERR" in *"unrecognized arguments"*) nope "$1: a opção nem existe (argparse)" ;; *"$2"*) eq "$RC" 2 "$1" ;; *) nope "$1: faltou «$2» no stderr (rc $RC)" ;; esac; }

# fixture, leitor de uma consulta e adulterador (arquivos .py no topo: heredoc dentro de $( ) quebra o bash 3.2)
cat > "$W/fix.py" <<'PYEOF'
import sys, duckdb
c = duckdb.connect(sys.argv[1])
for x in ("s1", "s2", "rfb"):
    c.execute("CREATE SCHEMA " + x)
c.execute("CREATE TABLE s1.t AS SELECT range AS i, 'x' || range AS v FROM range(1000)")
c.execute("CREATE TABLE s1.vazia (i INTEGER, v VARCHAR)")
c.execute('CREATE TABLE s1."Nome Estranho" AS SELECT 7 AS "Col X"')
c.execute("CREATE TYPE s1.cor AS ENUM ('a', 'b')")
c.execute("CREATE TABLE s1.exotica (i INTEGER, e s1.cor, l INTEGER[], st STRUCT(a INTEGER, b VARCHAR), d DECIMAL(18,3))")
c.execute("INSERT INTO s1.exotica VALUES (1, 'a', [1, 2], {'a': 1, 'b': 'z'}, 1.234)")
c.execute("CREATE TABLE s2.u AS SELECT range AS i, range * 2 AS x FROM range(50)")   # coluna x: o nome que o hash da linha usava de alias
c.execute("CREATE TABLE rfb.grande AS SELECT range AS i FROM range(200)")
c.close()
PYEOF
cat > "$W/q1.py" <<'PYEOF'
import sys, duckdb
c = duckdb.connect(sys.argv[1], read_only=True)
print("|".join(str(v) for row in c.execute(sys.argv[2]).fetchall() for v in row))
PYEOF
cat > "$W/tamper.py" <<'PYEOF'
import sys, duckdb
c = duckdb.connect(sys.argv[1])
c.execute(sys.argv[2])
c.close()
PYEOF
q1() { "$PY" -I "$W/q1.py" "$@" 2>&1; }   # q1 <arquivo> <sql>: as colunas de todas as linhas, separadas por |
# adultera <pasta> <sql>: cópia da réplica boa (R1) com UMA mudança; se a adulteração falha derruba o teste todo (senão testaria uma réplica intacta)
adultera() { mkdir -p "$W/$1" && cp "$RP" "$W/$1/real_estate.duckdb" && "$PY" -I "$W/tamper.py" "$W/$1/real_estate.duckdb" "$2" || { echo "FATAL: adulteração '$2' falhou"; exit 1; }; }
# segura <duckdb|leitor|flock> <arquivo>: processo que mantém o arquivo aberto (duckdb para escrita, duckdb read_only, ou flock) até solta; espera o sinal aparecer
cat > "$W/segura.py" <<'PYEOF'
import fcntl, sys, time, duckdb
if sys.argv[1] == "duckdb":
    c = duckdb.connect(sys.argv[2])
elif sys.argv[1] == "leitor":
    c = duckdb.connect(sys.argv[2], read_only=True)
else:
    f = open(sys.argv[2], "w")
    fcntl.flock(f, fcntl.LOCK_EX)
open(sys.argv[3], "w").close()
time.sleep(60)
PYEOF
segura() { "$PY" -I "$W/segura.py" "$1" "$2" "$2.sinal" & HP=$!; local i=0; while [ ! -e "$2.sinal" ] && [ "$i" -lt 100 ]; do sleep 0.1; i=$((i+1)); done; }
solta() { kill "$HP" 2>/dev/null; wait "$HP" 2>/dev/null; }

ORI="$W/orig/real_estate.duckdb"; mkdir -p "$W/orig"
"$PY" -I "$W/fix.py" "$ORI" || { echo "FATAL: não montei a fixture"; exit 1; }
CK0="$(cksum "$ORI")"; D1="$W/d1"; RP="$D1/real_estate.duckdb"; mkdir -p "$D1"

section "R: rodar (copiar e conferir)"
run --origem "$ORI" --destino "$D1"
eq "$RC $(veredito)" "0 IGUAL" "R1 origem estável: rc 0, IGUAL (veredito errado)"
has "$OUT" "igual 6" "R1 as 6 tabelas (s1, s2, rfb) conferem (tabela pulada ou contada a menos)"
eq "$(q1 "$RP" 'select count(*) from real_estate.s1.t')" 1000 "R2 a réplica abre pelo nome do banco (real_estate.s1.t) com as 1000 linhas (arquivo com outro nome muda o catálogo)"
eq "$(q1 "$RP" 'select count(*) from real_estate.s1.vazia')" 0 "R3 tabela vazia copiada (existe, 0 linhas), não pulada"
eq "$(q1 "$RP" 'select "Col X" from real_estate.s1."Nome Estranho"')" 7 "R4 nome de tabela e de coluna com espaço e maiúscula (identificador sem aspas)"
eq "$(q1 "$RP" 'select e, l[2], st.b, d from real_estate.s1.exotica')" "a|2|z|1.234" "R5 enum, lista, struct e decimal chegam iguais"
eq "$(ls "$D1")" "real_estate.duckdb" "R6 só o arquivo publicado fica na pasta (sem .tmp nem .wal)"
mkdir -p "$W/d2"; chmod a-w "$ORI" "$W/orig"; run --origem "$ORI" --destino "$W/d2"; chmod u+w "$ORI" "$W/orig"
eq "$RC" 0 "R7 origem sem permissão de escrita (pasta e arquivo): rc 0 (abrir a origem para escrita falharia)"
eq "$(cksum "$ORI")" "$CK0" "R8 a origem está byte a byte igual depois de duas rodadas (só SELECT)"

section "D: diferente (réplica adulterada; --so-conferir não copia nem escreve)"
adultera c0 "SELECT 1"; CKR="$(cksum "$W/c0/real_estate.duckdb")"
run --origem "$ORI" --destino "$W/c0" --so-conferir
eq "$RC $(veredito)" "0 IGUAL" "D1 réplica íntegra: rc 0, IGUAL (reprovar uma réplica boa)"
eq "$(cksum "$W/c0/real_estate.duckdb") $(ls "$W/c0")" "$CKR real_estate.duckdb" "D1 --so-conferir não escreve na réplica nem deixa .tmp ou .wal"
adultera d2 "DELETE FROM s1.t WHERE i = 5"; run --origem "$ORI" --destino "$W/d2" --so-conferir
eq "$RC $(veredito)" "1 DIFERENTE" "D2 uma linha a menos na réplica: rc 1"
has "$OUT" "DIFERENTE s1.t: contagem 1000 na origem e 999 na réplica" "D2 aponta a tabela e as duas contagens"
has "$OUT" "igual 5" "D2 as outras 5 seguem iguais"
adultera d3 "UPDATE s1.t SET v = 'z' WHERE i = 5"; run --origem "$ORI" --destino "$W/d3" --so-conferir
eq "$RC $(veredito)" "1 DIFERENTE" "D3 mesma contagem, um valor trocado: rc 1 (paridade só por contagem passaria)"
has "$OUT" "DIFERENTE s1.t: contagem igual, conteúdo diferente" "D3 diz que a contagem bate e o conteúdo não (diagnóstico de hash que diverge entre versões)"
segura leitor "$W/c0/real_estate.duckdb"; run --origem "$ORI" --destino "$W/c0" --so-conferir; solta
eq "$RC $(veredito)" "0 IGUAL" "D6 --so-conferir com um leitor read_only aberto na réplica (o desenho B tem leitores): convive, rc 0 (abrir a réplica para escrita bate no lock do leitor)"
adultera d4 "DROP TABLE s2.u"; run --origem "$ORI" --destino "$W/d4" --so-conferir
eq "$RC" 1 "D4 tabela só na origem: rc 1 (virar erro rc 3 ou ser ignorada)"
has "$OUT" "AUSENTE s2.u" "D4 diz que s2.u falta na réplica"
adultera d5 "CREATE TABLE s2.extra AS SELECT 1 AS i"; run --origem "$ORI" --destino "$W/d5" --so-conferir
eq "$RC" 1 "D5 tabela só na réplica: rc 1 (ignorada)"
has "$OUT" "SOBRA s2.extra" "D5 diz que s2.extra sobra na réplica"

adultera d7 "UPDATE s2.u SET i = i + 1000"; run --origem "$ORI" --destino "$W/d7" --so-conferir
eq "$RC $(veredito)" "1 DIFERENTE" "D7 tabela com coluna chamada x (o alias do hash): trocar OUTRA coluna dá DIFERENTE (com «x» virando a coluna, só ela seria hasheada e o resto passaria em silêncio)"
has "$OUT" "DIFERENTE s2.u: contagem igual, conteúdo diferente" "D7 aponta s2.u"

section "N: não apurado (leitura que falha ou vem vazia NUNCA vira IGUAL)"
CKP="$(cksum "$RP")"
run --origem "$W/nao-existe.duckdb" --destino "$D1"; na "N1 origem que não existe (traceback = rc 1 de DIFERENTE)"
has "$OUT" "nao-existe.duckdb" "N1 diz qual origem não abriu"
eq "$(cksum "$RP")" "$CKP" "N1 a réplica publicada antes segue intacta (rodada que falha não mexe nela)"
mkdir -p "$W/n2" "$W/n2d"; printf 'isto nao e um banco duckdb\n' > "$W/n2/real_estate.duckdb"
run --origem "$W/n2/real_estate.duckdb" --destino "$W/n2d"; na "N2 origem corrompida"
has "$OUT" "abrir a origem" "N2 a recusa diz o que se tentava abrir (o contexto some se o erro do duckdb passar cru)"
mkdir -p "$W/n3" "$W/n3d"; cp "$ORI" "$W/n3/real_estate.duckdb"; segura duckdb "$W/n3/real_estate.duckdb"
run --origem "$W/n3/real_estate.duckdb" --destino "$W/n3d"; solta; na "N3 origem aberta para escrita por outro processo (lock)"
mkdir -p "$W/n4" "$W/n4d"; "$PY" -I "$W/tamper.py" "$W/n4/real_estate.duckdb" "SELECT 1"
run --origem "$W/n4/real_estate.duckdb" --destino "$W/n4d"; na "N4 origem válida SEM tabela nenhuma (vazio não é paridade; antes saía «IGUAL, 0 tabelas»)"
has "$OUT" "não tem tabela nenhuma" "N4 diz que a ORIGEM está vazia (não que os filtros zeraram: outro diagnóstico)"
eq "$(ls "$W/n4d")" "" "N4 nada foi publicado nem deixado na pasta"
mkdir -p "$W/n5"; run --origem "$ORI" --destino "$W/n5" --so-conferir; na "N5 --so-conferir sem réplica no destino"
has "$OUT" "não há réplica" "N5 diz que não há réplica para conferir"
mkdir -p "$W/n6"; printf 'lixo\n' > "$W/n6/real_estate.duckdb"; run --origem "$ORI" --destino "$W/n6" --so-conferir; na "N6 --so-conferir com réplica corrompida"
has "$OUT" "abrir a réplica" "N6 a recusa diz que era a réplica"

section "P: publicação, filtros e proteções (só um IGUAL completo troca o arquivo publicado)"
run --origem "$ORI" --destino "$D1" --esquemas s1
eq "$RC $(veredito)" "0 IGUAL" "P1 --esquemas s1: o pedaço confere"
has "$OUT" "tabelas: 4 " "P1 só as 4 tabelas de s1 entram (--esquemas ignorado)"
has "$OUT" "NÃO publicada" "P1 o resumo diz que não publicou"
eq "$(cksum "$RP")" "$CKP" "P1 rodada parcial NUNCA troca a réplica inteira já publicada"
eq "$(q1 "$RP.tmp" "select (select count(*) from information_schema.tables where table_schema = 's1'), (select count(*) from information_schema.tables where table_schema in ('s2', 'rfb'))")" "4|0" "P1 o .tmp tem s1 e nada de s2 ou rfb"
mkdir -p "$W/p3"; run --origem "$ORI" --destino "$W/p3" --excluir rfb.grande,s2.u
has "$OUT" "tabelas: 4 " "P2 --excluir rfb.grande,s2.u deixa 4 tabelas"
hasnt "$OUT" "s2.u" "P2 a tabela excluída não aparece"
run --origem "$ORI" --destino "$D1" --so-conferir --esquemas s1
eq "$RC" 0 "P3 --so-conferir --esquemas s1 numa réplica inteira: rc 0 (o filtro valer só na origem faria s2 e rfb virarem SOBRA)"
mkdir -p "$W/p5"; printf 'em uso\n' > "$W/p5/real_estate.duckdb.tmp"; segura flock "$W/p5/.motherduck-replica.lock"
run --origem "$ORI" --destino "$W/p5"; solta
has "$OUT" "outra rodada" "P4 pasta trancada por outra rodada (flock): recusa por isso"
eq "$RC $(cat "$W/p5/real_estate.duckdb.tmp")" "3 em uso" "P4 rc 3 e o .tmp da rodada em curso intocado (a 2ª apagaria o .tmp da 1ª)"
mkdir -p "$W/p6"; printf 'lixo de uma rodada que morreu\n' > "$W/p6/real_estate.duckdb.tmp"; run --origem "$ORI" --destino "$W/p6"
eq "$RC $(ls "$W/p6")" "0 real_estate.duckdb" "P5 .tmp velho de rodada que morreu: a nova começa do zero, publica e não sobra .tmp"
mkdir -p "$W/p7"; run --origem "$ORI" --destino "$W/p7" --min-livre-gb 99999999; na "P6 disco com menos que --min-livre-gb (o mini já chegou a 2 GB livres por um job pesado)"
eq "$(printf '%s' "$OUT" | grep -c 'GB livres')$(ls "$W/p7")" "1" "P6 diz quantos GB livres há e não criou nada na pasta"
cp "$ORI" "$W/orig2.duckdb"; "$PY" -I "$W/tamper.py" "$W/orig2.duckdb" "CREATE TABLE s2.nova AS SELECT 1 AS i"; run --origem "$W/orig2.duckdb" --destino "$D1"
eq "$RC $(q1 "$RP" 'select count(*) from real_estate.s2.nova') $(ls "$D1")" "0 1 real_estate.duckdb" "P7 réplica nova troca a antiga (a tabela nova está nela) e consome o .tmp velho de P1"
mkdir -p "$W/p9"; run --origem "$ORI" --destino "$W/p9" --esquemas nao_existe; na "P8 --esquemas que não casa nada (vazio não é «0 tabelas, tudo igual»)"
eq "$(printf '%s' "$OUT" | grep -c 'nenhuma tabela')$(ls "$W/p9")" "1" "P8 diz que os filtros não deixaram tabela e não criou nada"
mkdir -p "$W/p10/real_estate.duckdb.tmp"; run --origem "$ORI" --destino "$W/p10"; na "P9 .tmp velho que não dá para apagar (aqui é uma pasta)"
has "$OUT" "não consegui apagar" "P9 diz que não conseguiu apagar o .tmp velho"

section "E/V: medidas e --tsv"
VER="$("$PY" -I -c 'import duckdb; print(duckdb.__version__)')"; mkdir -p "$W/v1"
run --origem "$ORI" --destino "$W/v1" --tsv "$W/v1.tsv"
has "$OUT" "duckdb $VER" "E1 o cabeçalho diz a versão do duckdb (réplica e leitores têm de rodar a mesma)"
has "$OUT" "réplica: $(wc -c < "$W/v1/real_estate.duckdb" | tr -d ' ') bytes" "E2 o tamanho da réplica publicada bate com o do arquivo"
if printf '%s\n' "$OUT" | grep -E 'rodada de [0-9]+\.[0-9] s' >/dev/null; then ok "E3 o tempo da rodada vem em segundos"; else nope "E3 faltou «rodada de N.N s»"; fi
eq "$(wc -l < "$W/v1.tsv" | tr -d ' ')" 7 "V1 --tsv: cabeçalho + 6 tabelas"
eq "$(sed 1d "$W/v1.tsv" | cut -f1,2 | tr '\t' '.' | tr '\n' ' ')" "rfb.grande s1.Nome Estranho s1.exotica s1.t s1.vazia s2.u " "V1 ordenado por esquema e tabela"
eq "$(awk -F'\t' '$1 == "s1" && $2 == "t" { print $3, $4, $5, $7 }' "$W/v1.tsv")" "igual 1000 1000 1" "V1 s1.t: igual, 1000 linhas dos dois lados, 1 tentativa"
run --origem "$ORI" --destino "$W/v1" --tsv "$W/nao-existe/v.tsv"; na "V2 --tsv numa pasta que não existe (descoberto antes da cópia, não depois)"
has "$OUT" "tsv não gravável" "V2 a recusa é a do preflight do tsv (e não a rede de segurança «erro não previsto»)"
eq "$(printf '%s\n' "$OUT" | grep -c '^REPLICA:')$(printf '%s\n' "$OUT" | grep -c '^tabelas:')" "10" "V2 uma só linha REPLICA e nenhuma tabela copiada"

section "T: origem na nuvem (md:) — token e recusa; o ATTACH 'md:' em si só o 64 executa (token e rede)"
mkdir -p "$W/bin1" "$W/bin2" "$W/t1" "$W/home-vazio"
printf '#!/bin/sh\necho parcial\nexit 1\n' > "$W/bin1/secret"; printf '#!/bin/sh\necho xyz\n' > "$W/bin2/secret"; chmod +x "$W/bin1/secret" "$W/bin2/secret"
RUNENV="PATH=/usr/bin:/bin HOME=$W/home-vazio MOTHERDUCK_TOKEN="; run --destino "$W/t1"; RUNENV=""
na "T1 sem --origem (padrão md:real_estate), sem MOTHERDUCK_TOKEN e sem cofre"
has "$OUT" "sem token" "T1 a recusa é por falta de token (não por «md:real_estate não é um arquivo»)"
RUNENV="PATH=$W/bin1:/usr/bin:/bin HOME=$W/home-vazio MOTHERDUCK_TOKEN="; run --origem md:real_estate --destino "$W/t1"; RUNENV=""
na "T2 o cofre (secret) falha: token vazio não segue"
eq "$(printf '%s' "$OUT" | grep -c 'sem token')$(ls "$W/t1")" "1" "T2 a recusa é por falta de token e nada foi criado na pasta"

section "U: uso errado (rc 2; o motivo vai para o stderr)"
run --origem "$ORI"; uso "U1 sem --destino" "--destino"
run --origem "$ORI" --destino "$W/pasta-que-nao-existe"; uso "U2 --destino que não existe" "--destino não é uma pasta"
run --origem "$ORI" --destino "$ORI"; uso "U2 --destino que é um arquivo" "--destino não é uma pasta"
run --origem "$ORI" --destino "$D1" --tentativas 0; uso "U3 --tentativas 0 (nenhuma tentativa viraria «igual» por vazio)" "--tentativas deve ser >= 1"
run --origem "$ORI" --destino "$D1" --timeout-tabela 0; uso "U3 --timeout-tabela 0" "--timeout-tabela deve ser > 0"
run --origem "$ORI" --destino "$D1" --min-livre-gb -1; uso "U3 --min-livre-gb negativo" "--min-livre-gb deve ser >= 0"
run --origem "$ORI" --destino "$D1" --banco "../x"; uso "U4 --banco com caminho dentro (sairia da pasta de destino)" "--banco inválido"
run --origem "$ORI" --destino "$D1" --excluir abc; uso "U5 --excluir sem esquema.tabela" "esquema.tabela"
run --origem "$ORI" --destino "$D1" --tsv ""; uso "U6 --tsv vazio (seria ignorado e um TSV velho passaria por novo)" "--tsv vazio"
run --origem "$ORI" --destino "$D1" --esquemas ""; uso "U6 --esquemas vazio" "--esquemas vazio"
run --origem "$ORI" --destino "$D1" --excluir ""; uso "U6 --excluir vazio" "--excluir vazio"
run --origem "$RP" --destino "$D1"; uso "U7 --origem é a própria réplica do destino (a publicação a sobrescreveria)" "própria réplica"

section "X: funções internas (o módulo real importado; leituras injetadas só onde a origem em arquivo não consegue se mexer: o DuckDB tranca a escrita enquanto há leitor)"
cat > "$W/h.py" <<'PYEOF'
import contextlib, importlib.util, io, os, sys, tempfile, threading
spec = importlib.util.spec_from_file_location("mdrep", sys.argv[1])
m = importlib.util.module_from_spec(spec)
spec.loader.exec_module(m)
def mostra(k, f):
    try:
        print("%s=%s" % (k, f()))
    except Exception as e:  # função que ainda não existe aparece como EXC, não derruba o resto
        print("%s=EXC %s" % (k, type(e).__name__))
def seq(vals):
    it, ult = iter(vals), [None]
    def f():
        ult[0] = next(it, ult[0])
        return ult[0]
    return f
def sobe():
    n = [0]
    def f():
        n[0] += 1
        return (n[0], n[0])
    return f
def levanta():
    raise RuntimeError("boom")
def pr(ler_o, ler_r, tentativas):
    copias = []
    r = m.processar(ler_o, ler_r, lambda: copias.append(1), tentativas)
    return "%s tent=%d copias=%d n_o=%s n_r=%s msg=%s" % (r["estado"], r["tent"], len(copias), r["n_o"], r["n_r"], r["msg"])
mostra("cl_igual", lambda: m.classificar((1000, 5), (1000, 5), (1000, 5)))
mostra("cl_hash", lambda: m.classificar((1000, 5), (1000, 6), (1000, 5)))
mostra("cl_movendo", lambda: m.classificar((1000, 5), (999, 5), (1001, 5)))
mostra("pr_estabiliza", lambda: pr(seq([(10, 1), (11, 2), (11, 2), (11, 2)]), lambda: (11, 2), 3))
mostra("pr_sempre_movendo", lambda: pr(sobe(), lambda: (1, 1), 3))
mostra("pr_erro", lambda: pr(levanta, lambda: (1, 1), 3))
mostra("ve_erro", lambda: m.veredito(["igual", "erro"]))
mostra("ve_dif_e_erro", lambda: m.veredito(["diferente", "erro"]))
mostra("ve_vazio", lambda: m.veredito([]))
mostra("lp_token", lambda: m.limpar("ATTACH falhou com tok123 e de novo tok123", "tok123"))
mostra("lp_vazio", lambda: m.limpar("abc", ""))
def scrub():
    m.TOKEN[0] = "tok123"
    try:
        return m.resumo(RuntimeError("Could not connect with tok123 inside"))
    finally:
        m.TOKEN[0] = ""
mostra("rs_token", scrub)
def boom_executar():
    orig = m.main
    def boom(argv):
        raise RuntimeError("boom")
    m.main = boom
    buf = io.StringIO()
    try:
        with contextlib.redirect_stdout(buf):
            rc = m.executar([])
    finally:
        m.main = orig
    return "%d %s" % (rc, "REPLICA: NAO-APURADO" in buf.getvalue())
mostra("ex_boom", boom_executar)
def disco(pasta, minimo):
    try:
        m.checar_disco(pasta, minimo)
        return "passou"
    except m.Recusa:
        return "Recusa"
mostra("dk_curto", lambda: disco("/", 10**9))
mostra("dk_ausente", lambda: disco("/nao/existe/mesmo", 1))
def tok(path_dir, env_token=None):
    salvo = dict(os.environ)
    try:
        os.environ.pop("MOTHERDUCK_TOKEN", None)
        if env_token is not None:
            os.environ["MOTHERDUCK_TOKEN"] = env_token
        os.environ["PATH"], os.environ["HOME"] = path_dir, "/nao/existe"
        return repr(m.obter_token())
    finally:
        os.environ.clear()
        os.environ.update(salvo)
mostra("tk_env", lambda: tok("/nao/existe", "abc"))
mostra("tk_cofre", lambda: tok(os.environ["BIN2"]))
mostra("tk_cofre_falha", lambda: tok(os.environ["BIN1"]))
mostra("pub", lambda: [m.motivo_de_nao_publicar(v, p) for v, p in (("IGUAL", False), ("DIFERENTE", False), ("NAO-APURADO", False), ("IGUAL", True))])
def nuvem():
    salvo = dict(os.environ)
    try:
        os.environ.pop("motherduck_token", None)
        os.environ["MOTHERDUCK_TOKEN"] = "abc"
        m.preparar_nuvem()
        return "%s %s" % (os.environ.get("motherduck_token"), m.TOKEN[0])
    finally:
        os.environ.clear()
        os.environ.update(salvo)
        m.TOKEN[0] = ""
mostra("nuvem_env", nuvem)
mostra("at_md", lambda: m.sql_attach_origem("md:real_estate"))
mostra("at_arq", lambda: m.sql_attach_origem("/tmp/o'x.duckdb"))
def tsv_san():
    p = tempfile.mkdtemp() + "/t.tsv"
    m.escrever_tsv(p, [{"s": "a", "t": "b", "estado": "erro", "msg": "x\ty\nz", "n_o": None, "n_r": None, "seg": 0.5, "tent": 1}])
    linhas = open(p).read().split("\n")
    return "%d %d" % (len(linhas), linhas[1].count("\t"))
mostra("tsv_san", tsv_san)
import duckdb
con = duckdb.connect()
wd = threading.Timer(40, lambda: os._exit(7))   # se o timeout não interromper, a consulta de 1e11 linhas não termina: o harness se mata
wd.daemon = True
wd.start()
def lenta():
    try:
        m.com_timeout(con, 0.3, lambda: con.execute("SELECT sum(hash(i)) FROM range(100000000000) t(i)").fetchone())
        return "terminou"
    except duckdb.InterruptException:   # só a interrupção do duckdb conta: função inexistente aparece como EXC, nunca como «interrompida»
        return "interrompida"
mostra("to_lenta", lenta)
mostra("to_rapida", lambda: m.com_timeout(con, 5, lambda: con.execute("SELECT 41 + 1").fetchone()[0]))
wd.cancel()
PYEOF
HOUT="$(BIN1="$W/bin1" BIN2="$W/bin2" "$PY" -I "$W/h.py" "$SUT" 2>&1)"; OUT="$HOUT"; ERR=""   # OUT = a saída do harness, é o que o FAIL mostra
hv() { printf '%s\n' "$HOUT" | sed -n "s/^$1=//p"; }
eq "$(hv cl_igual)" igual "X1 origem estável e réplica igual: igual"
eq "$(hv cl_hash)" diferente "X1 mesma contagem, hash diferente, origem estável: diferente"
eq "$(hv cl_movendo)" movendo "X1 a origem mudou DURANTE a cópia (e a réplica não bate): movendo, nada se conclui (olhar só antes==réplica erraria)"
eq "$(hv pr_estabiliza)" "igual tent=2 copias=2 n_o=11 n_r=11 msg=" "X2 a origem se mexe uma vez e estabiliza: refaz a cópia e fecha igual na 2ª tentativa"
eq "$(hv pr_sempre_movendo)" "movendo tent=3 copias=3 n_o=5 n_r=1 msg=" "X2 origem que nunca para: movendo depois de --tentativas (3), 3 cópias (o «antes» da 3ª é a 5ª leitura)"
eq "$(hv pr_erro)" "erro tent=1 copias=0 n_o=None n_r=None msg=RuntimeError: boom" "X2 leitura que falha vira erro na hora (sem repetir às cegas, sem copiar)"
eq "$(hv ve_erro)" "('NAO-APURADO', 3)" "X3 igual + erro: NAO-APURADO rc 3"
eq "$(hv ve_dif_e_erro)" "('DIFERENTE', 1)" "X3 diferente + erro: DIFERENTE rc 1 (o «não bate» certo não vira «não sei»)"
eq "$(hv ve_vazio)" "('NAO-APURADO', 3)" "X3 nenhuma tabela: NAO-APURADO, nunca IGUAL"
eq "$(hv lp_token)/$(hv lp_vazio)" "ATTACH falhou com *** e de novo ***/abc" "X4 o token some da mensagem (todas as ocorrências); token vazio não mexe nela"
eq "$(hv rs_token)" "RuntimeError: Could not connect with *** inside" "X4 o resumo de uma exceção do duckdb esconde o token"
eq "$(hv ex_boom)" "3 True" "X5 exceção não prevista: rc 3 e REPLICA: NAO-APURADO (traceback sairia com rc 1)"
eq "$(hv dk_curto)/$(hv dk_ausente)" "Recusa/Recusa" "X6 pedir 1e9 GB livres e pasta que não dá para medir: recusa (falha de leitura não é «tem espaço»)"
eq "$(hv tk_env)/$(hv tk_cofre)/$(hv tk_cofre_falha)" "'abc'/'xyz'/''" "X7 token: variável vale; senão o cofre (fim de linha some); cofre que sai com erro = vazio mesmo se imprimiu algo (o chamador recusa)"
eq "$(hv nuvem_env)" "abc abc" "X7 o token vai ao duckdb pela variável motherduck_token (o ATTACH não o leva) e fica em TOKEN para esconder das mensagens"
eq "$(hv pub)" "[None, 'veredito DIFERENTE', 'veredito NAO-APURADO', 'rodada parcial (--esquemas/--excluir)']" "X8 só um IGUAL de rodada completa publica (uma rodada completa não dá «diferente» por caixa-preta: a cópia iguala)"
eq "$(hv at_md)|$(hv at_arq)" "ATTACH 'md:real_estate' AS origem|ATTACH '/tmp/o''x.duckdb' AS origem (READ_ONLY)" "X8 nuvem sem token no texto; arquivo READ_ONLY e com aspa simples escapada"
eq "$(hv tsv_san)" "3 7" "X9 TSV: 8 colunas (7 tabs) e 1 linha mesmo com tab e quebra de linha na mensagem"
eq "$(hv to_lenta)/$(hv to_rapida)" "interrompida/42" "X10 consulta de ~1e11 linhas passa de 0,3 s e é interrompida; a rápida passa e a conexão segue usável"

echo; echo "motherduck-replica.selftest: $PASS ok, $FAIL FAIL"
[ "$FAIL" -eq 0 ]
