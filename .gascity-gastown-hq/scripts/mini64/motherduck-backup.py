#!/usr/bin/env python3
"""motherduck-backup.py — backup do arquivo DuckDB local no S3 + restore de prova (ga-ke5w2ie.13.2, degrau M2 do 13-motherduck.md).

## Contents
  O que faz · Layout no S3 · Veredito · Uso · Limites

O QUE FAZ   subir: fotografa o <banco>.duckdb que o M1 (motherduck-replica.py) publicou (contagem + soma do hash das linhas de cada tabela: a MESMA conta do M1, importada dele; mais o
            sha256 do arquivo), sobe o arquivo e o manifesto e SÓ ENTÃO move o ponteiro latest.json. Recusa arquivo com .wal ao lado (fora de checkpoint) e arquivo que mudou durante a leitura.
            provar: baixa o backup para uma pasta de scratch, confere tamanho e sha256 contra o manifesto, abre o arquivo read_only, refaz a conta de cada tabela e mede o tempo contra o RTO.
LAYOUT      s3://BUCKET/PREFIXO/<banco>/<AAAAMMDDTHHMMSSZ>/{<banco>.duckdb,manifest.json} e s3://BUCKET/PREFIXO/<banco>/latest.json (o ponteiro: o último backup COMPLETO). Nada é apagado no S3.
VEREDITO    BACKUP: OK rc 0 · DIFERENTE rc 1 (o S3 guarda um tamanho diferente do que subiu) · NAO-APURADO rc 3 (tudo o que impede concluir; exceção não prevista também: nunca vira OK).
            RESTORE: OK rc 0 · SLOW rc 4 (conteúdo confere, passou do RTO) · DIFERENTE rc 1 (tamanho, sha256 ou tabela não bate) · NAO-APURADO rc 3. Uso errado: rc 2, só no stderr.
            A última linha é «BACKUP: <veredito>» ou «RESTORE: <veredito>».
USO         python3 motherduck-backup.py subir --arquivo DIR/real_estate.duckdb --s3 s3://BUCKET/PREFIXO [--banco real_estate] [--timeout-s3 14400] [--timeout-tabela 3600] [--aws CAMINHO]
            python3 motherduck-backup.py provar --s3 s3://BUCKET/PREFIXO --scratch DIR [--instantaneo AAAAMMDDTHHMMSSZ] [--rto-segundos 1800] [--min-livre-gb N] [--manter] [--banco ...] [...]
LIMITES     o aws e o S3 reais NÃO foram exercitados (a credencial é do 64; o aws daqui é um falso). `provar` puxa o arquivo inteiro para fora da AWS (≈ US$ 0,09/GB, preço de lista):
            uma prova por vez, sem laço. O hash é calculado pelo duckdb de cada lado: versões diferentes podem dar «diferente» com a contagem igual (o cabeçalho diz as duas versões).
"""
from __future__ import annotations

import argparse
import contextlib
import datetime
import fcntl
import hashlib
import importlib.util
import json
import os
import re
import shutil
import signal
import socket
import subprocess
import sys
import tempfile
import time

sys.dont_write_bytecode = True  # importar o M1 não deixa __pycache__ na pasta de scripts
CARIMBO_RE = re.compile(r"^[0-9]{8}T[0-9]{6}Z$")
SHA_RE = re.compile(r"^[0-9a-f]{64}$")
S3_RE = re.compile(r"^s3://([a-z0-9][a-z0-9.-]{1,61}[a-z0-9])(?:/([A-Za-z0-9._/-]*))?$")
PRAZO_CURTO = 300  # s: um JSON pequeno ou um head-object
GRACA_S = 10  # s entre o SIGINT e o SIGKILL no grupo do aws


def _carregar_replica():
    # o M1 fica ao lado deste arquivo; ausente ou quebrado → (None, motivo) e main() recusa: sem ele a conta de cada tabela deixaria de ser a mesma do M1
    try:
        spec = importlib.util.spec_from_file_location("motherduck_replica", os.path.join(os.path.dirname(os.path.abspath(__file__)), "motherduck-replica.py"))
        mod = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(mod)
        return mod, ""
    except Exception as e:  # noqa: BLE001
        return None, "%s: %s" % (type(e).__name__, str(e).splitlines()[0] if str(e) else "")


R, FALHA_R = _carregar_replica()
Recusa = R.Recusa if R else type("Recusa", (Exception,), {})


def chave(a, *partes) -> str:
    return "/".join(p for p in (a.prefixo, a.banco) + partes if p)


def uri(a, *partes) -> str:
    return "s3://%s/%s" % (a.bucket, chave(a, *partes))


def rodar(cmd, prazo, entrada=None):
    # prazo estourado ou sinal → o GRUPO inteiro sai (SIGINT primeiro, para o aws abortar o multipart; SIGKILL se não sair em GRACA_S): subprocess.run(timeout) só mata o filho direto e
    # espera o pipe de um neto que gira. when_required: o aws-cli >= 2.33 embrulha o corpo do upload num wrapper que não rebobina numa queda de conexão (ga-tyaozh, dolt-s3-backup.sh)
    env = dict(os.environ, AWS_REQUEST_CHECKSUM_CALCULATION="when_required")
    p = subprocess.Popen(cmd, stdin=subprocess.DEVNULL if entrada is None else subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.PIPE, env=env, start_new_session=True)
    try:
        out, err = p.communicate(entrada, timeout=prazo)
    except BaseException:  # noqa: BLE001  (TimeoutExpired, ou o sinal que virou Recusa)
        for sinal in (signal.SIGINT, signal.SIGKILL):
            with contextlib.suppress(ProcessLookupError):
                os.killpg(p.pid, sinal)
            try:
                p.communicate(timeout=GRACA_S)
                break
            except subprocess.TimeoutExpired:
                continue
        raise
    return p.returncode, out, err


def s3(a, args, que, prazo=PRAZO_CURTO, entrada=None) -> bytes:
    # vazio → o stdout vazio volta como está (quem chamou valida: sozinho não prova nada); falhou (aws que não roda, rc ≠ 0, prazo estourado) → Recusa com o motivo (1ª linha do stderr)
    try:
        rc, out, err = rodar([a.aws] + args, prazo, entrada)
    except subprocess.TimeoutExpired:
        raise Recusa("aws (%s) passou de %g s e foi encerrado com os processos dele" % (que, prazo))
    except OSError as e:
        raise Recusa("não consegui rodar o aws (%s): %s" % (a.aws, R.resumo(e)))
    if rc != 0:
        linhas = err.decode("utf-8", "replace").strip().splitlines()
        raise Recusa("aws (%s) falhou, rc %d: %s" % (que, rc, linhas[0][:200] if linhas else "sem mensagem"))
    return out


def ler_json(a, parte, que) -> dict:
    # vazio/ilegível (corpo vazio, JSON inválido, não é um objeto) → Recusa; falhou (chave ausente, aws com erro) → Recusa: um backup que não dá para ler NÃO é «sem backup»
    bruto = s3(a, ["s3", "cp", uri(a, parte), "-", "--only-show-errors"], "ler " + que)
    with R.lendo("ler " + que):
        obj = json.loads(bruto.decode("utf-8"))
    if not isinstance(obj, dict):
        raise Recusa("%s não é um objeto JSON" % que)
    return obj


def campos_comuns(o, que, a) -> dict:
    # o ponteiro e o manifesto dizem o mesmo sobre o arquivo; campo faltando, tipo errado (bool não é int) ou banco de outro → Recusa
    ok = (o.get("schema") == 1 and o.get("banco") == a.banco and isinstance(o.get("carimbo"), str) and CARIMBO_RE.match(o["carimbo"]) is not None
          and type(o.get("bytes")) is int and o["bytes"] > 0 and isinstance(o.get("sha256"), str) and SHA_RE.match(o["sha256"]) is not None)
    if not ok:
        raise Recusa("%s ilegível ou de outro formato (esperava schema 1, banco %s, carimbo, bytes > 0 e sha256 de 64 hex)" % (que, a.banco))
    return o


def tabela_valida(t) -> bool:
    return (isinstance(t, dict) and isinstance(t.get("s"), str) and isinstance(t.get("t"), str) and type(t.get("n")) is int and t["n"] >= 0
            and isinstance(t.get("h"), str) and re.fullmatch(r"-?[0-9]+", t["h"]) is not None)


def validar_manifesto(o, a) -> dict:
    campos_comuns(o, "o manifesto", a)
    tabs = o.get("tabelas")
    if not (isinstance(tabs, list) and tabs and all(tabela_valida(t) for t in tabs) and len({(t["s"], t["t"]) for t in tabs}) == len(tabs)):
        raise Recusa("o manifesto não tem lista de tabelas válida (vazia, com campo faltando ou com tabela repetida)")
    return o


def sha256_de(caminho) -> str:
    # arquivo vazio → o sha256 de zero bytes (quem chama já recusou 0 bytes); ilegível → a exceção sobe e quem chama a embrulha em lendo()
    h = hashlib.sha256()
    with open(caminho, "rb") as f:
        for bloco in iter(lambda: f.read(8 << 20), b""):
            h.update(bloco)
    return h.hexdigest()


def identidade(caminho):
    # falhou (sumiu, sem permissão) → a exceção sobe e quem chama a embrulha em lendo()
    st = os.stat(caminho)
    return (st.st_dev, st.st_ino, st.st_size, st.st_mtime_ns)


def ha_wal(arq) -> bool:
    # existe → True; ausente → False; não deu para saber → Recusa (os.path.exists devolveria False e deixaria subir um arquivo fora de checkpoint)
    try:
        os.lstat(arq + ".wal")
        return True
    except FileNotFoundError:
        return False
    except OSError as e:
        raise Recusa("não consegui verificar se há %s.wal: %s" % (arq, R.resumo(e)))


def travar(pasta):
    # uma rodada de subir por pasta: duas gravariam o ponteiro fora de ordem. O lock cai sozinho quando o processo morre
    caminho = os.path.join(pasta, ".motherduck-backup.lock")
    try:
        f = open(caminho, "w")
        fcntl.flock(f, fcntl.LOCK_EX | fcntl.LOCK_NB)
    except BlockingIOError:
        raise Recusa("outra rodada de subir em andamento nesta pasta (lock %s)" % caminho)
    except OSError as e:
        raise Recusa("não consegui abrir o lock %s: %s" % (caminho, R.resumo(e)))
    return f


def fotografar(con, a) -> list:
    # arquivo sem tabela → [] (quem chama recusa); leitura que falha ou passa do --timeout-tabela → Recusa com o nome da tabela
    with R.lendo("listar as tabelas"):
        todas = R.listar(con, "origem")
    res = []
    for s, t in todas:
        with R.lendo("contar %s.%s" % (s, t)):
            n, h = R.com_timeout(con, a.timeout_tabela, lambda: R.impressao(con, "origem", s, t))
        res.append({"s": s, "t": t, "n": n, "h": str(h)})
    return res


def subir(a):
    trava = travar(os.path.dirname(a.arquivo))  # noqa: F841  (fica aberta até o processo acabar)
    with R.lendo("ler o estado de " + a.arquivo):
        id0 = identidade(a.arquivo)
    if id0[2] == 0:
        raise Recusa("o arquivo %s tem 0 bytes" % a.arquivo)
    if ha_wal(a.arquivo):
        raise Recusa("há %s.wal ao lado: o arquivo não está em checkpoint (ou alguém o tem aberto para escrever). O DuckDB read_only enxerga as linhas do .wal e o arquivo cru que sobe "
                     "não (medido: 6000 contra 1000), então o backup divergiria do manifesto em silêncio" % a.arquivo)
    with R.lendo("importar o duckdb"):
        import duckdb
    print("motherduck-backup subir: %s → %s · duckdb %s · %s" % (a.arquivo, uri(a), duckdb.__version__, datetime.datetime.now(datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")))
    con = duckdb.connect()
    with R.lendo("abrir " + a.arquivo):
        con.execute(R.sql_attach_origem(a.arquivo))
    tabelas = fotografar(con, a)
    con.close()
    if not tabelas:
        raise Recusa("o arquivo %s não tem tabela nenhuma: sem o que conferir depois, um backup assim não prova nada" % a.arquivo)
    with R.lendo("calcular o sha256 de " + a.arquivo):
        sha = sha256_de(a.arquivo)
    agora = datetime.datetime.now(datetime.timezone.utc)
    carimbo, destino = agora.strftime("%Y%m%dT%H%M%SZ"), a.banco + ".duckdb"
    t1 = time.monotonic()
    s3(a, ["s3", "cp", a.arquivo, uri(a, carimbo, destino), "--only-show-errors"], "subir o arquivo", a.timeout_s3)
    sobe_s = time.monotonic() - t1
    bruto = s3(a, ["s3api", "head-object", "--bucket", a.bucket, "--key", chave(a, carimbo, destino), "--query", "ContentLength", "--output", "text"], "conferir o tamanho no S3")
    try:
        remoto = int(bruto.decode("utf-8").strip())
    except ValueError:
        raise Recusa("o head-object devolveu um tamanho ilegível: %r" % bruto[:60])
    # é o MESMO arquivo (inode, tamanho, mtime) de antes de fotografar, hashear e subir; mudou ou sumiu → Recusa: o manifesto, o sha256 e o que subiu poderiam ser de arquivos diferentes
    with R.lendo("reler o estado de " + a.arquivo):
        id1 = identidade(a.arquivo)
    if id1 != id0:
        raise Recusa("o arquivo %s mudou durante a leitura e a subida (o M1 publicou outra réplica?): nada foi publicado; repita a rodada" % a.arquivo)
    print("subido: %d bytes (sha256 %s…) em %.1f s · %d tabelas, %d linhas" % (id0[2], sha[:12], sobe_s, len(tabelas), sum(t["n"] for t in tabelas)))
    if remoto != id0[2]:
        print("DIFERENTE: o S3 guarda %d bytes e o arquivo tem %d: nada foi publicado (o objeto de %s ficou no S3 sem ponteiro)" % (remoto, id0[2], carimbo))
        return "DIFERENTE", 1
    man = {"schema": 1, "banco": a.banco, "carimbo": carimbo, "utc": agora.strftime("%Y-%m-%dT%H:%M:%SZ"), "duckdb": duckdb.__version__, "host": socket.gethostname(), "arquivo": destino, "bytes": id0[2], "sha256": sha, "tabelas": tabelas}
    ptr = {k: man[k] for k in ("schema", "banco", "carimbo", "utc", "bytes", "sha256")}
    for parte, obj, que in ((carimbo + "/manifest.json", man, "gravar o manifesto"), ("latest.json", ptr, "mover o ponteiro latest.json")):  # o ponteiro por ÚLTIMO
        s3(a, ["s3", "cp", "-", uri(a, parte), "--only-show-errors"], que, entrada=json.dumps(obj, sort_keys=True, indent=1).encode("utf-8"))
    print("publicado: %s (ponteiro: %s)" % (uri(a, carimbo), uri(a, "latest.json")))
    return "OK", 0


def conferir(con, man, a) -> list:
    # por tabela: igual | diferente (contagem ou hash) | ausente (só no manifesto) | sobra (só no arquivo) | erro (leitura falhou ou passou do prazo); lista do arquivo ilegível → Recusa
    esperado = {(t["s"], t["t"]): (t["n"], t["h"]) for t in man["tabelas"]}
    with R.lendo("listar as tabelas do arquivo restaurado"):
        no_arquivo = set(R.listar(con, "origem"))
    res = []
    for s, t in sorted(set(esperado) | no_arquivo):
        r = {"s": s, "t": t, "estado": "erro", "msg": ""}
        if (s, t) not in no_arquivo:
            r["estado"] = "ausente"
        elif (s, t) not in esperado:
            r["estado"] = "sobra"
        else:
            try:
                n, h = R.com_timeout(con, a.timeout_tabela, lambda: R.impressao(con, "origem", s, t))
            except Exception as e:  # noqa: BLE001
                r["msg"] = R.resumo(e)
            else:
                en, eh = esperado[(s, t)]
                r["estado"] = "igual" if (n, str(h)) == (en, eh) else "diferente"
                if r["estado"] == "diferente":
                    r["msg"] = "contagem igual, conteúdo diferente" if n == en else "contagem %d no manifesto e %d no restaurado" % (en, n)
        res.append(r)
    return res


def egresso_us(n_bytes) -> float:
    return n_bytes / 1e9 * 0.09  # US$ por GB que sai da AWS, preço de lista (não conferido na fatura)


def restaurar(a, man, run):
    import duckdb  # já importado por provar(), que o validou
    destino = os.path.join(run, a.banco + ".duckdb")
    t1 = time.monotonic()
    s3(a, ["s3", "cp", uri(a, man["carimbo"], a.banco + ".duckdb"), destino, "--only-show-errors"], "baixar o arquivo", a.timeout_s3)
    busca_s = time.monotonic() - t1
    # arquivo que não chegou/ilegível → Recusa (lendo); chegou com outro sha256 (e então com outro conteúdo) → DIFERENTE
    with R.lendo("ler o arquivo baixado"):
        tam, sha = os.path.getsize(destino), sha256_de(destino)
    print("baixado: %d bytes (manifesto: %d) · sha256 %s… · busca %.1f s · egresso ≈ US$ %.2f (US$ 0,09/GB, preço de lista)" % (tam, man["bytes"], sha[:12], busca_s, egresso_us(tam)))
    if sha != man["sha256"]:
        print("DIFERENTE: o arquivo restaurado não é o que o manifesto registrou (sha256 diferente; tamanho %d contra %d)" % (tam, man["bytes"]))
        return "DIFERENTE", 1
    con = duckdb.connect()
    with R.lendo("abrir o arquivo restaurado " + destino):
        con.execute(R.sql_attach_origem(destino))
    res = conferir(con, man, a)
    con.close()
    for r in res:
        print("%s %s.%s%s" % (r["estado"].upper(), r["s"], r["t"], (": " + r["msg"]) if r["msg"] else ""))
    total = time.monotonic() - t1
    v, rc = R.veredito([r["estado"] for r in res])
    if v == "IGUAL":
        v, rc = ("OK", 0) if total <= a.rto_segundos else ("SLOW", 4)
    print("tabelas: %d · igual %d · busca %.1f s · conferência %.1f s · total %.1f s (RTO %g s)" % (len(res), sum(1 for r in res if r["estado"] == "igual"), busca_s, total - busca_s, total, a.rto_segundos))
    return v, rc


def provar(a):
    with R.lendo("importar o duckdb"):
        import duckdb
    ponteiro = None
    if a.instantaneo:
        carimbo = a.instantaneo
    else:
        ponteiro = campos_comuns(ler_json(a, "latest.json", "o ponteiro latest.json"), "o ponteiro", a)
        carimbo = ponteiro["carimbo"]
    man = validar_manifesto(ler_json(a, carimbo + "/manifest.json", "o manifesto de " + carimbo), a)
    if man["carimbo"] != carimbo or (ponteiro and (ponteiro["bytes"], ponteiro["sha256"]) != (man["bytes"], man["sha256"])):
        raise Recusa("o ponteiro e o manifesto de %s não concordam (carimbo, tamanho ou sha256)" % carimbo)
    print("motherduck-backup provar: %s · backup de %s em %s (duckdb %s) · esta prova: duckdb %s" % (uri(a, carimbo), man.get("utc", "?"), man.get("host", "?"), man.get("duckdb", "?"), duckdb.__version__))
    R.checar_disco(a.scratch, a.min_livre_gb if a.min_livre_gb is not None else man["bytes"] * 1.2 / 1e9)
    with R.lendo("criar a pasta de trabalho em " + a.scratch):
        run = tempfile.mkdtemp(prefix="restore-", dir=a.scratch)
    limpeza = "mantido"
    try:
        return restaurar(a, man, run)
    finally:
        if not a.manter:
            try:
                shutil.rmtree(run)
                limpeza = "ok"
            except OSError as e:
                limpeza = "FALHOU (%s)" % R.resumo(e)
        print("limpeza: %s%s" % (limpeza, "" if limpeza == "ok" else " · o arquivo restaurado segue em " + run))


def ler_args(argv):
    ap = argparse.ArgumentParser(prog="motherduck-backup.py")
    sub = ap.add_subparsers(dest="cmd", required=True)
    for nome in ("subir", "provar"):
        p = sub.add_parser(nome)
        p.add_argument("--s3", required=True)
        p.add_argument("--banco", default="real_estate")
        p.add_argument("--aws", default=shutil.which("aws") or "/opt/homebrew/bin/aws")
        p.add_argument("--timeout-s3", type=float, default=14400.0)
        p.add_argument("--timeout-tabela", type=float, default=3600.0)
        if nome == "subir":
            p.add_argument("--arquivo", required=True)
        else:
            p.add_argument("--scratch", required=True)
            p.add_argument("--instantaneo", default=None)
            p.add_argument("--rto-segundos", type=float, default=1800.0)
            p.add_argument("--min-livre-gb", type=float, default=None)
            p.add_argument("--manter", action="store_true")
    a = ap.parse_args(argv)

    def exigir(cond, msg):
        if not cond:
            ap.error(msg)
    m = S3_RE.match(a.s3)
    exigir(m is not None, "--s3 inválido: esperava s3://bucket[/prefixo] (bucket em minúsculas)")
    a.bucket, a.prefixo = m.group(1), (m.group(2) or "").strip("/")
    exigir(not a.prefixo or all(x not in ("", ".", "..") for x in a.prefixo.split("/")), "--s3 inválido: o prefixo tem segmento vazio, . ou ..")
    exigir(R.BANCO_RE.match(a.banco), "--banco inválido: só letras, números e _")
    exigir(a.timeout_s3 > 0, "--timeout-s3 deve ser > 0")
    exigir(a.timeout_tabela > 0, "--timeout-tabela deve ser > 0")
    if a.cmd == "subir":
        exigir(os.path.isfile(a.arquivo), "--arquivo não é um arquivo: %s" % a.arquivo)
        exigir(os.path.basename(a.arquivo) == a.banco + ".duckdb", "--arquivo tem de se chamar %s.duckdb (o DuckDB dá ao catálogo o nome do arquivo)" % a.banco)
        a.arquivo = os.path.abspath(a.arquivo)
    else:
        exigir(os.path.isdir(a.scratch), "--scratch não é uma pasta: %s" % a.scratch)
        exigir(a.instantaneo is None or CARIMBO_RE.match(a.instantaneo), "--instantaneo inválido: esperava AAAAMMDDTHHMMSSZ")
        exigir(a.rto_segundos > 0, "--rto-segundos deve ser > 0")
        exigir(a.min_livre_gb is None or a.min_livre_gb >= 0, "--min-livre-gb deve ser >= 0")
    return a


def _sinal(signum, _frame):
    raise Recusa("interrompido pelo sinal %d" % signum)


def main(argv) -> int:
    if R is None:
        raise Recusa("não carreguei motherduck-replica.py (fica ao lado deste arquivo; é de lá a conta de cada tabela): %s" % FALHA_R)
    a = ler_args(argv)
    for s in (signal.SIGTERM, signal.SIGINT):
        signal.signal(s, _sinal)
    v, rc = (subir if a.cmd == "subir" else provar)(a)
    print("%s: %s" % ("BACKUP" if a.cmd == "subir" else "RESTORE", v))
    return rc


def executar(argv) -> int:
    try:
        return main(argv)
    except Exception as e:  # noqa: BLE001
        # Recusa tem mensagem pronta; exceção que ninguém previu também sai 3 (o 1 do traceback do Python seria «diferente»)
        print("NAO-APURADO: %s" % (e if isinstance(e, Recusa) else "erro não previsto: " + (R.resumo(e) if R else repr(e))))
    print("%s: NAO-APURADO" % ("BACKUP" if argv[:1] == ["subir"] else "RESTORE"))
    return 3


if __name__ == "__main__":
    sys.exit(executar(sys.argv[1:]))
