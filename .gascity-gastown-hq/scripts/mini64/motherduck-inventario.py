#!/usr/bin/env python3
"""motherduck-inventario.py — inventário ESTÁTICO de quem fala com o MotherDuck (ga-ke5w2ie.13, fatia 1). SÓ LEITURA.

## Contents
  Sinais · Categorias · Escritor · Saída · Códigos de saída · Limites

SINAIS     por arquivo de texto, o mais forte que achar. conexao = aspa (simples ou dupla) COLADA em md: e, depois, nome de banco,
           chaves de f-string, ? ou a aspa de fechamento (a forma do connect, do ATTACH e da f-string); token = motherduck_token /
           motherduck-token (variável ou cofre, sem string de conexão); menciona = só a palavra «motherduck». Texto puro: nada é
           executado, nenhum client é instanciado, não há rede, não segue import. md: sem aspa colada antes (anotação de tipo,
           YAML, prosa em crase) e a classe md:flex do Tailwind NÃO contam.
CATEGORIAS teste · launchd · doc · changelog · config (json/yaml/toml/tsv/csv/txt/ini/cfg) · codigo (o resto). «Viva» = codigo,
           config e launchd: é o que roda ou configura; teste, doc e changelog só citam.
NUVEM      marcador de comentário numa linha própria: `# md-inventario: nuvem-por-desenho — <razão de 20+ caracteres>` (também `//` e
           `--`). Em arquivo vivo com sinal conexao, tira o arquivo da conta de conexão viva e do ESCRITOR: ele fica de propósito
           no MotherDuck (ex.: confere o ESTADO ATUAL da nuvem, onde a réplica daria «ok» sobre dado velho), aparece numa linha
           à parte e no tsv com o sinal `nuvem`. Marcador SEM razão (ou com menos de 20 caracteres) NÃO tira nada da conta e é
           avisado com o nome do arquivo: a razão é o que um revisor lê para aceitar a exceção. Os 20 caracteres são de TEXTO:
           espaço repetido, espaço no fim, o CR do CRLF e razão só de travessões não contam (ga-tof6gc8). Marcador em arquivo que
           TAMBÉM tem comando de escrita SQL (a regex DML do ESCRITOR) não tira nada da conta nem do escritor e é avisado: quem
           ESCREVE no MotherDuck não usa o marcador. Marcador em teste, doc ou changelog não muda nada (esses já não são vivos).
ESCRITOR   em código com conexao/token: o arquivo tem comando de escrita SQL na forma completa da regex DML (insert-into, create-
           table/view/schema, drop, delete-from, update-set, merge-into, alter-table). É TETO: pode mirar um SQLite local.
SAÍDA      resumo por raiz e total. --tsv grava uma linha por arquivo com sinal (ordenada, estável entre rodadas).
PULA       sem contar: .git, node_modules, __pycache__, venv/.venv, .mypy_cache, .pytest_cache. Pula E CONTA no cabeçalho da raiz
           (nunca vira «sem sinal»): subpasta que é outro repositório (tem .git: worktree ou clone de crew, que repetiria o mesmo
           código), link simbólico, binário (NUL nos 8 KB iniciais) e arquivo > MD_INV_MAX_BYTES (16 MB).
CÓDIGOS    0 completo · 1 --teto-conexao estourado (catraca da saída por camadas: conta só conexão VIVA) · 2 uso · 3 NÃO APURADO
           (raiz que não é pasta, arquivo ou pasta ilegível, --tsv não gravado: o resumo diz quais; o 3 vence o 1).
USO        python3 motherduck-inventario.py --raiz wa=<checkout> --raiz ps=<checkout> [--tsv saida.tsv] [--teto-conexao N]
LIMITES    heurística de texto: a string montada em pedaços (`"m" + "d:"`), `md:` sem aspas (shell, plist, .env) e um `md:` dentro
           de docstring ou comentário (que conta) mudam o número; a conta é boa para dimensionar e para a catraca, não é prova.
           O marcador vale pelo ARQUIVO, não pela linha da conexão, e uma linha com cara de comentário DENTRO de docstring também
           conta: o controle é o humano que lê a razão (runbook 13-motherduck.md), o scanner só garante que ela exista e tenha texto.
"""
from __future__ import annotations

import argparse
import collections
import os
import re
import sys

PODA = {".git", "node_modules", "__pycache__", ".venv", "venv", ".mypy_cache", ".pytest_cache"}
CONEXAO = re.compile(r"""["']md:(?:([A-Za-z_][A-Za-z0-9_]*)|\{[^}\n]*\})?(?:\?|["'])""")
TOKEN = re.compile(r"motherduck[_-]token", re.I)
MENCIONA = re.compile(r"motherduck", re.I)
DML = re.compile(r"\b(?:INSERT\s+(?:OR\s+\w+\s+)?INTO|CREATE\s+(?:OR\s+REPLACE\s+)?(?:TEMP(?:ORARY)?\s+)?(?:TABLE|VIEW|SCHEMA)"
                 r"|DROP\s+(?:TABLE|VIEW|SCHEMA)|DELETE\s+FROM|UPDATE\s+[\w.\"]+\s+SET|MERGE\s+INTO|ALTER\s+TABLE)\b", re.I)
# marcador de «fica no MotherDuck de propósito»: comentário numa linha própria, com a razão depois do travessão. A regex só ACHA a linha e
# captura o resto dela (razão que não começa por travessão); quem decide se a razão paga é razao_vale() (ga-tof6gc8)
MARCADOR = re.compile(r"^[ \t]*(?:#|//|--)[ \t]*md-inventario:[ \t]*nuvem-por-desenho[ \t]*[—-]+[ \t]*(?![—-])(\S[^\n]*)$", re.M)
RAZAO_MIN = 20
MARCADOR_QUALQUER = re.compile(r"md-inventario:[ \t]*nuvem-por-desenho")
TAILWIND = {"flex", "grid", "block", "hidden", "inline", "table", "contents", "static", "fixed", "absolute", "relative", "sticky",
            "container"}
CONFIG = {".json", ".yaml", ".yml", ".toml", ".tsv", ".csv", ".txt", ".ini", ".cfg"}
CATS = ("codigo", "teste", "launchd", "config", "doc", "changelog")
VIVAS = ("codigo", "config", "launchd")
SINAIS = ("conexao", "token", "menciona")
ORDEM_SINAIS = SINAIS + ("nuvem",)   # «nuvem» (marcador nuvem-por-desenho) só ordena o tsv e tem linha própria: não é coluna da tabela


def categoria(rel):
    p = rel.split("/")
    base = p[-1]
    if "changelog.d" in p:
        return "changelog"
    if ("tests" in p or "test" in p or base.startswith("test_") or base == "conftest.py" or ".selftest." in base
            or base.endswith(("_test.py", "_test.sh"))):
        return "teste"
    if base.endswith(".plist") or "launchd" in p:
        return "launchd"
    if base.endswith((".md", ".rst")) or "docs" in p:
        return "doc"
    if os.path.splitext(base)[1].lower() in CONFIG:
        return "config"
    return "codigo"


def razao_vale(razao):
    """A razão tem RAZAO_MIN caracteres de TEXTO: espaços repetidos, espaço no fim e o \\r do CRLF não contam (nada de encher a razão)."""
    return len(" ".join(razao.split())) >= RAZAO_MIN


def marcador_com_razao(txt):
    """True se alguma linha de marcador do texto tem razão que paga (a 1ª linha curta não esconde uma 2ª boa)."""
    return any(razao_vale(m.group(1)) for m in MARCADOR.finditer(txt))


def sinal_do_texto(txt):
    """(sinal, bancos): o sinal mais forte do texto (None = nenhum) e os nomes de banco das strings de conexão."""
    bancos, conexao = set(), False
    for m in CONEXAO.finditer(txt):
        if m.group(1) in TAILWIND:
            continue
        conexao = True
        if m.group(1):
            bancos.add(m.group(1))
    if conexao:
        return "conexao", bancos
    if TOKEN.search(txt):
        return "token", bancos
    if MENCIONA.search(txt):
        return "menciona", bancos
    return None, bancos


def varrer(raiz, max_bytes):
    r = {"linhas": [], "varridos": 0, "binarios": 0, "grandes": 0, "links": 0, "aninhados": 0, "nao_lidos": [], "marcador_sem_razao": [], "marcador_com_escrita": []}
    # vazio → pasta sem arquivo dá varridos=0 e o cabeçalho mostra o 0 (nunca «limpo»); falhou → o os.walk engole o erro de listagem, o onerror o anota em nao_lidos (NÃO APURADO)
    for dp, dns, fns in os.walk(raiz, onerror=lambda e: r["nao_lidos"].append(os.path.relpath(str(e.filename), raiz).replace(os.sep, "/"))):
        keep = []
        for d in sorted(dns):
            cheio = os.path.join(dp, d)
            if d in PODA:
                continue
            if os.path.islink(cheio):
                r["links"] += 1
            elif os.path.lexists(os.path.join(cheio, ".git")):
                r["aninhados"] += 1
            else:
                keep.append(d)
        dns[:] = keep
        for fn in sorted(fns):
            ap = os.path.join(dp, fn)
            rel = os.path.relpath(ap, raiz).replace(os.sep, "/")
            if os.path.islink(ap):
                r["links"] += 1
                continue
            # vazio → arquivo de 0 byte conta como varrido sem sinal; falhou/ilegível (OSError) → vai para nao_lidos e a raiz vira NÃO APURADO (rc 3), nunca «sem sinal»
            try:
                if os.path.getsize(ap) > max_bytes:
                    r["grandes"] += 1
                    continue
                with open(ap, "rb") as fh:
                    cab = fh.read(8192)
                    if b"\0" in cab:
                        r["binarios"] += 1
                        continue
                    txt = (cab + fh.read()).decode("utf-8", "replace")
            except OSError:
                r["nao_lidos"].append(rel)
                continue
            r["varridos"] += 1
            s, bancos = sinal_do_texto(txt)
            if s is None:
                continue
            cat = categoria(rel)
            escritor = cat == "codigo" and s in ("conexao", "token") and bool(DML.search(txt))
            if cat in VIVAS and s == "conexao" and MARCADOR_QUALQUER.search(txt):
                # vazio → sem marcador: o arquivo conta como sempre; marcador sem razão de 20+ caracteres de texto → conta como sempre E é
                # avisado (nunca «com marcador = fora»: a razão é a exceção); marcador com razão e SEM escrita → sinal «nuvem», fora da
                # catraca e do escritor; marcador com razão e COM escrita SQL → conta como sempre (conexão e escritor) E é avisado: sob
                # dúvida o arquivo fica na conta, nunca fora dela (runbook: quem escreve no MotherDuck não usa o marcador)
                if not marcador_com_razao(txt):
                    r["marcador_sem_razao"].append(rel)
                elif escritor:
                    r["marcador_com_escrita"].append(rel)
                else:
                    r["linhas"].append((cat, "nuvem", False, sorted(bancos), rel))
                    continue
            r["linhas"].append((cat, s, escritor, sorted(bancos), rel))
    return r


def resumo(nome, caminho, r):
    out = ["== %s (%s): varridos %d · binários %d · grandes %d (não varridos) · links %d · repos aninhados %d (pulados) · NÃO LIDOS %d"
           % (nome, caminho, r["varridos"], r["binarios"], r["grandes"], r["links"], r["aninhados"], len(r["nao_lidos"]))]
    if r["nao_lidos"]:
        out.append("NÃO APURADO: %s%s" % (", ".join(r["nao_lidos"][:8]), " …" if len(r["nao_lidos"]) > 8 else ""))
    cont = collections.Counter((c, s) for c, s, _, _, _ in r["linhas"])
    out.append("%-10s %8s %6s %9s %6s" % ("categoria", "conexao", "token", "menciona", "total"))
    for c in CATS:
        n = [cont[(c, s)] for s in SINAIS]
        out.append("%-10s %8d %6d %9d %6d" % (c, n[0], n[1], n[2], sum(n)))
    nuvem = sorted(x[4] for x in r["linhas"] if x[1] == "nuvem")
    out.append("ficam no MotherDuck por desenho (marcador nuvem-por-desenho, fora da catraca): %d%s"
               % (len(nuvem), (" — " + ", ".join(nuvem)) if nuvem else ""))
    if r["marcador_sem_razao"]:
        out.append("AVISO: marcador nuvem-por-desenho SEM razão de 20+ caracteres (o arquivo continua na catraca): %s"
                   % ", ".join(sorted(r["marcador_sem_razao"])))
    if r["marcador_com_escrita"]:
        out.append("AVISO: marcador nuvem-por-desenho em arquivo com escrita SQL (quem ESCREVE no MotherDuck não usa o marcador; "
                   "o arquivo continua na catraca e no escritor provável): %s" % ", ".join(sorted(r["marcador_com_escrita"])))
    esc = sum(1 for x in r["linhas"] if x[2])
    amostra = sum(1 for x in r["linhas"] if x[0] == "codigo" and x[1] in ("conexao", "token"))
    bancos = collections.Counter(b for x in r["linhas"] for b in x[3])
    out.append("escritor provável (código com conexão/token e DML): %d de %d" % (esc, amostra))
    out.append("bancos nas strings de conexão (arquivos): %s" % (", ".join("%s=%d" % kv for kv in sorted(bancos.items())) or "nenhum"))
    return out


def main(argv=None):
    ap = argparse.ArgumentParser(prog="motherduck-inventario.py", description=__doc__.split("\n")[0])
    ap.add_argument("--raiz", action="append", default=[], metavar="NOME=CAMINHO", help="um checkout (repetível)")
    ap.add_argument("--tsv", metavar="ARQUIVO", help="uma linha por arquivo com sinal")
    ap.add_argument("--teto-conexao", type=int, metavar="N", help="rc 1 se a conexão md: viva (código, config, launchd) passar de N")
    a = ap.parse_args(argv)
    raizes, vistos = [], set()
    for item in a.raiz:
        nome, sep, caminho = item.partition("=")
        if not sep or not caminho or not re.fullmatch(r"[A-Za-z0-9_-]+", nome):
            ap.error("--raiz quer NOME=CAMINHO (NOME só com letras, dígitos, _ e -): %r" % item)
        if nome in vistos:
            ap.error("nome de raiz repetido: %s" % nome)
        vistos.add(nome)
        raizes.append((nome, caminho))
    if not raizes:
        ap.error("passe ao menos uma --raiz NOME=CAMINHO")
    if a.teto_conexao is not None and a.teto_conexao < 0:
        ap.error("--teto-conexao não pode ser negativo")
    if a.tsv:
        alvo = os.path.realpath(a.tsv)
        for nome, caminho in raizes:
            base = os.path.realpath(caminho)
            if alvo == base or alvo.startswith(base + os.sep):
                ap.error("--tsv dentro da raiz %s: o arquivo entraria na próxima varredura" % nome)
    try:
        max_bytes = int(os.environ.get("MD_INV_MAX_BYTES", str(16 * 1024 * 1024)))
        if max_bytes <= 0:
            raise ValueError
    except ValueError:
        ap.error("MD_INV_MAX_BYTES precisa ser um inteiro positivo")
    nao_apurado, todas, conexao_viva, escritores = [], [], 0, 0
    for nome, caminho in raizes:
        # vazio → n/a (a raiz é dado de entrada); falhou → raiz que não é pasta NÃO vira «0 arquivos»: entra em nao_apurado e o rc é 3
        if not os.path.isdir(caminho):
            print("== %s (%s): NÃO APURADO — não é uma pasta" % (nome, caminho))
            nao_apurado.append(nome)
            continue
        r = varrer(caminho, max_bytes)
        print("\n".join(resumo(nome, caminho, r)))
        if r["nao_lidos"]:
            nao_apurado.append(nome)
        conexao_viva += sum(1 for x in r["linhas"] if x[0] in VIVAS and x[1] == "conexao")
        escritores += sum(1 for x in r["linhas"] if x[2])
        todas += [(nome,) + x for x in r["linhas"]]
    print("TOTAL: conexão md: viva (código+config+launchd) %d · escritor provável %d · raízes não apuradas %d de %d"
          % (conexao_viva, escritores, len(nao_apurado), len(raizes)))
    if a.tsv:
        try:
            with open(a.tsv, "w", encoding="utf-8") as fh:
                fh.write("raiz\tcategoria\tsinal\tescritor\tbancos\tcaminho\n")
                for n, c, s, e, b, rel in sorted(todas, key=lambda x: (x[0], CATS.index(x[1]), ORDEM_SINAIS.index(x[2]), x[5])):
                    fh.write("%s\t%s\t%s\t%s\t%s\t%s\n" % (n, c, s, "s" if e else "n", ",".join(b) or "-", rel))
        except OSError as e:
            print("NÃO APURADO: não gravei %s (%s)" % (a.tsv, e), file=sys.stderr)
            nao_apurado.append("tsv")
    if nao_apurado:
        print("veredito: NÃO APURADO (rc 3)")
        return 3
    if a.teto_conexao is not None and conexao_viva > a.teto_conexao:
        print("veredito: CATRACA estourada, %d > teto %d (rc 1)" % (conexao_viva, a.teto_conexao))
        return 1
    print("veredito: completo (rc 0)")
    return 0


if __name__ == "__main__":
    sys.exit(main())
