#!/usr/bin/env bash
# hex-job-local.selftest.sh — testa scripts/mini64/hex-job-local.py (ga-ke5w2ie.13.5) com DuckDB REAL em arquivos de mentira: o «MotherDuck» é uma réplica local; token, Hex e rede nem entram.
#
# ## Contents
#   Fixtures · Seções · Como rodar
#
# FIXTURES  réplica real_estate.duckdb (ops.mega_data_set com 3 linhas, market.loft com 2); notebooks .py de células e .json no formato REAL do export do Hex (chaves cellType, contents.codeCell.source,
#           contents.sqlCell, dataConnectionId, id, label, staticId, medidas em docs/hex_exports/raw do WhatsApp; o formato de uma célula SQL NÃO está nesses exports: a fixture dela é suposição).
# SEÇÕES    F formatos · M md: para a réplica · V --var e --set · E erros e prazo · S --so-varrer · T --tsv · U uso
#           A descrição de cada teste diz a QUEBRA que ele pega (o que passaria a falhar se o script errasse daquele jeito).
# COMO RODAR  bash scripts/mini64/hex-job-local.selftest.sh   ·   HEXJOB_ST_SUT=<arquivo> · HEXJOB_ST_PY=<python com duckdb>
set -uo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
SUT="${HEXJOB_ST_SUT:-$HERE/hex-job-local.py}"
[ -f "$SUT" ] || { echo "FATAL: hex-job-local.py não encontrado em $SUT"; exit 1; }
# o python do teste TEM de importar duckdb (as fixtures são arquivos DuckDB): HEXJOB_ST_PY manda; sem ele, o primeiro candidato que importa. Nenhum = falha, nunca «pulado».
acha_py() {
  local c
  if [ -n "${HEXJOB_ST_PY:-}" ]; then
    "$HEXJOB_ST_PY" -I -c 'import duckdb' >/dev/null 2>&1 && command -v "$HEXJOB_ST_PY"
    return
  fi
  for c in python3 "$HOME/gt/whatsapp_automation/venv/bin/python" /Users/athos/gt/whatsapp_automation/venv/bin/python "$HOME/gt-remote/venv-wa/bin/python" "$HOME/gt-remote/venv-ps/bin/python"; do
    command -v "$c" >/dev/null 2>&1 || continue
    "$c" -I -c 'import duckdb' >/dev/null 2>&1 && { command -v "$c"; return 0; }
  done
  return 1
}
PY="$(acha_py)" || { echo "FATAL: nenhum python com duckdb (HEXJOB_ST_PY=${HEXJOB_ST_PY:-<vazio>}). Aponte HEXJOB_ST_PY=<python com duckdb>"; exit 1; }
W="$(mktemp -d "${TMPDIR:-/tmp}/hexjob-selftest.XXXXXX")" || { echo "FATAL: mktemp"; exit 1; }
case "$W" in */hexjob-selftest.??????) ;; *) echo "FATAL: diretório de trabalho estranho: $W"; exit 1 ;; esac
trap 'chmod -R u+rwx "$W" 2>/dev/null; rm -rf "$W"' EXIT
PASS=0; FAIL=0; OUT=""; ERR=""; RC=0; RUNENV=""
ok()   { PASS=$((PASS+1)); printf 'ok   - %s\n' "$1"; }
nope() { FAIL=$((FAIL+1)); printf 'FAIL - %s\n' "$1"; [ -n "$OUT" ] && printf '%s\n' "$OUT" | sed 's/^/        | /' | tail -n 20; [ -n "$ERR" ] && printf '%s\n' "$ERR" | sed 's/^/        ! /' | tail -n 6; return 0; }
eq()    { if [ "$1" = "$2" ]; then ok "$3"; else nope "$3 (obtido '$1', esperado '$2')"; fi; }
has()   { case "$1" in *"$2"*) ok "$3" ;; *) nope "$3 (faltou: $2)" ;; esac; }
hasnt() { case "$1" in *"$2"*) nope "$3 (não devia ter: $2)" ;; *) ok "$3" ;; esac; }
section() { printf '\n== %s\n' "$1"; }
# RUNENV = variáveis (VAR=valor, sem espaço) para UMA rodada; --timeout-celula 20 vai na frente de todo teste (o último vale): um notebook que trava não prende o selftest
run() { OUT="$(env $RUNENV "$PY" -I -B "$SUT" --timeout-celula 20 "$@" 2> "$W/err")"; RC=$?; ERR="$(cat "$W/err")"; }
veredito() { printf '%s\n' "$OUT" | sed -n 's/^HEXJOB: \([A-Z-]*\).*/\1/p'; }
# na <descrição>: rc 3 E veredito NAO-APURADO (rc 1 é «falhou»; um traceback do Python também sai com 1)
na() { if [ "$RC" = 3 ] && [ "$(veredito)" = NAO-APURADO ]; then ok "$1: rc 3, NAO-APURADO"; else nope "$1: rc 3 e NAO-APURADO (obtido rc $RC, '$(veredito)')"; fi; }
# uso <descrição> <trecho do stderr>: rc 2 pela validação do script (não pelo «unrecognized arguments» do argparse, que passaria por engano)
uso() { case "$ERR" in *"unrecognized arguments"*) nope "$1: a opção nem existe (argparse)" ;; *"$2"*) eq "$RC" 2 "$1" ;; *) nope "$1: faltou «$2» no stderr (rc $RC)" ;; esac; }
# nb <nome> <texto da(s) célula(s)>: notebook .py de UMA célula (o texto pode ter várias linhas); nbs <nome> escreve o que vier em $2 sem banner (para montar vários)
nb() { printf '# CELL 1 — t\n%s\n' "$2" > "$W/$1.py"; }

# fixture: réplica; escritor de .json no formato real do export; leitor de uma consulta
cat > "$W/fix.py" <<'PYEOF'
import sys, duckdb
c = duckdb.connect(sys.argv[1])
c.execute("CREATE SCHEMA ops")
c.execute("CREATE SCHEMA market")
c.execute("CREATE TABLE ops.mega_data_set AS SELECT range AS i, 'x' || range AS v FROM range(3)")
c.execute("CREATE TABLE market.loft AS SELECT range AS i FROM range(2)")
c.close()
PYEOF
cat > "$W/mkjson.py" <<'PYEOF'
import json, sys
def cel(i, tipo, src=None, sql=None, label=None):
    return {"cellType": tipo, "contents": {"codeCell": ({"source": src} if src is not None else None), "sqlCell": sql},
            "dataConnectionId": None, "id": "id%d" % i, "label": label, "staticId": "st%d" % i}
kind, out = sys.argv[1], sys.argv[2]
if kind == "ex":      # 2 de código no meio de 4 de tela
    cs = [cel(1, "COLLAPSIBLE"), cel(2, "COMPONENT_IMPORT"), cel(3, "CODE", 'print("J1")', label="primeira"), cel(4, "MARKDOWN"), cel(5, "CODE", 'print("J2 %s" % (1 + 1))', label="segunda"), cel(6, "DISPLAY_TABLE")]
elif kind == "sql":   # SQL na posição 2 (cellType SQL e sqlCell preenchido: o formato real não tem exemplo)
    cs = [cel(1, "CODE", 'print("Q1")'), cel(2, "SQL", sql={"source": "select 1", "dataConnectionId": "x"}), cel(3, "CODE", 'print("Q3")')]
elif kind == "semfonte":
    cs = [cel(1, "CODE")]
elif kind == "soui":
    cs = [cel(1, "COLLAPSIBLE"), cel(2, "DISPLAY_TABLE"), cel(3, "MARKDOWN")]
elif kind == "tiponovo":   # um cellType que o runner não conhece e que CARREGA código (tipo novo do Hex): pular em silêncio mudaria o resultado
    cs = [cel(1, "CODE", 'print("N1")'), cel(2, "CODE_V2", 'print("N2")')]
elif kind == "semtipo":    # export sem cellType numa célula de tela (sem código dentro): segue como tela, mas o resumo conta
    cs = [cel(1, "CODE", 'print("T1")'), cel(2, None)]
elif kind == "semtipocod": # export sem cellType numa célula que TEM código: não dá para saber se roda
    cs = [cel(1, "CODE", 'print("U1")'), cel(2, None, 'print("U2")')]
elif kind == "surr":  # rótulo com um surrogate solto: o print do runner quebra (exceção que o runner não previu)
    cs = [cel(1, "CODE", 'print("S1")', label="\ud800")]
json.dump({"name": "x", "id": "i", "note": "n", "total_cells": len(cs), "cells": cs}, open(out, "w"))
PYEOF
REP="$W/rep"; mkdir -p "$REP"
"$PY" -I -B "$W/fix.py" "$REP/real_estate.duckdb" || { echo "FATAL: não montei a réplica"; exit 1; }
CK0="$(cksum "$REP/real_estate.duckdb")"

# --- notebooks ---------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------
cat > "$W/ok.py" <<'EOF'
"""cabeçalho: só docstring, como o do hex_notebook_mega_enrichment.py real"""

# ============================================================
# CELL 1 — Config
# ============================================================
OUT = "prod"
TBL = "real_estate.ops.mega_data_set"
SEED = 41
print("NOME=%s" % __name__)

# ============================================================
# CELL 2 — Auth & conexão
# ============================================================
import duckdb
tok = globals().get("MOTHERDUCK_TOKEN")
if not tok:
    raise Exception("MOTHERDUCK_TOKEN variable not set")
md = duckdb.connect("md:real_estate?motherduck_token=SEGREDO123456")

# ============================================================
# CELL 3 — Lê
# ============================================================
print("N=%d OUT=%s" % (md.execute("select count(*) from " + TBL).fetchone()[0], OUT))
print("U=%d" % md.execute("select count(*) from ops.mega_data_set").fetchone()[0])

# ============================================================
# CELL 4 — Usa o que as outras definiram
# ============================================================
print("SEED=%d" % (SEED + 1))
EOF
cat > "$W/erro.py" <<'EOF'
# CELL 1 — a
print("A-RODOU")
# CELL 2 — b
x = 1
y = 1 / 0
# CELL 3 — c
print("C-RODOU")
EOF
cat > "$W/sets.py" <<'EOF'
# CELL 1 — c1
OUT = "prod"
# CELL 2 — c2
print("OUT2=%s" % OUT)
# CELL 3 — c3
OUT = "prod3"
# CELL 4 — c4
print("OUT4=%s" % OUT)
EOF
cat > "$W/vars.py" <<'EOF'
# CELL 1 — vars
print("A=%s B-len=%d" % (A, len(B)))
raise Exception("falhou com " + C)
EOF
cat > "$W/republica.py" <<'EOF'
# CELL 1 — abre
import duckdb
a = duckdb.connect("md:real_estate")
print("A=%d" % a.execute("select count(*) from ops.mega_data_set").fetchone()[0])
# CELL 2 — republica
import os, shutil
shutil.copy(REP + "/real_estate.duckdb", REP + "/novo.tmp")
os.replace(REP + "/novo.tmp", REP + "/real_estate.duckdb")
# CELL 3 — abre de novo
b = duckdb.connect("md:real_estate")
print("B-ABRIU")
EOF
cat > "$W/attach.py" <<'EOF'
# CELL 1 — antes
print("ANTES-RODOU")
# CELL 2 — attach
import duckdb
c = duckdb.connect()
c.execute("ATTACH 'md:real_estate' AS m")
EOF
cat > "$W/pip.py" <<'EOF'
# CELL 1 — instala
import subprocess, sys
print("PIP-RODOU")
subprocess.check_call([sys.executable, "-m", "pip", "install", "x", "-q"])
# CELL 2 — depois
print("DEPOIS-PIP")
EOF
cat > "$W/sint.py" <<'EOF'
# CELL 1 — a
print("S1-RODOU")
# CELL 2 — quebrada
def (
EOF
cat > "$W/scan.py" <<'EOF'
# CELL 1 — tabelas
TBL = "real_estate.ops.mega_data_set"
OTHER = "real_estate.market.loft"
# CELL 2 — escritor
import duckdb, os
tok = os.environ["motherduck_token"]
c = duckdb.connect("md:real_estate")
c.execute("INSERT INTO ops.x VALUES (1)")
print("SCAN-RODOU")
# CELL 3 — attach
d.execute("ATTACH 'md:real_estate' AS m")
# CELL 4 — pip
import subprocess
subprocess.check_call(["pip", "install", "x"])
# CELL 5 — dinâmico
db = "real_estate"
c = duckdb.connect(f"md:{db}")
# CELL 6 — token só
t = globals().get("MOTHERDUCK_TOKEN")
# CELL 7 — nada
print("nada")
# CELL 8 — escreve em OUTRO banco (não é MotherDuck)
import sqlite3
sqlite3.connect("x.db").execute("DELETE FROM t")
EOF
printf '"""só um docstring"""\nprint("sem banner")\n' > "$W/semcel.py"
printf 'print("PREAMBULO-RODOU")\n\n# CELL 2 — a\nprint("A2")\n' > "$W/cab.py"
printf 'isto não é python\n# CELL 1 — a\nprint("A1")\n' > "$W/cabruim.py"
printf '\xef\xbb\xbf# CELL 1 — a\nprint("BOM-OK")\n' > "$W/bom.py"
printf '# CELL 1 — a\nprint(1)\n# CELL 1 — b\nprint(2)\n' > "$W/dup.py"
: > "$W/vazio.py"
printf 'garbage: isto não é json' > "$W/lixo.json"
printf '[1, 2]' > "$W/forma.json"
for k in ex sql semfonte soui surr tiponovo semtipo semtipocod; do "$PY" -I -B "$W/mkjson.py" "$k" "$W/$k.json" || { echo "FATAL: mkjson $k"; exit 1; }; done
nb anot 'def f(x: int): return x
print("ANOT-EAGER", f.__annotations__["x"] is int)'
nb md_outro 'import duckdb
duckdb.connect("md:outro_banco")
print("ABRIU")'
nb md_engole 'import duckdb
try:
    c = duckdb.connect("md:outro_banco")
except Exception as e:
    c = None
print("SEGUIU c=%s" % c)'
nb md_escreve 'import duckdb
c = duckdb.connect("md:real_estate", read_only=False, config={"motherduck_token": "SEGREDO123456"})
c.execute("INSERT INTO ops.mega_data_set VALUES (99, 0)")
print("ESCREVEU")'
nb md_vazio 'import duckdb
duckdb.connect("md:")'
nb md_ruim 'import duckdb
c = duckdb.connect("md:../fora")
print("FORA=%d" % c.execute("select count(*) from ops.mega_data_set").fetchone()[0])'
nb md_kw 'import duckdb
a = duckdb.connect(database="md:real_estate")
b = duckdb.connect("motherduck:real_estate")
u = duckdb.connect("MD:real_estate")
print("KW=%d MD=%d UP=%d" % (a.execute("select count(*) from ops.mega_data_set").fetchone()[0], b.execute("select count(*) from ops.mega_data_set").fetchone()[0], u.execute("select count(*) from ops.mega_data_set").fetchone()[0]))'
nb tokmsg 'raise Exception("falha em md:real_estate?motherduck_token=SEGREDOTOK789 por rede")'
nb md_env 'import os
print("ENV", os.environ.get("motherduck_token"), os.environ.get("MOTHERDUCK_TOKEN"))'
nb md_mem 'import duckdb
c = duckdb.connect()
c.execute("create table t as select 1 as i")
d = duckdb.connect(LOCAL)
d.execute("create table u as select 2 as j")
print("MEM", c.execute("select count(*) from t").fetchone()[0], "LOCAL", d.execute("select count(*) from u").fetchone()[0])'
nb sai 'import sys
sys.exit(0)
print("DEPOIS-SAI")'
nb lento 'import time
time.sleep(30)'
nb engole_prazo 'import time
try:
    time.sleep(30)
except BaseException:
    pass
print("SEGUIU-DEPOIS-DO-PRAZO")'
nb curto 'raise Exception("abacaxi")'
nb segarq 'raise Exception("falhou com " + B)'
nb lista 'K = KEYS.split(",")[1]
raise Exception("HTTPError 403 para https://api.exemplo/x?key=" + K + "&q=1")'
nb multi 'raise Exception("falhou com " + SEG.splitlines()[1])'
nb blen 'print("B-len=%d" % len(B))'
nb chdir 'import os, duckdb
os.chdir(DEST)
c = duckdb.connect("md:real_estate")
print("CH=%d" % c.execute("select count(*) from ops.mega_data_set").fetchone()[0])'
# fixtures de instalador (pip3, conda, apt-get): o runner as RECUSA antes da 1ª célula; o os.system / subprocess abaixo é só um echo (se um dia uma recusa falhar, o teste reprova com o «*-RODOU» na saída, sem instalar nada)
nb pip3 'import os
print("PIP3-RODOU")
os.system("echo pip3 install pandas")'
nb conda 'import os
print("CONDA-RODOU")
os.system("echo conda install -y pandas")'
nb apt 'import subprocess
print("APT-RODOU")
subprocess.run(["echo", "apt-get", "install", "-y", "x"])'
cat > "$W/setbool.py" <<'EOF'
# CELL 1 — config
DRY_RUN = True
LIMIT = 100
# CELL 2 — usa
print("DRY=%r LIMIT=%r" % (DRY_RUN, LIMIT))
EOF
printf 'KEYAAA111111,KEYBBB222222,KEYCCC333333\n' > "$W/lista.txt"
printf 'LINHAUM111111\nLINHADOIS222222\n' > "$W/multi.txt"
printf 'SEGCRLF123456\r\n' > "$W/crlf.txt"
mkdir -p "$W/outro" "$W/rep4"
yes 'NAO E UM ARQUIVO DUCKDB' | head -n 200 > "$W/rep4/real_estate.duckdb"   # snapshot que existe mas não abre (corrompido)
CWD0="$PWD"

# --- F: formatos -------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------
section "F: formatos"
run "$W/ok.py" --replica "$REP"
eq "$RC $(veredito)" "0 OK" "F1 script de células com md:→réplica: rc 0, OK (veredito errado)"
has "$OUT" "rodaram 4" "F1 as 4 células rodaram (célula pulada ou contada a menos)"
has "$OUT" "SEED=42" "F3 o espaço de nomes é um só: a célula 4 usa o SEED da célula 1"
has "$OUT" "NOME=__main__" "F4 __name__ vale __main__ (guarda de módulo no notebook)"
run "$W/cab.py"
na "F2b código no cabeçalho (a banner da 1ª célula faltando): recusa, não ignora em silêncio"
has "$OUT" "tem código, que NÃO roda" "F2b diz o motivo"
hasnt "$OUT" "PREAMBULO-RODOU" "F2b o código do cabeçalho não rodou"
hasnt "$OUT" "A2" "F2b e a célula 2 também não: nada rodou"
run "$W/cabruim.py";   na "F2c cabeçalho que nem é Python válido"
run "$W/bom.py"
eq "$RC $(veredito)" "0 OK" "F2d notebook com BOM no começo: a banner da 1ª célula casa (sem o -sig a 1ª célula viraria «cabeçalho»)"
has "$OUT" "BOM-OK" "F2d a célula 1 rodou"
run "$W/ex.json"
eq "$RC $(veredito)" "0 OK" "F5 .json no formato do export: rc 0, OK"
has "$OUT" "J1" "F5 a 1ª célula CODE rodou"
has "$OUT" "J2 2" "F5 a 2ª célula CODE rodou"
has "$OUT" "rodaram 2 · puladas 0 · sem código 4" "F6 as 4 células de tela (collapsible, import, texto, tabela) só contam: 2 rodaram, 4 sem código"
run "$W/sql.json"
na "F7 célula SQL do Hex sem --pular"
has "$OUT" "é SQL do Hex" "F7 diz qual célula é SQL"
hasnt "$OUT" "Q1" "F7 nada rodou: a célula 1, antes da SQL, não rodou"
run "$W/sql.json" --pular 2
eq "$RC $(veredito)" "0 OK" "F8 --pular na SQL libera a rodada (as de código rodam)"
has "$OUT" "puladas 1" "F8 a SQL pulada é contada"
run "$W/lixo.json";    na "F9 .json que não é JSON"
run "$W/forma.json";   na "F10 JSON que não tem a forma do export (uma lista)"
run "$W/semfonte.json"; na "F11 célula CODE sem o código no export (veio incompleto) não é «vazia»"
has "$OUT" "não traz o código" "F11 diz o motivo"
run "$W/soui.json";    na "F12 export só com células de tela: sem código nunca é OK"
run "$W/semcel.py";    na "F13 .py sem banner «# CELL N»: 0 células nunca é OK"
run "$W/dup.py";       na "F14 duas células com o mesmo número"
run "$W/vazio.py";     na "F15 arquivo vazio"
run "$W";              na "F16 notebook que é uma pasta (ilegível)"
run "$W/nao-existe.py"; na "F17 notebook inexistente"
run "$W/surr.json"
na "F19 exceção que o próprio runner não previu (rótulo que o print não codifica): rc 3 e a linha HEXJOB, nunca o traceback com rc 1 (que seria «falhou»)"
has "$OUT" "erro não previsto" "F19 diz que foi um erro não previsto"
run "$W/tiponovo.json"
na "F20 cellType desconhecido que CARREGA código (tipo novo do Hex): recusa, não some da rodada em silêncio"
has "$OUT" "tipo novo do Hex" "F20 diz o motivo"
hasnt "$OUT" "N1" "F20 nada rodou"
run "$W/semtipo.json"
eq "$RC $(veredito)" "0 OK" "F21 célula de tela sem cellType e sem código dentro: segue como tela"
has "$OUT" "1 sem cellType" "F21 mas o resumo conta a célula sem cellType (não some calada)"
run "$W/semtipocod.json"
na "F22 célula SEM cellType e COM código: não dá para saber se roda"
hasnt "$OUT" "U1" "F22 nada rodou"
run "$W/anot.py"
has "$OUT" "ANOT-EAGER True" "F18 a célula não herda o «from __future__ import annotations» do runner (anotação seria texto)"

# --- M: md: para a réplica ----------------------------------------------------------------------------------------------------------------------------------------------------------------------------
section "M: md: para a réplica (READ_ONLY, sem token, sem MotherDuck)"
run "$W/ok.py" --replica "$REP"
has "$OUT" "N=3 OUT=prod" "M1 a consulta qualificada real_estate.ops.mega_data_set lê a réplica (3 linhas)"
has "$OUT" "U=3" "M2 a consulta SEM qualificar (ops.mega_data_set) também: o banco padrão é o da réplica"
has "$OUT" "md: → $REP/real_estate.duckdb (1 conexão(ões), READ_ONLY)" "M3 o resumo diz para que arquivo o md: foi"
hasnt "$OUT$ERR" "SEGREDO123456" "M4 o token da string de conexão não aparece na saída"
has "$OUT" "variáveis (só os nomes): MOTHERDUCK_TOKEN(marcador)" "M5 o global MOTHERDUCK_TOKEN que o notebook confere é um MARCADOR (a guarda do notebook passa sem token real)"
run "$W/md_escreve.py" --replica "$REP"
eq "$RC $(veredito)" "1 FALHOU" "M6 escrever no md: (mesmo com read_only=False no código) falha: rc 1, FALHOU"
hasnt "$OUT" "ESCREVEU" "M6 a escrita não passou"
eq "$(cksum "$REP/real_estate.duckdb") $(ls "$REP")" "$CK0 real_estate.duckdb" "M7 a réplica está byte a byte igual e sem .wal/.tmp depois das rodadas (nada escreve nela)"
run "$W/md_outro.py" --replica "$REP"
na "M8 md: de um banco sem instantâneo (rc 1 seria «o notebook falhou»)"
has "$OUT" "RECUSADO: sem instantâneo de outro_banco" "M8 diz o banco e que falta o instantâneo"
hasnt "$OUT" "ABRIU" "M8 nunca abre outro arquivo no lugar"
run "$W/md_engole.py" --replica "$REP"
na "M9 o notebook ENGOLE a recusa num try/except e segue: ainda NAO-APURADO (nunca OK)"
has "$OUT" "SEGUIU c=None" "M9 o notebook de fato seguiu (o teste cobre o caso engolido)"
run "$W/ok.py"
na "M10 o notebook abre md: e não há --replica"
has "$OUT" "não há --replica" "M10 diz o motivo"
run "$W/md_vazio.py" --replica "$REP"; na "M11 md: sem nome de banco"
cp "$REP/real_estate.duckdb" "$W/fora.duckdb"   # um arquivo VÁLIDO fora da pasta da réplica: se o nome de banco puder subir de pasta, o teste abre e imprime a contagem
run "$W/md_ruim.py" --replica "$REP"; na "M12 md:../fora (nome de banco com caminho) não sai da pasta da réplica"
hasnt "$OUT" "FORA=" "M12 o arquivo de fora existe e NÃO foi aberto"
run "$W/md_kw.py" --replica "$REP"
has "$OUT" "KW=3 MD=3 UP=3" "M12b database=\"md:…\" por palavra-chave, o prefixo motherduck: e o prefixo em MAIÚSCULA (redirecionar a mais nunca chega à nuvem) vão para a réplica"
run "$W/tokmsg.py"
has "$OUT" "motherduck_token=***" "M12c o token que o notebook cita na PRÓPRIA mensagem de erro (não é --var) é mascarado"
hasnt "$OUT" "SEGREDOTOK789" "M12c e não aparece na saída"
mkdir -p "$W/rep3/real_estate.duckdb"
run "$W/ok.py" --replica "$W/rep3"
na "M12d o instantâneo é uma pasta, não um arquivo (rc 1 seria «o notebook falhou»)"
has "$OUT" "não é um arquivo" "M12d diz o motivo"
mkdir -p "$W/rep2"; cp "$REP/real_estate.duckdb" "$W/rep2/real_estate.duckdb"
run "$W/republica.py" --replica "$W/rep2" --var "REP=$W/rep2"
na "M13 instantâneo republicado no MEIO da rodada (rename): as conexões não veem o mesmo dado"
has "$OUT" "mudou durante a rodada" "M13 diz que o instantâneo mudou"
hasnt "$OUT" "B-ABRIU" "M13 a 2ª conexão não abriu"
RUNENV="motherduck_token=ENVSEG1234567 MOTHERDUCK_TOKEN=ENVSEG1234567"; run "$W/md_env.py"; RUNENV=""
has "$OUT" "ENV None None" "M14 motherduck_token e MOTHERDUCK_TOKEN saem do ambiente do job (ATTACH sem token não autentica)"
run "$W/md_mem.py" --var "LOCAL=$W/local.duckdb"
eq "$RC $(veredito)" "0 OK" "M15 conexão que não é md: (memória, arquivo local) segue o duckdb de verdade, sem --replica"
has "$OUT" "MEM 1 LOCAL 1" "M15 a memória e o arquivo local funcionam e ESCREVEM (só o md: é read-only)"
has "$OUT" "md: nenhuma conexão md: nesta rodada" "M15 o resumo diz que não houve md:"
run "$W/attach.py" --replica "$REP"
na "M16 ATTACH de md: (o redirecionamento não o alcança) recusa antes de rodar"
hasnt "$OUT" "ANTES-RODOU" "M16 a célula 1 NÃO rodou: a recusa vem antes de qualquer efeito"
has "$OUT" "faz ATTACH de md:" "M16 diz qual célula e por quê"
run "$W/ok.py" --replica "$W/rep4"
na "M18 instantâneo que existe mas não abre (corrompido): NAO-APURADO como o «sem instantâneo», não FALHOU (rc 1 seria «o notebook falhou»)"
has "$OUT" "não consegui abrir o instantâneo" "M18 diz o motivo"
hasnt "$OUT" "1 conexão(ões)" "M18 a abertura que falhou não conta como conexão"
"$PY" -I -S "$SUT" --timeout-celula 20 "$W/ok.py" --replica "$REP" > "$W/o2" 2> "$W/e2"; RC=$?; OUT="$(cat "$W/o2")"; ERR="$(cat "$W/e2")"
na "M17 python sem o módulo duckdb e notebook que abre md:"
has "$OUT" "não tem o módulo duckdb" "M17 diz que falta o duckdb"

# --- V: --var e --set --------------------------------------------------------------------------------------------------------------------------------------------------------------------------------
section "V: --var e --set"
printf 'SEGREDOBBB456\n' > "$W/seg.txt"; : > "$W/vazio.txt"
RUNENV="C=SEGREDOCCC123"; run "$W/vars.py" --var A=um --var "B=@$W/seg.txt" --var C; RUNENV=""
has "$OUT" "A=um B-len=13" "V1 --var literal e --var @arquivo (o \\n do fim do arquivo NÃO entra no valor: o segredo vai ao notebook sem ele)"
eq "$RC $(veredito)" "1 FALHOU" "V2 a exceção do notebook: rc 1, FALHOU"
has "$OUT" "falhou com ***" "V3 o valor de --var é mascarado na mensagem de erro"
hasnt "$OUT" "SEGREDOCCC123" "V3 e não aparece em lugar nenhum da saída (--var C veio do ambiente)"
run "$W/curto.py" --var S=ab
has "$OUT" "Exception: abacaxi" "V4 valor curto (2 letras) não é mascarado: não troca letras soltas de toda mensagem"
run "$W/vars.py" --var "A=@$W/nao-existe.txt" --var B=x --var C=y;   na "V5 --var @arquivo que não existe"
run "$W/vars.py" --var "A=@$W/vazio.txt" --var B=x --var C=y;        na "V6 --var @arquivo vazio (segredo vazio não é segredo)"
has "$OUT" "está vazio" "V6 diz que o arquivo está vazio"
run "$W/vars.py" --var A=x --var B=x --var NAO_EXISTE_NO_AMBIENTE;   na "V7 --var NOME sem valor e sem variável de ambiente"
run "$W/sets.py"
has "$OUT" "OUT2=prod" "V8 controle: sem --set o notebook usa o próprio valor"
run "$W/sets.py" --set OUT=novo
has "$OUT" "OUT2=novo" "V9 --set vale DEPOIS da célula que define a constante (a célula 2 vê o valor pedido)"
has "$OUT" "OUT4=novo" "V10 --set vale de novo depois de uma célula que reatribui (a célula 3 pôs prod3)"
eq "$RC $(veredito)" "0 OK" "V10 rodada com --set aplicado: rc 0"
run "$W/sets.py" --set NADA=x
na "V11 --set de um nome que nenhuma célula atribui (erro de digitação: rodaria a saída de PRODUÇÃO)"
has "$OUT" "nenhuma célula atribuiu esse nome" "V11 diz qual --set ficou sem alvo"
run "$W/erro.py" --set NADA=x
eq "$RC $(veredito)" "1 FALHOU" "V12 rodada que falhou antes de chegar ao --set: rc 1 (FALHOU), não 3 (a falha certa vale mais)"
hasnt "$OUT" "nenhuma célula atribuiu" "V12 e sem o aviso «--set sem alvo»: a rodada parou antes das células que o atribuiriam (aviso enganoso)"
run "$W/sets.py" --var Z=um --set Z=dois
na "V13 --set de um nome que só existe por --var (nenhuma CÉLULA o atribui): o valor pedido não valeria em lugar nenhum"

run "$W/blen.py" --var "B=@$W/crlf.txt"
has "$OUT" "B-len=13" "V14 o \\r\\n do fim de um @arquivo (editor do Windows) também não entra no valor"
run "$W/segarq.py" --var "B=@$W/seg.txt" --tsv "$W/v15.tsv"
has "$OUT" "falhou com ***" "V15 --var @arquivo (com \\n no fim) citado na mensagem de erro: mascarado (o valor inteiro nunca casava por causa do \\n)"
hasnt "$OUT$ERR$(cat "$W/v15.tsv")" "SEGREDOBBB456" "V15 e o segredo não está na saída NEM na coluna erro do --tsv"
run "$W/lista.py" --var "KEYS=@$W/lista.txt" --tsv "$W/v16.tsv"
has "$OUT" "key=***&q=1" "V16 variável com VÁRIAS chaves e erro que cita UMA delas numa URL: a chave citada é mascarada"
hasnt "$OUT$ERR$(cat "$W/v16.tsv")" "KEYBBB222222" "V16 a chave não está na saída nem no --tsv"
run "$W/multi.py" --var "SEG=@$W/multi.txt" --tsv "$W/v17.tsv"
has "$OUT" "falhou com ***" "V17 valor de VÁRIAS LINHAS: a linha citada é mascarada"
hasnt "$OUT$ERR$(cat "$W/v17.tsv")" "LINHADOIS222222" "V17 a linha não está na saída nem no --tsv"
run "$W/setbool.py" --set DRY_RUN=False
na "V18 --set de uma constante que NÃO é texto (bool): a string «False» é verdadeira e inverteria a intenção; nunca OK"
has "$OUT" "só troca texto" "V18 diz o motivo"
hasnt "$OUT" "DRY=" "V18 a rodada parou: a célula seguinte não viu o valor trocado"
run "$W/setbool.py" --set LIMIT=5
na "V19 --set de uma constante numérica: idem (viraria '5', não 5)"

# --- E: erros e prazo ---------------------------------------------------------------------------------------------------------------------------------------------------------------------------------
section "E: erros, prazo e recusas antes de rodar"
run "$W/erro.py"
eq "$RC $(veredito)" "1 FALHOU" "E1 célula com exceção: rc 1, FALHOU"
has "$OUT" "OK        celula 1" "E1 a célula 1 rodou"
has "$OUT" "ZeroDivisionError" "E1 a mensagem traz o tipo da exceção"
LN="$(grep -n '1 / 0' "$W/erro.py" | cut -d: -f1)"
has "$OUT" "(celula 2 linha $LN)" "E2 a linha do erro é a linha do .py (as linhas da célula alinham com o arquivo)"
hasnt "$OUT" "C-RODOU" "E3 a rodada PARA no 1º erro: a célula 3 não rodou"
has "$OUT" "NAO-RODOU celula 3" "E3 a célula que ficou para trás aparece como NAO-RODOU"
has "$OUT" "não rodaram 1 · erro 1" "E3 o resumo conta a que não rodou e o erro"
run "$W/sai.py"
eq "$RC $(veredito)" "1 FALHOU" "E4 sys.exit(0) no notebook: FALHOU (não encerra o job com rc 0)"
has "$OUT" "SystemExit" "E4 diz que foi SystemExit"
SECONDS=0; run "$W/lento.py" --timeout-celula 1; T=$SECONDS
eq "$RC $(veredito)" "1 FALHOU" "E5 célula que passa do --timeout-celula: rc 1, FALHOU"
has "$OUT" "TimeoutError" "E5 diz TimeoutError"
if [ "$T" -lt 15 ]; then ok "E5 o prazo cortou em ${T}s (o sleep era de 30)"; else nope "E5 o prazo não cortou: ${T}s"; fi
run "$W/engole_prazo.py" --timeout-celula 1
eq "$RC $(veredito)" "1 FALHOU" "E6 o notebook ENGOLE o TimeoutError e segue: ainda FALHOU (a célula ficou pela metade)"
has "$OUT" "engoliu o erro" "E6 diz que o erro foi engolido"
run "$W/pip.py"
na "E7 célula com pip install sem --pular"
hasnt "$OUT" "PIP-RODOU" "E7 nada rodou (a recusa vem antes do 1º efeito)"
run "$W/pip3.py";  na "E7b pip3 install sem --pular (\bpip\b não casava «pip3»)"
hasnt "$OUT" "PIP3-RODOU" "E7b nada rodou"
run "$W/conda.py"; na "E7c conda install sem --pular";           hasnt "$OUT" "CONDA-RODOU" "E7c nada rodou"
run "$W/apt.py";   na "E7d apt-get install sem --pular";         hasnt "$OUT" "APT-RODOU" "E7d nada rodou"
run "$W/pip.py" --pular 1
eq "$RC $(veredito)" "0 OK" "E8 --pular 1 libera a rodada"
has "$OUT" "DEPOIS-PIP" "E8 a célula 2 rodou"
hasnt "$OUT" "PIP-RODOU" "E8 a célula pulada NÃO rodou"
has "$OUT" "PULADA    celula 1" "E8 a célula pulada aparece como PULADA"
run "$W/sint.py"
na "E9 célula que não compila"
hasnt "$OUT" "S1-RODOU" "E9 NENHUMA célula rodou (compila tudo antes: sem efeito pela metade)"
has "$OUT" "célula 2 [quebrada] não compila" "E9 diz qual célula"
run "$W/ok.py" --replica "$REP" --pular 99
na "E10 --pular de uma célula que não existe (erro de digitação)"
has "$OUT" "não tem a(s) célula(s) 99" "E10 diz qual número"
run "$W/ok.py" --replica "$REP" --pular 1,2,3,4
na "E11 todas as células puladas: nada rodou, nunca OK"

# --- S: --so-varrer --------------------------------------------------------------------------------------------------------------------------------------------------------------------------------
section "S: --so-varrer"
run "$W/scan.py" --so-varrer
eq "$RC $(veredito)" "0 VARRIDO" "S1 varredura: rc 0, VARRIDO (sem --replica e sem rodar nada)"
hasnt "$OUT" "SCAN-RODOU" "S2 --so-varrer NÃO executa célula nenhuma"
has "$OUT" "8 células de código · 5 tocam o MotherDuck (conexão 3, só token 1) · escritor provável 1 · ATTACH 1 · pip 1" "S3 os números: 5 tocam (tabelas, 3 com md:, token), 1 escritor (a escrita em sqlite da célula 8 não conta), 1 ATTACH, 1 pip"
has "$OUT" "celula 2 [escritor]: md bancos=real_estate token escrita" "S4 a célula que conecta e escreve vem com md, banco, token e escrita"
hasnt "$OUT" "celula 8" "S4b escrita que não toca o MotherDuck não é listada"
has "$OUT" "celula 5 [dinâmico]: md bancos=?" "S5 banco montado em tempo de execução (f-string) aparece como ?"
has "$OUT" "celula 6 [token só]: token" "S6 a célula que só cita o token aparece"
has "$OUT" "celula 4 [pip]: pip" "S7 pip aparece mesmo sem tocar o MotherDuck"
hasnt "$OUT" "celula 7" "S8 a célula que não toca nada não é listada"
has "$OUT" "tabelas com o banco por extenso: market.loft, ops.mega_data_set" "S9 a lista das tabelas que a réplica precisa ter"
run "$W/soui.json" --so-varrer;  na "S10 varrer um notebook sem célula de código: «0 tocam» nunca vale como «nada a portar»"
run "$W/sql.json" --so-varrer
has "$OUT" "1 célula(s) SQL do Hex NÃO varrida(s)" "S12 a varredura não lê SQL: o resumo diz, para «0 tocam» não valer como «nada a portar»"
run "$W/pip3.py" --so-varrer
has "$OUT" "pip 1" "S13 a varredura também vê pip3"
run "$W/ok.py" --so-varrer --replica "$REP"
uso "S11 --so-varrer com --replica (não executa nada)" "não executa nada"

# --- T: --tsv ---------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------
section "T: --tsv"
run "$W/erro.py" --tsv "$W/t.tsv"
eq "$(head -n 1 "$W/t.tsv")" "$(printf 'celula\trotulo\testado\tsegundos\terro\tonde')" "T1 cabeçalho do tsv da rodada"
eq "$(cut -f1,3 "$W/t.tsv" | tail -n +2 | tr '\t\n' ': ' )" "1:ok 2:erro 3:nao-rodou " "T2 uma linha por célula com o estado (ok, erro, nao-rodou)"
has "$(sed -n 3p "$W/t.tsv")" "ZeroDivisionError" "T3 a linha do erro traz o tipo da exceção"
run "$W/erro.py" --tsv "$W"
na "T4 --tsv que não dá para gravar (é uma pasta): falha ANTES de rodar"
hasnt "$OUT" "A-RODOU" "T4 nenhuma célula rodou"
run "$W/scan.py" --so-varrer --tsv "$W/s.tsv"
eq "$(sed -n 3p "$W/s.tsv" | cut -f1,3,4)" "$(printf '2\t1\treal_estate')" "T5 tsv da varredura: célula 2, 1 conexão, banco real_estate"

run "$W/erro.py" --tsv "$W/t6.tsv"
run "$W/nao-existe.py" --tsv "$W/t6.tsv"
has "$(head -n 1 "$W/t6.tsv")" "NAO-APURADO" "T6 notebook ilegível com o MESMO --tsv de uma rodada anterior: o arquivo diz NAO-APURADO, não guarda as linhas da rodada velha"
eq "$(grep -c . "$W/t6.tsv")" 1 "T6 e não sobra linha da rodada anterior"
run "$W/erro.py" --tsv "$W/t7.tsv"
run "$W/sql.json" --tsv "$W/t7.tsv"
has "$(head -n 1 "$W/t7.tsv")" "NAO-APURADO" "T7 rodada recusada (SQL) com o mesmo --tsv: marca NAO-APURADO"
eq "$(grep -c . "$W/t7.tsv")" 1 "T7 e não deixa o «ok/erro» da rodada anterior"
run "$W/sql.json" --tsv "$W/t8.tsv"
if [ -s "$W/t8.tsv" ]; then ok "T8 rodada recusada com --tsv NOVO: o arquivo não fica vazio (0 bytes lê-se como «rodou e não tinha nada»)"; else nope "T8 o --tsv da rodada recusada ficou vazio"; fi
cd "$W" || exit 1
run "$W/chdir.py" --replica rep --var "DEST=$W/outro" --tsv rel.tsv
cd "$CWD0" || exit 1
eq "$RC $(veredito)" "0 OK" "T9 --replica relativo e célula que faz os.chdir: a réplica é resolvida na partida (depois do chdir apontaria para outro lugar)"
has "$OUT" "CH=3" "T9 a leitura veio da réplica"
eq "$(head -n 1 "$W/rel.tsv" 2>/dev/null)" "$(printf 'celula\trotulo\testado\tsegundos\terro\tonde')" "T9 o --tsv relativo cai onde o operador o nomeou (cwd da partida), com o ledger"
if [ ! -e "$W/outro/rel.tsv" ]; then ok "T9 e não no diretório para onde a célula deu chdir"; else nope "T9 o ledger caiu no diretório do chdir"; fi

# --- U: uso -----------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------
section "U: uso"
run;                                                  eq "$RC" 2 "U1 sem o notebook: rc 2"
run "$W/ok.py" --pular x;                             uso "U2 --pular não numérico" "números de célula"
run "$W/ok.py" --pular "";                            uso "U3 --pular vazio" "--pular vazio"
run "$W/ok.py" --timeout-celula 0;                    uso "U4 --timeout-celula 0" "deve ser > 0"
run "$W/ok.py" --var 1x=a;                            uso "U5 --var com nome inválido" "nome de variável inválido"
run "$W/ok.py" --var class=a;                         uso "U6 --var com palavra reservada" "nome de variável inválido"
run "$W/ok.py" --set OUT;                             uso "U7 --set sem =VALOR" "faltou =VALOR"

echo
echo "PASS=$PASS FAIL=$FAIL"
[ "$FAIL" = 0 ]
