#!/usr/bin/env bash
# motherduck-backup.selftest.sh — testa scripts/mini64/motherduck-backup.py (ga-ke5w2ie.13.2) com DuckDB REAL em arquivos de mentira e um `aws` FALSO: o S3 é uma pasta ($FAKE_S3/BUCKET/CHAVE); credencial, rede e S3 de verdade nem entram.
#
# ## Contents
#   Fixture · Seções · Como rodar
#
# FIXTURE   a do motherduck-replica.selftest.sh: 6 tabelas (s1.t 1000 linhas, s1.vazia, s1."Nome Estranho", s1.exotica, s2.u com coluna x, rfb.grande). O aws falso (fakeaws.py) falha, trunca, dorme, troca o arquivo ou tranca a pasta sob pedido.
# SEÇÕES    S subir · P provar · X funções internas e o M1 ausente. A descrição de cada teste diz a QUEBRA que ele pega (o que passaria a falhar se o script errasse daquele jeito).
# COMO RODAR  bash scripts/mini64/motherduck-backup.selftest.sh   ·   MDBKP_ST_SUT=<arquivo> · MDBKP_ST_PY=<python com duckdb>
set -uo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
SUT="${MDBKP_ST_SUT:-$HERE/motherduck-backup.py}"
[ -f "$SUT" ] || { echo "FATAL: motherduck-backup.py não encontrado em $SUT"; exit 1; }
# o python do teste TEM de importar duckdb (o python3 do nó e o de um mini limpo não têm): MDBKP_ST_PY manda; sem ele, o primeiro candidato que importa. Nenhum = falha, nunca «pulado».
acha_py() {
  local c
  if [ -n "${MDBKP_ST_PY:-}" ]; then
    "$MDBKP_ST_PY" -I -c 'import duckdb' >/dev/null 2>&1 && command -v "$MDBKP_ST_PY"
    return
  fi
  for c in python3 "$HOME/gt/whatsapp_automation/venv/bin/python" /Users/athos/gt/whatsapp_automation/venv/bin/python "$HOME/gt-remote/venv-wa/bin/python" "$HOME/gt-remote/venv-ps/bin/python"; do
    command -v "$c" >/dev/null 2>&1 || continue
    "$c" -I -c 'import duckdb' >/dev/null 2>&1 && { command -v "$c"; return 0; }
  done
  return 1
}
PY="$(acha_py)" || { echo "FATAL: nenhum python com duckdb (MDBKP_ST_PY=${MDBKP_ST_PY:-<vazio>}). Aponte MDBKP_ST_PY=<python com duckdb>"; exit 1; }
# o TMPDIR do macOS termina em «/» e /var é link para /private/var: sem a forma
# física o $W ganha «//» e o script (os.path.abspath, cwd do getcwd) imprime outro
# texto que o esperado aqui. Por isso o $W nasce já normalizado (pwd -P).
_T="${TMPDIR:-/tmp}"
while [ "${#_T}" -gt 1 ] && [ "${_T%/}" != "$_T" ]; do _T="${_T%/}"; done
W="$(mktemp -d "$_T/mdbkp-selftest.XXXXXX")" || { echo "FATAL: mktemp"; exit 1; }
W="$(cd "$W" && pwd -P)" || { echo "FATAL: pwd -P"; exit 1; }
case "$W" in */mdbkp-selftest.??????) ;; *) echo "FATAL: diretório de trabalho estranho: $W"; exit 1 ;; esac
trap 'chmod -R u+rwx "$W" 2>/dev/null; rm -rf "$W"' EXIT
unset AWS_REQUEST_CHECKSUM_CALCULATION   # só o script sob teste pode pô-la no aws
export FAKE_S3="$W/s3" FAKE_AWS_LOG="$W/aws.log"
PASS=0; FAIL=0; OUT=""; ERR=""; RC=0; RUNENV=""
ok()   { PASS=$((PASS+1)); printf 'ok   - %s\n' "$1"; }
nope() { FAIL=$((FAIL+1)); printf 'FAIL - %s\n' "$1"; [ -n "$OUT" ] && printf '%s\n' "$OUT" | sed 's/^/        | /' | tail -n 24; [ -n "$ERR" ] && printf '%s\n' "$ERR" | sed 's/^/        ! /' | tail -n 6; return 0; }
eq()    { if [ "$1" = "$2" ]; then ok "$3"; else nope "$3 (obtido '$1', esperado '$2')"; fi; }
has()   { case "$1" in *"$2"*) ok "$3" ;; *) nope "$3 (faltou: $2)" ;; esac; }
hasnt() { case "$1" in *"$2"*) nope "$3 (não devia ter: $2)" ;; *) ok "$3" ;; esac; }
section() { printf '\n== %s\n' "$1"; }
# RUNENV = variáveis (VAR=valor, sem espaço) para UMA rodada
run() { OUT="$(env $RUNENV "$PY" -I -B "$SUT" "$@" 2> "$W/err")"; RC=$?; ERR="$(cat "$W/err")"; }
veredito() { printf '%s\n' "$OUT" | awk '/^(BACKUP|RESTORE): /{ v = $2 } END { print v }'; }
# na <descrição>: rc 3 E veredito NAO-APURADO (rc 1 é «não bate»; um traceback do Python também sai com 1)
na() { if [ "$RC" = 3 ] && [ "$(veredito)" = NAO-APURADO ]; then ok "$1: rc 3, NAO-APURADO"; else nope "$1: rc 3 e NAO-APURADO (obtido rc $RC, '$(veredito)')"; fi; }
# uso <descrição> <trecho do stderr>: rc 2 pela validação do script (não pelo «unrecognized arguments» do argparse, que passaria por engano)
uso() { case "$ERR" in *"unrecognized arguments"*) nope "$1: a opção nem existe (argparse)" ;; *"$2"*) eq "$RC" 2 "$1" ;; *) nope "$1: faltou «$2» no stderr (rc $RC)" ;; esac; }
neto() { if [ ! -s "$FAKE_S3/.neto" ]; then nope "$1: o aws falso nem chegou a dormir (sem pid do neto)"; elif vivo "$(cat "$FAKE_S3/.neto")"; then nope "$1: o NETO do aws (mesmo grupo) ainda roda: só o filho direto foi encerrado"; else ok "$1: o grupo inteiro do aws foi encerrado, neto incluso"; fi; }
vivo() { kill -0 "$1" 2>/dev/null || return 1; case "$(ps -o stat= -p "$1" 2>/dev/null)" in Z*) return 1 ;; esac; return 0; }   # zumbi não conta como vivo

# fixture, aws falso e ajudantes (arquivos .py no topo: heredoc dentro de $( ) quebra o bash 3.2)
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
cat > "$W/fakeaws.py" <<'PYEOF'
import os, signal, subprocess, sys, time
raiz, a = os.environ["FAKE_S3"], sys.argv[1:]
open(os.environ["FAKE_AWS_LOG"], "a").write("%s [chk=%s]\n" % (" ".join(a), os.environ.get("AWS_REQUEST_CHECKSUM_CALCULATION")))
def local(u):
    return os.path.join(raiz, u[5:])
def tipo(u):
    return "arquivo" if u.endswith(".duckdb") else "manifesto" if u.endswith("manifest.json") else "ponteiro"
def falha_se(op):
    if os.environ.get("FAKE_AWS_FALHA") == op:
        sys.stderr.write("fatal error: An error occurred (AccessDenied) when calling the %s operation\n" % op)
        sys.exit(1)
def dorme_se(u):   # só o objeto grande: o ponteiro e o manifesto respondem na hora
    if os.environ.get("FAKE_AWS_DORME") and tipo(u) == "arquivo":
        s = os.environ["FAKE_AWS_DORME"]
        signal.signal(signal.SIGINT, lambda *_: (open(raiz + "/.int", "w").close(), os._exit(130)))   # o aws de verdade aborta o multipart no SIGINT: a marca prova que ele o recebeu ANTES de qualquer SIGKILL
        open(raiz + "/.neto", "w").write(str(subprocess.Popen(["sleep", s]).pid))   # um neto no mesmo grupo, que só o killpg alcança
        time.sleep(float(s))
if a[:2] == ["s3", "cp"]:
    src, dst = a[2], a[3]
    if dst.startswith("s3://"):
        falha_se("up-" + tipo(dst))
        dorme_se(dst)
        os.makedirs(os.path.dirname(local(dst)), exist_ok=True)
        dados = sys.stdin.buffer.read() if src == "-" else open(src, "rb").read()
        if os.environ.get("FAKE_AWS_TRUNCA") and tipo(dst) == "arquivo":
            dados = dados[:1000]
        open(local(dst), "wb").write(dados)
        if os.environ.get("FAKE_AWS_TROCA") and tipo(dst) == "arquivo":   # "ORIGINAL:OUTRO": depois de subir, o M1 publica outra réplica por cima
            os.replace(*os.environ["FAKE_AWS_TROCA"].split(":")[::-1])
        if os.environ.get("FAKE_AWS_TOQUE") and tipo(dst) == "arquivo":   # mesmo inode e tamanho, só o mtime muda (escrita no lugar)
            os.utime(os.environ["FAKE_AWS_TOQUE"], (time.time() + 100, time.time() + 100))
    else:
        falha_se("down-" + tipo(src))
        dorme_se(src)
        if not os.path.exists(local(src)):
            sys.stderr.write('fatal error: An error occurred (404) when calling the HeadObject operation: Key "%s" does not exist\n' % src)
            sys.exit(1)
        dados = open(local(src), "rb").read()
        if dst == "-":
            sys.stdout.buffer.write(dados)
        else:
            open(dst, "wb").write(dados)
            if os.environ.get("FAKE_AWS_TRAVA"):   # a pasta do restaurado vira só-leitura: o rmtree do fim não consegue apagar
                os.chmod(os.path.dirname(dst), 0o555)
elif a[:2] == ["s3api", "head-object"]:
    falha_se("head")
    d = dict(zip(a[2::2], a[3::2]))
    p = os.path.join(raiz, d["--bucket"], d["--key"])
    if not os.path.exists(p):
        sys.stderr.write("An error occurred (404) when calling the HeadObject operation: Not Found\n")
        sys.exit(254)
    print(os.environ.get("FAKE_AWS_HEAD") or os.path.getsize(p))
else:
    sys.stderr.write("aws falso: comando não modelado: %s\n" % " ".join(a))
    sys.exit(2)
PYEOF
cat > "$W/tamper.py" <<'PYEOF'
import sys, duckdb
c = duckdb.connect(sys.argv[1])
c.execute(sys.argv[2])
c.close()
PYEOF
cat > "$W/jedit.py" <<'PYEOF'
import json, sys
d = json.load(open(sys.argv[1]))
if len(sys.argv) > 2:
    exec(sys.argv[2])   # só o selftest chama isto, com instruções escritas no próprio selftest: nada vem de fora
    json.dump(d, open(sys.argv[1], "w"), indent=1)
else:
    print(json.dumps(d))
PYEOF
cat > "$W/pj.py" <<'PYEOF'
import json, sys
d = json.load(open(sys.argv[1]))
print(eval(sys.argv[2]))   # só o selftest chama isto, com expressões escritas no próprio selftest: nada vem de fora
PYEOF
cat > "$W/segura.py" <<'PYEOF'
import fcntl, sys, time, duckdb
if sys.argv[1] == "duckdb":
    c = duckdb.connect(sys.argv[2])
elif sys.argv[1] == "leitor":
    c = duckdb.connect(sys.argv[2], read_only=True)
elif sys.argv[1] == "wal":   # escritor vivo com linhas fora do checkpoint: o .wal existe ao lado do arquivo
    c = duckdb.connect(sys.argv[2])
    c.execute("set checkpoint_threshold='1GB'")
    c.execute("create table t as select range i from range(1000)")
    c.execute("checkpoint")
    c.execute("insert into t select range + 100000 from range(5000)")
else:
    f = open(sys.argv[2], "w")
    fcntl.flock(f, fcntl.LOCK_EX)
open(sys.argv[3], "w").close()
time.sleep(60)
PYEOF
printf '#!/bin/sh\nexec "%s" -I -B "%s/fakeaws.py" "$@"\n' "$PY" "$W" > "$W/aws"; chmod +x "$W/aws"
segura() { "$PY" -I "$W/segura.py" "$1" "$2" "$2.sinal" & HP=$!; local i=0; while [ ! -e "$2.sinal" ] && [ "$i" -lt 100 ]; do sleep 0.1; i=$((i+1)); done; }
solta() { kill "$HP" 2>/dev/null; wait "$HP" 2>/dev/null; }
sha() { "$PY" -I -c 'import hashlib, sys; print(hashlib.sha256(open(sys.argv[1], "rb").read()).hexdigest())' "$1"; }
pj() { "$PY" -I "$W/pj.py" "$1" "$2"; }
jedit() { "$PY" -I "$W/jedit.py" "$@"; }
sub()  { local p="$1"; shift; run subir --arquivo "${SRC:-$ORI}" --s3 "s3://bkt/$p" --aws "$W/aws" "$@"; }
prov() { local p="$1"; shift; run provar --s3 "s3://bkt/$p" --scratch "$W/scratch" --aws "$W/aws" "$@"; }
tree() { (cd "$FAKE_S3/bkt/$1" 2>/dev/null && find . -type f | sort | sed 's|^\./||' | tr '\n' ' '); }   # o que o S3 falso guarda sob o prefixo (vazio se nada)
stamp() { ls "$FAKE_S3/bkt/$1/real_estate" | grep '^2' | head -n 1; }
sumtree() { (cd "$FAKE_S3/bkt/$1" && find . -type f | sort | while read -r f; do cksum "$f"; done); }
# adultera <prefixo-novo> <sql>: cópia do backup bom (pp) com UMA mudança no arquivo do S3; o sha256 e o tamanho são refeitos no manifesto e no ponteiro, então SÓ a conferência das tabelas pode pegá-la
copia() { cp -R "$FAKE_S3/bkt/pp" "$FAKE_S3/bkt/$1" || { echo "FATAL: cópia do backup"; exit 1; }; }
refaz() {
  local f="$FAKE_S3/bkt/$1/real_estate/$STAMP/real_estate.duckdb" j
  for j in "$FAKE_S3/bkt/$1/real_estate/$STAMP/manifest.json" "$FAKE_S3/bkt/$1/real_estate/latest.json"; do
    jedit "$j" "d['sha256'] = '$(sha "$f")'; d['bytes'] = $(wc -c < "$f" | tr -d ' ')" || { echo "FATAL: refazer sha256 de $j"; exit 1; }
  done
}
adultera() { copia "$1"; "$PY" -I -B "$W/tamper.py" "$FAKE_S3/bkt/$1/real_estate/$STAMP/real_estate.duckdb" "$2" || { echo "FATAL: adulteração '$2' falhou"; exit 1; }; refaz "$1"; }

ORI="$W/orig/real_estate.duckdb"; mkdir -p "$W/orig" "$W/scratch" "$FAKE_S3"
"$PY" -I -B "$W/fix.py" "$ORI" || { echo "FATAL: não montei a fixture"; exit 1; }
CK0="$(cksum "$ORI")"; BYTES0="$(wc -c < "$ORI" | tr -d ' ')"; SHA0="$(sha "$ORI")"; SHA12="$(printf '%s' "$SHA0" | cut -c1-12)"; VER="$("$PY" -I -c 'import duckdb; print(duckdb.__version__)')"; HOST="$("$PY" -I -c 'import socket; print(socket.gethostname())')"

section "S: subir (o ponteiro só se move com tudo no S3; arquivo suspeito nunca sobe)"
sub pp
eq "$RC $(veredito)" "0 OK" "S1 arquivo íntegro: rc 0, BACKUP: OK"
STAMP="$(stamp pp)"
eq "$(tree pp)" "real_estate/$STAMP/manifest.json real_estate/$STAMP/real_estate.duckdb real_estate/latest.json " "S1 o S3 recebe o arquivo, o manifesto e o ponteiro, e nada mais"
eq "$(cksum < "$FAKE_S3/bkt/pp/real_estate/$STAMP/real_estate.duckdb")" "$(cksum < "$ORI")" "S1 o que subiu é byte a byte o arquivo (cópia parcial ou de outro arquivo)"
M="$FAKE_S3/bkt/pp/real_estate/$STAMP/manifest.json"; PT="$FAKE_S3/bkt/pp/real_estate/latest.json"
eq "$(pj "$M" "(d['schema'], d['banco'], d['carimbo'] == '$STAMP', d['duckdb'], d['arquivo'])")" "(1, 'real_estate', True, '$VER', 'real_estate.duckdb')" "S2 manifesto: schema, banco, carimbo da pasta, versão do duckdb e nome do arquivo"
eq "$(pj "$M" "(d['bytes'], d['sha256'])")" "($BYTES0, '$SHA0')" "S2 manifesto: tamanho e sha256 do arquivo (calculados de fora)"
eq "$(pj "$M" "d['host']")" "$HOST" "S2 manifesto: o nome da máquina que fez o backup (o ponteiro é do último subir de QUALQUER máquina: dois servidores vivos é o risco nº 1 do épico)"
eq "$(pj "$M" "[(t['s'], t['t'], t['n']) for t in d['tabelas']]")" "[('rfb', 'grande', 200), ('s1', 'Nome Estranho', 1), ('s1', 'exotica', 1), ('s1', 't', 1000), ('s1', 'vazia', 0), ('s2', 'u', 50)]" "S2 manifesto: as 6 tabelas (esquema, nome e contagem), a vazia e a de nome estranho inclusive"
eq "$(pj "$M" "[t['h'] for t in d['tabelas'] if t['t'] == 'vazia']")" "['0']" "S2 tabela vazia: soma do hash 0 (coalesce), não nulo"
eq "$(pj "$PT" "(d['carimbo'] == '$STAMP', d['bytes'], d['sha256'], 'tabelas' in d)")" "(True, $BYTES0, '$SHA0', False)" "S3 ponteiro: aponta para o carimbo, repete tamanho e sha256 e não carrega a lista de tabelas"
eq "$(cksum "$ORI")$(ls "$W/orig")" "${CK0}real_estate.duckdb" "S4 a origem segue byte a byte igual e sem .wal ou .tmp ao lado (só lê)"
eq "$(grep -c . "$W/aws.log")$(grep -c 'chk=when_required' "$W/aws.log")" "44" "S5 toda chamada ao aws leva AWS_REQUEST_CHECKSUM_CALCULATION=when_required (o upload de GBs aborta numa queda de conexão sem ela)"
eq "$(awk '{ print $1 "," $2 }' "$W/aws.log" | tr '\n' ' ')" "s3,cp s3api,head-object s3,cp s3,cp " "S5 ordem: arquivo, conferência do tamanho no S3, manifesto e por ÚLTIMO o ponteiro"
has "$(sed -n 4p "$W/aws.log")" "latest.json" "S5 a 4ª e última chamada move o latest.json"
mkdir -p "$W/w10"; cp "$ORI" "$W/w10/real_estate.duckdb"; segura leitor "$W/w10/real_estate.duckdb"; SRC="$W/w10/real_estate.duckdb" sub p13; solta
eq "$RC $(veredito)" "0 OK" "S4 réplica com um leitor read_only aberto (o desenho B tem leitores): o subir convive, rc 0 (abrir a origem para ESCRITA bate no lock do leitor e não podia ser a origem do backup)"
: > "$W/aws.log"
RUNENV="FAKE_AWS_FALHA=up-ponteiro"; sub p2; RUNENV=""
na "S6 o ponteiro não sobe"
has "$OUT" "ponteiro latest.json" "S6 diz que foi o ponteiro"
eq "$(tree p2)" "real_estate/$(stamp p2)/manifest.json real_estate/$(stamp p2)/real_estate.duckdb " "S6 arquivo e manifesto ficam no S3 SEM ponteiro (backup que ninguém aponta não é «o último»)"
RUNENV="FAKE_AWS_FALHA=up-manifesto"; sub p3; RUNENV=""
na "S7 o manifesto não sobe"
eq "$(tree p3 | grep -c 'latest\|manifest')" "0" "S7 sem manifesto nem ponteiro (o ponteiro nunca vem antes do manifesto)"
RUNENV="FAKE_AWS_FALHA=up-arquivo"; sub p4; RUNENV=""
na "S8 o arquivo não sobe"
eq "$(tree p4)" "" "S8 nada foi gravado (nem manifesto, nem ponteiro)"
RUNENV="FAKE_AWS_TRUNCA=1"; sub p5; RUNENV=""
eq "$RC $(veredito)" "1 DIFERENTE" "S9 o S3 guarda só 1000 bytes: rc 1, DIFERENTE (upload truncado não vira «ok»)"
has "$OUT" "guarda 1000 bytes e o arquivo tem $BYTES0" "S9 diz os dois tamanhos"
eq "$(tree p5 | grep -c 'latest\|manifest')" "0" "S9 nem manifesto nem ponteiro"
RUNENV="FAKE_AWS_FALHA=head"; sub p6; RUNENV=""
na "S10 o head-object falha: o tamanho no S3 não foi conferido"
eq "$(tree p6 | grep -c 'latest\|manifest')" "0" "S10 sem manifesto nem ponteiro"
RUNENV="FAKE_AWS_HEAD=abc"; sub p7; RUNENV=""
na "S10 o head-object devolve lixo no lugar do tamanho (garbage)"
has "$OUT" "tamanho ilegível" "S10 diz que o tamanho veio ilegível"
mkdir -p "$W/bin"; printf '#!/bin/sh\necho "credencial vencida" >&2\nexit 1\n' > "$W/bin/aws-ruim"; chmod +x "$W/bin/aws-ruim"
sub p8 --aws "$W/bin/aws-ruim"; na "S11 aws que sai com rc 1"
has "$OUT" "credencial vencida" "S11 a mensagem do aws vai na recusa (1ª linha do stderr)"
sub p8 --aws "$W/nao-existe/aws"; na "S11 aws que não existe"
has "$OUT" "não consegui rodar o aws" "S11 diz que não conseguiu rodar o aws"
: > "$W/aws.log"
mkdir -p "$W/w1"; cp "$ORI" "$W/w1/real_estate.duckdb"; printf 'x' > "$W/w1/real_estate.duckdb.wal"
SRC="$W/w1/real_estate.duckdb" sub p9; na "S12 .wal ao lado do arquivo"
has "$OUT" "não está em checkpoint" "S12 explica: arquivo fora de checkpoint"
eq "$(grep -c . "$W/aws.log")" 0 "S12 recusa ANTES de qualquer chamada ao aws"
mkdir -p "$W/w2"; segura wal "$W/w2/real_estate.duckdb"; SRC="$W/w2/real_estate.duckdb" sub p9; solta
na "S12 escritor vivo com linhas fora do checkpoint (o .wal de verdade)"
has "$OUT" ".wal ao lado" "S12 a recusa é a do .wal (o read_only enxergaria 6000 linhas e o arquivo cru que sobe só 1000)"
mkdir -p "$W/w3"; cp "$ORI" "$W/w3/real_estate.duckdb"; segura duckdb "$W/w3/real_estate.duckdb"; SRC="$W/w3/real_estate.duckdb" sub p9; solta
na "S13 arquivo aberto para escrita por outro processo (lock)"
has "$OUT" "abrir " "S13 a recusa diz que não abriu o arquivo"
mkdir -p "$W/w4"; printf 'isto nao e um banco duckdb\n' > "$W/w4/real_estate.duckdb"; SRC="$W/w4/real_estate.duckdb" sub p9; na "S14 arquivo corrompido (não é um banco)"
mkdir -p "$W/w5"; : > "$W/w5/real_estate.duckdb"; SRC="$W/w5/real_estate.duckdb" sub p9; na "S14 arquivo de 0 bytes"
has "$OUT" "0 bytes" "S14 diz que tem 0 bytes"
mkdir -p "$W/w6"; "$PY" -I -B "$W/tamper.py" "$W/w6/real_estate.duckdb" "SELECT 1"; SRC="$W/w6/real_estate.duckdb" sub p9; na "S15 banco válido SEM tabela nenhuma (vazio não prova nada)"
has "$OUT" "não tem tabela nenhuma" "S15 diz que o arquivo está vazio de tabelas"
eq "$(tree p9)" "" "S12-S15 nenhuma dessas recusas deixou objeto no S3"
mkdir -p "$W/w7"; cp -p "$ORI" "$W/w7/real_estate.duckdb"; cp -p "$ORI" "$W/w7/outro.duckdb"
RUNENV="FAKE_AWS_TROCA=$W/w7/real_estate.duckdb:$W/w7/outro.duckdb"; SRC="$W/w7/real_estate.duckdb" sub p10; RUNENV=""
na "S16 o M1 publica uma réplica de MESMO tamanho e mesmo mtime (cp -p) DURANTE a subida: só o inode muda"
has "$OUT" "mudou durante a leitura e a subida" "S16 diz que o arquivo mudou"
eq "$(tree p10 | grep -c 'latest\|manifest')" "0" "S16 sem manifesto nem ponteiro (o objeto que subiu pode ser de outro arquivo)"
mkdir -p "$W/w9"; cp "$ORI" "$W/w9/real_estate.duckdb"
RUNENV="FAKE_AWS_TOQUE=$W/w9/real_estate.duckdb"; SRC="$W/w9/real_estate.duckdb" sub p10; RUNENV=""
na "S16 escrita no lugar (mesmo inode e tamanho, só o mtime muda) durante a subida"
mkdir -p "$W/w8"; cp "$ORI" "$W/w8/real_estate.duckdb"; segura flock "$W/w8/.motherduck-backup.lock"; : > "$W/aws.log"; SRC="$W/w8/real_estate.duckdb" sub p9; solta
na "S17 outra rodada de subir na mesma pasta (flock)"
has "$OUT" "outra rodada" "S17 diz que há outra rodada"
eq "$(grep -c . "$W/aws.log")" 0 "S17 não chamou o aws (dois subir gravariam o ponteiro fora de ordem)"
rm -f "$FAKE_S3/.neto" "$FAKE_S3/.int"; t0=$SECONDS; RUNENV="FAKE_AWS_DORME=30"; sub p11 --timeout-s3 1; RUNENV=""
na "S18 aws que passa do --timeout-s3"
has "$OUT" "passou de 1 s" "S18 diz que passou do prazo"
eq "$([ $((SECONDS - t0)) -lt 25 ] && echo rapido)" rapido "S18 voltou em menos de 25 s (o filho dorme 30: esperar por ele é o defeito do subprocess.run(timeout))"
neto "S18"
eq "$([ -e "$FAKE_S3/.int" ] && echo recebeu)" recebeu "S18 o aws recebeu SIGINT antes de morrer (é o que lhe dá a chance de abortar o multipart; só SIGKILL deixaria GBs de partes órfãs)"
rm -f "$FAKE_S3/.neto"; ( exec env FAKE_AWS_DORME=30 "$PY" -I -B "$SUT" subir --arquivo "$ORI" --s3 s3://bkt/p12 --aws "$W/aws" > "$W/term.out" 2>&1 ) & TP=$!
i=0; while [ ! -e "$FAKE_S3/.neto" ] && [ "$i" -lt 100 ]; do sleep 0.1; i=$((i+1)); done; kill -TERM "$TP"; wait "$TP"; RC=$?; OUT="$(cat "$W/term.out")"; ERR=""
na "S19 SIGTERM no meio da subida"
has "$OUT" "interrompido pelo sinal 15" "S19 diz o sinal"
neto "S19 (SIGTERM)"
eq "$(tree p12 | grep -c 'latest\|manifest')" "0" "S19 interrompido não publica"
OLD="$PWD"; cd "$W/orig"; run subir --arquivo real_estate.duckdb --s3 s3://bkt/prel --aws "$W/aws"; cd "$OLD"
eq "$RC $(veredito)" "0 OK" "S20 --arquivo relativo: rc 0"
has "$OUT" "subir: $W/orig/real_estate.duckdb" "S20 o caminho vira absoluto (o aws recebe um caminho que não começa com «-»)"
sleep 1.1; sub pp
eq "$RC $(veredito)" "0 OK" "S20 segundo backup no mesmo prefixo: rc 0"
eq "$(ls "$FAKE_S3/bkt/pp/real_estate" | grep -c '^2')" 2 "S20 o anterior fica (nada é apagado) e o novo entra com carimbo próprio"
STAMP="$(ls "$FAKE_S3/bkt/pp/real_estate" | grep '^2' | tail -n 1)"   # daqui em diante o backup do ponteiro é o MAIS NOVO
eq "$(pj "$PT" "d['carimbo']")" "$STAMP" "S20 o ponteiro passa para o mais novo"
mkdir -p "$W/ob"; cp "$ORI" "$W/ob/outrobanco.duckdb"; SRC="$W/ob/outrobanco.duckdb" sub pb --banco outrobanco
eq "$RC $(veredito) $(ls "$FAKE_S3/bkt/pb")" "0 OK outrobanco" "S20 --banco outrobanco: o prefixo do S3 segue o banco"
has "$(tree pb)" "/outrobanco.duckdb" "S20 e o nome do objeto também (nada fixo em real_estate)"
run subir --s3 s3://bkt/x --aws "$W/aws"; uso "S21 sem --arquivo" "--arquivo"
run subir --arquivo "$W/nao-existe.duckdb" --s3 s3://bkt/x; uso "S21 --arquivo que não existe" "não é um arquivo"
run subir --arquivo "$W/w1/real_estate.duckdb" --s3 s3://bkt/x --banco outro; uso "S22 arquivo com nome de outro banco (o catálogo mudaria na restauração)" "tem de se chamar outro.duckdb"
run subir --arquivo "$ORI" --s3 http://bkt/x; uso "S23 --s3 que não é s3://" "--s3 inválido"
run subir --arquivo "$ORI" --s3 s3://Bkt/x; uso "S23 bucket com maiúscula" "--s3 inválido"
run subir --arquivo "$ORI" --s3 s3://bkt/a/../b; uso "S23 prefixo com .." "o prefixo tem segmento"
run subir --arquivo "$ORI" --s3 s3://bkt/x --banco "../x"; uso "S24 --banco com caminho" "--banco inválido"
run subir --arquivo "$ORI" --s3 s3://bkt/x --timeout-s3 0; uso "S24 --timeout-s3 0" "--timeout-s3 deve ser > 0"
run subir --arquivo "$ORI" --s3 s3://bkt/x --timeout-tabela 0; uso "S24 --timeout-tabela 0" "--timeout-tabela deve ser > 0"

section "P: provar (baixa, confere tamanho, sha256 e cada tabela; só lê o S3)"
S0="$(sumtree pp)"; prov pp
eq "$RC $(veredito)" "0 OK" "P1 backup íntegro: rc 0, RESTORE: OK"
has "$OUT" "tabelas: 6 · igual 6" "P1 as 6 tabelas conferem"
has "$OUT" "baixado: $BYTES0 bytes (manifesto: $BYTES0) · sha256 $SHA12…" "P1 diz o tamanho baixado, o do manifesto e o começo do sha256"
has "$OUT" "egresso ≈ US\$ 0.00" "P1 diz o custo de egresso (a prova puxa o arquivo inteiro para fora da AWS)"
has "$OUT" "duckdb $VER" "P1 o cabeçalho diz as versões do duckdb do backup e da prova (o hash muda entre versões)"
has "$OUT" "em $HOST (duckdb" "P1 e a máquina que fez o backup"
eq "$(ls -A "$W/scratch" | wc -l | tr -d ' ') $(printf '%s\n' "$OUT" | grep -c '^limpeza: ok')" "0 1" "P2 o restaurado é apagado e o fim diz «limpeza: ok» (17 GB esquecidos no disco)"
eq "$(sumtree pp)" "$S0" "P3 a prova só lê: nenhum objeto do S3 mudou"
mkdir -p "$W/scratch2"; printf 'meu\n' > "$W/scratch2/ja-existia.txt"; run provar --s3 s3://bkt/pp --scratch "$W/scratch2" --aws "$W/aws"
eq "$RC $(ls -A "$W/scratch2")" "0 ja-existia.txt" "P3 só a pasta de trabalho DESTA rodada é apagada: o que já estava no --scratch fica (rmtree do --scratch apagaria tudo)"
prov pp --instantaneo "$STAMP" --manter
eq "$RC $(veredito)" "0 OK" "P4 --instantaneo com --manter: rc 0"
RUN1="$(ls "$W/scratch" | head -n 1)"
eq "$(cksum < "$W/scratch/$RUN1/real_estate.duckdb")" "$(cksum < "$ORI")" "P4 --manter deixa o restaurado, igual ao original"
has "$OUT" "limpeza: mantido · o arquivo restaurado segue em $W/scratch/$RUN1" "P4 diz onde o restaurado ficou"
chmod -R u+rwx "$W/scratch"; "$PY" -I -c 'import shutil, sys; shutil.rmtree(sys.argv[1])' "$W/scratch/$RUN1"
"$PY" -I -B -c 'import sys; d = open(sys.argv[1], "rb").read(); i = len(d) // 2; open(sys.argv[2], "wb").write(d[:i] + bytes([d[i] ^ 1]) + d[i + 1:])' "$FAKE_S3/bkt/pp/real_estate/$STAMP/real_estate.duckdb" "$W/trocado"
copia pbyte; cp "$W/trocado" "$FAKE_S3/bkt/pbyte/real_estate/$STAMP/real_estate.duckdb"; prov pbyte
eq "$RC $(veredito)" "1 DIFERENTE" "P5 um bit trocado no S3: rc 1, DIFERENTE (o tamanho igual não prova nada)"
has "$OUT" "sha256 diferente" "P5 diz que foi o sha256"
eq "$(ls -A "$W/scratch" | wc -l | tr -d ' ')" 0 "P5 o restaurado ruim também é apagado"
copia ptrunc; head -c 5000 "$FAKE_S3/bkt/pp/real_estate/$STAMP/real_estate.duckdb" > "$FAKE_S3/bkt/ptrunc/real_estate/$STAMP/real_estate.duckdb"; prov ptrunc
eq "$RC $(veredito)" "1 DIFERENTE" "P6 objeto truncado no S3: rc 1"
has "$OUT" "tamanho 5000 contra $BYTES0" "P6 diz os dois tamanhos"
adultera pc1 "UPDATE s1.t SET v = 'z' WHERE i = 5"; prov pc1
eq "$RC $(veredito)" "1 DIFERENTE" "P7 arquivo trocado por outro com UM valor mudado, sha256 e tamanho do manifesto refeitos: rc 1 (só a conferência das tabelas pega)"
has "$OUT" "DIFERENTE s1.t: contagem igual, conteúdo diferente" "P7 aponta a tabela e diz que a contagem bate e o conteúdo não"
has "$OUT" "igual 5" "P7 as outras 5 seguem iguais"
adultera pc2 "DELETE FROM s1.t WHERE i = 5"; prov pc2
has "$OUT" "DIFERENTE s1.t: contagem 1000 no manifesto e 999 no restaurado" "P8 uma linha a menos: as duas contagens"
adultera pc3 "UPDATE s2.u SET i = i + 1000"; prov pc3
has "$OUT" "DIFERENTE s2.u: contagem igual, conteúdo diferente" "P9 tabela com coluna chamada x (o alias do hash): trocar OUTRA coluna dá DIFERENTE (com «x» virando a coluna, só ela seria hasheada)"
adultera pc4 "DROP TABLE s2.u"; prov pc4
eq "$RC" 1 "P10 tabela do manifesto ausente no restaurado: rc 1"
has "$OUT" "AUSENTE s2.u" "P10 diz que s2.u falta"
adultera pc5 "CREATE TABLE s2.extra AS SELECT 1 AS i"; prov pc5
eq "$RC" 1 "P11 tabela a mais no restaurado: rc 1"
has "$OUT" "SOBRA s2.extra" "P11 diz que s2.extra sobra"
prov pb --banco outrobanco --manter
eq "$RC $(veredito) $(ls "$W/scratch"/restore-*)" "0 OK outrobanco.duckdb" "P12 --banco outrobanco: baixa o objeto desse banco e o restaurado leva o nome do banco (o catálogo do DuckDB é o nome do arquivo)"
"$PY" -I -c 'import glob, shutil, sys; [shutil.rmtree(p) for p in glob.glob(sys.argv[1] + "/restore-*")]' "$W/scratch"
prov pp --rto-segundos 0.000001
eq "$RC $(veredito)" "4 SLOW" "P12 conteúdo igual mas acima do RTO: rc 4, SLOW (não é OK nem DIFERENTE)"
has "$OUT" "igual 6" "P12 as tabelas conferem mesmo assim"
prov pnada; na "P13 sem backup publicado (latest.json não existe)"
has "$OUT" "o ponteiro latest.json" "P13 diz que não leu o ponteiro (o aws recusou: chave ausente não vira «0 diferenças»)"
mkdir -p "$FAKE_S3/bkt/pg/real_estate"; printf 'isto nao e json: garbage\n' > "$FAKE_S3/bkt/pg/real_estate/latest.json"; prov pg; na "P14 latest.json que não é JSON"
has "$OUT" "JSONDecodeError" "P14 a recusa traz o erro do JSON"
printf '[]' > "$FAKE_S3/bkt/pg/real_estate/latest.json"; prov pg; na "P14 latest.json que é JSON mas não é um objeto"
has "$OUT" "não é um objeto JSON" "P14 diz que não é um objeto (senão cai no «erro não previsto» do AttributeError)"
n=0
for caso in "d['schema'] = 2" "d['bytes'] = '5'" "d['bytes'] = True" "d['sha256'] = 'abc'" "d['banco'] = 'outro'" "d['tabelas'] = []" "d['tabelas'].append(d['tabelas'][0])" "del d['tabelas'][0]['h']" "d['tabelas'][0]['n'] = -1" "d['bytes'] = 0" "d['tabelas'][0]['h'] = 'xyz'" "d['carimbo'] = '20200101T000000Z'"; do
  n=$((n+1)); copia "pm$n"; jedit "$FAKE_S3/bkt/pm$n/real_estate/$STAMP/manifest.json" "$caso"; : > "$W/aws.log"; prov "pm$n" --instantaneo "$STAMP"
  na "P15 manifesto inválido ($caso)"
  eq "$(grep -c 'restore-' "$W/aws.log")" 0 "P15 nada foi baixado com um manifesto assim"
done
copia pe; jedit "$FAKE_S3/bkt/pe/real_estate/latest.json" "d['carimbo'] = '../pi'"; prov pe
na "P16 ponteiro com carimbo que sairia do prefixo (../pi viraria parte da chave do S3)"
has "$OUT" "o ponteiro ilegível ou de outro formato" "P16 a recusa é a validação do ponteiro"
copia pk; for j in "$FAKE_S3/bkt/pk/real_estate/$STAMP/manifest.json" "$FAKE_S3/bkt/pk/real_estate/latest.json"; do jedit "$j" "d['bytes'] = 10**15"; done; prov pk
na "P16 manifesto de 1 PB: o piso padrão (1,2 x o tamanho do manifesto) recusa sem baixar nada"
has "$OUT" "GB livres" "P16 diz que o disco não chega"
copia pd; jedit "$FAKE_S3/bkt/pd/real_estate/latest.json" "d['sha256'] = 'f' * 64"; prov pd
na "P16 o ponteiro e o manifesto discordam do sha256"
has "$OUT" "não concordam" "P16 diz que não concordam"
copia pi; cp -R "$FAKE_S3/bkt/pi/real_estate/$STAMP" "$FAKE_S3/bkt/pi/real_estate/20200101T000000Z"; jedit "$FAKE_S3/bkt/pi/real_estate/20200101T000000Z/manifest.json" "d['carimbo'] = '20200101T000000Z'"
prov pi --instantaneo 20200101T000000Z
eq "$RC $(veredito)" "0 OK" "P17 --instantaneo escolhe o carimbo pedido (não o do ponteiro)"
has "$OUT" "pi/real_estate/20200101T000000Z" "P17 e o cabeçalho diz qual foi provado"
prov pi --instantaneo 20190101T000000Z; na "P17 --instantaneo que não existe"
has "$OUT" "o manifesto de 20190101T000000Z" "P17 diz que não leu o manifesto"
RUNENV="FAKE_AWS_FALHA=down-arquivo"; prov pp; RUNENV=""
na "P18 o download do arquivo falha"
eq "$(ls -A "$W/scratch" | wc -l | tr -d ' ')" 0 "P18 e a pasta de trabalho é apagada mesmo assim"
rm -f "$FAKE_S3/.neto"; t0=$SECONDS; RUNENV="FAKE_AWS_DORME=30"; prov pp --timeout-s3 1; RUNENV=""
na "P19 download que passa do --timeout-s3"
eq "$([ $((SECONDS - t0)) -lt 25 ] && echo rapido) $(ls -A "$W/scratch" | wc -l | tr -d ' ')" "rapido 0" "P19 voltou rápido e apagou a pasta de trabalho"
neto "P19"
rm -f "$FAKE_S3/.neto"; ( exec env FAKE_AWS_DORME=30 "$PY" -I -B "$SUT" provar --s3 s3://bkt/pp --scratch "$W/scratch" --aws "$W/aws" > "$W/term.out" 2>&1 ) & TP=$!
i=0; while [ ! -e "$FAKE_S3/.neto" ] && [ "$i" -lt 100 ]; do sleep 0.1; i=$((i+1)); done; kill -TERM "$TP"; wait "$TP"; RC=$?; OUT="$(cat "$W/term.out")"; ERR=""
na "P20 SIGTERM no meio do download"
neto "P20 (SIGTERM)"
eq "$(ls -A "$W/scratch" | wc -l | tr -d ' ')" 0 "P20 o SIGTERM também apaga o restaurado (o finally roda)"
adultera pg1 "SELECT 1"; printf 'isto nao e um banco duckdb\n' > "$FAKE_S3/bkt/pg1/real_estate/$STAMP/real_estate.duckdb"; refaz pg1; prov pg1
na "P21 objeto com sha256 certo mas que não abre no duckdb (corrompido)"
has "$OUT" "abrir o arquivo restaurado" "P21 diz que não abriu o restaurado"
prov pp --min-livre-gb 99999999; na "P22 disco com menos que --min-livre-gb"
eq "$(printf '%s' "$OUT" | grep -c 'GB livres')$(ls -A "$W/scratch" | wc -l | tr -d ' ')" "10" "P22 diz quantos GB livres há e não criou pasta de trabalho"
if [ "$(id -u)" = 0 ]; then echo "SKIP - P23 (chmod 000 não vale como root)"; else
  mkdir -p "$W/fechada"; chmod 000 "$W/fechada"; run provar --s3 s3://bkt/pp --scratch "$W/fechada" --aws "$W/aws"; chmod 755 "$W/fechada"; na "P23 --scratch sem permissão de escrita"
fi
RUNENV="FAKE_AWS_TRAVA=1"; prov pp; RUNENV=""
eq "$RC $(veredito)" "0 OK" "P24 a limpeza que falha NÃO muda o veredito (o conteúdo conferiu)"
has "$OUT" "limpeza: FALHOU" "P24 mas o fim diz que a limpeza falhou"
has "$OUT" "segue em $W/scratch/" "P24 e diz onde está o restaurado"
chmod -R u+rwx "$W/scratch"; "$PY" -I -c 'import glob, shutil, sys; [shutil.rmtree(p) for p in glob.glob(sys.argv[1] + "/restore-*")]' "$W/scratch"
run provar --s3 s3://bkt/pp --aws "$W/aws"; uso "P25 sem --scratch" "--scratch"
run provar --s3 s3://bkt/pp --scratch "$W/nao-existe" --aws "$W/aws"; uso "P25 --scratch que não existe" "--scratch não é uma pasta"
run provar --s3 s3://bkt/pp --scratch "$W/scratch" --instantaneo ontem; uso "P26 --instantaneo fora do formato (viraria parte da chave do S3)" "--instantaneo inválido"
run provar --s3 s3://bkt/pp --scratch "$W/scratch" --rto-segundos 0; uso "P26 --rto-segundos 0" "--rto-segundos deve ser > 0"
run provar --s3 s3://bkt/pp --scratch "$W/scratch" --min-livre-gb -1; uso "P26 --min-livre-gb negativo" "--min-livre-gb deve ser >= 0"
run; uso "P27 sem subcomando" "required"

section "X: funções internas e o M1 ausente"
cat > "$W/h.py" <<'PYEOF'
import contextlib, importlib.util, io, os, subprocess, sys, tempfile, time
spec = importlib.util.spec_from_file_location("mdbkp", sys.argv[1])
m = importlib.util.module_from_spec(spec)
spec.loader.exec_module(m)
def mostra(k, f):
    try:
        print("%s=%s" % (k, f()))
    except Exception as e:  # função que ainda não existe aparece como EXC, não derruba o resto
        print("%s=EXC %s" % (k, type(e).__name__))
class A:
    pass
a, b = A(), A()
a.bucket, a.prefixo, a.banco = "bkt", "p/q", "real_estate"
b.bucket, b.prefixo, b.banco = "bkt", "", "real_estate"
mostra("uri", lambda: m.uri(a, "c", "x.duckdb") + " " + m.chave(a, "latest.json"))
mostra("uri_sem", lambda: m.uri(b, "latest.json"))
d = tempfile.mkdtemp()
arq = d + "/x.duckdb"
mostra("wal_nao", lambda: m.ha_wal(arq))
open(arq + ".wal", "w").close()
mostra("wal_sim", lambda: m.ha_wal(arq))
os.remove(arq + ".wal")
os.chmod(d, 0)
mostra("wal_negado", lambda: m.ha_wal(arq))   # PermissionError: não saber não é «não há»
os.chmod(d, 0o700)
big = d + "/grande"
open(big, "wb").write(b"ab" * (9 << 20))
import hashlib
mostra("sha_blocos", lambda: m.sha256_de(big) == hashlib.sha256(open(big, "rb").read()).hexdigest())
mostra("sha_ausente", lambda: m.sha256_de(d + "/nao-existe"))
mostra("id_ausente", lambda: m.identidade(d + "/nao-existe"))
mostra("id_muda", lambda: m.identidade(big) != (open(big, "ab").write(b"x"), m.identidade(big))[1])
def surdo():   # o aws que ignora o SIGINT tem de estar MORTO depois (só o SIGKILL o alcança), e a rodada não espera os 30 s dele
    m.GRACA_S = 1
    pf = d + "/pid"
    t = time.monotonic()
    try:
        m.rodar(["/bin/sh", "-c", "trap '' INT; echo $$ > %s; sleep 30" % pf], 1)
        return "terminou"
    except subprocess.TimeoutExpired:
        pass
    try:
        os.kill(int(open(pf).read()), 0)
        return "VIVO"
    except ProcessLookupError:
        return "morto em menos de 8 s: %s" % (time.monotonic() - t < 8)
def educado():   # sai sozinho 0,5 s depois do SIGINT: com GRACA_S=3 o SIGKILL não pode vir antes (a marca só existe se a graça foi respeitada)
    m.GRACA_S = 3
    marca = d + "/educado"
    try:
        m.rodar(["/bin/sh", "-c", "trap 'sleep 0.5; echo ok > %s; exit 0' INT; sleep 30" % marca], 0.5)
    except subprocess.TimeoutExpired:
        pass
    return os.path.exists(marca)
mostra("surdo", surdo)
mostra("educado", educado)
mostra("egresso", lambda: round(m.egresso_us(17e9), 2))
def boom(argv):
    orig = m.main
    def b(_a):
        raise RuntimeError("boom")
    m.main = b
    buf = io.StringIO()
    try:
        with contextlib.redirect_stdout(buf):
            rc = m.executar(argv)
    finally:
        m.main = orig
    l = buf.getvalue().strip().splitlines()
    return "%d %s|%s" % (rc, l[-2], l[-1])
mostra("boom_subir", lambda: boom(["subir"]))
mostra("boom_provar", lambda: boom(["provar"]))
import duckdb, threading
con = duckdb.connect()
con.execute("ATTACH '%s' AS origem (READ_ONLY)" % sys.argv[2])
m.R.impressao = lambda c, cat, s, t: c.execute("SELECT sum(hash(i)) FROM range(100000000000) t(i)").fetchone()   # só uma consulta de 1e11 linhas passa de 0,3 s
a.timeout_tabela = 0.3
wd = threading.Timer(60, lambda: os._exit(7))   # se o timeout não interromper, o harness se mata
wd.daemon = True
wd.start()
def foto():
    try:
        m.fotografar(con, a)
        return "terminou"
    except m.Recusa as e:
        return "Recusa " + str(e)[:6]
mostra("tt_foto", foto)
mostra("tt_conf", lambda: sorted({r["estado"] for r in m.conferir(con, {"tabelas": [{"s": "s1", "t": "t", "n": 1000, "h": "1"}]}, a)}))
wd.cancel()
PYEOF
HOUT="$("$PY" -I -B "$W/h.py" "$SUT" "$ORI" 2>&1)"; OUT="$HOUT"; ERR=""
hv() { printf '%s\n' "$HOUT" | sed -n "s/^$1=//p"; }
eq "$(hv uri)|$(hv uri_sem)" "s3://bkt/p/q/real_estate/c/x.duckdb p/q/real_estate/latest.json|s3://bkt/real_estate/latest.json" "X1 URI e chave com e sem prefixo (barra dupla ou prefixo perdido apontam para outro objeto)"
eq "$(hv wal_nao)/$(hv wal_sim)/$(hv wal_negado)" "False/True/EXC Recusa" "X2 .wal: ausente False, presente True, pasta sem permissão = Recusa (os.path.exists diria False e deixaria subir arquivo fora de checkpoint)"
eq "$(hv sha_blocos)/$(hv sha_ausente)/$(hv id_ausente)/$(hv id_muda)" "True/EXC FileNotFoundError/EXC FileNotFoundError/True" "X3 sha256 de 18 MB (vários blocos), arquivo ausente que levanta (não vira o sha de vazio) e identidade que muda quando o arquivo cresce"
eq "$(hv surdo)" "morto em menos de 8 s: True" "X4 aws que ignora o SIGINT está MORTO depois da graça (só o SIGKILL o alcança; sem ele o aws segue subindo GBs)"
eq "$(hv educado)" "True" "X4 aws que sai sozinho depois do SIGINT não leva SIGKILL antes da graça (o SIGINT existe para ele abortar o multipart)"
eq "$(hv egresso)" "1.53" "X4b a conta do egresso: 17 GB a US\$ 0,09/GB = US\$ 1,53 (o número que embasa o custo de cada prova)"
eq "$(hv boom_subir)" "3 NAO-APURADO: erro não previsto: RuntimeError: boom|BACKUP: NAO-APURADO" "X5 exceção não prevista: rc 3, mensagem «erro não previsto» e o veredito do subcomando (o traceback sairia com rc 1)"
eq "$(hv boom_provar)" "3 NAO-APURADO: erro não previsto: RuntimeError: boom|RESTORE: NAO-APURADO" "X5 o mesmo no provar (o rótulo vem do subcomando)"
eq "$(hv tt_foto)/$(hv tt_conf)" "Recusa contar/['erro', 'sobra']" "X5b --timeout-tabela interrompe a conta de uma tabela lenta: subir recusa, provar marca «erro» (nunca «igual»)"
mkdir -p "$W/sozinho"; cp "$SUT" "$W/sozinho/motherduck-backup.py"; SUT0="$SUT"; SUT="$W/sozinho/motherduck-backup.py"
run subir --arquivo "$ORI" --s3 s3://bkt/x --aws "$W/aws"; na "X6 sem o motherduck-replica.py ao lado (a conta das tabelas é dele)"
has "$OUT" "não carreguei motherduck-replica.py" "X6 diz o que faltou"
run provar --s3 s3://bkt/x --scratch "$W/scratch" --aws "$W/aws"; na "X6 provar também recusa sem o M1"
SUT="$SUT0"
mkdir -p "$W/pyc"; cp "$SUT" "$(dirname "$SUT")/motherduck-replica.py" "$W/pyc/"; env "$PY" -I "$W/pyc/motherduck-backup.py" --help > /dev/null 2>&1
eq "$(ls -A "$W/pyc" | tr '\n' ' ')" "motherduck-backup.py motherduck-replica.py " "X7 importar o M1 não deixa __pycache__ ao lado do script (sujaria o checkout do 64)"

echo; echo "motherduck-backup.selftest: $PASS ok, $FAIL FAIL"
[ "$FAIL" -eq 0 ]
