#!/usr/bin/env python3
"""hex-job-local.py — roda o código de um notebook do Hex como JOB LOCAL, com o md: apontado para o instantâneo da réplica (ga-ke5w2ie.13.5, degrau M5 do 13-motherduck.md).

## Contents
  O que faz · Formatos · Estados · Veredito · Uso · Limites

O QUE FAZ   executa, em ordem e num só espaço de nomes (como o kernel do Hex), as células de CÓDIGO de um notebook. Todo `duckdb.connect("md:<banco>…")` abre <--replica>/<banco>.duckdb
            READ_ONLY (o arquivo que o motherduck-replica.py publica): por esse caminho o MotherDuck não é contatado e o token não é usado (motherduck_token e MOTHERDUCK_TOKEN saem do ambiente do job;
            o global MOTHERDUCK_TOKEN que o notebook confere recebe um valor-marcador, que o redirecionamento descarta). Escrever no md: falha: o arquivo abre só para leitura.
            --so-varrer não executa nada: lista, por célula, o que toca o MotherDuck (conexão, ATTACH, token, escrita provável, tabelas citadas com o banco por extenso, real_estate.esquema.tabela)
            e a união dessas tabelas (o que a réplica tem de ter; as citadas sem o banco, como FROM ops.x, não entram).
FORMATOS    .py de células (blocos «# CELL N — rótulo», como scripts/hex_notebook_mega_enrichment.py do property_scrapers; o texto antes da 1ª célula é cabeçalho: só comentário ou docstring,
            código ali é recusado) ou .json de células da API do Hex (GET /api/v1/cells?projectId=, como docs/hex_exports/raw/ do WhatsApp: cells[].cellType e contents.codeCell.source; o
            número da célula é a posição na lista). Só células de código rodam. Célula SQL do Hex é RECUSADA (não há conexão de dados local); as de tela (tabela, filtro, mapa, texto) só contam.
ESTADOS     por célula: ok · erro (exceção, inclusive SystemExit, ou passou de --timeout-celula) · pulada (--pular) · sem-codigo · nao-rodou (veio depois de um erro; a rodada para no 1º erro).
VEREDITO    OK rc 0 · FALHOU rc 1 (uma célula deu erro) · NAO-APURADO rc 3 (notebook ilegível, sem célula de código ou com código no cabeçalho, célula que não compila (nada roda), SQL do Hex, ATTACH de md: ou pip/conda/apt install
            sem --pular, md: sem --replica ou sem instantâneo, instantâneo republicado no meio da rodada, recusa que o notebook engoliu num try/except, --set que nenhuma célula atribuiu, --set sobre constante que não é texto (a rodada para), instantâneo que existe mas não abre,
            nenhuma célula rodou, --var sem valor, --tsv não gravável, exceção não prevista; sob dúvida, nunca OK) · 2 uso (só o stderr). Nos rc 0, 1 e 3 a última linha é «HEXJOB: <veredito>»
            (--so-varrer: «HEXJOB: VARRIDO», rc 0). O agendador deve exigir essa linha: um os._exit(0) do notebook sairia 0 sem ela.
USO         python3 hex-job-local.py NOTEBOOK [--replica DIR] [--var NOME=VALOR | NOME=@ARQUIVO | NOME (do ambiente)]... [--set NOME=VALOR]... [--pular N,N] [--timeout-celula 3600] [--tsv ARQ]
            python3 hex-job-local.py NOTEBOOK --so-varrer [--tsv ARQ]
            --var define o global antes da 1ª célula (segredos do projeto do Hex; o valor, cada linha dele e cada pedaço separado por espaço, vírgula, «=», «:» ou «&» (6+ caracteres) são mascarados
            nas mensagens de erro, na linha RECUSADO e no --tsv; o fim de linha de um @ARQUIVO não entra no valor). --set troca o valor de uma constante de config DEPOIS da célula que a
            define (ex.: a pasta de saída, para rodar em paridade sem tocar a saída de produção); só texto, e só troca constante que a célula atribuiu como texto.
            --tsv é ZERADO e marcado «# NAO-APURADO» logo na partida (rodada recusada nunca deixa o arquivo vazio nem as linhas da rodada anterior); --tsv e --replica relativos resolvem na partida.
LIMITES     o notebook roda como está: o que ele grava (Drive, arquivos) é efeito real, igual ao do Hex; rode só código em que o operador confia. Só o duckdb.connect é redirecionado (uma
            chamada HTTP do notebook ao MotherDuck ou ao Hex não é barrada; ATTACH de md: é recusado). O Hex executa as células pelo grafo de
            dependências, aqui é a ordem do documento (NameError numa célula = a ordem difere). O export da API é do RASCUNHO; o schedule do Hex roda a versão PUBLICADA. Variável de INPUT do
            Hex não vem no export: passe com --var. --timeout-celula interrompe código Python; uma chamada de C que não volta (duckdb, socket sem prazo) só é cortada quando voltar, então o
            agendador impõe o prazo de fora. A varredura é de TEXTO (string de conexão montada em pedaços e ATTACH em duas linhas escapam). MEDIDO com dado real: o parser lê os 10 exports de
            docs/hex_exports/raw e o hex_notebook_mega_enrichment.py; NENHUM notebook real foi executado de ponta a ponta (sem MotherDuck, Hex nem Drive neste nó).
"""
from __future__ import annotations

import argparse
import ast
import collections
import contextlib
import datetime
import json
import keyword
import os
import re
import signal
import stat
import sys
import time
import traceback

NOME_RE = re.compile(r"^[A-Za-z_][A-Za-z0-9_]*$")
CELULA_RE = re.compile(r"^#[ \t]*CELL[ \t]+(\d+)[ \t]*[—–-]+[ \t]*(.*?)[ \t]*#*[ \t]*$", re.M)
MD_ALVO = re.compile(r"^(?:md|motherduck):([^?]*)", re.I)
# o que a varredura e as recusas procuram no TEXTO da célula
MD_STR = re.compile(r"""["'](?:md|motherduck):([A-Za-z_][A-Za-z0-9_]*)?""", re.I)
ATTACH = re.compile(r"""\battach\b[^\n]*["'](?:md|motherduck):""", re.I)
TOKEN = re.compile(r"motherduck_token", re.I)
# instalador de pacote no ambiente do job: pip (pip3, pip3.11, python -m pip), conda/mamba, apt/apt-get, brew; o «\bpip\b» antigo não casava «pip3»
PIP = re.compile(r"""\b(?:pip[0-9.]*|pipx|conda|mamba|micromamba|apt|apt-get|brew)\b["'\s,]*install\b|\bpip[0-9.]*\.main\b""", re.I)
ESCRITA = re.compile(r"\b(?:insert\s+into|update\s+\S+\s+set|delete\s+from|create\s+(?:or\s+replace\s+)?(?:table|view|schema)|drop\s+(?:table|view|schema)|alter\s+table|merge\s+into|copy\s+\S+\s+to)\b", re.I)
TABELA = re.compile(r"\breal_estate\.([A-Za-z_][A-Za-z0-9_]*)\.([A-Za-z_][A-Za-z0-9_]*)")
MARCADOR_TOKEN = "(sem token: o md: deste job vai para a réplica local)"
NAO = object()

SEGREDOS = []   # valores de --var E cada fragmento deles (6+ caracteres; ver fragmentos()): as mensagens de erro e de recusa passam por limpar() (o que o notebook imprime por conta própria, não)
RECUSAS = []    # recusas do redirecionamento; o notebook pode tê-las engolido, então o veredito as lê aqui e não só da exceção
SNAP = {}       # arquivo -> assinatura na 1ª abertura: todas as conexões da rodada veem o mesmo instantâneo
CONEXOES = {}   # arquivo -> quantas conexões md: foram para ele
PRAZOS = []     # células cujo prazo estourou (o notebook pode ter engolido o TimeoutError)


class Recusa(Exception):
    """Não dá para apurar: vira NAO-APURADO (rc 3) com a mensagem."""


def fragmentos(v: str):
    # uma mensagem de erro raramente cita o valor INTEIRO de um segredo: cita uma chave de uma lista, uma linha de um valor de várias linhas, o token dentro de «?key=<token>&…».
    # Por isso mascara-se o valor, o valor sem as pontas e cada pedaço separado por espaço, vírgula, ponto-e-vírgula, «=», «:» ou «&». Mascarar a mais é o lado inerte (a mensagem fica menos clara);
    # mascarar a menos publica o segredo no stdout e no --tsv. Pedaço curto (< 6) trocaria letras soltas de toda mensagem.
    partes = {v, v.strip()}
    partes.update(v.splitlines())
    partes.update(re.split(r"[\s,;=:&]+", v))
    return {p for p in partes if len(p) >= 6}


def limpar(msg: str) -> str:
    for s in SEGREDOS:  # do maior para o menor (job() ordena): um pedaço não parte o valor inteiro antes de ele ser trocado
        msg = msg.replace(s, "***")
    # o token de uma string de conexão que o notebook cite na própria mensagem de erro (não é um valor de --var, então a lista acima não o conhece)
    return re.sub(r"(motherduck_token=)[^&\s'\"]+", r"\1***", msg, flags=re.I)


def resumo(e: BaseException) -> str:
    # mascara a mensagem INTEIRA antes de cortar na 1ª linha: um segredo de várias linhas que o corte partiria no meio não casaria mais
    linhas = limpar(str(e)).splitlines()
    return "%s%s" % (type(e).__name__, (": " + linhas[0][:200]) if linhas else "")


def cel(x) -> str:
    return re.sub(r"[\t\r\n]+", " ", "" if x is None else str(x))


def conferir_cabecalho(cab: str) -> None:
    # o texto antes da 1ª célula não roda: só pode ser comentário ou docstring. Código ali é, quase sempre, uma 1ª célula cuja banner não casou: ignorá-la em silêncio rodaria o resto sem ela
    try:
        corpo = ast.parse(cab).body
    except (SyntaxError, ValueError) as e:
        raise Recusa("o cabeçalho antes da 1ª célula não é Python válido (%s)" % resumo(e))
    if any(not (isinstance(x, ast.Expr) and isinstance(x.value, ast.Constant)) for x in corpo):  # só expressão constante (o docstring): não executa nada
        raise Recusa("o cabeçalho antes da 1ª célula tem código, que NÃO roda: a banner «# CELL 1 — rótulo» da 1ª célula está faltando ou fora do formato?")


def celulas_de_script(texto: str):
    marcas = list(CELULA_RE.finditer(texto))
    if marcas:
        conferir_cabecalho(texto[:marcas[0].start()])
    out, vistos = [], set()
    for i, m in enumerate(marcas):
        n = int(m.group(1))
        if n in vistos:
            raise Recusa("o notebook tem duas células %d" % n)
        vistos.add(n)
        fim = marcas[i + 1].start() if i + 1 < len(marcas) else len(texto)
        # linhas em branco na frente: o «linha N» de um erro é a linha do .py
        fonte = "\n" * texto.count("\n", 0, m.start()) + texto[m.end():fim]
        out.append({"n": n, "rotulo": m.group(2), "tipo": "codigo", "fonte": fonte})
    return out


def celulas_de_json(texto: str):
    # vazio (texto em branco) e ilegível (JSON quebrado) → Recusa com o motivo, nunca «zero células»
    try:
        d = json.loads(texto)
    except ValueError as e:
        raise Recusa("o .json não é JSON válido: %s" % resumo(e))
    # chave «cells» ausente ou que não é lista → Recusa (forma desconhecida), nunca «lista vazia»
    cs = d.get("cells") if isinstance(d, dict) else None
    if not isinstance(cs, list):
        raise Recusa("o .json não tem a forma das células do Hex (objeto com a lista «cells»)")
    out = []
    for i, c in enumerate(cs, 1):
        if not isinstance(c, dict):
            raise Recusa("a célula %d do .json não é um objeto" % i)
        cont = c.get("contents") if isinstance(c.get("contents"), dict) else {}
        cod = cont.get("codeCell")
        ct = c.get("cellType")
        tipo = ct.strip().upper() if isinstance(ct, str) and ct.strip() else "?"  # ausente / não-texto: «?» (conta no resumo)
        fonte = cod.get("source") if isinstance(cod, dict) else None
        if cont.get("sqlCell") or tipo == "SQL":
            t = "sql"
        elif tipo == "CODE":
            # uma célula CODE sem o texto do código não é «célula vazia»: o export veio incompleto e rodar sem ela mudaria o resultado
            if not isinstance(fonte, str):
                raise Recusa("a célula %d é CODE mas o .json não traz o código dela" % i)
            t = "codigo"
        elif isinstance(fonte, str) and fonte.strip():
            # tipo que o runner não conhece e que CARREGA código (tipo novo do Hex, ou export sem cellType): tratá-lo como tela o tiraria da rodada em silêncio e o veredito ainda poderia ser OK
            raise Recusa("a célula %d (cellType %s) traz código em contents.codeCell e o runner não conhece esse tipo: tipo novo do Hex? Rodar sem ela mudaria o resultado" % (i, "ausente" if tipo == "?" else tipo))
        else:
            t = "tela"
        out.append({"n": i, "rotulo": cel(c.get("label")), "tipo": t, "fonte": fonte if t == "codigo" else None, "semtipo": tipo == "?"})
    return out


def carregar(caminho: str):
    # vazio (arquivo sem texto) → sem célula de código → Recusa abaixo; falhou/ilegível (ausente, pasta, sem permissão, não UTF-8) → Recusa com o motivo
    try:
        with open(caminho, encoding="utf-8-sig") as f:  # -sig: um BOM no começo faria a banner da 1ª célula não casar
            texto = f.read()
    except (OSError, UnicodeDecodeError) as e:
        raise Recusa("não consegui ler o notebook %s: %s" % (caminho, resumo(e)))
    cs = celulas_de_json(texto) if caminho.lower().endswith(".json") else celulas_de_script(texto)
    if not any(c["tipo"] == "codigo" for c in cs):
        raise Recusa("o notebook %s não tem célula de código: sem o que rodar nem varrer (formato errado?)" % caminho)
    return cs


MARCA_TSV = "# NAO-APURADO: a rodada não chegou ao fim (recusada ou interrompida); este arquivo não tem o ledger das células\n"


def preparar_saida(caminho: str) -> None:
    # falha cedo: um --tsv que não dá para gravar só apareceria depois da rodada. ZERA o arquivo e deixa a marca NAO-APURADO: a rodada que não chega ao fim (recusada, interrompida) não pode deixar
    # o arquivo vazio (lê-se como «rodou e não tinha nada») nem as linhas da rodada anterior sem id nem hora; quando a rodada termina, escrever_tsv troca a marca pelo ledger
    try:
        with open(caminho, "w", encoding="utf-8") as f:
            f.write(MARCA_TSV)
    except OSError as e:
        raise Recusa("tsv não gravável %s: %s" % (caminho, resumo(e)))


def escrever_tsv(caminho: str, cabecalho, linhas) -> None:
    with open(caminho, "w", encoding="utf-8") as f:
        f.write("\n".join("\t".join(cel(x) for x in l) for l in [cabecalho] + linhas) + "\n")


def ler_valor(item: str):
    # a forma do item (nome válido; --set com «=») já foi conferida em ler_args
    nome, igual, valor = item.partition("=")
    if not igual:
        # vazio ou ausente → Recusa (segredo vazio não é segredo); falhou/ilegível: não se aplica (variável de ambiente)
        v = os.environ.get(nome, "")
        if not v:
            raise Recusa("--var %s: a variável de ambiente %s não existe ou está vazia" % (nome, nome))
        return nome, v
    if valor.startswith("@"):
        # vazio (arquivo sem texto) → Recusa; falhou/ilegível (ausente, pasta, sem permissão, não UTF-8) → Recusa com o motivo
        try:
            with open(valor[1:], encoding="utf-8") as f:
                v = f.read()
        except (OSError, UnicodeDecodeError) as e:
            raise Recusa("%s: não consegui ler %s: %s" % (nome, valor[1:], resumo(e)))
        if not v.strip():
            raise Recusa("%s: o arquivo %s está vazio" % (nome, valor[1:]))
        return nome, v.rstrip("\r\n")  # o fim de linha do arquivo não é parte do segredo: sem tirá-lo o notebook o receberia dentro da variável
    return nome, valor


def traduzir(database, replica):
    """None = não é md: (o duckdb de verdade abre); senão o caminho do instantâneo, ou Recusa."""
    if not isinstance(database, str):
        return None
    m = MD_ALVO.match(database)
    if not m:
        return None
    banco = m.group(1)  # o token, se vier na string, fica depois do «?»: nunca entra em mensagem
    if not NOME_RE.match(banco):
        raise Recusa("conexão md: sem nome de banco válido (%r)" % limpar(banco[:40]))
    if not replica:
        raise Recusa("o notebook abre md:%s e não há --replica" % banco)
    caminho = os.path.join(replica, banco + ".duckdb")
    # vazio (instantâneo ausente) → Recusa; falhou/ilegível (stat falha, não é arquivo) → Recusa: nunca abre outro arquivo e nunca cai no MotherDuck
    try:
        st = os.stat(caminho)
    except OSError as e:
        raise Recusa("sem instantâneo de %s em %s (%s)" % (banco, caminho, type(e).__name__))
    if not stat.S_ISREG(st.st_mode):
        raise Recusa("%s não é um arquivo" % caminho)
    assinatura = (st.st_dev, st.st_ino, st.st_size, st.st_mtime_ns)
    if SNAP.setdefault(caminho, assinatura) != assinatura:
        raise Recusa("o instantâneo %s mudou durante a rodada (foi republicado): as conexões não veem o mesmo dado" % caminho)
    return caminho


def instalar(duckdb, replica) -> None:
    original = duckdb.connect

    def connect(database=":memory:", *args, **kw):
        try:
            caminho = traduzir(database, replica)
        except Recusa as e:
            RECUSAS.append(str(e))
            raise
        if caminho is None:
            return original(database, *args, **kw)
        # abriu → devolve; falhou (corrompido, travado, versão do duckdb diferente) → recusa (NAO-APURADO), como o «sem instantâneo»: nunca um erro de célula (FALHOU, «o notebook falhou») e nunca conta como conexão
        try:
            con = original(caminho, read_only=True)  # config e read_only do notebook (o token vai ali) são descartados
        except Exception as e:  # noqa: BLE001
            msg = "não consegui abrir o instantâneo %s READ_ONLY: %s" % (caminho, resumo(e))
            RECUSAS.append(msg)
            raise Recusa(msg) from e
        CONEXOES[caminho] = CONEXOES.get(caminho, 0) + 1
        return con

    duckdb.connect = connect


@contextlib.contextmanager
def prazo(n: int, seg: float):
    # SIGALRM interrompe código PYTHON da célula; chamada de C que não volta só é cortada quando voltar (ver LIMITES)
    def estouro(signum, frame):
        PRAZOS.append(n)
        raise TimeoutError("a célula passou de %g s" % seg)
    antigo = signal.signal(signal.SIGALRM, estouro)
    signal.setitimer(signal.ITIMER_REAL, seg)
    try:
        yield
    finally:
        signal.setitimer(signal.ITIMER_REAL, 0)
        signal.signal(signal.SIGALRM, antigo)


def onde_falhou(e: BaseException) -> str:
    # o último quadro do traceback que está num código de célula (o notebook chamando a biblioteca que falhou); sem ele → ""
    achado = ""
    for fr in traceback.extract_tb(e.__traceback__):
        m = re.match(r"<celula (\d+)>$", fr.filename)
        if m:
            achado = "celula %s linha %s" % (m.group(1), fr.lineno)
    return achado


def rodar_celulas(cs, pular, sets, seg, ns):
    reg, aplicados, falhou = [], set(), False
    for c in cs:
        r = {"n": c["n"], "rotulo": c["rotulo"], "estado": "ok", "seg": 0.0, "erro": "", "onde": ""}
        reg.append(r)
        if c["tipo"] != "codigo":
            r["estado"] = "pulada" if c["tipo"] == "sql" else "sem-codigo"
            continue
        if c["n"] in pular:
            r["estado"] = "pulada"
            print("PULADA    celula %d [%s]" % (c["n"], c["rotulo"]), flush=True)
            continue
        if falhou:
            r["estado"] = "nao-rodou"
            print("NAO-RODOU celula %d [%s]" % (c["n"], c["rotulo"]), flush=True)
            continue
        antes = {nome: ns.get(nome, NAO) for nome, _ in sets}
        t0 = time.monotonic()
        try:
            with prazo(c["n"], seg):
                exec(c["codigo"], ns)
        except KeyboardInterrupt:
            raise
        except BaseException as e:  # noqa: BLE001  (SystemExit também: um sys.exit() no notebook não encerra o job com rc 0)
            r["estado"], r["erro"], r["onde"] = "erro", resumo(e), onde_falhou(e)
        if r["estado"] == "ok" and c["n"] in PRAZOS:
            r["estado"], r["erro"] = "erro", "TimeoutError: a célula passou do prazo e o notebook engoliu o erro"
        r["seg"] = time.monotonic() - t0
        if r["estado"] == "erro":
            falhou = True
            print("ERRO      celula %d [%s] %s%s" % (c["n"], c["rotulo"], r["erro"], (" (%s)" % r["onde"]) if r["onde"] else ""), flush=True)
            continue
        for nome, valor in sets:
            if nome in ns and ns[nome] is not antes[nome]:  # a célula (re)atribuiu o nome: o valor pedido vale daqui em diante
                if not isinstance(ns[nome], str):
                    # trocar um bool/número/lista por TEXTO muda o sentido sem ninguém ver («False» é verdadeiro, «5» não é 5) e as células seguintes rodariam com a constante errada: a rodada para aqui
                    raise Recusa("--set %s: a célula %d atribui %s (não é texto) e --set só troca texto: «False» seria verdadeiro e «5» não seria 5; a rodada parou aqui" % (nome, c["n"], type(ns[nome]).__name__))
                ns[nome] = valor
                aplicados.add(nome)
        print("OK        celula %d [%s] %.2f s" % (c["n"], c["rotulo"], r["seg"]), flush=True)
    return reg, [nome for nome, _ in sets if nome not in aplicados]


def veredito(reg, faltam):
    # sob dúvida o estado é o inerte (NAO-APURADO): recusa do redirecionamento (mesmo engolida pelo notebook), nada rodou, --set sem alvo
    if RECUSAS:
        return "NAO-APURADO", 3
    if any(r["estado"] == "erro" for r in reg):
        return "FALHOU", 1
    if not any(r["estado"] == "ok" for r in reg):
        return "NAO-APURADO", 3
    return ("NAO-APURADO", 3) if faltam else ("OK", 0)


def antes_de_rodar(cs, pular):
    # o que NÃO roda sem decisão do operador (SQL do Hex, ATTACH de md:, pip install, célula que não compila) é conferido ANTES da 1ª célula: essas recusas não deixam efeito pela metade
    # (já md: sem --replica, sem instantâneo ou republicado só aparecem quando a célula conecta, no meio da rodada)
    motivos = []
    for c in cs:
        if c["n"] in pular:
            continue
        rot = "célula %d [%s]" % (c["n"], c["rotulo"])
        if c["tipo"] == "sql":
            motivos.append("%s é SQL do Hex: não há conexão de dados local (--pular %d, ou porte-a para código)" % (rot, c["n"]))
        elif c["tipo"] == "codigo":
            if ATTACH.search(c["fonte"]):
                motivos.append("%s faz ATTACH de md: e isso não é redirecionável (--pular %d)" % (rot, c["n"]))
            if PIP.search(c["fonte"]):
                motivos.append("%s instala pacote (pip, conda, apt…: rede e ambiente do job; instale antes e use --pular %d)" % (rot, c["n"]))
            try:
                c["codigo"] = compile(c["fonte"], "<celula %d>" % c["n"], "exec", dont_inherit=True)  # sem herdar o __future__ deste arquivo: a célula roda como no Hex
            except (SyntaxError, ValueError) as e:
                motivos.append("%s não compila (%s)" % (rot, resumo(e)))
    if motivos:
        raise Recusa("nada rodou; %d recusa(s):\n  " % len(motivos) + "\n  ".join(motivos))


def job(a, cs, pular):
    antes_de_rodar(cs, pular)
    variaveis = [ler_valor(x) for x in a.var]
    sets = [ler_valor(x) for x in a.sets]
    SEGREDOS[:] = sorted(set(SEGREDOS).union(*(fragmentos(v) for _, v in variaveis)), key=len, reverse=True)
    try:
        import duckdb
    except ImportError:
        duckdb = None
    if duckdb is None and any(MD_STR.search(c["fonte"]) for c in cs if c["tipo"] == "codigo" and c["n"] not in pular):
        raise Recusa("o notebook abre md: e este python não tem o módulo duckdb")
    for k in ("motherduck_token", "MOTHERDUCK_TOKEN"):
        os.environ.pop(k, None)  # sem token no ambiente, nada no job autentica no MotherDuck
    ns = {"__name__": "__main__", "MOTHERDUCK_TOKEN": MARCADOR_TOKEN}
    ns.update(dict(variaveis))
    print("variáveis (só os nomes): %s" % ", ".join(sorted(k + ("(marcador)" if ns[k] is MARCADOR_TOKEN else "") for k in ns if k != "__name__")))
    if duckdb is not None:
        instalar(duckdb, a.replica)  # vale até o fim do processo: o job é um processo por rodada
    reg, faltam = rodar_celulas(cs, pular, sets, a.timeout_celula, ns)
    # rodada que parou num erro não chegou às células que atribuiriam o --set: aí o «sem alvo» não vale (o veredito é o FALHOU)
    return reg, ([] if any(r["estado"] == "erro" for r in reg) else faltam)


def varrer(cs):
    linhas, tabelas, n = [], set(), collections.Counter()
    for c in cs:
        n["sql"] += c["tipo"] == "sql"
        if c["tipo"] != "codigo":
            continue
        f = c["fonte"]
        md = MD_STR.findall(f)
        tabs = sorted({"%s.%s" % m for m in TABELA.findall(f)})
        tabelas.update(tabs)
        r = {"n": c["n"], "rotulo": c["rotulo"], "md": len(md), "bancos": sorted({b for b in md if b}) + (["?"] if any(not b for b in md) else []),
             "token": bool(TOKEN.search(f)), "attach": bool(ATTACH.search(f)), "pip": bool(PIP.search(f)), "escrita": bool(ESCRITA.search(f)), "tabelas": tabs}
        r["toca"] = bool(r["md"] or r["token"] or r["attach"] or tabs)
        n["codigo"] += 1
        n["toca"] += r["toca"]
        n["conexao"] += bool(r["md"])
        n["token_so"] += bool(r["token"] and not r["md"])
        n["escritor"] += bool(r["toca"] and r["escrita"])
        n["attach"] += r["attach"]
        n["pip"] += r["pip"]
        linhas.append(r)
    return linhas, sorted(tabelas), n


def main(argv) -> int:
    sys.stdout.reconfigure(line_buffering=True)
    a = ler_args(argv)
    t0 = time.monotonic()
    if a.tsv:  # antes de ler o notebook: um notebook ilegível também recusa a rodada, e o ledger de uma rodada anterior não pode ficar parecendo o desta
        preparar_saida(a.tsv)
    cs = carregar(a.notebook)
    tipos = collections.Counter(c["tipo"] for c in cs)
    sem_tipo = sum(1 for c in cs if c["tipo"] == "tela" and c.get("semtipo"))
    print("hex-job-local: %s · %d células (%d código, %d SQL, %d tela%s) · %s" % (
        a.notebook, len(cs), tipos["codigo"], tipos["sql"], tipos["tela"], (", %d sem cellType" % sem_tipo) if sem_tipo else "",
        datetime.datetime.now(datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")))
    if a.so_varrer:
        linhas, tabelas, n = varrer(cs)
        for r in linhas:
            if r["toca"] or r["pip"]:
                print("celula %d [%s]: %s" % (r["n"], r["rotulo"], " ".join(x for x in (
                    ("md bancos=" + ",".join(r["bancos"])) if r["md"] else "", "token" if r["token"] else "", "ATTACH" if r["attach"] else "", "pip" if r["pip"] else "",
                    "escrita" if r["escrita"] else "", ("tabelas=" + ",".join(r["tabelas"])) if r["tabelas"] else "") if x)))
        print("varredura: %d células de código · %d tocam o MotherDuck (conexão %d, só token %d) · escritor provável %d · ATTACH %d · pip %d%s" % (
            n["codigo"], n["toca"], n["conexao"], n["token_so"], n["escritor"], n["attach"], n["pip"],
            (" · %d célula(s) SQL do Hex NÃO varrida(s): «0 tocam» não vale para elas" % n["sql"]) if n["sql"] else ""))
        print("tabelas com o banco por extenso: %s" % (", ".join(tabelas) or "-"))
        if a.tsv:
            escrever_tsv(a.tsv, ["celula", "rotulo", "md", "bancos", "token", "attach", "pip", "escrita", "tabelas"],
                         [[r["n"], r["rotulo"], r["md"], ",".join(r["bancos"]), int(r["token"]), int(r["attach"]), int(r["pip"]), int(r["escrita"]), ",".join(r["tabelas"])] for r in linhas])
        print("HEXJOB: VARRIDO")
        return 0
    pular = a.pular_set
    faltam_celula = sorted(pular - {c["n"] for c in cs})
    if faltam_celula:
        raise Recusa("--pular: o notebook não tem a(s) célula(s) %s" % ",".join(map(str, faltam_celula)))
    reg, faltam = job(a, cs, pular)
    n = collections.Counter(r["estado"] for r in reg)
    for caminho, k in sorted(CONEXOES.items()):
        print("md: → %s (%d conexão(ões), READ_ONLY)" % (caminho, k))
    if not CONEXOES:
        print("md: nenhuma conexão md: nesta rodada")
    for nome in faltam:
        print("--set %s: nenhuma célula atribuiu esse nome (erro de digitação?)" % nome)
    for m in RECUSAS:
        print("RECUSADO: %s" % limpar(m))
    print("celulas: %d · rodaram %d · puladas %d · sem código %d · não rodaram %d · erro %d · %.1f s" % (
        len(cs), n["ok"], n["pulada"], n["sem-codigo"], n["nao-rodou"], n["erro"], time.monotonic() - t0))
    v, rc = veredito(reg, faltam)
    if a.tsv:  # uma gravação que falha aqui sobe como exceção: executar() a imprime e sai NAO-APURADO (o ledger não ficou registrado)
        escrever_tsv(a.tsv, ["celula", "rotulo", "estado", "segundos", "erro", "onde"], [[r["n"], r["rotulo"], r["estado"], "%.3f" % r["seg"], r["erro"], r["onde"]] for r in reg])
    print("HEXJOB: " + v)
    return rc


def ler_args(argv):
    ap = argparse.ArgumentParser(prog="hex-job-local.py")
    ap.add_argument("notebook")
    ap.add_argument("--replica", default=None)
    ap.add_argument("--var", action="append", default=[])
    ap.add_argument("--set", dest="sets", action="append", default=[])
    ap.add_argument("--pular", default=None)
    ap.add_argument("--timeout-celula", type=float, default=3600.0)
    ap.add_argument("--so-varrer", action="store_true")
    ap.add_argument("--tsv", default=None)
    a = ap.parse_args(argv)

    def exigir(cond, msg):
        if not cond:
            ap.error(msg)
    exigir(a.timeout_celula > 0, "--timeout-celula deve ser > 0")
    exigir(a.tsv != "" and a.replica != "", "--tsv/--replica vazio")
    # caminho relativo resolve AGORA: uma célula que faz os.chdir mudaria o destino do ledger e a pasta da réplica (a rodada leria outro real_estate.duckdb ou gravaria o ledger onde ninguém o procura)
    a.tsv = a.tsv if (a.tsv is None or os.path.isabs(a.tsv)) else os.path.abspath(a.tsv)
    a.replica = a.replica if (a.replica is None or os.path.isabs(a.replica)) else os.path.abspath(a.replica)
    exigir(not a.so_varrer or not (a.var or a.sets or a.pular or a.replica), "--so-varrer não executa nada: não aceita --var, --set, --pular nem --replica")
    a.pular_set = set()
    for x in filter(None, (a.pular or "").split(",")):
        exigir(x.isdigit(), "--pular espera números de célula separados por vírgula: %r" % x)
        a.pular_set.add(int(x))
    exigir(a.pular is None or a.pular_set, "--pular vazio")
    for flag, itens in (("--var", a.var), ("--set", a.sets)):
        for item in itens:
            nome, igual, _ = item.partition("=")
            exigir(NOME_RE.match(nome) and not keyword.iskeyword(nome), "%s: nome de variável inválido: %r" % (flag, nome))
            exigir(igual or flag == "--var", "--set %s: faltou =VALOR" % nome)
    return a


def executar(argv) -> int:
    try:
        return main(argv)
    except Recusa as e:
        print("NAO-APURADO: %s" % limpar(str(e)))
    except Exception as e:  # noqa: BLE001
        # exceção que ninguém previu: sai com o 3 de «não apurado», não com o 1 do traceback (que seria «falhou»)
        print("NAO-APURADO: erro não previsto: %s" % resumo(e))
    print("HEXJOB: NAO-APURADO")
    return 3


if __name__ == "__main__":
    sys.exit(executar(sys.argv[1:]))
