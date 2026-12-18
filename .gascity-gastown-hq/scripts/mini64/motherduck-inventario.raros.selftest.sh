#!/usr/bin/env bash
# motherduck-inventario.raros.selftest.sh — trava de teste dos achados RAROS do gate em ga-ke5w2ie.13.3.7.1 (bead ga-tof6gc8, tipo bug).
# Roda o MESMO scripts/mini64/motherduck-inventario.py numa árvore de MENTIRA: nada real é lido, rede e MotherDuck nem entram.
#
# ## Contents
#   O que trava · Seções · Como rodar
#
# TRAVA    (1) marcador nuvem-por-desenho EM arquivo que também escreve (DML): o marcador não pode jogar fora o sinal de escritor — o arquivo
#          segue na conta de conexão viva e no escritor provável, e sai um AVISO (runbook: «quem ESCREVE no MotherDuck não usa o marcador»);
#          (2) a razão de 20+ caracteres não pode ser enchida com espaço no fim, no meio, com o \r do CRLF ou só com travessões.
#          Fora da trava, de propósito: o marcador não ser amarrado à linha da conexão e valer dentro de docstring (o humano que lê a razão é o controle).
# SEÇÕES   marcador + escrita · razão enchida · controles (o que tem de continuar valendo)
# COMO RODAR  bash scripts/mini64/motherduck-inventario.raros.selftest.sh   ·   MDINV_ST_SUT=<arquivo> · MDINV_ST_PY=<python3>
set -uo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
SUT="${MDINV_ST_SUT:-$HERE/motherduck-inventario.py}"
PY="$(command -v "${MDINV_ST_PY:-python3}")" || { echo "FATAL: python3 não encontrado"; exit 1; }
[ -f "$SUT" ] || { echo "FATAL: motherduck-inventario.py não encontrado em $SUT"; exit 1; }
W="$(mktemp -d "${TMPDIR:-/tmp}/mdinv-raros.XXXXXX")" || { echo "FATAL: mktemp"; exit 1; }
case "$W" in */mdinv-raros.??????) ;; *) echo "FATAL: diretório de trabalho estranho: $W"; exit 1 ;; esac
trap 'rm -rf "$W"' EXIT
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
MARC='# md-inventario: nuvem-por-desenho —'
CONN="con = duckdb.connect('md:real_estate')"
RAZAO='confere o ESTADO ATUAL da nuvem: a réplica daria ok sobre dado velho'
SP20="$(printf '%20s' '')"; SP25="$(printf '%25s' '')"

section "marcador + escrita SQL no mesmo arquivo"
ROOT="$W/e"
mk scripts/escreve.py "$MARC $RAZAO" "$CONN" 'con.execute("DELETE FROM ops.x")'
mk scripts/atualiza.py "$MARC $RAZAO" "$CONN" 'con.execute("UPDATE ops.y SET a = 1")'
mk scripts/le.py "$MARC $RAZAO" "$CONN" 'con.execute("SELECT 1")'
run --raiz "e=$W/e" --tsv "$W/e.tsv" --teto-conexao 2
eq "$RC" 0 "teto 2 = os dois que escrevem seguem na conta: passa"
has "$OUT" "$(row codigo 2 0 0 2)" "código: o leitor marcado sai da coluna conexão; os dois que escrevem ficam (o marcador não os isenta)"
has "$OUT" "escritor provável (código com conexão/token e DML): 2 de 2" "o escritor marcado continua contado como escritor provável"
has "$OUT" "TOTAL: conexão md: viva (código+config+launchd) 2 · escritor provável 2 ·" "o total vivo e o de escritores contam os dois"
has "$OUT" "ficam no MotherDuck por desenho (marcador nuvem-por-desenho, fora da catraca): 1 — scripts/le.py" "só o leitor fica por desenho"
aviso="$(printf '%s\n' "$OUT" | grep 'AVISO: marcador nuvem-por-desenho em arquivo com escrita SQL' || true)"
has "$aviso" "scripts/atualiza.py, scripts/escreve.py" "AVISO nomeia os dois arquivos que misturam marcador e escrita"
hasnt "$aviso" "scripts/le.py" "o leitor marcado não é avisado"
tsve="$(cat "$W/e.tsv")"
has "$tsve" "$(printf 'e\tcodigo\tconexao\ts\treal_estate\tscripts/escreve.py')" "tsv: segue conexao e escritor s (não vira nuvem)"
has "$tsve" "$(printf 'e\tcodigo\tnuvem\tn\treal_estate\tscripts/le.py')" "tsv: o leitor marcado segue nuvem"
run --raiz "e=$W/e" --teto-conexao 1
eq "$RC" 1 "teto 1 < 2: o marcador não deixa a catraca folgar para quem escreve"

section "razão enchida não vale"
ROOT="$W/p"
mk scripts/pad_fim.py "$MARC x$SP20" "$CONN"
printf '%s 1234567890123456789\r\n%s\r\n' "$MARC" "$CONN" > "$W/p/scripts/crlf19.py"
mk scripts/pad_meio.py "$MARC a${SP25}b" "$CONN"
mk scripts/travessoes.py "$MARC ---------------------" "$CONN"
mk scripts/borda19.py "$MARC abcdefghij abcdefgh" "$CONN"
mk scripts/borda20.py "$MARC abcdefghij abcdefghi" "$CONN"
printf '%s %s%s\r\n%s\r\n' "$MARC" "$RAZAO" "$SP20" "$CONN" > "$W/p/scripts/ok_crlf_pad.py"
run --raiz "p=$W/p" --tsv "$W/p.tsv" --teto-conexao 5
eq "$RC" 0 "teto 5 = as 5 razões enchidas/curtas seguem na conta; as 2 válidas saem: passa"
has "$OUT" "$(row codigo 5 0 0 5)" "código: 5 conexões seguem; borda20 e ok_crlf_pad saem"
has "$OUT" "ficam no MotherDuck por desenho (marcador nuvem-por-desenho, fora da catraca): 2 — scripts/borda20.py, scripts/ok_crlf_pad.py" "só a razão de 20 caracteres exatos e a com CRLF + espaço no fim valem"
has "$OUT" "AVISO: marcador nuvem-por-desenho SEM razão de 20+ caracteres (o arquivo continua na catraca): scripts/borda19.py, scripts/crlf19.py, scripts/pad_fim.py, scripts/pad_meio.py, scripts/travessoes.py" "o AVISO lista as 5 razões que não pagam"
run --raiz "p=$W/p" --teto-conexao 4
eq "$RC" 1 "teto 4 < 5: razão enchida não deixa a catraca folgar"

section "controles: o que já valia continua valendo"
ROOT="$W/c"
mk scripts/fica.py "$MARC $RAZAO" "$CONN"
mk scripts/sem.py "$CONN" 'con.execute("INSERT INTO t VALUES (1)")'
mk tests/test_marcado.py "$MARC $RAZAO" "$CONN" 'con.execute("DELETE FROM t")'
run --raiz "c=$W/c"
eq "$RC" 0 "rc 0"
has "$OUT" "ficam no MotherDuck por desenho (marcador nuvem-por-desenho, fora da catraca): 1 — scripts/fica.py" "leitor marcado com razão boa continua fora da conta"
hasnt "$OUT" "AVISO: marcador" "nenhum AVISO onde o marcador é leitor com razão boa (e teste não avisa)"
has "$OUT" "escritor provável (código com conexão/token e DML): 1 de 1" "escritor sem marcador segue contado"

section "sintaxe"
eq "$(bash -n "$0" 2>&1; echo "rc=$?")" "rc=0" "bash -n deste selftest"

printf '\n%d ok, %d falha(s)\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
