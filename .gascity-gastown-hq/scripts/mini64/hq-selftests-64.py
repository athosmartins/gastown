#!/usr/bin/env python3
"""hq-selftests-64.py — o motor da F2 do 09-hetzner.md (ga-ke5w2ie.24): os *.selftest.sh do hq no mini 64.

Contents
  O que é · Subcomandos · Códigos de saída · Estado em disco · As leituras (três respostas) · Leitura por seção do código

O QUE É: o motor da rodada noturna. O wrapper (hq-selftests-64.sh) cuida do que é do launchd (heavy-guard, taskpolicy, mail ao Mayor); aqui mora tudo o que decide: o perfil do sandbox,
  a sonda, a árvore clonada, o escalonador de selftests, a linha de base, `referencia` e `compara`. Runbook: docs/runbooks/mini64/09-f2-hq-selftests.md.
SUBCOMANDOS: run [--sha SHA] [--forcar] [--jobs N] [--budget-s S] [--per-test-s S] · semear [--refazer] · compara [--rodada ID] [--ref DIR] [--divergencias TSV] · referencia · perfil SCRATCH [HOME].
CÓDIGOS DE SAÍDA: run 0 completa (selftest vermelho é dado) ou sem-novidade · 2 configuração torta · 3 não rodou ou não completou · 4 trava ocupada · 128+sinal parada por TERM/INT.
  semear 0 cópia persistente pronta · 3 não consegui · 4 trava ocupada.
  compara 0 IGUAL-AO-NO · 1 DIVERGE · 3 INCONCLUSIVO (algum selftest que um lado não soube julgar) ou NAO-SEI (não dá para comparar). referencia 0 · 3 não consegui · 98 ssh fora · 99 nó desligado.
  perfil 0 · 1 recusa (nada impresso).
ESTADO EM DISCO (<cidade>/.gc/hq-selftests-mini64/): last (a ponta da última rodada completa na linha de base), failed (quem reprovou nela), durations (segundos de cada um), durations-parcial (o que as rodadas INCOMPLETAS mediram, só para ordenar a próxima noite; some quando uma rodada completa), results.jsonl
  (uma linha por desfecho), rounds/<id>/ (results.tsv, summary.json, logs), referencia/<sha>/, lock (flock), scratch/<id>/ (o único lugar onde o sandbox deixa gravar),
  repo-cache.git (a cópia persistente do repositório, bare, FORA do scratch: a árvore de cada rodada lê os objetos dela por alternates; o fetch de cada noite leva só o delta; ga-svly3kb.2.5.1).
AS LEITURAS: toda leitura do mundo (arquivo de estado, git, ps, df) tem TRÊS respostas — tem · não tem · não consegui saber — e a terceira nunca vira "vazio" nem "zero": a rodada recusa,
  fica cega e DIZ que ficou (df_ilegivel, rss_cego, leaked null), ou não mexe no que não consegue ver. Cada leitura traz, na linha de cima, o que o código faz nos dois casos.
LEITURA POR SEÇÃO DO CÓDIGO: perfil/sandbox_prende (o Seatbelt) · Config/inteiro_positivo (a configuração) · ler_arquivo/registrar/emitir (o estado) · adquirir_lock · git/achar_repo/resolver_sha/clonar
  (a ponta) · executar/iniciar/fechar/amostrar (os selftests) · preparar_shim/MKTEMP_SHIM (o mktemp que respeita o TMPDIR) · arvore_ok/curar_arvore/vigiar_arvore (a árvore que um selftest apagou) ·
  diagnostico/estrago_da_arvore (o porquê de uma rodada que não completou) · preparar_estado/trocar_estado (a linha de base) · cmd_run · ler_tabela_divergencias/ler_referencia/ler_rodada/cmd_compara · cmd_referencia.

Python 3.9 de propósito: é o python3 que o macOS traz (Command Line Tools) e o motor roda lá.
"""
from __future__ import annotations

import argparse
import errno
import fcntl
import json
import os
import re
import resource
import shutil
import signal
import stat
import subprocess
import sys
import tempfile
import time

HOST = "mini64"
SUMARIO = "BALLAST-SUMMARY: "   # o mesmo prefixo da linha que o item hq-selftests do nó imprime: quem já sabe procurá-la acha esta
SANDBOX_EXEC_PADRAO = "/usr/bin/sandbox-exec"
TASKPOLICY_PADRAO = "/usr/sbin/taskpolicy"
ENV_BIN = "/usr/bin/env"
# O PATH que o selftest enxerga: o do gate (Homebrew primeiro) mais as pastas sbin, onde moram o sysctl, o ioreg e o vm_stat que os selftests só-macOS chamam.
PATH_DO_SELFTEST = "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin"
# As pastas que o macOS protege com o TCC: varrer uma delas faz o sistema abrir um pedido de permissão que bloqueia a sessão (ga-6cyp1l). A MESMA lista do gate.
TCC_PASTAS = ("Desktop", "Documents", "Downloads", "Pictures", "Movies", "Music", "Library/CloudStorage", "Library/Mobile Documents")
PADRAO = {"jobs": 4, "budget_s": 18000, "per_test_s": 1200}   # os 4 núcleos e os 1200 s por selftest são os do item do nó; 18000 s = 5 h de janela
FSIZE_MB = 512            # teto de tamanho de UM arquivo que o selftest grava (o mesmo do heavy-guard na classe selftest)
GRACA_KILL_S = 10         # do TERM ao KILL num selftest que estourou o prazo (o `timeout -k 10` do nó)
GRACA_VAZAMENTO_S = 1.0   # quanto esperar depois que o selftest sai antes de olhar o que ficou vivo no grupo dele
GRACA_PARADA_S = 3        # do TERM ao KILL nos selftests em andamento quando a rodada recebe TERM/INT ou aborta (o launchd dá 60 s de ExitTimeOut)
PASSO_S = 0.1
AMOSTRA_S = 5.0           # de quanto em quanto tempo a rodada olha o disco e a memória
RSS_TETO_MB = 6144        # teto da SOMA do RSS dos selftests em andamento (o pico medido no nó foi 1584 MB, com o cache de arquivo dentro)
DISCO_PISO_MB = 4000      # abaixo disto a rodada não começa e, no meio, é abortada: o DISK_PUSH_STOP_MB do heavy-guard
_PARAR = [0]              # 0 = seguir · senão o número do sinal (TERM ou INT) que mandou parar
PRAZO_NO_S = 1200         # o prazo por selftest do nó: duração >= isto na tabela do nó é "estourou o prazo" (inconclusivo), não vermelho
LADOS = ("so_no_64", "so_no_no", "sumiu")   # as divergências que a tabela de explicações pode explicar
SHA40 = re.compile(r"[0-9a-f]{40}")
VEREDITOS = ("pass", "fail", "flaky", "ambiente", "timeout", "memoria")
MANTER_RODADAS = 30       # quantas pastas rounds/<id>/ ficam (as mais novas)
LOG_CAUDA = 64 * 1024     # do log de um selftest que NÃO passou só o fim fica na pasta da rodada
CACHE_NOME = "repo-cache.git"   # a cópia persistente do repositório (bare), em <estado>/, FORA do scratch: o sandbox só grava dentro do scratch
CACHE_SEMEAR_S = 3600     # a cópia inteira, UMA vez (a primeira, ou depois de apagada): 900 s era o prazo da cópia de TODA noite e estourou de madrugada (ga-svly3kb.2.5.1)
CACHE_ATUALIZAR_S = 900   # o delta de cada noite: só o que mudou desde a anterior
REF_PONTA = "refs/hq64/ponta"   # a ponta que a última rodada pediu; o fetch de cada noite a move e leva só o que falta
PRIORIDADES = ("fundo", "nice")   # fundo = `taskpolicy -b` (o do 64); nice = `nice -n 10` (o do 16, ocioso à noite: usa todos os núcleos e cede aos outros; hq-selftests-16.py)
NICE_PADRAO = "/usr/bin/nice"
PULL_TENTATIVAS = 3       # o `git fetch origin main` da noite: lock disputada ou rede que pisca passa na 2ª ou 3ª (07/12: pull=falhou sem dizer por quê, ga-8om9rue)
PULL_ESPERA_S = 10        # a espera antes da 2ª tentativa; antes da 3ª, o dobro
SHIM_PASTA = "shim"       # <estado>/shim/: a pasta que vai na frente do PATH dos selftests (hoje só o mktemp), FORA do scratch: o selftest lê e executa, o sandbox não deixa gravar
CURAS_PASTA = "curas"     # <estado>/curas/: onde a cura monta a árvore nova (numa pasta privada, mkdtemp 0700) ANTES de renomeá-la para dentro do scratch; fora do que o selftest escreve
MKTEMP_PADRAO = "/usr/bin/mktemp"
MAX_CURAS = 10            # quantas árvores novas por rodada o motor monta quando um selftest apaga a anterior (cada uma é um clone+checkout de segundos e algumas dezenas de MB no scratch); passando disto a árvore fica como está e os disparos falham como antes
# O mktemp que o selftest enxerga (ga-svly3kb.2.5.2). O /usr/bin/mktemp do macOS IGNORA o TMPDIR quando não recebe um caminho: `mktemp -d` cria em /var/folders/.../T, que o Seatbelt da rodada nega
# (só o scratch é gravável), e todo selftest com TMP="$(mktemp -d)" reprovava «só no 64» (~600 chamadas assim no hq); um deles, ao seguir com TMP vazio, apagou a árvore da rodada (487 selftests sem
# disparar em 12/12, 512 em 15/12). Aqui toda chamada SEM caminho cai sob $TMPDIR, como no mktemp do GNU (o do nó); a chamada COM caminho passa intacta, e qualquer forma que o shim não conhece também.
MKTEMP_SHIM = r'''#!/bin/sh
# mktemp dos selftests do hq no motor hq-selftests-64 (ga-svly3kb.2.5.2): ver MKTEMP_SHIM em hq-selftests-64.py. Gerado pelo motor a cada rodada; não edite.
real="__REAL__"
[ -x "$real" ] || real=/usr/bin/mktemp
[ -x "$real" ] || real=/bin/mktemp
[ -x "$real" ] || { echo "mktemp: não achei o mktemp de verdade para repassar" >&2; exit 127; }
base="${TMPDIR:-}"
base="${base%/}"
# sem TMPDIR utilizável (vazio, ou não é uma pasta) → o comportamento de sempre, com o erro de sempre: este mktemp não inventa um lugar
if [ -z "$base" ] || [ ! -d "$base" ]; then exec "$real" "$@"; fi
tflag=0; targ=""; npos=0; esperando=0
for a in "$@"; do
  if [ "$esperando" = 1 ]; then targ="$a"; esperando=0; continue; fi
  case "$a" in
    -d|-q|-u) ;;
    -t) tflag=$((tflag + 1)); esperando=1 ;;
    -*) exec "$real" "$@" ;;
    *) npos=$((npos + 1)) ;;
  esac
done
# -t sem operando, -t repetido ou um caminho explícito: não é a chamada sem caminho que este shim conserta
[ "$esperando" = 0 ] || exec "$real" "$@"
if [ "$tflag" -gt 1 ] || [ "$npos" -ne 0 ]; then exec "$real" "$@"; fi
if [ "$tflag" -eq 1 ]; then
  # -t <prefixo> (BSD) cria <prefixo>.XXXXXXXXXX sob o TMPDIR; -t <modelo com XXX no fim> (GNU) cria o modelo sob o TMPDIR
  case "$targ" in
    */*) exec "$real" "$@" ;;
    *XXX) modelo="$targ" ;;
    *) modelo="$targ.XXXXXXXXXX" ;;
  esac
else
  modelo="tmp.XXXXXXXXXX"
fi
# tira o -t e o operando dele da lista (gira os argumentos: cada volta tira o 1º e o devolve ao fim, menos o -t e o que vem depois dele)
cnt=$#
while [ "$cnt" -gt 0 ]; do
  a="$1"; shift; cnt=$((cnt - 1))
  case "$a" in
    -t) shift; cnt=$((cnt - 1)) ;;
    *) set -- "$@" "$a" ;;
  esac
done
exec "$real" "$@" "$base/$modelo"
'''


def perfil(scratch, home=""):
    """O perfil do sandbox-exec (Seatbelt): byte a byte o de gate_base_test_sandbox_profile (quality-gate-guard.sh), que o selftest S1 compara com a função REAL.

    Rede inteira negada, escrita negada fora do scratch, launchctl/osascript negados e, com home, a leitura das pastas do TCC negada.
    Devolve None (recusa, nada a executar) quando scratch não é um caminho absoluto sem aspas, barra invertida nem quebra de linha, ou quando home, se dado,
    não é absoluto e limpo: um subpath vazio ou torto liberaria tudo. Pura: nenhuma leitura do mundo.
    """
    for s in (scratch, home):
        if '"' in s or "\\" in s or "\n" in s:
            return None
    if not scratch.startswith("/"):
        return None
    if home and not home.startswith("/"):
        return None
    out = "(version 1)\n(allow default)\n(deny network*)\n(deny file-write*)\n"
    out += '(deny process-exec (literal "/bin/launchctl") (literal "/usr/bin/osascript"))\n'
    out += '(allow file-write* (subpath "%s") (literal "/dev/null") (literal "/dev/dtracehelper") (regex #"^/dev/tty"))\n' % scratch
    if home:
        for d in TCC_PASTAS:
            out += '(deny file-read* (subpath "%s/%s"))\n' % (home, d)
    return out


def inteiro_positivo(nome, valor, padrao):
    """vazio (ausente ou "") → o padrão; falhou/ilegível (não é um inteiro maior que zero de até 9 dígitos) → ValueError: configuração torta nunca vira o padrão calado."""
    if valor is None or valor == "":
        return padrao
    if not re.fullmatch(r"[1-9][0-9]{0,8}", str(valor)):
        raise ValueError("%s=%r não é um inteiro maior que zero de até 9 dígitos" % (nome, valor))
    return int(valor)


def numero_positivo(nome, valor, padrao):
    """Como inteiro_positivo, para segundos com fração (só o selftest troca estes): vazio → o padrão; lixo ou <= 0 → ValueError."""
    if valor is None or valor == "":
        return padrao
    try:
        v = float(valor)
    except ValueError:
        raise ValueError("%s=%r não é um número" % (nome, valor))
    if not (0 < v < float("inf")):
        raise ValueError("%s=%r não é um número finito maior que zero" % (nome, valor))
    return v


class Config:
    """O que a rodada lê do ambiente e da linha de comando. Só o selftest troca as variáveis HQ64_*: o plist não as define."""

    def __init__(self, args):
        env = os.environ
        aqui = os.path.dirname(os.path.abspath(__file__))
        # vazio → a cidade é a que contém este script (scripts/mini64/..); falhou → n/a (só caminhos, nenhuma leitura)
        self.city = env.get("GC_CITY_PATH") or os.path.dirname(os.path.dirname(aqui))
        self.state = env.get("HQ64_STATE") or os.path.join(self.city, ".gc", "hq-selftests-mini64")
        self.repo = env.get("HQ64_REPO") or ""
        self.subdir = env.get("HQ64_SUBDIR") or ".gascity-gastown-hq"
        self.git = env.get("HQ64_GIT") or "git"
        self.sandbox_exec = env.get("HQ64_SANDBOX_EXEC") or SANDBOX_EXEC_PADRAO
        self.taskpolicy = env.get("HQ64_TASKPOLICY") or TASKPOLICY_PADRAO
        self.home = env.get("HOME", "")
        self.host = env.get("HQ64_HOST") or HOST   # o nome que o resumo e o histórico levam: mini64 aqui; mini16 quando o orquestrador (hq-selftests-16.py) roda o motor lá
        self.prio = env.get("HQ64_PRIORIDADE") or "fundo"
        self.nice = env.get("HQ64_NICE") or NICE_PADRAO
        self.mktemp_real = env.get("HQ64_MKTEMP_REAL") or MKTEMP_PADRAO   # o mktemp «de verdade» para onde o shim repassa (só o selftest troca: ele embute o do macOS que ignora o TMPDIR)
        self.pull_espera_s = PULL_ESPERA_S
        self.extra_fixo = {}   # campos que entram em TODO resumo depois de postos (o diagnóstico do fetch)
        self.run_id = env.get("HQ64_RUN_ID") or time.strftime("%Y%m%dT%H%M%SZ", time.gmtime()) + "-%d" % os.getpid()   # HQ64_RUN_ID: só o selftest (id previsível para forçar uma falha dentro da pasta da rodada)
        self.t0 = time.time()
        self.args = args
        self.com_lock = False   # só depois de ter a trava o motor escreve no histórico

    def numeros(self):
        """A linha de comando vale mais que o ambiente, que vale mais que o padrão. ValueError = configuração torta: a rodada recusa (rc 2)."""
        a, env = self.args, os.environ
        self.jobs = inteiro_positivo("--jobs/HQ_SELFTESTS_JOBS", getattr(a, "jobs", None) or env.get("HQ_SELFTESTS_JOBS"), PADRAO["jobs"])
        self.budget_s = inteiro_positivo("--budget-s/HQ_SELFTESTS_BUDGET_S", getattr(a, "budget_s", None) or env.get("HQ_SELFTESTS_BUDGET_S"), PADRAO["budget_s"])
        self.per_test_s = inteiro_positivo("--per-test-s/HQ_SELFTEST_TIMEOUT", getattr(a, "per_test_s", None) or env.get("HQ_SELFTEST_TIMEOUT"), PADRAO["per_test_s"])
        # None → sem --sha: testa o origin/main; "" ou qualquer coisa que não seja de 7 a 40 hexadecimais → ValueError (nunca vira "sem --sha")
        self.sha_arg = getattr(a, "sha", None)
        if self.sha_arg is not None and not re.fullmatch(r"[0-9a-fA-F]{7,40}", self.sha_arg):
            raise ValueError("--sha=%r não é um sha de 7 a 40 hexadecimais" % self.sha_arg)
        self.forcar = bool(getattr(a, "forcar", False))
        self.rss_teto_mb = inteiro_positivo("HQ_SELFTESTS_RSS_CEILING_MB", env.get("HQ_SELFTESTS_RSS_CEILING_MB"), RSS_TETO_MB)
        self.disco_piso_mb = inteiro_positivo("DISK_PUSH_STOP_MB", env.get("DISK_PUSH_STOP_MB"), DISCO_PISO_MB)
        self.amostra_s = numero_positivo("HQ64_AMOSTRA_S", env.get("HQ64_AMOSTRA_S"), AMOSTRA_S)
        self.graca_s = numero_positivo("HQ64_GRACA_S", env.get("HQ64_GRACA_S"), GRACA_VAZAMENTO_S)
        self.fsize_mb = inteiro_positivo("HQ64_FSIZE_MB", env.get("HQ64_FSIZE_MB"), FSIZE_MB)
        self.pull_espera_s = numero_positivo("HQ64_PULL_ESPERA_S", env.get("HQ64_PULL_ESPERA_S"), PULL_ESPERA_S)
        if not re.fullmatch(r"[a-z0-9][a-z0-9-]{0,19}", self.host):
            raise ValueError("HQ64_HOST=%r não é um nome curto (a-z, 0-9 e hífen)" % self.host)
        if self.prio not in PRIORIDADES:
            raise ValueError("HQ64_PRIORIDADE=%r não é fundo nem nice" % self.prio)
        # o caminho vai DENTRO de um script sh entre aspas duplas: só um caminho absoluto simples (sem aspas, cifrão, crase, barra invertida nem espaço) pode entrar nele
        if not re.fullmatch(r"/[A-Za-z0-9_./+-]{1,200}", self.mktemp_real):
            raise ValueError("HQ64_MKTEMP_REAL=%r não é um caminho absoluto simples" % self.mktemp_real)


def _pedido_de_parar(signum, frame):
    _PARAR[0] = signum


def executavel(caminho):
    return os.path.isfile(caminho) and os.access(caminho, os.X_OK)


def existe(caminho):
    """Há uma entrada neste caminho (sem seguir elo)? Três respostas: True · False (SÓ quando o lstat diz que não existe) · None (não consegui ver: o stat deu outro erro, EACCES, ENOTDIR, EIO).
    O os.path.lexists dá False para QUALQUER erro de stat e lê «não vi» como «não existe»."""
    try:
        os.lstat(caminho)
    except FileNotFoundError:
        return False
    except OSError:
        return None
    return True


def tentar(fn, *args):
    """Melhor esforço: roda fn(*args) e devolve True, ou False se levantou OSError. Só para LIMPEZA (apagar um .tmp, sinalizar um grupo que pode já ter acabado, dar chmod numa pasta que pode
    já ter sumido), onde a falha não muda nenhuma decisão do motor: o que sobra é varrido na rodada seguinte. Leitura que decide algo NUNCA passa por aqui."""
    try:
        fn(*args)
    except OSError:
        return False
    return True


def montar_resumo(cfg, resultado, extra):
    d = {"result": resultado, "host": cfg.host, "sandbox": "seatbelt", "round": cfg.run_id}
    d.update(cfg.extra_fixo)
    d.update(extra)
    return d


def registrar(cfg, resumo, rc):
    """Acrescenta UMA linha a results.jsonl no formato das linhas do nó (ts, item, run, secs, rc, summary). Devolve True/False; False = o histórico não gravou."""
    linha = json.dumps({"ts": time.strftime("%Y-%m-%dT%H:%M:%S%z"), "item": "hq-selftests", "host": cfg.host, "run": cfg.run_id,
                        "secs": int(time.time() - cfg.t0), "rc": rc, "summary": resumo}) + "\n"
    try:
        fd = os.open(os.path.join(cfg.state, "results.jsonl"), os.O_WRONLY | os.O_APPEND | os.O_CREAT, 0o644)
        try:
            os.write(fd, linha.encode("utf-8"))
        finally:
            os.close(fd)
    except OSError as e:
        sys.stderr.write("hq-selftests-64: não gravei o histórico (results.jsonl): %s\n" % e)
        return False
    return True


def emitir(cfg, resultado, rc, **extra):
    """Imprime a linha BALLAST-SUMMARY, a registra no histórico (com a trava na mão) e devolve o rc. Todo desfecho tem a sua linha: o .out do launchd é o batimento da
    rodada (silêncio não é sucesso). Histórico que não gravou nunca deixa o rc em 0: a rodada não conta como feita."""
    d = montar_resumo(cfg, resultado, extra)
    sys.stdout.write(SUMARIO + json.dumps(d) + "\n")
    sys.stdout.flush()
    if cfg.com_lock and not registrar(cfg, d, rc):
        return max(rc, 3)
    return rc


def ler_arquivo(caminho):
    """Leitura de estado em TRÊS estados: ("tem", texto) | ("nao-tem", "") quando o arquivo não existe | ("nao-sei", "") quando existe e não abre (pasta, permissão, bytes que não são UTF-8)."""
    try:
        with open(caminho, encoding="utf-8") as f:
            return "tem", f.read()
    except FileNotFoundError:
        return "nao-tem", ""
    except (OSError, UnicodeDecodeError):
        return "nao-sei", ""


PARCIAL = "durations-parcial"   # ga-aftv2ps: o que as rodadas que NÃO completaram mediram (selftest TAB segundos TAB rodada TAB veredito). Só ordena a próxima noite; NÃO é a linha de base


def ler_parcial(texto):
    """O texto do durations-parcial como {selftest: (segundos, rodada, veredito)}. vazio → {}; linha torta (sem os 4 campos, segundos que não é número, rodada ou veredito em branco) é
    ignorada: nunca vira duração 0 nem entra pela metade."""
    tab = {}
    for linha in texto.splitlines():
        c = linha.split("\t")
        if len(c) == 4 and c[0].strip() and c[1].strip().isascii() and c[1].strip().isdigit() and c[2].strip() and c[3].strip():
            tab[c[0]] = (int(c[1]), c[2].strip(), c[3].strip())
    return tab


def ordem_por_duracao(lista, texto, parcial=None):
    """Os mais lentos da rodada anterior primeiro (empacota melhor os núcleos); quem não tem duração conhecida vai antes de todos (pode ser o mais lento). vazio ou ilegível →
    a ordem da lista. Linha torta da tabela é ignorada, nunca vira duração 0.

    `parcial` (o que ler_parcial devolveu; vazio ou None = não há) é o que as rodadas que fecharam pela janela mediram. Sem ele uma rodada que nunca completa repetia, toda noite, a ordem
    alfabética e deixava sem rodar o mesmo fim da lista (ga-aftv2ps). Ele vale mais que o durations (é mais novo: a rodada completa o apaga) e divide a lista em três faixas: (0) quem nunca
    rodou · (1) quem tem medida mas não rodou na ÚLTIMA rodada que o parcial conhece (o maior id de rodada; o que a noite passada não alcançou) · (2) o resto. Cada faixa, do mais lento
    ao mais rápido; empate fica na ordem da lista. Sem parcial só há as faixas 0 e 1, e a ordem é a de sempre."""
    dur = {}
    for linha in texto.splitlines():
        k, _, v = linha.partition("\t")
        if v.strip().isdigit():
            dur[k] = int(v)
    rod = {}
    for k, (segundos, rodada, _veredito) in (parcial or {}).items():
        dur[k] = segundos
        rod[k] = rodada
    ultima = max(rod.values()) if rod else None

    def chave(r):
        if r not in dur:
            return (0, 0)
        return (2 if ultima is not None and rod.get(r) == ultima else 1, -dur[r])
    return sorted(lista, key=chave)


def gravar_parcial(cfg, lista, res, antigo):
    """Grava o durations-parcial: o que ESTA rodada mediu (res) por cima do que as anteriores mediram (antigo, o que ler_parcial devolveu), só para os selftests que a lista de hoje tem
    (o que saiu da lista é descartado; o que não rodou nesta noite mantém a linha velha). Devolve "" ou o erro. Falhar aqui não derruba a rodada (é só a ordem das próximas noites) e não
    deixa .tmp: o arquivo velho fica como estava."""
    linhas = []
    for r in lista:
        if r in res:
            linhas.append("%s\t%d\t%s\t%s\n" % (r, res[r]["secs"], cfg.run_id, res[r]["kind"]))
        elif r in antigo:
            segundos, rodada, veredito = antigo[r]
            linhas.append("%s\t%d\t%s\t%s\n" % (r, segundos, rodada, veredito))
    destino = os.path.join(cfg.state, PARCIAL)
    tmp = destino + ".tmp"
    try:
        if os.path.isdir(destino):
            raise IsADirectoryError("%s é uma pasta" % destino)
        with open(tmp, "w", encoding="utf-8") as f:
            f.writelines(linhas)
        os.replace(tmp, destino)
    except OSError as e:
        tentar(os.remove, tmp)
        return "%s: %s" % (type(e).__name__, e)
    return ""


def cauda_do_log(origem, destino):
    """Copia só o fim (LOG_CAUDA bytes) do log de um selftest que não passou. Devolve True/False; falhar aqui não derruba a rodada (o log é diagnóstico).

    O motor lê FORA do sandbox um caminho que o selftest (preso ao scratch) pode ter trocado: por um elo para um arquivo de fora (o que o TCC protege) ou por um FIFO (um open de leitura que nunca
    volta). Por isso O_NOFOLLOW + O_NONBLOCK e só arquivo comum: qualquer outra coisa é False (o log não é copiado), nunca uma leitura."""
    try:
        with open(origem, "rb", opener=lambda caminho, flags: os.open(caminho, flags | os.O_NOFOLLOW | os.O_NONBLOCK)) as f:
            if not stat.S_ISREG(os.fstat(f.fileno()).st_mode):
                return False
            f.seek(0, os.SEEK_END)
            tam = f.tell()
            f.seek(max(0, tam - LOG_CAUDA))
            dado = f.read()
        with open(destino, "wb") as g:
            g.write(dado)
        return True
    except OSError:
        return False


def preparar_estado(cfg, res1, res2, kinds, lista, resumo, fixado, novo_failed_ok):
    """Deixa tudo pronto para a rodada contar como feita. Devolve (trocas, erro): trocas = [(tmp, destino)] na ordem em que trocam (durations, failed e, por ÚLTIMO, last: é ela que dá a
    rodada por feita); erro = "" ou o que falhou, e nesse caso NADA ficou: nem .tmp nem pasta de rodada pela metade.

    Primeiro a linha de base (um alvo que é pasta falha AQUI, antes de qualquer troca), depois a pasta da rodada (rounds/<id>/), com o summary.json por último: é a marca de que ela está inteira.
    """
    rd = os.path.join(cfg.state, "rounds", cfg.run_id)
    trocas = []
    try:
        if not fixado:
            alvos = [("durations", "".join("%s\t%d\n" % (r, res1[r]["secs"]) for r in lista))]
            if novo_failed_ok:
                alvos.append(("failed", "".join(r + "\n" for r in lista if kinds[r] == "fail")))
            alvos.append(("last", resumo["sha"] + "\n"))
            for nome, texto in alvos:
                destino = os.path.join(cfg.state, nome)
                if os.path.isdir(destino):
                    raise IsADirectoryError("%s é uma pasta" % destino)
                with open(destino + ".tmp", "w", encoding="utf-8") as f:
                    f.write(texto)
                trocas.append((destino + ".tmp", destino))
        os.makedirs(os.path.join(rd, "logs"))
        with open(os.path.join(rd, "results.tsv"), "w", encoding="utf-8") as f:
            for r in lista:
                f.write("%s\t%d\t%d\t%s\n" % (r, res1[r]["rc"], res1[r]["secs"], kinds[r]))
        for r in lista:
            for tentativa, res in (("", res1), (".retry", res2)):
                if r in res and res[r]["rc"] != 0 and res[r].get("log"):
                    cauda_do_log(res[r]["log"], os.path.join(rd, "logs", r.replace("/", "_") + tentativa + ".log"))
        with open(os.path.join(rd, "summary.json"), "w", encoding="utf-8") as f:
            json.dump(resumo, f)
    except OSError as e:
        for tmp, _ in trocas:
            tentar(os.remove, tmp)
        shutil.rmtree(rd, ignore_errors=True)
        return [], "%s: %s" % (type(e).__name__, e)
    return trocas, ""


def trocar_estado(trocas):
    """Troca os .tmp pelos arquivos de verdade, na ordem. Devolve "" ou o erro; a ponta (last) é a última, então uma troca que falha deixa a rodada por refazer."""
    try:
        for tmp, destino in trocas:
            os.replace(tmp, destino)
    except OSError as e:
        return "%s: %s" % (type(e).__name__, e)
    return ""


def podar_rodadas(state):
    """Deixa só as MANTER_RODADAS pastas mais novas de rounds/ (o nome começa pela hora UTC, então a ordem do nome é a do tempo). Melhor esforço: não derruba a rodada."""
    raiz = os.path.join(state, "rounds")
    try:
        nomes = sorted(n for n in os.listdir(raiz) if os.path.isdir(os.path.join(raiz, n)))
    except OSError:
        return   # a pasta não lista: nada a podar agora, e a rodada seguinte tenta de novo
    for n in nomes[:-MANTER_RODADAS]:
        shutil.rmtree(os.path.join(raiz, n), ignore_errors=True)


def adquirir_lock(state):
    """Trava de instância única: flock não bloqueante em <state>/lock; morre junto com o processo, então não há trava velha para roubar.

    Devolve ("tem", fd) | ("ocupado", None) | ("nao-sei", None). Pasta que não cria ou arquivo que não abre é "nao-sei", nunca "tem": sem a trava não se roda.
    """
    # vazio → a pasta ainda não existe e é criada; falhou/ilegível (sem permissão, disco cheio) → nao-sei
    try:
        os.makedirs(state, exist_ok=True)
        fd = os.open(os.path.join(state, "lock"), os.O_RDWR | os.O_CREAT, 0o644)
    except OSError:
        return "nao-sei", None
    try:
        fcntl.flock(fd, fcntl.LOCK_EX | fcntl.LOCK_NB)
    except OSError as e:
        os.close(fd)
        return ("ocupado", None) if e.errno in (errno.EWOULDBLOCK, errno.EAGAIN, errno.EACCES) else ("nao-sei", None)
    return "tem", fd


def sandbox_prende(cfg, base):
    """A sonda do gate (gate_base_test_sandbox_ok): sob o perfil de verdade, escrever DENTRO do scratch funciona e escrever logo FORA dele é recusado.

    Devolve (True, "") ou (False, motivo). O lugar de fora é o irmão da pasta da sonda, na MESMA pasta em que o motor acabou de criar a da sonda (ele grava lá, então um touch recusado é o
    sandbox e não a permissão). Qualquer dúvida é False: "sem sandbox, nada roda" é o estado inerte. Não deixa arquivo nenhum para trás.
    """
    prova = os.path.join(base, ".sonda-%d" % os.getpid())
    fora = os.path.join(base, ".hq64-fora-%d" % os.getpid())
    try:
        os.makedirs(prova)
        with open(os.path.join(prova, ".hq64-scratch"), "w") as f:
            f.write("hq-selftests-64 sonda\n")
        prova = os.path.realpath(prova)
        dentro = os.path.join(prova, ".sonda-dentro")
        fora = os.path.join(os.path.dirname(prova), ".hq64-fora-%d" % os.getpid())
        prof = perfil(prova, "")
        if prof is None:
            return False, "scratch-ilegivel"
        # vazio → o touch falhou ou não criou o arquivo: o sandbox não deixa nem escrever dentro, não serve; falhou → idem
        r = subprocess.run([cfg.sandbox_exec, "-p", prof, "/usr/bin/touch", dentro], stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL,
                           stderr=subprocess.DEVNULL, timeout=60)
        if r.returncode != 0 or not os.path.isfile(dentro):
            return False, "escrita-dentro-falhou"
        subprocess.run([cfg.sandbox_exec, "-p", prof, "/usr/bin/touch", fora], stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL,
                       stderr=subprocess.DEVNULL, timeout=60)
        # vazio (o lstat diz que não existe: o touch de fora foi recusado e nada foi criado) → o sandbox prende; falhou/ilegível (o stat deu outro erro: EACCES, ENOTDIR, EIO) → NÃO SEI, e sem prova
        # de que prende nada roda. O os.path.exists dava False para TODO erro de stat e lia «não vi» como «não foi criado».
        criado_fora = existe(fora)
        if criado_fora is False:
            return True, ""
        return False, "escrita-fora-ilegivel" if criado_fora is None else "escrita-fora-passou"
    except (OSError, subprocess.SubprocessError) as e:
        return False, "sonda-falhou:%s" % type(e).__name__
    finally:
        shutil.rmtree(prova, ignore_errors=True)
        tentar(os.remove, fora)


def git(cfg, argv, cwd=None, timeout=300, env_extra=None):
    """Roda o git e devolve (rc, stdout, stderr); rc 124 = estourou o prazo, rc 127 = o git não executa. Nunca levanta: quem chama decide o que o rc ≠ 0 significa."""
    env = dict(os.environ)
    env.update(env_extra or {})
    try:
        r = subprocess.run([cfg.git] + argv, cwd=cwd, stdin=subprocess.DEVNULL, capture_output=True, text=True, errors="replace", timeout=timeout, env=env)
    except subprocess.TimeoutExpired:
        return 124, "", "git estourou o prazo de %d s" % timeout
    except OSError as e:
        return 127, "", "git não executa: %s" % e
    return r.returncode, r.stdout, r.stderr


def puxar(cfg, repo):
    """`git fetch origin main` em `repo`, até PULL_TENTATIVAS vezes. Devolve (rc, erro, tentativas); rc e erro são os da ÚLTIMA tentativa (rc 0 = trouxe ou já tinha).

    Tentar de novo é para o que passa sozinho (a lock de uma ref disputada com outro git, a rede que pisca); o 127 (git que não executa) não melhora com a espera. Falhar NÃO para a rodada
    (código velho não é código errado), mas o motivo vai no resumo (pull_rc, pull_erro): em 07/12 o resumo só dizia «falhou» e a causa ficava no .err."""
    rc, err, n = 1, "", 0
    for n in range(1, PULL_TENTATIVAS + 1):
        # vazio → n/a (o git sempre responde com um rc); falhou (rc ≠ 0: rede, lock, credencial; 124 = prazo) → espera e tenta de novo, e o rc/erro da última sobem para o resumo; 127 → desiste na hora
        rc, _, err = git(cfg, ["-C", repo, "fetch", "--quiet", "origin", "main"], timeout=300, env_extra={"GIT_TERMINAL_PROMPT": "0"})
        if rc in (0, 127) or n == PULL_TENTATIVAS:
            break
        time.sleep(cfg.pull_espera_s * n)
    return rc, re.sub(r"://[^/@\s]*@", "://***@", err.strip()), n   # a mensagem sobe para o resumo, o histórico e o mail: nenhuma credencial embutida numa URL vai junto


def achar_repo(cfg):
    """O repositório que tem o hq. Devolve (caminho, "") ou (None, motivo)."""
    if cfg.repo:
        return cfg.repo, ""
    # vazio ou falhou/ilegível (git que não roda, rc ≠ 0, saída que não é um caminho absoluto) → repo-ilegivel; nunca um caminho adivinhado
    rc, out, _ = git(cfg, ["-C", cfg.city, "rev-parse", "--show-toplevel"], timeout=60)
    topo = out.strip()
    if rc == 0 and topo.startswith("/"):
        return topo, ""
    return None, "repo-ilegivel"


def resolver_sha(cfg, repo, arg):
    """A ponta a testar: o --sha pedido, senão o origin/main do clone. Devolve ("ok", sha de 40) | ("ausente", "") | ("git-falhou", "")."""
    ref = (arg + "^{commit}") if arg else "refs/remotes/origin/main^{commit}"
    # vazio (rc 1 do rev-parse --verify: a ref não existe) → ausente; falhou/ilegível (qualquer outro rc, ou saída que não é um sha de 40) → git-falhou
    rc, out, _ = git(cfg, ["-C", repo, "rev-parse", "-q", "--verify", ref], timeout=60)
    sha = out.strip()
    if rc == 0 and SHA40.fullmatch(sha):
        return "ok", sha
    if rc == 1:
        return "ausente", ""
    return "git-falhou", ""


class Rodada:
    """O mundo de uma rodada: o scratch (o ÚNICO lugar onde o sandbox deixa gravar), a árvore clonada, o perfil e o que cada selftest precisa."""

    def __init__(self, cfg, base):
        self.base = base
        self.subdir = cfg.subdir
        self.per_test_s = cfg.per_test_s
        self.profile = ""
        self.bash = ""
        self.slot = 0
        self.criado = False      # True depois que ESTE processo criou a pasta do scratch (a marca então não é pedida para apagá-la: ver remover_scratch)
        self.abortar = ""        # o motivo (disco-baixo) de uma rodada que a própria rodada decidiu abortar
        self.pico_mb = None      # maior soma de RSS amostrada; None = nenhuma leitura valeu
        self.rss_cego = 0        # amostras de memória que não deu para ler
        self.df_ilegivel = 0     # amostras de disco que não deu para ler
        self.proxima_amostra = 0.0
        self.shim = ""           # a pasta do mktemp que respeita o TMPDIR (preparar_shim); vazio = nenhuma, o PATH do selftest fica como era
        self.sha = ""            # a ponta que a árvore tem de ter (a cura a repõe); vazio = rodada sem ponta, nada a curar
        self.curas = 0           # quantas vezes o motor tentou refazer a árvore que um selftest apagou (o teto é MAX_CURAS)
        self.curas_ok = 0        # ...e quantas deram certo
        self.cura_erro = ""      # o motivo da última cura que falhou
        self.suspeitos = {}      # selftest → quantas vezes estava rodando (ou tinha acabado de terminar) quando a árvore foi achada sumida
        self.ajustar(os.path.join(base, cfg.run_id))

    def ajustar(self, scratch):
        """Deriva todos os caminhos de um scratch; chamada de novo com o caminho RESOLVIDO (o perfil casa caminho real: no macOS /var é /private/var)."""
        self.scratch = scratch
        self.home = os.path.join(scratch, "home")
        self.tmp = os.path.join(scratch, "tmp")
        self.out = os.path.join(scratch, "out")
        self.tree_root = os.path.join(scratch, "tree")
        self.tree = os.path.join(self.tree_root, self.subdir)


def criar_scratch(rod):
    """Cria o scratch com a marca que autoriza apagá-lo (a PRIMEIRA coisa que entra: o que ficar pela metade tem a marca e some na limpeza) e, dentro, home/, tmp/ e out/. Devolve True/False."""
    try:
        os.makedirs(rod.scratch)
        rod.criado = True   # a pasta é nossa a partir daqui: se o resto falhar, ela some na limpeza mesmo sem a marca
        with open(os.path.join(rod.scratch, ".hq64-scratch"), "w") as f:
            f.write("hq-selftests-64 %s\n" % os.path.basename(rod.scratch))
        rod.ajustar(os.path.realpath(rod.scratch))
        for d in (rod.home, rod.tmp, rod.out):
            os.makedirs(d)
        return True
    except OSError:
        return False


def remover_scratch(rod):
    """A limpeza do scratch desta rodada. A marca que autoriza apagar mora DENTRO da pasta que o selftest escreve: um selftest que a apaga não pode impedir a limpeza da pasta que ESTE processo criou
    (rod.criado); a marca só é exigida para uma pasta que já existia (criar_scratch não a criou), e para varrer a que sobrou de outra rodada (varrer_sobras)."""
    return remover_scratch_de(rod.base, rod.scratch, exige_marca=not rod.criado)


def varrer_sobras(base):
    """Com a trava na mão nenhuma outra rodada está viva: o que sobrou em scratch/ é de uma que morreu (kill -9, queda de energia). Só some a pasta que TEM a marca; o resto fica e o
    stderr avisa. vazio → nada a varrer; falhou/ilegível (a pasta não lista) → deixa como está: sobra no disco, nunca apagada às cegas."""
    try:
        nomes = sorted(os.listdir(base))
    except OSError:
        return
    for n in nomes:
        caminho = os.path.join(base, n)
        if os.path.isdir(caminho) and not os.path.islink(caminho):
            remover_scratch_de(base, caminho)


def remover_scratch_de(base, s, exige_marca=True):
    """Apaga um scratch, só se não for um elo e estiver direto dentro da pasta de scratches, e com a marca dentro (salvo exige_marca=False: a pasta que este processo criou). Devolve True (sumiu) ou
    False (sobrou: o motivo vai no stderr)."""
    # vazio (o lstat diz que não existe) → já não existe: True; falhou/ilegível (o stat deu outro erro; sem a marca, link simbólico, fora da pasta-base, rmtree que não termina) → False e fica no disco,
    # nunca apaga às cegas e nunca diz «sumiu» por não ter visto
    existe_s = existe(s)
    if existe_s is False:
        return True
    if existe_s is None:
        sys.stderr.write("hq-selftests-64: não consegui ver %s: não sei se o scratch sumiu\n" % s)
        return False
    if os.path.islink(s) or (exige_marca and not os.path.isfile(os.path.join(s, ".hq64-scratch"))) or os.path.dirname(os.path.realpath(s)) != os.path.realpath(base):
        sys.stderr.write("hq-selftests-64: não apaguei %s: não é um scratch desta rodada\n" % s)
        return False
    for raiz, dirs, _ in os.walk(s):
        for d in dirs + [""]:
            caminho = os.path.join(raiz, d)
            if not os.path.islink(caminho):   # o chmod SEGUE o elo: um link para uma pasta de FORA do scratch (o selftest pode criá-lo) mudaria a permissão dela
                tentar(os.chmod, caminho, 0o700)   # um selftest que deixou pasta sem permissão não pode impedir a limpeza
    shutil.rmtree(s, ignore_errors=True)
    if existe(s) is not False:   # ainda está lá, ou o stat não deixa ver: nos dois casos sobrou
        sys.stderr.write("hq-selftests-64: sobrou %s (rmtree não terminou)\n" % s)
        return False
    return True


def caminho_cache(cfg):
    return os.path.join(cfg.state, CACHE_NOME)


def env_git(home, estado=None):
    """O ambiente do git do motor: sem configuração do sistema, sem prompt, HOME dentro de uma pasta que o motor controla (nenhum ~/.gitconfig do usuário).
    `estado` (a pasta de estado do motor, que MORA dentro do repositório de produção): vira o teto da descoberta de repositório — uma pasta que não é repositório
    nunca faz o git subir e usar o ~/gt que a envolve (gate da ga-svly3kb.2.5.1: o fetch gravaria refs/hq64/ponta no repositório de produção)."""
    env = {"HOME": home, "GIT_CONFIG_NOSYSTEM": "1", "GIT_TERMINAL_PROMPT": "0"}
    if estado:
        env["GIT_CEILING_DIRECTORIES"] = os.path.realpath(estado)
    return env


def remover_cache(cfg, caminho):
    """Apaga a cópia persistente (ou a sobra de uma semeadura que morreu no meio), só se for um dos dois nomes do motor, direto dentro da pasta de estado e não for um elo.
    Devolve True (sumiu) ou False (sobrou, ou não deu para ver: o motivo vai no stderr)."""
    # vazio (o lstat diz que não existe) → já não existe: True; falhou/ilegível (stat que não deixa ver, nome que não é nosso, elo, rmtree que não termina) → False e fica: nunca apaga às cegas
    ex = existe(caminho)
    if ex is False:
        return True
    if ex is None:
        sys.stderr.write("hq-selftests-64: não consegui ver %s: não sei se a cópia persistente sumiu\n" % caminho)
        return False
    nome = os.path.basename(caminho)
    if os.path.islink(caminho) or nome not in (CACHE_NOME, CACHE_NOME + ".semeando") or os.path.dirname(os.path.realpath(caminho)) != os.path.realpath(cfg.state):
        sys.stderr.write("hq-selftests-64: não apaguei %s: não é a cópia persistente do motor\n" % caminho)
        return False
    for raiz, dirs, _ in os.walk(caminho):
        for d in dirs + [""]:
            c = os.path.join(raiz, d)
            if not os.path.islink(c):
                tentar(os.chmod, c, 0o700)
    shutil.rmtree(caminho, ignore_errors=True)
    if existe(caminho) is not False:
        sys.stderr.write("hq-selftests-64: sobrou %s (rmtree não terminou)\n" % caminho)
        return False
    return True


def semear_cache(cfg, repo, env):
    """Cria a cópia persistente: UMA cópia inteira do repositório (bare, --no-hardlinks: nenhum objeto é compartilhado com ~/gt), feita ao lado e publicada com um rename — uma
    semeadura que morre no meio nunca deixa uma cópia pela metade no lugar da boa. Devolve "" ou o motivo."""
    cache = caminho_cache(cfg)
    tmp = cache + ".semeando"
    if not remover_cache(cfg, tmp):
        return "cache-falhou: não consegui limpar a sobra de uma semeadura anterior"
    rc, _, err = git(cfg, ["-c", "core.hooksPath=/dev/null", "clone", "--bare", "--local", "--no-hardlinks", "--quiet", repo, tmp], timeout=CACHE_SEMEAR_S, env_extra=env)
    if rc != 0:
        remover_cache(cfg, tmp)
        return "cache-falhou: semear: " + err.strip()[:160]
    try:
        os.rename(tmp, cache)
    except OSError as e:
        remover_cache(cfg, tmp)
        return "cache-falhou: não publiquei a cópia: %s" % e
    return ""


def preparar_cache(cfg, repo, sha, env, refazer=False):
    """Deixa a cópia persistente com o `sha` dentro, levando só o que mudou desde a última vez (fetch por sha). Devolve "" ou o motivo (cache-falhou: ...).

    Semeia (uma cópia inteira) só quando não há cópia. Um fetch que falha NÃO apaga a cópia por reflexo: estourar o prazo ou o repositório de produção que não responde não dizem nada sobre
    o estado dela; só se a sonda responde «não é um repositório» é que ela é refeita, uma vez (repositório de produção que não responde, prazo estourado, git que não executa ou que recusa a cópia: ela fica como está e a rodada diz cache-falhou)."""
    cache = caminho_cache(cfg)
    if refazer and not remover_cache(cfg, cache):
        return "cache-falhou: não consegui apagar a cópia para refazê-la"
    for tentativa in (1, 2):
        # vazio (ainda não há cópia) → semeia; falhou/ilegível (não consegui ver o caminho) → cache-falhou: não semeio por cima do que não consigo ver
        tem = existe(os.path.join(cache, "HEAD"))
        if tem is None:
            return "cache-falhou: não consegui ver " + cache
        if tem is False:
            # a pasta existe sem o HEAD: sobra torta (uma cópia que perdeu o essencial), não uma cópia — some antes de semear, senão o rename da semeadura não publica
            ex = existe(cache)
            if ex is None:
                return "cache-falhou: não consegui ver " + cache
            if ex is True and not remover_cache(cfg, cache):
                return "cache-falhou: não consegui apagar a pasta torta " + cache
            motivo = semear_cache(cfg, repo, env)
            if motivo:
                return motivo
        # `--git-dir=`, nunca `-C`: com `-C` uma pasta que não é repositório (HEAD ilegível, objects/ ou refs/ faltando) faz o git SUBIR e usar o repositório que a envolve
        rc, _, err = git(cfg, ["--git-dir=" + cache, "-c", "gc.auto=0", "-c", "maintenance.auto=false", "fetch", "--quiet", "--no-tags", repo, "+%s:%s" % (sha, REF_PONTA)],
                         timeout=CACHE_ATUALIZAR_S, env_extra=env)
        if rc == 0:
            # vazio (rc 1: o commit não está na cópia) ou falhou/ilegível (outro rc) → o motivo diz que o sha não chegou; nunca "tem" por não ter conseguido olhar
            rc2, _, err2 = git(cfg, ["--git-dir=" + cache, "cat-file", "-e", sha + "^{commit}"], timeout=60, env_extra=env)
            if rc2 == 0:
                return ""
            return "cache-falhou: o commit %s não está na cópia depois do fetch (rc %d) %s" % (sha[:9], rc2, err2.strip()[:100])
        if rc == 124:
            return "cache-falhou: fetch: " + err.strip()[:160]
        # o fetch falhou por outro motivo: a cópia abre como repositório? Três respostas da sonda: abre (rc 0) → o problema é do fetch ou do repositório de produção e a cópia fica;
        # «não é um repositório» (rc 128 com essa frase) → ESTRUTURAL: só aqui ela é refeita, uma vez; qualquer outra coisa (estourou o prazo 124, git que não executa 127, recusa
        # por dono suspeito...) é «não consegui perguntar»: a cópia fica como está e a rodada diz cache-falhou — apagar 880 MB por uma sonda que não respondeu é a ação destrutiva
        # sob dúvida que este motor nunca faz
        cabre, _, err_sonda = git(cfg, ["--git-dir=" + cache, "rev-parse", "--git-dir"], timeout=60, env_extra=env)
        nao_e_repositorio = cabre == 128 and "not a git repository" in err_sonda.lower()
        if not nao_e_repositorio or tentativa == 2:
            return "cache-falhou: fetch: %s (sonda da cópia: rc=%d %s)" % (err.strip()[:120], cabre, err_sonda.strip()[:80])
        sys.stderr.write("hq-selftests-64: a cópia persistente não é um repositório (%s): refaço uma vez\n" % err_sonda.strip()[:120])
        if not remover_cache(cfg, cache):
            return "cache-falhou: não consegui apagar a cópia que não abre"
    return "cache-falhou: sem desfecho"


def clonar(cfg, repo, rod, sha):
    """A árvore da rodada: lê os objetos de uma cópia persistente do repositório (fora do scratch) e tem os próprios só para o que o selftest criar. Devolve "" ou o motivo.

    Antes era uma cópia inteira de ~/gt a cada noite (clone --local --no-hardlinks: 880 MB, 23,5 mil objetos soltos): 143 s de dia e mais de 900 s de madrugada, com os testes noturnos do WA
    no mesmo mini (ga-svly3kb.2.5.1). Agora o custo da noite é o fetch do que mudou mais o checkout. A isolação de antes continua: os objetos que a árvore lê estão numa cópia FEITA com
    --no-hardlinks (nenhum compartilhado com ~/gt) e FORA do scratch, onde o sandbox não grava; o que o selftest grava vai para o objects/ da árvore, que é do scratch."""
    env = env_git(rod.home, cfg.state)
    motivo = preparar_cache(cfg, repo, sha, env)
    if motivo:
        return motivo
    return montar_arvore(cfg, rod, sha, env)


def montar_arvore(cfg, rod, sha, env):
    """A árvore da rodada (rod.tree_root) a partir da cópia persistente que JÁ está pronta: clone --shared e checkout da ponta. Devolve "" ou o motivo. É o que `clonar` faz depois de preparar a
    cópia (com o ambiente do scratch, ainda vazio nessa hora), e o que a cura (curar_arvore) repete numa árvore nova quando um selftest apagou a anterior (com o ambiente do MOTOR, ver
    env_git_do_motor): nenhum fetch em ~/gt, só a cópia local."""
    cache = os.path.realpath(caminho_cache(cfg))
    rc, _, err = git(cfg, ["-c", "core.hooksPath=/dev/null", "clone", "--shared", "--no-checkout", "--quiet", cache, rod.tree_root], timeout=900, env_extra=env)
    if rc != 0:
        return "clone-falhou: " + err.strip()[:160]
    rc, _, err = git(cfg, ["-c", "core.hooksPath=/dev/null", "-C", rod.tree_root, "checkout", "--quiet", "--detach", sha], timeout=900, env_extra=env)
    if rc != 0:
        return "checkout-falhou: " + err.strip()[:160]
    return ""


def listar_selftests(arvore):
    """Todo *.selftest.sh da árvore (relativo a ela, ordenado). Devolve ("ok", lista) | ("nao-sei", [])."""
    achados, erros = [], []
    # vazio → lista vazia (quem chama recusa: sem-testes); falhou/ilegível (uma pasta que não abre) → nao-sei: uma lista parcial NUNCA vale como "são esses"
    for raiz, _, arqs in os.walk(arvore, onerror=erros.append):
        for a in arqs:
            if a.endswith(".selftest.sh"):
                achados.append(os.path.relpath(os.path.join(raiz, a), arvore))
    if erros:
        return "nao-sei", []
    return "ok", sorted(achados)


def preparar_shim(cfg):
    """Grava <estado>/shim/mktemp (o mktemp que respeita o TMPDIR: ver MKTEMP_SHIM). Devolve ("ok", pasta) | ("falhou", motivo). A pasta mora FORA do scratch: o selftest lê e executa o shim, o
    sandbox não o deixa regravar. Gravado por rename, então um selftest que chame o mktemp naquele instante vê o de antes ou o novo, nunca um arquivo pela metade."""
    pasta = os.path.realpath(os.path.join(cfg.state, SHIM_PASTA))
    alvo = os.path.join(pasta, "mktemp")
    tmp = "%s.%d.tmp" % (alvo, os.getpid())
    # vazio (a pasta ainda não existe) → é criada; falhou/ilegível (sem permissão, disco cheio, o rename que não vale) → "falhou": a rodada diz shim-falhou e NADA roda, porque sem o mktemp certo
    # centenas de selftests reprovam por ambiente e a rodada sairia «completa» e vermelha
    try:
        os.makedirs(pasta, exist_ok=True)
        with open(tmp, "w", encoding="utf-8") as f:
            f.write(MKTEMP_SHIM.replace("__REAL__", cfg.mktemp_real))
        os.chmod(tmp, 0o755)
        os.replace(tmp, alvo)
    except OSError as e:
        tentar(os.remove, tmp)
        return "falhou", "shim: %s" % e
    return "ok", pasta


def arvore_ok(rod):
    """A árvore da rodada está de pé? O hq (o cwd de todo selftest) e o .git dela existem. Só dois stat: é chamada antes de cada disparo. Não diz nada sobre o CONTEÚDO (um arquivo apagado ou editado
    por um selftest não é achado aqui): é a checagem do estrago que parou a rodada de 12/12 e a de 15/12, o diretório inteiro sumido."""
    return os.path.isdir(rod.tree) and os.path.exists(os.path.join(rod.tree_root, ".git"))


def env_git_do_motor(cfg):
    """O ambiente do git da CURA: HOME e configuração global que são do MOTOR (<estado>/githome, vazia, fora do scratch), nunca os do scratch. Devolve (env, "") | (None, motivo).

    Por quê (revisão de segurança do ga-svly3kb.2.5.2): o scratch é o que os selftests GRAVAM, e o git da cura roda FORA do sandbox. Um `core.fsmonitor`, um filtro ou um `core.worktree` plantado no
    <scratch>/home/.gitconfig ou no .git/config da árvore velha (de propósito, ou por um `git config` descuidado dentro da árvore) executaria o que o selftest quisesse, fora do Seatbelt, ou
    escreveria fora do scratch. Antes da cura o motor só rodava git sem sandbox sobre o scratch ANTES de qualquer selftest começar. `GIT_CONFIG_GLOBAL=/dev/null` cobre também o git que ignora o HOME."""
    home = os.path.join(cfg.state, "githome")
    # vazio → a pasta é criada; falhou/ilegível (sem permissão, disco cheio) → (None, motivo): a cura NÃO roda git com o HOME do scratch no lugar
    try:
        os.makedirs(home, exist_ok=True)
    except OSError as e:
        return None, "cura-falhou: githome: %s" % e
    env = env_git(home, cfg.state)
    env["GIT_CONFIG_GLOBAL"] = os.devnull
    return env, ""


def curar_arvore(cfg, rod):
    """A árvore da rodada sumiu (um selftest a apagou): monta uma árvore NOVA a partir da cópia persistente e passa a usá-la, em <scratch>/tree.N. Devolve "" ou o motivo. O caso de 12/12 e 15/12 era
    o hq inteiro sumido com o .git de pé. A velha fica onde está até a limpeza do fim da rodada. Nunca mais de MAX_CURAS por rodada.

    Nada é feito sobre a velha, de propósito: nem git (o .git dela é escrito pelos selftests: ver env_git_do_motor), nem chmod ou rmtree (com outros selftests ainda rodando, um deles poderia trocar
    uma pasta por um elo entre o teste e a troca de permissão e fazê-la valer fora do scratch). O git da cura lê só a cópia persistente, que o sandbox não deixa gravar, e um HOME vazio do motor.

    A árvore nova é MONTADA numa pasta privada do motor (<estado>/curas/arvore-XXXX: mkdtemp, 0700, nome imprevisível, fora do scratch) e só depois RENOMEADA para <scratch>/tree.N. O caminho final é
    previsível e fica onde os selftests gravam: um deles ainda em voo poderia pré-criar tree.N como elo para uma pasta de fora, e o git da cura (sem sandbox) escreveria através dele. O rename não segue
    o elo: com um elo, um arquivo ou uma pasta cheia no lugar ele FALHA (a cura falha, e o próximo disparo tenta o N seguinte), e sobre uma pasta vazia plantada ele a substitui."""
    # vazio → n/a (um contador); falhou/ilegível → n/a: o teto é de tentativas, e uma cura que falhou também conta, para um disco que não deixa gravar não virar laço
    if rod.curas >= MAX_CURAS:
        return "limite-de-curas"
    rod.curas += 1
    env, motivo = env_git_do_motor(cfg)
    if env is None:
        return motivo
    # vazio → a pasta das curas é criada; falhou/ilegível (sem permissão, disco cheio) → o motivo, e nada é montado
    try:
        os.makedirs(os.path.join(cfg.state, CURAS_PASTA), exist_ok=True)
        privado = tempfile.mkdtemp(prefix="arvore-", dir=os.path.join(cfg.state, CURAS_PASTA))
    except OSError as e:
        return "cura-falhou: curas: %s" % e
    destino = os.path.join(rod.scratch, "tree.%d" % rod.curas)
    velha = (rod.tree_root, rod.tree)
    rod.tree_root, rod.tree = privado, os.path.join(privado, rod.subdir)   # montar_arvore trabalha em rod.tree_root: aponta para a pasta privada enquanto monta
    motivo = montar_arvore(cfg, rod, rod.sha, env)
    if not motivo and not arvore_ok(rod):
        motivo = "cura-falhou: a árvore refeita não tem o hq"
    if not motivo:
        try:
            os.rename(privado, destino)
        except OSError as e:
            motivo = "cura-falhou: não consegui pôr a árvore nova no scratch: %s" % e
    if motivo:
        rod.tree_root, rod.tree = velha   # a nova não serviu: tudo continua como estava, e o próximo disparo tenta de novo (se ainda houver curas)
        shutil.rmtree(privado, ignore_errors=True)   # a pasta privada é do motor: nenhum selftest a alcança, então apagá-la não corre risco de elo
        return motivo
    rod.tree_root, rod.tree = destino, os.path.join(destino, rod.subdir)
    return ""


def vigiar_arvore(cfg, rod, rodando, recentes):
    """Antes de cada disparo: a árvore está de pé? Devolve True se está (ou se a cura a refez) e False se sumiu e NÃO consegui refazê-la, ou se a rodada não tem ponta para curar. Quem chama é que
    decide o que fazer com o False: executar não dispara o selftest (vai para `falhas`, e a rodada fica incompleta) quando a rodada tem ponta; sem ela, dispara como antes.
    Quando acha a árvore sumida anota quem estava por perto: os que rodam agora e os que terminaram desde a última olhada (o que apagou pode já ter saído), e o stderr diz."""
    if arvore_ok(rod):
        return True
    if not rod.sha:   # rodada sem ponta (um teste do motor que chama executar direto): nada a repor
        return False
    por_perto = [t.rel for t in rodando] + list(recentes)
    for rel in por_perto:
        rod.suspeitos[rel] = rod.suspeitos.get(rel, 0) + 1
    sys.stderr.write("hq-selftests-64: a árvore da rodada sumiu (%s): monto uma árvore nova. Por perto: %s\n" % (rod.tree, ", ".join(por_perto) or "ninguém que eu saiba"))
    motivo = curar_arvore(cfg, rod)
    if motivo:
        rod.cura_erro = motivo
        sys.stderr.write("hq-selftests-64: não consegui refazer a árvore: %s\n" % motivo)
        return False
    rod.curas_ok += 1
    return True


def ambiente_do_selftest(rod, tmpdir):
    """O ambiente que o selftest vê: `env -i` mais isto. Nada da cidade nem do pai (tokens, GC_*, BEADS_*); HOME e TMPDIR dentro do scratch; identidade git fixa; o mktemp que respeita o TMPDIR
    na frente do PATH (MKTEMP_SHIM)."""
    pares = ["PATH=" + (rod.shim + ":" if rod.shim else "") + PATH_DO_SELFTEST, "HOME=" + rod.home, "TMPDIR=" + tmpdir, "LANG=en_US.UTF-8", "SHELL=/bin/bash", "TERM=dumb",
             "PYTHONDONTWRITEBYTECODE=1", "CI=1", "NO_COLOR=1", "GIT_CONFIG_NOSYSTEM=1",
             "GIT_AUTHOR_NAME=gt", "GIT_AUTHOR_EMAIL=gt@no", "GIT_COMMITTER_NAME=gt", "GIT_COMMITTER_EMAIL=gt@no"]
    # vazio → sem USER/LOGNAME (a variável some, nunca vira ""); falhou → n/a (só lê o ambiente)
    usuario = os.environ.get("USER") or os.environ.get("LOGNAME") or ""
    if usuario:
        pares += ["USER=" + usuario, "LOGNAME=" + usuario]
    return pares


def limites_do_filho(teto_mb):
    """Roda no filho entre o fork e o exec (o motor tem um só fio, então é seguro): teto de tamanho por arquivo e nenhum core dump. Os limites descem junto com o exec.

    O teto nunca passa do limite duro que o motor herdou (subir o limite duro é proibido: o setrlimit falharia e NENHUM selftest dispararia); sem limite duro, vale o pedido."""
    teto = teto_mb * 1024 * 1024
    _, duro = resource.getrlimit(resource.RLIMIT_FSIZE)
    if duro != resource.RLIM_INFINITY and duro < teto:
        teto = duro
    resource.setrlimit(resource.RLIMIT_FSIZE, (teto, teto))
    resource.setrlimit(resource.RLIMIT_CORE, (0, 0))


class Tarefa:
    def __init__(self, rel, slot):
        self.rel, self.slot = rel, slot
        self.popen = None
        self.pgid = 0
        self.t_ini = self.t_fim = 0.0
        self.prazo = 0.0
        self.term_em = 0.0
        self.estourou = False
        self.checar_em = 0.0
        self.rc = 0
        self.leak = None   # None = nada vazou · int = quantos processos ficaram · "?" = não deu para ler
        self.log = ""
        self.memoria = False   # morta por passar do teto de memória
        self.matar = False     # a rodada parou (sinal ou disco): o grupo inteiro vai junto e isso não é vazamento


def prefixo_prio(cfg):
    """O comando que põe um selftest em baixa prioridade. fundo: `taskpolicy -b`, o do 64 (com o 64 a ~60% de CPU de madrugada a rodada fez ~245 de ~700 em 5 h, com 4 jobs e com 10: a vazão não
    sobe com o paralelismo, o que é compatível com o fundo ficar restrito aos núcleos de eficiência; hipótese, não medida). nice: `nice -n 10`, o do 16 (ocioso à noite): usa todos os núcleos
    e cede quando outra coisa pede. Um ou outro, nunca os dois."""
    return [cfg.taskpolicy, "-b"] if cfg.prio == "fundo" else [cfg.nice, "-n", "10"]


def iniciar(cfg, rod, rel):
    """Dispara UM selftest: sob a baixa prioridade da rodada (prefixo_prio), ambiente limpo e o perfil do Seatbelt, no grupo de processos próprio. None = não consegui disparar."""
    rod.slot += 1
    t = Tarefa(rel, rod.slot)
    tmpdir = os.path.join(rod.tmp, str(t.slot))
    nome = rel.replace("/", "_")
    try:
        falha = os.environ.get("HQ64_FALHA_DISPARO")   # só o selftest: o disparo do selftest cujo caminho contém isto falha como um fork recusado (EAGAIN) falharia
        if falha and falha in rel:
            raise OSError(errno.EAGAIN, "disparo recusado (simulado pelo selftest)")
        os.makedirs(tmpdir)
        cmd = prefixo_prio(cfg) + [ENV_BIN, "-i"] + ambiente_do_selftest(rod, tmpdir) + [cfg.sandbox_exec, "-p", rod.profile, rod.bash, rel]
        t.log = os.path.join(rod.out, "%s.%d.log" % (nome, t.slot))
        with open(t.log, "wb") as log:
            t.popen = subprocess.Popen(cmd, cwd=rod.tree, stdin=subprocess.DEVNULL, stdout=log, stderr=subprocess.STDOUT, start_new_session=True,
                                       preexec_fn=lambda: limites_do_filho(cfg.fsize_mb))
    except (OSError, subprocess.SubprocessError) as e:
        sys.stderr.write("hq-selftests-64: não consegui disparar %s: %s\n" % (rel, e))
        return None
    t.pgid = t.popen.pid   # start_new_session: o filho é o líder do grupo e da sessão
    t.t_ini = time.monotonic()
    t.prazo = t.t_ini + rod.per_test_s
    return t


def prefixo_roda(cfg, rod):
    """A sonda do prefixo INTEIRO: a baixa prioridade, env -i, sandbox-exec com o perfil desta rodada e o bash dos selftests executam um `exit 0`? Devolve (True, "") ou (False, motivo).

    A sonda do sandbox prova que o perfil prende; esta prova que o COMANDO de cada selftest roda. Sem ela, um prefixo quebrado (um taskpolicy que recusa o -b sob o launchd, um perfil que o
    sandbox-exec não aceita) faria os ~660 selftests saírem todos com o mesmo rc, e a rodada seria registrada como completa com 660 vermelhos."""
    tmpdir = os.path.join(rod.tmp, "sonda")
    try:
        os.makedirs(tmpdir)
        cmd = prefixo_prio(cfg) + [ENV_BIN, "-i"] + ambiente_do_selftest(rod, tmpdir) + [cfg.sandbox_exec, "-p", rod.profile, rod.bash, "-c", "exit 0"]
        r = subprocess.run(cmd, cwd=rod.tree, stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, timeout=120)
    except (OSError, subprocess.SubprocessError) as e:
        return False, "sonda-do-prefixo:%s" % type(e).__name__
    if r.returncode != 0:
        return False, "prefixo-rc-%d" % r.returncode
    # A sonda do mktemp (ga-svly3kb.2.5.2): o MESMO comando completo, com o que ~600 selftests do hq fazem, `mktemp -d` sem caminho. Tem de dar uma pasta que existe DENTRO do TMPDIR do scratch (a
    # única que o Seatbelt deixa gravar): no macOS o /usr/bin/mktemp cria em /var/folders e o sandbox nega. O script sai 1 para qualquer coisa que não seja uma pasta dentro do TMPDIR (mktemp que falha,
    # saída vazia, pasta em outro lugar): rc ≠ 0 → mktemp-rc-N e nada roda. Sem ela os selftests reprovam por ambiente, e o que seguia com a pasta vazia podia apagar a árvore.
    script = 'd="$(mktemp -d)" && [ -d "$d" ] && case "$d" in "$TMPDIR"/*) rmdir "$d" && exit 0 ;; esac; exit 1'
    try:
        cmd = prefixo_prio(cfg) + [ENV_BIN, "-i"] + ambiente_do_selftest(rod, tmpdir) + [cfg.sandbox_exec, "-p", rod.profile, rod.bash, "-c", script]
        r = subprocess.run(cmd, cwd=rod.tree, stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, timeout=120)
    except (OSError, subprocess.SubprocessError) as e:
        return False, "mktemp-sonda:%s" % type(e).__name__
    return (True, "") if r.returncode == 0 else (False, "mktemp-rc-%d" % r.returncode)


def sinal_no_grupo(pgid, sig):
    if pgid <= 1:   # o 0 é o grupo de QUEM CHAMA (o próprio motor e o wrapper) e o 1 vira kill(-1), todo processo que o usuário pode sinalizar (medido no Linux do nó com o sinal 0); um negativo não é grupo (EINVAL)
        return
    tentar(os.killpg, pgid, sig)   # o grupo já acabou (ESRCH) ou não é mais nosso: não há o que sinalizar


def contar_grupo(pgid):
    """Quantos processos vivem no grupo. vazio → 0; falhou/ilegível (ps que não roda, rc ≠ 0 ou saída sem nenhuma linha numérica) → None (não sei), nunca 0."""
    try:
        r = subprocess.run(["ps", "-axo", "pgid="], capture_output=True, text=True, errors="replace", timeout=30)
    except (OSError, subprocess.SubprocessError):
        return None
    if r.returncode != 0:
        return None
    nums = [int(l) for l in (x.strip() for x in r.stdout.splitlines()) if l.isdigit()]
    if not nums:
        return None   # há sempre ao menos o próprio ps: sem nenhuma linha numérica a leitura não valeu
    return sum(1 for n in nums if n == pgid)


def classificar(rc, estourou):
    """O veredito de um selftest pelo rc de `bash <x>.selftest.sh` (o do item do nó): 0 passou · 97 ambiente · 124/137 prazo · outro reprovou."""
    if estourou or rc in (124, 137):
        return "timeout"
    if rc == 0:
        return "pass"
    if rc == 97:
        return "ambiente"
    return "fail"


def fechar(cfg, rod, t):
    """O selftest acabou e a janela de graça passou: olha o que ficou vivo no grupo dele, mata, limpa o TMPDIR e devolve o resultado."""
    if t.estourou or t.matar or t.memoria:
        sinal_no_grupo(t.pgid, signal.SIGKILL)   # estourou o prazo, foi morta pela rodada ou pelo teto de memória: o grupo inteiro vai junto, e isso não é vazamento
    else:
        n = contar_grupo(t.pgid)
        if n is None:
            t.leak = "?"   # ps ilegível: não sei quem está no grupo, então NÃO mato (estado inerte) e registro que não li
        elif n > 0:
            t.leak = n
            sinal_no_grupo(t.pgid, signal.SIGKILL)
    shutil.rmtree(os.path.join(rod.tmp, str(t.slot)), ignore_errors=True)
    rc = t.rc if t.rc >= 0 else 128 - t.rc   # morto por sinal: 128 + o número do sinal, como o shell
    if t.estourou:
        rc = 124
    kind = "memoria" if t.memoria else classificar(rc, t.estourou)
    return {"rc": rc, "secs": int(round(t.t_fim - t.t_ini)), "kind": kind, "leak": t.leak, "log": t.log}


def executar(cfg, rod, lista, jobs, fim_rodada):
    """Roda a lista com até `jobs` selftests ao mesmo tempo. Devolve (resultados por selftest, não iniciados, os que não consegui disparar).

    Um só fio: sem threads, o preexec_fn é seguro e o estado é só deste laço. Depois de `fim_rodada` nada novo começa; quem está rodando segue até o prazo dele.
    """
    pend, rodando, checar, res, falhas = list(lista), [], [], {}, []
    recentes = []   # os selftests que terminaram desde a última vez que olhei a árvore: se ela sumiu, quem a apagou pode estar entre eles (vigiar_arvore)
    parando = 0.0
    while rodando or checar or (pend and time.monotonic() < fim_rodada and not _PARAR[0] and not rod.abortar):
        agora = time.monotonic()
        if (_PARAR[0] or rod.abortar) and not parando:   # sinal ou disco: ninguém novo começa e os que rodam recebem TERM; o KILL vem depois da graça
            parando = agora
            for t in rodando:
                t.matar = True
                sinal_no_grupo(t.pgid, signal.SIGTERM)
        elif parando and agora >= parando + GRACA_PARADA_S:
            for t in rodando:
                sinal_no_grupo(t.pgid, signal.SIGKILL)
        if rodando and agora >= rod.proxima_amostra and not parando:
            rod.proxima_amostra = agora + cfg.amostra_s
            amostrar(cfg, rod, rodando)
        while pend and len(rodando) < jobs and agora < fim_rodada and not _PARAR[0] and not rod.abortar:
            # a árvore de pé antes de CADA disparo (ga-svly3kb.2.5.2): um selftest que a apagou deixava todo o resto da fila sem disparar (487 em 12/12, 512 em 15/12). de pé → segue; sumiu e refeita → segue;
            # sumiu e não consegui refazer → o selftest NÃO é disparado (vai para `falhas`) e a rodada fica incompleta, nunca verde. O retorno de vigiar_arvore é o que decide: deixar o Popen falhar
            # só cobre o hq sumido (o cwd não existe); com o hq de pé e só o .git da raiz sumido o selftest rodaria numa árvore sem git e a rodada podia fechar completa (ga-km5kon6)
            de_pe = vigiar_arvore(cfg, rod, rodando, recentes)
            if de_pe:
                del recentes[:]
            rel = pend.pop(0)
            # sem ponta (rod.sha vazio: um teste do motor que chama executar direto) vigiar_arvore devolve False sem ter tentado cura nenhuma e o disparo segue como sempre foi; com ponta, False é uma cura que FALHOU
            if not de_pe and rod.sha:
                falhas.append(rel)
                continue
            t = iniciar(cfg, rod, rel)
            if t is None:
                falhas.append(rel)
            else:
                rodando.append(t)
        for t in list(rodando):
            rc = t.popen.poll()
            if rc is None:
                if agora >= t.prazo and not t.term_em:
                    sinal_no_grupo(t.pgid, signal.SIGTERM)
                    t.term_em, t.estourou = agora, True
                elif t.term_em and agora >= t.term_em + GRACA_KILL_S:
                    sinal_no_grupo(t.pgid, signal.SIGKILL)
                continue
            rodando.remove(t)
            recentes.append(t.rel)
            del recentes[:-20]   # só os últimos 20: o que importa é quem estava por perto, e uma rodada de 800 não guarda 800 nomes
            t.rc, t.t_fim = rc, agora
            t.checar_em = agora if (t.estourou or t.matar or t.memoria) else agora + cfg.graca_s
            checar.append(t)
        for t in list(checar):
            if agora >= t.checar_em:
                checar.remove(t)
                res[t.rel] = fechar(cfg, rod, t)
        time.sleep(PASSO_S)
    return res, pend, falhas


def livre_mb(cfg):
    """Espaço livre (MB) do volume do estado. ("tem", mb) | ("nao-sei", None): leitura que falha ou vem torta NUNCA vale "livre". HQ64_DF_MB_FILE (só o selftest) troca a leitura por um arquivo."""
    ficticio = os.environ.get("HQ64_DF_MB_FILE")
    if ficticio:
        est, txt = ler_arquivo(ficticio)
        if est == "tem" and re.fullmatch(r"[0-9]{1,12}", txt.strip()):
            return "tem", int(txt.strip())
        return "nao-sei", None
    try:
        return "tem", shutil.disk_usage(cfg.state).free // (1024 * 1024)
    except OSError:
        return "nao-sei", None


def rss_por_grupo():
    """KB de RSS somados por grupo de processos: {pgid: kb}. vazio → {} (nenhum processo, impossível: há sempre o próprio ps); falhou/ilegível (ps que não roda, rc ≠ 0 ou nenhuma
    linha com 3 inteiros) → None (não sei), nunca um dicionário de zeros."""
    try:
        r = subprocess.run(["ps", "-axo", "pid=,pgid=,rss="], capture_output=True, text=True, errors="replace", timeout=30)
    except (OSError, subprocess.SubprocessError):
        return None
    if r.returncode != 0:
        return None
    por = {}
    achou = False
    for linha in r.stdout.splitlines():
        campos = linha.split()
        if len(campos) == 3 and all(c.isdigit() for c in campos):
            achou = True
            por[int(campos[1])] = por.get(int(campos[1]), 0) + int(campos[2])
    return por if achou else None


def amostrar(cfg, rod, rodando):
    """Uma amostra do disco e da memória. Disco abaixo do piso aborta a rodada; a soma do RSS dos selftests acima do teto mata o grupo MAIOR (vira `memoria`). Leitura que falha
    só conta (df_ilegivel, rss_cego): não sei nunca para a rodada nem mata ninguém."""
    est, mb = livre_mb(cfg)
    if est == "nao-sei":
        rod.df_ilegivel += 1
    elif mb < cfg.disco_piso_mb:
        rod.abortar = "disco-baixo"
        return
    por = rss_por_grupo()
    if por is None:
        rod.rss_cego += 1
        return
    meu = {t.pgid: por.get(t.pgid, 0) for t in rodando}
    total_mb = sum(meu.values()) // 1024
    if rod.pico_mb is None or total_mb > rod.pico_mb:
        rod.pico_mb = total_mb
    if total_mb > cfg.rss_teto_mb and rodando:
        culpado = max(rodando, key=lambda t: meu[t.pgid])
        culpado.memoria = True
        sinal_no_grupo(culpado.pgid, signal.SIGKILL)


def parada(cfg, rod, pull, sha):
    """Depois de cada fase de execução: se a rodada recebeu TERM/INT ou decidiu abortar (disco), o desfecho já é esse e vale o rc dele; senão None. Nada da fase parada é gravado."""
    if _PARAR[0]:
        sys.stderr.write("hq-selftests-64: recebi o sinal %d: parei, matei os grupos e apaguei o scratch\n" % _PARAR[0])
        return emitir(cfg, "interrompido", 128 + _PARAR[0], pull=pull, main=sha[:9])
    if rod.abortar:
        sys.stderr.write("hq-selftests-64: abortada: %s\n" % rod.abortar)
        return emitir(cfg, rod.abortar, 3, pull=pull, main=sha[:9], piso_mb=cfg.disco_piso_mb)
    return None


def carga():
    """A média de carga de 1 min como texto ("3.83"). vazio → n/a; falhou/ilegível (o SO não responde) → None, nunca "0.00"."""
    try:
        return "%.2f" % os.getloadavg()[0]
    except (OSError, AttributeError):
        return None


def estrago_da_arvore(rod):
    """Os campos do resumo sobre a árvore que um selftest apagou (ga-svly3kb.2.5.2): quantas vezes o motor a refez e quem estava por perto (os 10 que mais vezes). arvore_cura_erro só aparece
    quando uma cura FALHOU: a árvore ficou sumida e o resto da fila não disparou."""
    d = {"arvore_curada": rod.curas_ok, "arvore_suspeitos": dict(sorted(rod.suspeitos.items(), key=lambda kv: (-kv[1], kv[0]))[:10])}
    if rod.cura_erro:
        d["arvore_cura_erro"] = rod.cura_erro[:160]
    return d


def diagnostico(cfg, rod, res, carga0, clone_s, nao_iniciados, falhas, por_que):
    """O que o resumo de uma rodada que NÃO completou diz sobre o porquê (ga-svly3kb.2.5.2: antes trazia só feitos e nao_disparados, e não dava para saber se foi a janela, a lentidão, a memória ou
    o disco). Os campos que a rodada completa também tem têm o MESMO nome e o mesmo sentido: secs, secs_tests, load1_start/end, peak_rss_mb, rss_cego, df_ilegivel, clone_s, jobs, pass/fail/timeout/
    memoria/ambiente (contagens dos que já tiveram veredito). `por_que`: janela (a janela fechou com selftest por começar) · disparo (não consegui disparar) · janela+disparo (os dois) · reteste ·
    sem-resultado (faltou resultado sem pendente nem disparo que falhou: não devia acontecer). `lentos`: os 8 que mais
    levaram, rel:segundos. `primeiro_pendente`: onde a fila parou (sem durations a ordem é a alfabética, e uma rodada que nunca completa repete sempre o mesmo começo da lista)."""
    contagem = {}
    for r in res.values():
        contagem[r["kind"]] = contagem.get(r["kind"], 0) + 1
    lentos = sorted(res.items(), key=lambda kv: (-kv[1]["secs"], kv[0]))[:8]
    d = {"jobs": cfg.jobs, "janela_s": cfg.budget_s, "per_test_s": cfg.per_test_s, "clone_s": clone_s, "secs": int(time.time() - cfg.t0), "secs_tests": sum(r["secs"] for r in res.values()),
         "load1_start": carga0, "load1_end": carga(), "peak_rss_mb": rod.pico_mb, "rss_cego": rod.rss_cego, "df_ilegivel": rod.df_ilegivel, "por_que": por_que,
         "pendentes": len(nao_iniciados), "primeiro_pendente": nao_iniciados[0] if nao_iniciados else None, "lentos": ["%s:%d" % (rel, r["secs"]) for rel, r in lentos]}
    for k in ("pass", "fail", "timeout", "memoria", "ambiente"):
        d[k] = contagem.get(k, 0)
    d.update(estrago_da_arvore(rod))
    return d


def cmd_run(args):
    cfg = Config(args)
    try:
        cfg.numeros()
    except ValueError as e:
        sys.stderr.write("hq-selftests-64: configuração recusada: %s\n" % e)
        return emitir(cfg, "config-invalida", 2, motivo=str(e))
    # vazio ou "/" ou que não é pasta → home-ilegivel: sem o home real não há como negar a leitura das pastas do TCC, e varrer uma delas abre o pedido de permissão do macOS
    if not (cfg.home.startswith("/") and cfg.home != "/" and os.path.isdir(cfg.home) and os.access(cfg.home, os.X_OK)) or perfil("/x", cfg.home) is None:
        sys.stderr.write("hq-selftests-64: HOME ausente, '/' ou ilegível: sem ele o sandbox não protege as pastas do TCC; nada foi feito\n")
        return emitir(cfg, "home-ilegivel", 3)
    estado, _trava = adquirir_lock(cfg.state)   # _trava é o fd do flock: fica vivo até o fim da função e é a trava da rodada inteira
    if estado == "ocupado":
        sys.stderr.write("hq-selftests-64: outra rodada segura a trava; esta saiu sem fazer nada\n")
        return emitir(cfg, "ocupado", 4)
    if estado != "tem":
        sys.stderr.write("hq-selftests-64: não consegui a trava em %s; nada foi feito\n" % cfg.state)
        return emitir(cfg, "trava-ilegivel", 3)
    cfg.com_lock = True
    signal.signal(signal.SIGTERM, _pedido_de_parar)
    signal.signal(signal.SIGINT, _pedido_de_parar)
    if not executavel(cfg.sandbox_exec):
        sys.stderr.write("hq-selftests-64: sem sandbox-exec executável (%s): nada roda sem sandbox\n" % cfg.sandbox_exec)
        return emitir(cfg, "sem-sandbox", 3)
    prio_bin = prefixo_prio(cfg)[0]
    if not executavel(prio_bin):
        sys.stderr.write("hq-selftests-64: sem %s executável (%s): a baixa prioridade é requisito, nada roda sem ela\n" % ("taskpolicy" if cfg.prio == "fundo" else "nice", prio_bin))
        return emitir(cfg, "sem-taskpolicy" if cfg.prio == "fundo" else "sem-nice", 3)
    base = os.path.join(cfg.state, "scratch")
    try:
        os.makedirs(base, exist_ok=True)
    except OSError as e:
        sys.stderr.write("hq-selftests-64: não criei %s: %s\n" % (base, e))
        return emitir(cfg, "scratch-ilegivel", 3)
    varrer_sobras(base)
    # a sobra de uma cura que o motor não terminou (kill -9 no meio da montagem): a pasta é PRIVADA do motor e a trava está na mão, então ninguém a usa. vazio → n/a; falhou/ilegível → fica no disco
    # (é só espaço, e a próxima rodada tenta de novo)
    shutil.rmtree(os.path.join(cfg.state, CURAS_PASTA), ignore_errors=True)
    # vazio → n/a (sempre há um número ou não-sei); falhou/ilegível (não li o disco) → disco-ilegivel: na partida, sem leitura, a rodada recusa como o heavy-guard (rc 76); abaixo do piso → disco-baixo
    est_df, livre = livre_mb(cfg)
    if est_df != "tem":
        sys.stderr.write("hq-selftests-64: não consegui ler o espaço livre em disco: nada foi feito\n")
        return emitir(cfg, "disco-ilegivel", 3)
    if livre < cfg.disco_piso_mb:
        sys.stderr.write("hq-selftests-64: %d MB livres, abaixo do piso de %d MB: nada foi feito\n" % (livre, cfg.disco_piso_mb))
        return emitir(cfg, "disco-baixo", 3, livre_mb=livre, piso_mb=cfg.disco_piso_mb)
    prende, motivo = sandbox_prende(cfg, base)
    if not prende:
        sys.stderr.write("hq-selftests-64: o sandbox NÃO prende aqui (%s): nada roda\n" % motivo)
        return emitir(cfg, "sandbox-nao-prende", 3, motivo=motivo)
    # vazio → sem bash no PATH do selftest (sem-bash); falhou → n/a (só procura no PATH). HQ64_BASH (só o selftest) troca o bash a usar.
    bash = os.environ.get("HQ64_BASH") or shutil.which("bash", path=PATH_DO_SELFTEST)
    if not bash or not executavel(bash):
        sys.stderr.write("hq-selftests-64: não achei um bash executável (%s)\n" % (bash or PATH_DO_SELFTEST))
        return emitir(cfg, "sem-bash", 3)
    repo, why = achar_repo(cfg)
    if repo is None:
        sys.stderr.write("hq-selftests-64: não achei o repositório (%s)\n" % why)
        return emitir(cfg, "repo-ilegivel", 3)
    # o fetch falhar NÃO é motivo para parar: código velho não é código errado; o resumo diz pull=falhou
    rc, err, tentativas = puxar(cfg, repo)
    pull = "ok" if rc == 0 else "falhou"
    if pull == "falhou":
        sys.stderr.write("hq-selftests-64: git fetch falhou (rc %d, %d tentativa(s)): sigo com o origin/main que o clone já tem: %s\n" % (rc, tentativas, err[:160]))
        cfg.extra_fixo.update(pull_rc=rc, pull_erro=err[:160], pull_tentativas=tentativas)
    elif tentativas > 1:
        cfg.extra_fixo.update(pull_tentativas=tentativas)   # passou na 2ª ou 3ª: a rodada diz que a 1ª falhou
    est, sha = resolver_sha(cfg, repo, cfg.sha_arg or "")
    if est != "ok":
        sys.stderr.write("hq-selftests-64: não achei a ponta a testar (%s)\n" % est)
        return emitir(cfg, {"ausente": "sha-ausente" if cfg.sha_arg else "sem-main", "git-falhou": "git-falhou"}[est], 3, pull=pull)
    fixado = cfg.sha_arg is not None
    # vazio (nunca houve rodada completa) → roda; falhou/ilegível (arquivo que não abre ou que não tem o sha inteiro) → roda também: ler_arquivo devolve "" e "" nunca é igual a um
    # sha de 40 caracteres; o pior caso é repetir uma rodada, nunca pular uma
    _, ultima = ler_arquivo(os.path.join(cfg.state, "last"))
    if not fixado and not cfg.forcar and ultima.strip() == sha:
        return emitir(cfg, "sem-novidade", 0, main=sha[:9], pull=pull)
    rod = Rodada(cfg, base)
    try:
        if not criar_scratch(rod):
            return emitir(cfg, "scratch-ilegivel", 3, pull=pull, main=sha[:9])
        rod.profile = perfil(rod.scratch, cfg.home)
        if rod.profile is None:
            sys.stderr.write("hq-selftests-64: o caminho do scratch não serve para o perfil: %s\n" % rod.scratch)
            return emitir(cfg, "scratch-ilegivel", 3, pull=pull, main=sha[:9])
        rod.bash = bash
        # o mktemp que respeita o TMPDIR (MKTEMP_SHIM): vazio → n/a (o motor o grava); falhou/ilegível → shim-falhou (rc 3) e nada roda
        est_shim, shim = preparar_shim(cfg)
        if est_shim != "ok":
            sys.stderr.write("hq-selftests-64: não consegui montar o mktemp dos selftests (%s): nada roda\n" % shim)
            return emitir(cfg, "shim-falhou", 3, pull=pull, main=sha[:9], motivo=shim[:160])
        rod.shim = shim
        t_clone = time.monotonic()
        motivo = clonar(cfg, repo, rod, sha)
        clone_s = int(time.monotonic() - t_clone)
        if motivo:
            sys.stderr.write("hq-selftests-64: %s\n" % motivo)
            return emitir(cfg, motivo.split(":")[0], 3, pull=pull, main=sha[:9], clone_s=clone_s)
        rod.sha = sha   # só agora a árvore existe: a cura (curar_arvore) a repõe nesta ponta
        if not os.path.isdir(os.path.join(rod.tree, "scripts")):
            sys.stderr.write("hq-selftests-64: a árvore não tem scripts/ em %s\n" % rod.tree)
            return emitir(cfg, "arvore-sem-scripts", 3, pull=pull, main=sha[:9])
        est, lista = listar_selftests(rod.tree)
        if est != "ok":
            sys.stderr.write("hq-selftests-64: não consegui listar os selftests de %s\n" % rod.tree)
            return emitir(cfg, "listagem-falhou", 3, pull=pull, main=sha[:9])
        if not lista:
            sys.stderr.write("hq-selftests-64: nenhum selftest para rodar\n")
            return emitir(cfg, "sem-testes", 3, pull=pull, main=sha[:9])
        roda, motivo = prefixo_roda(cfg, rod)
        if not roda:
            sys.stderr.write("hq-selftests-64: o comando de um selftest não executa aqui (%s): nada roda\n" % motivo)
            return emitir(cfg, "mktemp-nao-funciona" if motivo.startswith("mktemp") else "prefixo-nao-roda", 3, pull=pull, main=sha[:9], motivo=motivo)
        # vazio ou ilegível (sem durations ainda, ou que não abre) → a ordem alfabética; o que importa é só empacotar melhor os núcleos
        _, durs = ler_arquivo(os.path.join(cfg.state, "durations"))
        # o parcial (ga-aftv2ps): vazio (nunca houve rodada incompleta desde a última completa) → n/a; falhou/ilegível (existe e não abre) → a ordem segue sem ele, o stderr diz, e ele NÃO é
        # reescrito (o que não consegui ler não é sobrescrito); nunca barra a rodada: o parcial é só a ordem
        est_parcial, txt_parcial = ler_arquivo(os.path.join(cfg.state, PARCIAL))
        if est_parcial == "nao-sei":
            sys.stderr.write("hq-selftests-64: não abri %s: a ordem segue sem ele e ele não é reescrito nesta rodada\n" % PARCIAL)
        parcial = ler_parcial(txt_parcial)
        ordem = ordem_por_duracao(lista, durs, parcial)
        carga0 = carga()
        t_exec = time.monotonic()
        res1, nao_iniciados, falhas = executar(cfg, rod, ordem, cfg.jobs, t_exec + cfg.budget_s)
        rc = parada(cfg, rod, pull, sha)
        if rc is not None:
            return rc
        # a rodada acabou sozinha (janela fechada ou todos rodaram; a que levou TERM ou parou pelo disco saiu acima, com selftest morto no meio): guarda o que mediu para a ordem da próxima noite. Rodada com
        # --sha não mexe em estado (ela não é a linha do tempo da noite). Falhou → só o stderr diz: a rodada e o desfecho seguem como estão
        if not fixado and est_parcial != "nao-sei":
            erro = gravar_parcial(cfg, lista, res1, parcial)
            if erro:
                sys.stderr.write("hq-selftests-64: não gravei %s (%s): a próxima noite não herda a ordem desta\n" % (PARCIAL, erro))
        if nao_iniciados or falhas or len(res1) != len(lista):
            sys.stderr.write("hq-selftests-64: incompleto: %d de %d resultados\n" % (len(res1), len(lista)))
            # vazio → «sem-resultado» (faltou resultado sem pendente nem falha de disparo: não devia acontecer, e o resumo o diz); nunca um «janela» inventado
            por_que = "+".join(p for p, c in (("janela", nao_iniciados), ("disparo", falhas)) if c) or "sem-resultado"
            return emitir(cfg, "incompleto", 3, pull=pull, main=sha[:9], total=len(lista), feitos=len(res1), nao_disparados=len(falhas),
                          **diagnostico(cfg, rod, res1, carga0, clone_s, nao_iniciados, falhas, por_que))
        # quem reprovou roda UMA vez de novo, com metade do paralelismo: CPU disputada reprova por prazo de teste, e passar na 2ª é flaky, não reprovada. O reteste respeita a MESMA janela da rodada:
        # depois dela nenhum selftest novo começa (o que está rodando termina no prazo dele)
        refazer = [r for r in lista if res1[r]["kind"] == "fail"]
        res2, nao_refeitos, falhas2 = executar(cfg, rod, refazer, max(1, (cfg.jobs + 1) // 2), t_exec + cfg.budget_s)
        rc = parada(cfg, rod, pull, sha)   # um TERM (ou o disco) no meio do reteste também para tudo: reteste pela metade nunca vira linha de base
        if rc is not None:
            return rc
        # vazio → todo reprovado foi refeito; falhou (a janela fechou antes do reteste dele, ou o disparo falhou) → incompleto: sem reteste não se sabe se é flaky, e ele NUNCA entra na linha de base
        # como «reprovou duas vezes»
        sem_reteste = nao_refeitos + falhas2
        if sem_reteste:
            sys.stderr.write("hq-selftests-64: incompleto: %d reprovado(s) sem reteste (a janela fechou ou o disparo falhou)\n" % len(sem_reteste))
            return emitir(cfg, "incompleto", 3, pull=pull, main=sha[:9], total=len(lista), feitos=len(res1), nao_disparados=len(falhas2), reteste_pendentes=len(sem_reteste), reteste_nomes=sem_reteste[:10],
                          **diagnostico(cfg, rod, res1, carga0, clone_s, nao_refeitos, falhas2, "reteste"))
        kinds = {}
        for rel in lista:
            k = res1[rel]["kind"]
            if k == "fail" and rel in res2 and res2[rel]["kind"] == "pass":
                k = "flaky"
            kinds[rel] = k
        nomes = {k: [r for r in lista if kinds[r] == k] for k in ("pass", "ambiente", "timeout", "fail", "flaky", "memoria")}
        vazou = [(r, res1[r]["leak"]) for r in lista if res1[r]["leak"] is not None]
        leaked = None if any(n == "?" for _, n in vazou) else len(vazou)
        leak_names = ["%s:%s" % (r, n) for r, n in sorted(vazou, key=lambda x: -(x[1] if isinstance(x[1], int) else 0))][:8]
        # a linha de base: vazio (sem failed ainda) → "primeira"; falhou/ilegível (existe e não abre) → "indisponivel" e a linha de base NÃO anda sem comparação confiável;
        # uma rodada com --sha não se compara com a linha de base (é de outra ponta): "fixada"
        est_prev, prev = ler_arquivo(os.path.join(cfg.state, "failed"))
        if fixado:
            compare, novas = "fixada", []
        elif est_prev == "tem":
            compare, novas = "ok", sorted(set(nomes["fail"]) - set(l for l in prev.splitlines() if l.strip()))
        elif est_prev == "nao-tem":
            compare, novas = "primeira", []
        else:
            compare, novas = "indisponivel", []
        campos = dict(main=sha[:9], sha=sha, pull=pull, clone_s=clone_s, jobs=cfg.jobs, total=len(lista), skipped_mac=0, fixado=fixado, compare=compare, new_fail_n=len(novas),
                      new_fail=novas[:15], fail_names=nomes["fail"][:25], flaky_names=nomes["flaky"][:10], timeout_names=nomes["timeout"][:10],
                      secs=int(time.time() - cfg.t0), secs_tests=sum(res1[r]["secs"] for r in lista), load1_start=carga0, load1_end=carga(),
                      leaked=leaked, leak_names=leak_names, **{"pass": len(nomes["pass"])}, fail=len(nomes["fail"]), flaky=len(nomes["flaky"]),
                      ambiente=len(nomes["ambiente"]), timeout=len(nomes["timeout"]), memoria=len(nomes["memoria"]), memoria_names=nomes["memoria"][:10],
                      peak_rss_mb=rod.pico_mb, rss_cego=rod.rss_cego, df_ilegivel=rod.df_ilegivel, **estrago_da_arvore(rod))
        resumo = montar_resumo(cfg, "completo", campos)
        trocas, erro = preparar_estado(cfg, res1, res2, kinds, lista, resumo, fixado, compare != "indisponivel")
        if erro:
            sys.stderr.write("hq-selftests-64: não gravei o estado (%s): nada foi trocado\n" % erro)
            return emitir(cfg, "gravacao-falhou", 3, erro=erro[:160], **campos)
        rc = emitir(cfg, "completo", 0, **campos)
        if rc != 0:
            for tmp, _ in trocas:
                tentar(os.remove, tmp)
            return rc
        erro = trocar_estado(trocas)
        if erro:
            sys.stderr.write("hq-selftests-64: a troca do estado falhou (%s): a ponta é a última, a rodada não conta como feita\n" % erro)
            # a linha «completo» já saiu (e está no histórico) antes da troca: esta é o desfecho de verdade e a ÚLTIMA do .out, a que o wrapper lê para o assunto do mail
            return emitir(cfg, "troca-falhou", 3, erro=erro[:160], **campos)
        if compare == "indisponivel":
            sys.stderr.write("hq-selftests-64: compare=indisponivel: o failed da rodada anterior não abre, new_fail é desconhecido e só o failed NÃO foi reescrito (durations e last andaram)\n")
        if not fixado:
            tentar(os.remove, os.path.join(cfg.state, PARCIAL))   # a rodada completa gravou o durations (a linha de base), que vale mais que o parcial; sem o arquivo, nada a apagar
        podar_rodadas(cfg.state)
        return 0
    finally:
        remover_scratch(rod)


def ler_tabela_divergencias(caminho):
    """A tabela de explicações (selftest TAB lado TAB motivo; # comenta). Devolve ("ok", {(selftest, lado): motivo}) | ("torta", {}) | ("nao-sei", {}).

    vazio (arquivo ausente ou sem linhas) → ("ok", {}): nada explicado, e isso vale; falhou/ilegível (existe e não abre) → nao-sei; linha que não tem 3 campos, lado que não existe ou
    motivo em branco → torta: uma tabela torta não explica NADA (ela recusa a comparação inteira, nunca é lida pela metade).
    """
    est, txt = ler_arquivo(caminho)
    if est == "nao-tem":
        return "ok", {}
    if est == "nao-sei":
        return "nao-sei", {}
    tab = {}
    for linha in txt.splitlines():
        if not linha.strip() or linha.lstrip().startswith("#"):
            continue
        campos = linha.split("\t")
        if len(campos) != 3 or campos[1] not in LADOS or not campos[0].strip() or not campos[2].strip():
            return "torta", {}
        tab[(campos[0].strip(), campos[1])] = campos[2].strip()
    return "ok", tab


def ler_referencia(pasta):
    """Os três arquivos que o nó guarda da última rodada completa. Devolve ("ok", sha, falhos, duracoes) | ("incompleta", "", set(), {}).

    Cada arquivo em três estados: ausente, ilegível ou torto (last que não é sha de 40, durations com segundos que não são número, ou vazio) → incompleta, a comparação inteira recusa.
    failed VAZIO é legítimo (a rodada do nó pode não ter reprovado ninguém); durations vazio não é (uma rodada completa tem selftests).
    """
    ruim = ("incompleta", "", set(), {})
    est, last = ler_arquivo(os.path.join(pasta, "last"))
    if est != "tem" or not SHA40.fullmatch(last.strip()):
        return ruim
    est, failed = ler_arquivo(os.path.join(pasta, "failed"))
    if est != "tem":
        return ruim
    est, durs = ler_arquivo(os.path.join(pasta, "durations"))
    if est != "tem":
        return ruim
    falhos = set(l.strip() for l in failed.splitlines() if l.strip())
    dur = {}
    for linha in durs.splitlines():
        if not linha.strip():
            continue
        k, tab, v = linha.partition("\t")
        if not tab or not k.strip() or not v.strip().isdigit():
            return ruim
        dur[k.strip()] = int(v.strip())
    if not dur:
        return ruim
    return "ok", last.strip(), falhos, dur


def ler_rodada(state, pedido):
    """Uma rodada guardada em rounds/<id>/. Devolve ("ok", id, resumo, {selftest: (rc, secs, veredito)}) | (motivo, "", {}, {}).

    pedido "ultima" = a mais nova que COMPLETOU. Rodada sem pasta ou sem id válido → rodada-ausente; pasta sem summary.json legível, que não completou ou com results.tsv torto → rodada-incompleta.
    """
    raiz = os.path.join(state, "rounds")
    if pedido == "ultima":
        try:
            ids = sorted((n for n in os.listdir(raiz) if os.path.isdir(os.path.join(raiz, n))), reverse=True)
        except OSError:
            ids = []
        for n in ids:
            r = ler_rodada(state, n)
            if r[0] == "ok":
                return r
        return "rodada-ausente", "", {}, {}
    if not re.fullmatch(r"[0-9A-Za-z._-]+", pedido or "") or not os.path.isdir(os.path.join(raiz, pedido)):
        return "rodada-ausente", "", {}, {}
    est, txt = ler_arquivo(os.path.join(raiz, pedido, "summary.json"))
    try:
        resumo = json.loads(txt) if est == "tem" else None
    except ValueError:
        resumo = None
    if not isinstance(resumo, dict) or resumo.get("result") != "completo" or not SHA40.fullmatch(str(resumo.get("sha", ""))):
        return "rodada-incompleta", "", {}, {}
    est, txt = ler_arquivo(os.path.join(raiz, pedido, "results.tsv"))
    if est != "tem":
        return "rodada-incompleta", "", {}, {}
    res = {}
    for linha in txt.splitlines():
        c = linha.split("\t")
        if len(c) != 4 or not c[1].lstrip("-").isdigit() or not c[2].isdigit() or c[3] not in VEREDITOS:
            return "rodada-incompleta", "", {}, {}
        res[c[0]] = (int(c[1]), int(c[2]), c[3])
    if not res:
        return "rodada-incompleta", "", {}, {}
    return "ok", pedido, resumo, res


def cmd_compara(args):
    cfg = Config(args)

    def nao_sei(motivo, **extra):
        sys.stdout.write("compara: NAO-SEI (%s): não dá para comparar, e isso NÃO quer dizer que sejam iguais\n" % motivo)
        sys.stdout.write("COMPARA: " + json.dumps(dict({"veredito": "NAO-SEI", "motivo": motivo}, **extra)) + "\n")
        return 3

    est, rid, resumo, res = ler_rodada(cfg.state, args.rodada or "ultima")
    if est != "ok":
        return nao_sei(est)
    sha = resumo["sha"]
    if args.ref:
        pasta, padrao = args.ref, False
    else:
        pasta, padrao = os.path.join(cfg.state, "referencia", sha), True
    if padrao and not os.path.isdir(pasta):
        return nao_sei("sem-referencia-para-este-sha", rodada=rid, sha=sha)
    est, ref_sha, falhos, dur = ler_referencia(pasta)
    if est != "ok":
        return nao_sei("ref-incompleta", rodada=rid, sha=sha)
    if ref_sha != sha:
        return nao_sei("sha-diferente", rodada=rid, sha=sha, ref_sha=ref_sha)
    est, tabela = ler_tabela_divergencias(args.divergencias or os.path.join(os.path.dirname(os.path.abspath(__file__)), "hq-selftests-64.divergencias.tsv"))
    if est != "ok":
        return nao_sei("tabela-torta" if est == "torta" else "tabela-ilegivel", rodada=rid, sha=sha)
    cat = {k: [] for k in ("igual", "ambos", "so_no_64", "so_no_no", "sem_referencia", "inconclusivo_64", "inconclusivo_no", "sumiu")}
    for rel in sorted(res):
        veredito = res[rel][2]
        if rel not in dur:
            cat["sem_referencia"].append(rel)   # o nó não rodou (lista só-macOS): sem referência, não é divergência
            continue
        no_vermelho = rel in falhos
        no_prazo = dur[rel] >= PRAZO_NO_S and not no_vermelho   # o nó rodou até o prazo e não deu veredito
        v64_vermelho = veredito == "fail"
        v64_inconclusivo = veredito in ("timeout", "ambiente", "memoria")
        # o 64 que não soube (prazo, ambiente, memória) NUNCA é «igual», seja qual for o lado do nó (verde, vermelho ou sem veredito): só «igual» quem tem veredito dos dois lados e o mesmo
        if v64_inconclusivo:
            cat["inconclusivo_64"].append(rel)
        elif no_vermelho and v64_vermelho:
            cat["ambos"].append(rel)
        elif v64_vermelho and no_prazo:
            cat["inconclusivo_no"].append(rel)
        elif v64_vermelho:
            cat["so_no_64"].append(rel)
        elif no_vermelho:
            cat["so_no_no"].append(rel)
        elif no_prazo:
            cat["sem_referencia"].append(rel)   # o nó não deu veredito (estourou o prazo) e o 64 passou: não há veredito do nó para igualar
        else:
            cat["igual"].append(rel)
    cat["sumiu"] = sorted(r for r in dur if r not in res)
    divergencias = [(r, "so_no_64") for r in cat["so_no_64"]] + [(r, "so_no_no") for r in cat["so_no_no"]] + [(r, "sumiu") for r in cat["sumiu"]]
    explicadas = [d for d in divergencias if d in tabela]
    inexplicadas = [d for d in divergencias if d not in tabela]
    comparaveis = len(res) - len(cat["sem_referencia"])
    # o veredito nunca diz «igual» enquanto sobrar um selftest que um dos lados não soube julgar: divergência sem explicação manda (rc 1), depois o inconclusivo (rc 3, como o NAO-SEI: não dá
    # para afirmar «igual»), e só sem os dois é IGUAL-AO-NO (rc 0)
    if inexplicadas:
        veredito, rc = "DIVERGE", 1
    elif cat["inconclusivo_64"] or cat["inconclusivo_no"]:
        veredito, rc = "INCONCLUSIVO", 3
    else:
        veredito, rc = "IGUAL-AO-NO", 0
    saida = {"veredito": veredito, "rodada": rid, "sha": sha, "ref_sha": ref_sha, "comparaveis": comparaveis, "explicadas": len(explicadas), "inexplicadas": len(inexplicadas),
             "secs_no": sum(dur[r] for r in res if r in dur), "secs_64": sum(res[r][1] for r in res if r in dur)}
    for k, v in cat.items():
        saida[k] = len(v)
        saida[k + "_names"] = v[:60]
    sys.stdout.write("compara: rodada %s (ponta %s) contra a referência do nó (ponta %s)\n" % (rid, sha[:9], ref_sha[:9]))
    sys.stdout.write("  comparáveis %d · iguais %d · vermelhos nos dois %d · SÓ NO 64 %d · SÓ NO NÓ %d · sumiram %d\n" % (comparaveis, len(cat["igual"]), len(cat["ambos"]), len(cat["so_no_64"]), len(cat["so_no_no"]), len(cat["sumiu"])))
    sys.stdout.write("  sem referência (o nó pulou ou não deu veredito) %d · inconclusivos: no 64 %d, no nó %d · divergências: %d explicadas, %d SEM explicação\n" % (len(cat["sem_referencia"]), len(cat["inconclusivo_64"]), len(cat["inconclusivo_no"]), len(explicadas), len(inexplicadas)))
    for rel, lado in inexplicadas:
        sys.stdout.write("    SEM EXPLICAÇÃO (%s): %s\n" % (lado, rel))
    for rel in cat["inconclusivo_64"]:
        sys.stdout.write("    INCONCLUSIVO no 64 (%s): %s\n" % (res[rel][2], rel))
    for rel in cat["inconclusivo_no"]:
        sys.stdout.write("    INCONCLUSIVO no nó (estourou o prazo): %s\n" % rel)
    sys.stdout.write("veredito: %s\n" % veredito)
    sys.stdout.write("COMPARA: " + json.dumps(saida) + "\n")
    return rc


REMOTO = ('cd "$HOME/gt-remote/ballast" && echo @@LAST1 && cat hq-selftests.last && echo @@FAILED && cat hq-selftests.failed && echo @@DURATIONS && cat hq-selftests.durations'
          ' && echo @@LAST2 && cat hq-selftests.last && echo @@FIM')


def cmd_referencia(args):
    """Traz do nó os três arquivos da última rodada completa, numa leitura consistente (o last é lido antes e depois dos outros dois), para <estado>/referencia/<sha>/."""
    cfg = Config(args)
    # vazio (sem a bandeira) → nó desligado, rc 99, o ssh nem é chamado; falhou/ilegível (a bandeira existe e não dá para ler) → rc 3, nunca "ligado"
    try:
        os.stat(os.path.join(cfg.city, ".gc", "hetzner-node.on"))
    except FileNotFoundError:
        sys.stderr.write("hq-selftests-64: o nó está desligado (falta %s/.gc/hetzner-node.on): nada foi feito\n" % cfg.city)
        return 99
    except OSError as e:
        sys.stderr.write("hq-selftests-64: não consegui ler a bandeira do nó: %s\n" % e)
        return 3
    ssh = os.environ.get("HQ64_SSH") or "ssh"
    host = os.environ.get("HQ64_NODE_HOST") or "hetzner-teste"
    try:
        r = subprocess.run([ssh, "-o", "BatchMode=yes", "-o", "ConnectTimeout=10", "-o", "ServerAliveInterval=15", "-o", "ServerAliveCountMax=3", host, REMOTO],
                           stdin=subprocess.DEVNULL, capture_output=True, text=True, errors="replace", timeout=300)
    except (OSError, subprocess.SubprocessError) as e:
        sys.stderr.write("hq-selftests-64: o ssh não rodou: %s\n" % e)
        return 98
    if r.returncode == 255:
        sys.stderr.write("hq-selftests-64: ssh não conectou (%s): nada foi gravado\n" % host)
        return 98
    # a resposta tem de trazer os 5 marcadores na ordem e o @@FIM por último: uma resposta cortada (um cat que falhou no nó) nunca vale como leitura
    partes, atual, ordem = {}, None, []
    for linha in r.stdout.splitlines():
        if linha in ("@@LAST1", "@@FAILED", "@@DURATIONS", "@@LAST2", "@@FIM"):
            atual = linha
            ordem.append(linha)
            partes[atual] = []
        elif atual:
            partes[atual].append(linha)
    if r.returncode != 0 or ordem != ["@@LAST1", "@@FAILED", "@@DURATIONS", "@@LAST2", "@@FIM"]:
        sys.stderr.write("hq-selftests-64: a leitura do nó veio incompleta (rc %d): %s\n" % (r.returncode, r.stderr.strip()[:160]))
        return 3
    l1, l2 = "".join(partes["@@LAST1"]).strip(), "".join(partes["@@LAST2"]).strip()
    if l1 != l2:
        sys.stderr.write("hq-selftests-64: o nó trocou de rodada no meio da leitura (%s → %s): repita\n" % (l1[:9], l2[:9]))
        return 3
    failed = "".join(l + "\n" for l in partes["@@FAILED"] if l.strip())
    durs = "".join(l + "\n" for l in partes["@@DURATIONS"] if l.strip())
    tmp = os.path.join(cfg.state, "referencia", ".tmp-%d" % os.getpid())
    destino = os.path.join(cfg.state, "referencia", l1)
    try:
        os.makedirs(tmp)
        for nome, texto in (("last", l1 + "\n"), ("failed", failed), ("durations", durs)):
            with open(os.path.join(tmp, nome), "w", encoding="utf-8") as f:
                f.write(texto)
        est, sha, falhos, dur = ler_referencia(tmp)   # o que gravei tem de passar na MESMA leitura que o compara faz
        if est != "ok" or sha != l1:
            sys.stderr.write("hq-selftests-64: o que o nó devolveu não é uma referência válida (last, failed e durations): nada foi gravado\n")
            return 3
        shutil.rmtree(destino, ignore_errors=True)
        os.rename(tmp, destino)
    except OSError as e:
        sys.stderr.write("hq-selftests-64: não gravei a referência: %s\n" % e)
        return 3
    finally:
        shutil.rmtree(tmp, ignore_errors=True)
    sys.stdout.write("referencia: ponta %s do nó: %d selftests, %d reprovados -> %s\n" % (l1[:9], len(dur), len(falhos), destino))
    return 0


def cmd_perfil(args):
    p = perfil(args.scratch, args.home)
    if p is None:
        return 1
    sys.stdout.write(p)
    return 0


def cmd_semear(args):
    """Semeia (ou atualiza) a cópia persistente SEM rodar selftest: serve para fazer a cópia inteira de dia, para que a primeira noite já seja só o delta. Imprime UMA linha HQ64-CACHE.
    rc 0 pronta · 3 não consegui (a linha diz por quê) · 4 outra rodada segura a trava."""
    cfg = Config(args)
    estado, _trava = adquirir_lock(cfg.state)
    if estado == "ocupado":
        sys.stderr.write("hq-selftests-64: outra rodada (ou semeadura) segura a trava; esta saiu sem fazer nada\n")
        return 4
    if estado != "tem":
        sys.stderr.write("hq-selftests-64: não consegui a trava em %s; nada foi feito\n" % cfg.state)
        return 3
    # vazio → n/a; falhou/ilegível (não li o disco) ou abaixo do piso → recusa: a cópia inteira não começa sem saber que cabe
    est_df, livre = livre_mb(cfg)
    if est_df != "tem" or livre < DISCO_PISO_MB:
        sys.stderr.write("hq-selftests-64: disco ilegível ou abaixo do piso de %d MB: nada foi feito\n" % DISCO_PISO_MB)
        return 3
    repo, why = achar_repo(cfg)
    if repo is None:
        sys.stderr.write("hq-selftests-64: não achei o repositório (%s)\n" % why)
        return 3
    rc, _, err = git(cfg, ["-C", repo, "fetch", "--quiet", "origin", "main"], timeout=300)
    if rc != 0:
        sys.stderr.write("hq-selftests-64: git fetch falhou (rc %d): sigo com o origin/main que o clone já tem: %s\n" % (rc, err.strip()[:160]))
    est, sha = resolver_sha(cfg, repo, "")
    if est != "ok":
        sys.stderr.write("hq-selftests-64: não achei a ponta (%s)\n" % est)
        return 3
    home = os.path.join(cfg.state, "git-home")
    try:
        os.makedirs(home, exist_ok=True)
    except OSError as e:
        sys.stderr.write("hq-selftests-64: não criei %s: %s\n" % (home, e))
        return 3
    t0 = time.monotonic()
    motivo = preparar_cache(cfg, repo, sha, env_git(home, cfg.state), refazer=bool(getattr(args, "refazer", False)))
    d = {"result": "cache-pronto" if not motivo else motivo.split(":")[0], "sha": sha, "secs": int(time.monotonic() - t0)}
    if motivo:
        d["motivo"] = motivo[:200]
    sys.stdout.write("HQ64-CACHE: " + json.dumps(d) + "\n")
    return 0 if not motivo else 3


def main(argv):
    ap = argparse.ArgumentParser(prog="hq-selftests-64.py")
    sub = ap.add_subparsers(dest="cmd")
    sp = sub.add_parser("perfil", help="imprime o perfil do Seatbelt (recusa com status 1 e nada impresso)")
    sp.add_argument("scratch")
    sp.add_argument("home", nargs="?", default="")
    sp.set_defaults(fn=cmd_perfil)
    sp = sub.add_parser("run", help="uma rodada: todos os *.selftest.sh do hq, sob o Seatbelt, em baixa prioridade")
    sp.add_argument("--jobs")
    sp.add_argument("--budget-s", dest="budget_s")
    sp.add_argument("--per-test-s", dest="per_test_s")
    sp.add_argument("--sha", help="testa ESTA ponta (7 a 40 hexadecimais) em vez do origin/main; não move a linha de base")
    sp.add_argument("--forcar", action="store_true", help="roda mesmo que a ponta seja a da última rodada completa")
    sp.set_defaults(fn=cmd_run)
    sp = sub.add_parser("semear", help="semeia ou atualiza a cópia persistente do repositório, sem rodar selftest (rc 0 pronta · 3 não consegui · 4 trava ocupada)")
    sp.add_argument("--refazer", action="store_true", help="apaga a cópia persistente e semeia de novo")
    sp.set_defaults(fn=cmd_semear)
    sp = sub.add_parser("compara", help="compara uma rodada do 64 com a referência do nó (rc 0 igual · 1 diverge · 3 inconclusivo ou NAO-SEI)")
    sp.add_argument("--rodada", help="o id da rodada (rounds/<id>/); padrão: a última que completou")
    sp.add_argument("--ref", help="a pasta da referência (last, failed, durations); padrão: <estado>/referencia/<sha da rodada>")
    sp.add_argument("--divergencias", help="a tabela de divergências explicadas (selftest TAB lado TAB motivo); padrão: hq-selftests-64.divergencias.tsv ao lado do motor")
    sp.set_defaults(fn=cmd_compara)
    sp = sub.add_parser("referencia", help="traz do nó a referência da última rodada completa (rc 0 · 3 não consegui · 98 ssh fora · 99 nó desligado)")
    sp.set_defaults(fn=cmd_referencia)
    args = ap.parse_args(argv)
    if not getattr(args, "fn", None):
        ap.print_usage(sys.stderr)
        return 2
    return args.fn(args)


if __name__ == "__main__":
    try:
        sys.exit(main(sys.argv[1:]))
    except Exception as e:  # nunca um Traceback solto: o apport do Ubuntu gasta 20 s de CPU nele e no mini o log fica ilegível
        sys.stderr.write("hq-selftests-64: %s: %s\n" % (type(e).__name__, e))
        sys.exit(3)
