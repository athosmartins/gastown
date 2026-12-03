#!/usr/bin/env python3
"""motherduck-replica.py — réplica LOCAL de leitura do MotherDuck + conferência de paridade (ga-ke5w2ie.13.1, degrau M1 do 13-motherduck.md).

## Contents
  O que faz · Estados · Veredito · Publicação · Uso · Limites

O QUE FAZ   copia cada tabela da ORIGEM (md:<banco> por padrão; ou um arquivo DuckDB, para teste) para <destino>/<banco>.duckdb e confere uma a uma: contagem + soma do hash de
            cada linha, medidos na origem ANTES e DEPOIS da cópia e na réplica. A origem só recebe SELECT (o arquivo abre READ_ONLY). O arquivo tem o nome do banco de propósito: o
            DuckDB dá ao catálogo o nome do arquivo, e assim `real_estate.esquema.tabela` continua valendo para quem abrir a réplica.
ESTADOS     igual · diferente (origem estável e a réplica não bate) · movendo (a origem mudou DURANTE a cópia: não prova nada; repete até --tentativas) · ausente / sobra (só na origem /
            só na réplica; só em --so-conferir) · erro (leitura ou cópia falhou, ou passou de --timeout-tabela).
VEREDITO    IGUAL rc 0 · DIFERENTE rc 1 (um «não bate» certo vale mais que um «não sei») · NAO-APURADO rc 3 (erro, movendo, origem ou réplica ilegível ou trancada, sem token, sem tabela,
            disco curto, outra rodada em curso, --tsv não gravável; nunca vira IGUAL; exceção não prevista também é 3, não o 1 do Python) · 2 uso (só o stderr). Nos rc 0, 1 e 3 a última linha é «REPLICA: <veredito>».
PUBLICAÇÃO  a rodada monta <banco>.duckdb.tmp e SÓ com todas as tabelas IGUAL troca o arquivo publicado (rename atômico); senão o anterior segue valendo e o .tmp fica para inspeção.
            Rodada com --esquemas/--excluir nunca publica (um pedaço não sobrescreve a réplica inteira). --so-conferir só lê a origem e a réplica: não copia, não trava e não escreve nelas (só o --tsv, se pedido).
USO         python3 motherduck-replica.py --destino DIR [--origem md:banco|ARQUIVO] [--banco real_estate] [--esquemas a,b] [--excluir esquema.tabela,...] [--so-conferir]
            [--tentativas 3] [--timeout-tabela 3600] [--min-livre-gb 40] [--tsv ARQ]. Token: MOTHERDUCK_TOKEN ou `secret motherduck-token` (vai ao duckdb por variável, nunca na string).
LIMITES     o caminho md: (ATTACH 'md:<banco>') NÃO foi executado: só o 64 tem token e rede. Views, sequências, macros e restrições não são copiadas (CREATE TABLE AS). O hash é
            calculado pelo duckdb de cada lado: versões diferentes podem dar «diferente» com a contagem igual (a linha da tabela diz qual das duas não bateu).
"""
from __future__ import annotations

import argparse
import contextlib
import datetime
import fcntl
import os
import re
import shutil
import subprocess
import sys
import threading
import time

TOKEN = [""]  # o token da rodada: toda mensagem de erro passa por limpar() com ele
INTERNOS = "'information_schema', 'pg_catalog'"
BANCO_RE = re.compile(r"^[A-Za-z_][A-Za-z0-9_]*$")


class Recusa(Exception):
    """Não dá para apurar: vira NAO-APURADO (rc 3) com a mensagem."""


def limpar(msg: str, token: str) -> str:
    # token vazio não se troca (entraria asterisco entre todas as letras)
    return msg.replace(token, "***") if token else msg


def resumo(e: BaseException) -> str:
    linhas = str(e).splitlines()
    return limpar("%s%s" % (type(e).__name__, (": " + linhas[0]) if linhas else ""), TOKEN[0])


@contextlib.contextmanager
def lendo(que: str):
    # leitura ou escrita que falha vira Recusa com o motivo, nunca traceback: o rc 1 do Python é o rc de «diferente»
    try:
        yield
    except Recusa:
        raise
    except Exception as e:  # noqa: BLE001
        raise Recusa("%s: %s" % (que, resumo(e)))


def q(nome: str) -> str:
    return '"' + nome.replace('"', '""') + '"'


def lit(texto: str) -> str:
    return "'" + texto.replace("'", "''") + "'"


def obter_token() -> str:
    t = os.environ.get("MOTHERDUCK_TOKEN", "").strip()
    if t:
        return t
    # ausente ou o cofre falhou/não respondeu → "": o chamador recusa. Os dois casos caem no mesmo estado inerte (sem token nada segue)
    exe = shutil.which("secret") or os.path.expanduser("~/.local/bin/secret")
    try:
        r = subprocess.run([exe, "motherduck-token"], capture_output=True, text=True, timeout=15)
    except (OSError, subprocess.SubprocessError):
        return ""
    return r.stdout.strip() if r.returncode == 0 else ""


def preparar_nuvem() -> None:
    TOKEN[0] = obter_token()
    if not TOKEN[0]:
        raise Recusa("sem token do MotherDuck: MOTHERDUCK_TOKEN vazio e `secret motherduck-token` não respondeu")
    os.environ["motherduck_token"] = TOKEN[0]  # é por esta variável que o duckdb autentica no MotherDuck (não pela string do ATTACH)


def sql_attach_origem(origem: str) -> str:
    # nuvem: o token segue pela variável motherduck_token, nunca na string; arquivo: só leitura (a origem nunca recebe escrita)
    return "ATTACH " + lit(origem) + " AS origem" + ("" if origem.startswith("md:") else " (READ_ONLY)")


def com_timeout(con, seg: float, fn):
    # passado `seg`, interrompe a conexão: a consulta lança e quem chamou vê um erro (leitura que nunca responde não prende a rodada)
    timer = threading.Timer(seg, con.interrupt)
    timer.daemon = True
    timer.start()
    try:
        return fn()
    finally:
        timer.cancel()


def travar(pasta: str):
    # uma rodada por pasta: a segunda apagaria o .tmp da primeira que ainda escreve. O lock cai sozinho quando o processo morre
    caminho = os.path.join(pasta, ".motherduck-replica.lock")
    try:
        f = open(caminho, "w")
        fcntl.flock(f, fcntl.LOCK_EX | fcntl.LOCK_NB)
    except BlockingIOError:
        raise Recusa("outra rodada em andamento nesta pasta (lock %s)" % caminho)
    except OSError as e:
        raise Recusa("não consegui abrir o lock %s: %s" % (caminho, resumo(e)))
    return f


def checar_disco(pasta: str, minimo_gb: float) -> None:
    # falhou em medir → recusa, nunca «tem espaço»
    try:
        livre = shutil.disk_usage(pasta).free / 1e9
    except OSError as e:
        raise Recusa("não consegui medir o disco de %s: %s" % (pasta, resumo(e)))
    if livre < minimo_gb:
        raise Recusa("o disco de %s tem %.1f GB livres, abaixo do mínimo de %g GB (--min-livre-gb)" % (pasta, livre, minimo_gb))


def limpar_tmp(tmp: str) -> None:
    # sobra de uma rodada que morreu (temos o lock, então ninguém mais escreve nele); não dar para apagar é recusa
    for p in (tmp, tmp + ".wal"):
        try:
            os.remove(p)
        except FileNotFoundError:
            pass
        except OSError as e:
            raise Recusa("não consegui apagar o resto da rodada anterior %s: %s" % (p, resumo(e)))


def preparar_saida(caminho: str) -> None:
    # falha cedo: um --tsv que não dá para gravar só apareceria depois de uma cópia de horas (abre para acrescentar: não apaga nada)
    try:
        open(caminho, "a").close()
    except OSError as e:
        raise Recusa("tsv não gravável %s: %s" % (caminho, resumo(e)))


def listar(con, cat: str):
    # vazio → []; falhou/ilegível → a exceção sobe
    linhas = con.execute("SELECT table_schema, table_name FROM information_schema.tables WHERE table_catalog = " + lit(cat)
                         + " AND table_type = 'BASE TABLE' AND table_schema NOT IN (" + INTERNOS + ") ORDER BY 1, 2").fetchall()
    return [(s, t) for s, t in linhas]


def impressao(con, cat: str, s: str, t: str):
    # tabela vazia → (0, 0); falhou → a exceção sobe. O alias da linha é exótico de propósito: uma coluna com o nome do alias o sequestra (medido: com alias x e
    # uma coluna x, hash(x) é o hash só dessa coluna e o resto da linha passaria em silêncio)
    return tuple(con.execute('SELECT count(*), coalesce(sum(hash("__mdrep_linha")::HUGEINT), 0) FROM ' + cat + "." + q(s) + "." + q(t) + ' AS "__mdrep_linha"').fetchone())


def classificar(antes, local, depois) -> str:
    # a origem mudou entre as duas leituras: a cópia pode ter pegado qualquer momento no meio, e isso não prova igual nem diferente
    if antes != depois:
        return "movendo"
    return "igual" if local == antes else "diferente"


def processar(ler_o, ler_r, copiar, tentativas: int) -> dict:
    """Uma tabela: mede a origem ANTES, copia (copiar None = só conferir), mede a réplica, mede a origem DEPOIS."""
    r = {"estado": "erro", "n_o": None, "n_r": None, "tent": 0, "msg": "", "seg": 0.0}
    t0 = time.monotonic()
    for i in range(1, tentativas + 1):
        r["tent"] = i
        try:
            antes = ler_o()
            if copiar is not None:
                copiar()
            local = ler_r()
            depois = ler_o()
        except Exception as e:  # noqa: BLE001
            # erro de leitura ou de cópia não se repete às cegas: vira estado erro (a rodada sai NAO-APURADO, salvo um «não bate» certo de outra tabela)
            r["estado"], r["msg"] = "erro", resumo(e)
            break
        r["n_o"], r["n_r"] = antes[0], local[0]
        r["estado"] = classificar(antes, local, depois)
        if r["estado"] == "diferente":
            r["msg"] = "contagem igual, conteúdo diferente" if antes[0] == local[0] else "contagem %d na origem e %d na réplica" % (antes[0], local[0])
        if r["estado"] != "movendo":
            break
    r["seg"] = time.monotonic() - t0
    return r


def veredito(estados):
    # um «não bate» certo vale mais que um «não sei»; sem nenhuma tabela nunca é IGUAL
    if any(e in ("diferente", "ausente", "sobra") for e in estados):
        return "DIFERENTE", 1
    if not estados or any(e in ("erro", "movendo") for e in estados):
        return "NAO-APURADO", 3
    return "IGUAL", 0


def motivo_de_nao_publicar(v: str, parcial: bool):
    # None = pode publicar: só um IGUAL de rodada completa troca o arquivo publicado
    if parcial:
        return "rodada parcial (--esquemas/--excluir)"
    return None if v == "IGUAL" else "veredito " + v


def escrever_tsv(caminho: str, res) -> None:
    def cel(x):
        return "" if x is None else re.sub(r"[\t\r\n]+", " ", str(x))
    linhas = ["esquema\ttabela\testado\tn_origem\tn_replica\tsegundos\ttentativas\tmensagem"]
    for r in sorted(res, key=lambda r: (r["s"], r["t"])):
        linhas.append("\t".join([cel(r["s"]), cel(r["t"]), r["estado"], cel(r.get("n_o")), cel(r.get("n_r")), "%.3f" % r.get("seg", 0.0), str(r.get("tent", 0)), cel(r["msg"])]))
    with open(caminho, "w", encoding="utf-8") as f:
        f.write("\n".join(linhas) + "\n")


def ler_args(argv):
    ap = argparse.ArgumentParser(prog="motherduck-replica.py")
    ap.add_argument("--destino", required=True)
    ap.add_argument("--origem", default=None)
    ap.add_argument("--banco", default="real_estate")
    ap.add_argument("--esquemas", default=None)
    ap.add_argument("--excluir", default=None)
    ap.add_argument("--so-conferir", action="store_true")
    ap.add_argument("--tentativas", type=int, default=3)
    ap.add_argument("--timeout-tabela", type=float, default=3600.0)
    ap.add_argument("--min-livre-gb", type=float, default=40.0)
    ap.add_argument("--tsv", default=None)
    a = ap.parse_args(argv)

    def exigir(cond, msg):
        if not cond:
            ap.error(msg)
    exigir(os.path.isdir(a.destino), "--destino não é uma pasta: %s" % a.destino)
    exigir(a.tentativas >= 1, "--tentativas deve ser >= 1")
    exigir(a.timeout_tabela > 0, "--timeout-tabela deve ser > 0")
    exigir(a.min_livre_gb >= 0, "--min-livre-gb deve ser >= 0")
    exigir(BANCO_RE.match(a.banco), "--banco inválido: só letras, números e _")
    for nome in ("esquemas", "excluir", "tsv"):
        exigir(getattr(a, nome) != "", "--%s vazio" % nome)
    a.esq = {x for x in (a.esquemas or "").split(",") if x}
    a.exc = set()
    for x in filter(None, (a.excluir or "").split(",")):
        e, _, t = x.partition(".")
        exigir(e and t, "--excluir espera esquema.tabela[,esquema.tabela]: %r" % x)
        a.exc.add((e, t))
    a.origem = a.origem or "md:" + a.banco
    a.final = os.path.join(a.destino, a.banco + ".duckdb")
    a.tmp = a.final + ".tmp"
    for alvo in (a.final, a.tmp):
        mesmo = os.path.abspath(a.origem) == os.path.abspath(alvo) or (os.path.exists(a.origem) and os.path.exists(alvo) and os.path.samefile(a.origem, alvo))
        exigir(a.origem.startswith("md:") or not mesmo, "--origem é a própria réplica do destino (%s)" % alvo)
    return a


def no_filtro(a, s: str, t: str) -> bool:
    return (not a.esq or s in a.esq) and (s, t) not in a.exc


def main(argv) -> int:
    t0 = time.monotonic()
    a = ler_args(argv)
    if a.origem.startswith("md:"):
        preparar_nuvem()
    elif not os.path.isfile(a.origem):  # ausente → recusa com o caminho; existe mas não abre (corrompido, trancado) → a recusa do ATTACH abaixo
        raise Recusa("origem %s não é um arquivo" % a.origem)
    if a.so_conferir and not os.path.isfile(a.final):
        raise Recusa("não há réplica para conferir em %s" % a.final)
    if a.tsv:
        preparar_saida(a.tsv)
    if not a.so_conferir:
        trava = travar(a.destino)  # noqa: F841  (fica aberta até o processo acabar)
        checar_disco(a.destino, a.min_livre_gb)
        limpar_tmp(a.tmp)
    with lendo("importar o duckdb"):
        import duckdb
    print("motherduck-replica: origem %s · réplica %s · duckdb %s · %s" % (a.origem, a.final, duckdb.__version__, datetime.datetime.now(datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")))
    con = duckdb.connect()
    with lendo("abrir a origem " + a.origem):
        con.execute(sql_attach_origem(a.origem))
        todas = listar(con, "origem")
    if not todas:
        raise Recusa("a origem %s não tem tabela nenhuma: sem o que replicar não há paridade a afirmar" % a.origem)
    sel = [x for x in todas if no_filtro(a, *x)]
    if not sel:
        raise Recusa("os filtros --esquemas/--excluir não deixaram nenhuma tabela")
    alvo = a.final if a.so_conferir else a.tmp
    with lendo("abrir a réplica " + alvo):
        con.execute("ATTACH " + lit(alvo) + " AS replica" + (" (READ_ONLY)" if a.so_conferir else ""))
        na_replica = set(listar(con, "replica")) if a.so_conferir else set()

    def medir(cat, s, t):
        return com_timeout(con, a.timeout_tabela, lambda: impressao(con, cat, s, t))

    def copiar(s, t):
        com_timeout(con, a.timeout_tabela, lambda: (con.execute("CREATE SCHEMA IF NOT EXISTS replica." + q(s)),
                                                    con.execute("CREATE OR REPLACE TABLE replica." + q(s) + "." + q(t) + " AS SELECT * FROM origem." + q(s) + "." + q(t))))

    res = []
    for s, t in sel:
        if a.so_conferir and (s, t) not in na_replica:
            res.append({"s": s, "t": t, "estado": "ausente", "msg": ""})
            continue
        r = processar(lambda: medir("origem", s, t), lambda: medir("replica", s, t), None if a.so_conferir else (lambda: copiar(s, t)), a.tentativas)
        res.append(dict(r, s=s, t=t))
    res += [{"s": s, "t": t, "estado": "sobra", "msg": ""} for s, t in sorted(x for x in na_replica if no_filtro(a, *x) and x not in set(sel))]
    if not a.so_conferir:
        con.execute("CHECKPOINT replica")
        con.execute("DETACH replica")
    con.close()
    for r in res:
        print("%s %s.%s%s" % (r["estado"].upper(), r["s"], r["t"], (": " + r["msg"]) if r["msg"] else ""))
    n = {e: sum(1 for r in res if r["estado"] == e) for e in ("igual", "diferente", "ausente", "sobra", "movendo", "erro")}
    print("tabelas: %d · igual %d · diferente %d · ausente %d · sobra %d · movendo %d · erro %d" % (len(res), n["igual"], n["diferente"], n["ausente"], n["sobra"], n["movendo"], n["erro"]))
    v, rc = veredito([r["estado"] for r in res])
    publicada = False
    if not a.so_conferir:
        motivo = motivo_de_nao_publicar(v, bool(a.esq or a.exc))
        if motivo is None:
            os.replace(a.tmp, a.final)
            publicada = True
            print("réplica publicada: %s" % a.final)
        else:
            print("réplica NÃO publicada (%s); o arquivo desta rodada ficou em %s%s" % (motivo, a.tmp, " e o publicado antes continua valendo" if os.path.exists(a.final) else ""))
    try:  # sem o arquivo (não chegou a existir) → «?»; o número vem do arquivo que esta rodada produziu ou conferiu
        tam = str(os.path.getsize(a.final if (a.so_conferir or publicada) else a.tmp))
    except OSError:
        tam = "?"
    print("réplica: %s bytes · rodada de %.1f s" % (tam, time.monotonic() - t0))
    if a.tsv:
        try:
            escrever_tsv(a.tsv, res)
        except OSError as e:
            print("NAO-APURADO: tsv não gravado %s: %s" % (a.tsv, resumo(e)))
            v, rc = ("DIFERENTE", 1) if rc == 1 else ("NAO-APURADO", 3)
    print("REPLICA: " + v)
    return rc


def executar(argv) -> int:
    try:
        return main(argv)
    except Recusa as e:
        print("NAO-APURADO: %s" % e)
    except Exception as e:  # noqa: BLE001
        # exceção que ninguém previu: sai com o 3 de «não apurado», não com o 1 do traceback (que seria «diferente»)
        print("NAO-APURADO: erro não previsto: %s" % resumo(e))
    print("REPLICA: NAO-APURADO")
    return 3


if __name__ == "__main__":
    sys.exit(executar(sys.argv[1:]))
