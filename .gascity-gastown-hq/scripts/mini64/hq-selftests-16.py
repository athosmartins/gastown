#!/usr/bin/env python3
"""hq-selftests-16.py — a rodada dos *.selftest.sh do hq no MINI 16, disparada do mini 64 (ga-8om9rue). Runbook: docs/runbooks/mini64/09-f2-hq-selftests.md, «No mini 16».

Contents
  O que é · Por que um espelho completo · O que roda no 16 · Códigos de saída · As leituras

O QUE É: o 64 só dispara. O wrapper hq-selftests-64.sh chama este arquivo, no lugar do motor, quando existe a bandeira <cidade>/.gc/hq-selftests-mini16.on. Ele leva o motor (hq-selftests-64.py, o MESMO) ao 16 por
  ssh, lança a rodada lá em segundo plano (a conexão pode cair sem matar nada), consulta de minuto em minuto e traz o resumo e as linhas novas do histórico para o results.jsonl do 64.
  SUBCOMANDOS: run [--sha SHA] [--forcar] [--jobs N] [--budget-s S] [--per-test-s S] (os do motor) · coletar (só traz as linhas do histórico que faltam, de uma rodada cuja conexão caiu).
POR QUE UM ESPELHO COMPLETO: o clone do gascity que o mini16-install.py mantém no 16 (repo.git) é PARCIAL (blob:none) e o git hermético do motor (sem credencial, sem rede) não busca o que falta (medido no git 2.43:
  o fetch da cópia aborta com «could not fetch ... from promisor remote» e o checkout sai sem os arquivos). O espelho é um repositório completo SÓ da main, em ~/gt-remote/hq-selftests/mirror.git, criado com a
  URL que está no clone do instalador (a mesma credencial do git do host) e posto em dia TODA noite pelo preparo (3 tentativas; falhou = 16-preparo-falhou, passo 76: nunca uma rodada calada sobre a main velha) e de novo pelo fetch do motor.
O QUE RODA NO 16: o motor com HQ64_HOST=mini16, HQ64_PRIORIDADE=nice (todos os núcleos, cede aos outros), estado em ~/gt-remote/hq-selftests/state, janela de 6 h e teto de memória de 4096 MB (o 16 tem 16 GB; são PADRÕES:
  HQ_SELFTESTS_BUDGET_S, HQ_SELFTESTS_RSS_CEILING_MB e --budget-s, se definidos, os trocam SEM aviso; hoje o plist define HQ_SELFTESTS_JOBS e HQ_SELFTESTS_BUDGET_S=21600, igual ao padrão do 16); jobs, prazo por selftest e disco pelas mesmas variáveis do plist. No 64 só roda o ssh.
CÓDIGOS DE SAÍDA: os do motor (0 completa ou sem-novidade · 2 configuração · 3 não completou · 4 outra rodada segura a trava · 128+sinal) e 3 para o que é do orquestrador (resultado `16-...` na linha
  BALLAST-SUMMARY, com orquestrador:true). Nunca roda a rodada no 64 no lugar do 16: ssh fora é falha, não plano B. O TERM do launchd pede o TERM ao motor do 16. Se o motor ouviu e parou, o resumo é o dele (`interrompido`, rc 143: a
  prova de que chegou); senão o do orquestrador (`interrompido` ou `16-prazo`) diz no campo `parar`: enviado · nada (não havia motor vivo) · nao-repassado (o 16 não ouviu: a rodada de lá segue até a janela dela acabar).
AS LEITURAS: toda leitura (arquivo local, ssh, saída do 16) tem TRÊS respostas — tem · não tem · não consegui saber — e a terceira nunca vira «vazio» nem «sumiu».
Python 3.9 de propósito: é o python3 do macOS, no 64 e no 16."""
from __future__ import annotations

import argparse
import hashlib
import json
import os
import re
import shlex
import signal
import subprocess
import sys
import time

HOST = "mini16"
SUMARIO = "BALLAST-SUMMARY: "
SSH_ALVO = "athos@mini-16.tail707232.ts.net"   # o do mini16-install.py (MINI16_SSH)
BUDGET_16_S, POR_TESTE_S, RSS_16_MB = 21600, 1200, 4096   # a janela do 16 (6 h: ele é ocioso à noite), o prazo por selftest do motor e o teto de memória (16 GB de RAM)
FOLGA_S = 7200            # além da janela e do prazo de um selftest: o clone, o reteste e a coleta
_PARAR = [0]              # 0 = seguir · senão o número do sinal (TERM ou INT) que mandou parar
_PARADO = [None]          # a melhor resposta do 16 aos pedidos de TERM no motor dele (do pior ao melhor: ORDEM_PARADO); None = ninguém pediu
ORDEM_PARADO = ("nao-repassado", "nada", "enviado")
ENVIA = 'mkdir -p "$HOME/gt-remote/hq-selftests/bin" && cat > "$HOME/gt-remote/hq-selftests/bin/hq-selftests-64.py.novo"'
CAB = ('set -u\nPATH="/opt/homebrew/bin:$HOME/.local/bin:$PATH"; export PATH\nR="$HOME/gt-remote/hq-selftests"; S="$R/state"; M="$R/mirror.git"; ID=@ID@\n')
# PREPARA: confere o motor que chegou (hash), publica, e deixa o espelho completo da main EM DIA, toda noite e com até 3 tentativas (o espelho só anda por aqui e pelo fetch do motor, que tolera a falha: sem isto um fetch que
# falha toda noite viraria rodada «completo» calada sobre a main velha). Os códigos de saída 70-76 dizem qual passo falhou; o 76 é o fetch que falhou nas 3 tentativas.
PREPARA = r'''for c in python3 git shasum; do command -v "$c" > /dev/null 2>&1 || { echo "FALTA $c"; exit 71; }; done
mkdir -p "$R/bin" "$S" || exit 70
[ "$(shasum -a 256 "$R/bin/hq-selftests-64.py.novo" | cut -d' ' -f1)" = @HASH@ ] || exit 72
mv -f "$R/bin/hq-selftests-64.py.novo" "$R/bin/hq-selftests-64.py" || exit 73
U=$(git -C "$HOME/gt-remote/git/gascity/repo.git" config --get remote.origin.url) && [ -n "$U" ] || { echo "sem o clone do instalador (mini16-install.py install --apply)"; exit 74; }
git init -q --bare "$M" && git -C "$M" config remote.origin.url "$U" && git -C "$M" config remote.origin.fetch '+refs/heads/main:refs/remotes/origin/main' && git -C "$M" config remote.origin.tagopt --no-tags || exit 75
t=0; until GIT_TERMINAL_PROMPT=0 git -C "$M" fetch -q --no-tags origin main; do t=$((t + 1)); [ "$t" -lt 3 ] || exit 76; sleep @PAUSA@; done
'''
# LANCA: o motor em segundo plano, com a saída em arquivos do 16 e o rc em run.<id>.rc. Lançar duas vezes a mesma rodada NÃO lança de novo: devolve o pid que já vive, ou o de uma rodada que já deixou o rc (o ssh que caiu no meio pode
# ser repetido, e uma saída rápida — sem-novidade, trava ocupada, configuração torta — já acabou quando a repetição chega: sem olhar o rc o motor rodaria de novo). Sem rc e sem pid vivo → lança. O `[ -f ]` não distingue «não existe»
# de «não consigo ver» e os dois lançam: a pasta de estado é nossa (o preparo a cria na mesma conexão e sai 70 se não puder).
LANCA = r'''P="$S/run.$ID.pid"
if [ -f "$S/run.$ID.rc" ] || { [ -s "$P" ] && kill -0 "$(cat "$P")" 2> /dev/null; }; then echo "LANCADO $(cat "$P" 2> /dev/null)"; exit 0; fi
find "$S" -maxdepth 1 -name 'run.*' -mtime +7 -delete 2> /dev/null
( sh -c 'echo $$ > "$1"; shift; exec "$@"' _ "$P" nohup env @ENV@ python3 "$R/bin/hq-selftests-64.py" @ARGS@ > "$S/run.$ID.out" 2> "$S/run.$ID.err" < /dev/null
  echo $? > "$S/run.$ID.rc.tmp" && mv "$S/run.$ID.rc.tmp" "$S/run.$ID.rc" ) > /dev/null 2>&1 < /dev/null &
i=0; while [ ! -s "$P" ] && [ "$i" -lt 50 ]; do sleep 0.1; i=$((i + 1)); done
[ -s "$P" ] || exit 81
echo "LANCADO $(cat "$P")"
'''
VIVO = 'ps -p "$p" -o command= 2> /dev/null | grep -q hq-selftests-64.py'
CONSULTA = ('if [ -f "$S/run.$ID.rc" ]; then echo "FIM $(cat "$S/run.$ID.rc")"\n'
            'elif p=$(cat "$S/run.$ID.pid" 2> /dev/null) && [ -n "$p" ] && ' + VIVO + '; then echo VIVO\nelse echo SUMIU; fi\n')
PARA = 'p=$(cat "$S/run.$ID.pid" 2> /dev/null) && [ -n "$p" ] && ' + VIVO + ' && kill -TERM "$p" && echo ENVIADO || echo NADA\n'
# COLETA: toda marca que vem depois de conteúdo do 16 (@@ERR, @@HIST, @@HIST-ILEGIVEL, @@FIM) leva um `echo` vazio antes: um .out, .err ou histórico que não termina em quebra de linha (o motor morto no meio de uma escrita)
# não cola a marca na última linha e não derruba a coleta de uma rodada que completou
COLETA = ('echo @@OUT; cat "$S/run.$ID.out" 2> /dev/null\necho; echo @@ERR; tail -c 600 "$S/run.$ID.err" 2> /dev/null\n'
          'echo; echo @@HIST; if [ -f "$S/results.jsonl" ]; then tail -n 200 "$S/results.jsonl" || { echo; echo @@HIST-ILEGIVEL; }; else echo @@SEM-HIST; fi\necho; echo @@FIM\n')


def limpar(texto):
    """O que vai para o resumo, o histórico e o mail: sem credencial embutida em URL e curto."""
    return re.sub(r"://[^/@\s]*@", "://***@", texto.strip())[-300:]


def inteiro(nome, valor, padrao):
    """vazio → o padrão; falhou/ilegível (não é um inteiro maior que zero de até 9 dígitos) → ValueError: configuração torta nunca vira o padrão calado."""
    if valor is None or valor == "":
        return padrao
    if not re.fullmatch(r"[1-9][0-9]{0,8}", str(valor)):
        raise ValueError("%s=%r não é um inteiro maior que zero de até 9 dígitos" % (nome, valor))
    return int(valor)


def propria(rid, resultado, saida, **extra):
    """O desfecho que é do orquestrador (o motor nem rodou, ou não deu para saber como acabou): a mesma linha BALLAST-SUMMARY que o motor imprime. Devolve o código de saída `saida`
    (o nome não é `rc` para o `rc=` do ssh poder entrar nos campos extras)."""
    d = {"result": resultado, "host": HOST, "orquestrador": True, "round": rid}
    d.update(extra)
    sys.stdout.write(SUMARIO + json.dumps(d) + "\n")
    sys.stdout.flush()
    return saida


def dormir(s):
    """Dorme em fatias de meio segundo: um TERM do launchd não espera a consulta seguinte."""
    fim = time.monotonic() + s
    while time.monotonic() < fim and not _PARAR[0]:
        time.sleep(min(0.5, max(0.0, fim - time.monotonic())))


class Cfg:
    def __init__(self):
        env = os.environ
        aqui = os.path.dirname(os.path.abspath(__file__))
        self.ssh = env.get("HQ16_SSH") or "ssh"
        self.alvo = env.get("MINI16_SSH") or SSH_ALVO
        self.motor = env.get("HQ16_MOTOR") or os.path.join(aqui, "hq-selftests-64.py")
        self.estado = env.get("HQ64_STATE") or os.path.join(env.get("GC_CITY_PATH") or os.path.dirname(os.path.dirname(aqui)), ".gc", "hq-selftests-mini64")
        self.prio = env.get("HQ16_PRIORIDADE") or "nice"
        self.sonda_s = float(env.get("HQ16_SONDA_S") or 60)        # de quanto em quanto tempo consulta o 16 (só o selftest troca)
        self.max_falhas = int(env.get("HQ16_MAX_FALHAS") or 60)    # consultas seguidas sem resposta do 16 até desistir (60 × 60 s = 1 h)
        self.espera_s = float(env.get("HQ16_ESPERA_S") or 20)      # entre as tentativas de um ssh que não falou com o 16


def rsh(cfg, cmd, entrada=b"", timeout=120, tentativas=1):
    """ssh para o 16 (BatchMode, sem multiplexação: cada consulta é uma conexão nova). Devolve (rc, stdout, stderr); rc 255 = não falei com o 16 (ssh caiu, recusou, estourou o prazo).
    Só o 255 repete: um rc de verdade é a resposta do comando remoto."""
    argv = [cfg.ssh, "-o", "BatchMode=yes", "-o", "ConnectTimeout=10", "-o", "ServerAliveInterval=15", "-o", "ServerAliveCountMax=4", cfg.alvo, cmd]
    for n in range(tentativas):
        try:
            r = subprocess.run(argv, input=entrada, capture_output=True, timeout=timeout)
            res = (r.returncode, r.stdout.decode(errors="replace"), r.stderr.decode(errors="replace"))
        except (OSError, subprocess.SubprocessError) as e:
            res = (255, "", "%s: %s" % (type(e).__name__, e))
        if res[0] != 255:
            break
        if n < tentativas - 1:
            dormir(cfg.espera_s)
    return res


def roteiro(corpo, rid, **v):
    """O texto que o `sh -s` do 16 lê: o cabeçalho, o corpo e as marcas @X@ trocadas por valores JÁ entre aspas (shlex.quote) ou fixos daqui."""
    t = CAB + corpo
    for k, x in dict(v, ID=shlex.quote(rid)).items():
        t = t.replace("@%s@" % k, x)
    return t.encode()


def consultar(cfg, rid):
    """Uma consulta ao 16. Devolve ("fim", rc) | ("vivo", None) | ("sumiu", None) | ("nao-sei", None): o que não for uma das três respostas (ssh que caiu, saída torta) é «não sei»."""
    rc, out, _ = rsh(cfg, "sh -s", roteiro(CONSULTA, rid), timeout=60)
    m = re.fullmatch(r"(FIM ([0-9]{1,3})|VIVO|SUMIU)", out.strip())
    if rc != 0 or not m:
        return "nao-sei", None
    return ("fim", int(m.group(2))) if m.group(2) else (m.group(1).lower(), None)


def parar(cfg, rid):
    """Pede ao 16 o TERM no motor da rodada e guarda a resposta em _PARADO (a melhor de todos os pedidos): "enviado" (o TERM foi entregue) · "nada" (o 16 respondeu que não há motor vivo: nada a parar) ·
    "nao-repassado" (o 16 não respondeu ou respondeu torto: o TERM NÃO chegou e a rodada de lá segue até a janela dela acabar). Devolve a resposta deste pedido."""
    rc, out, _ = rsh(cfg, "sh -s", roteiro(PARA, rid), timeout=30)
    # vazio (rc 0 sem texto) ou falhou/ilegível (ssh que não falou com o 16, rc ≠ 0, texto que não é ENVIADO nem NADA) → nao-repassado: sem a resposta do 16 não se sabe que o TERM chegou
    est = {"ENVIADO": "enviado", "NADA": "nada"}.get(out.strip() if rc == 0 else "", "nao-repassado")
    if _PARADO[0] is None or ORDEM_PARADO.index(est) > ORDEM_PARADO.index(_PARADO[0]):
        _PARADO[0] = est
    return est


def parado():
    """O que o resumo diz do pedido de parar: {"parar": <a melhor resposta do 16>} se alguém pediu, {} se não."""
    return {"parar": _PARADO[0]} if _PARADO[0] else {}


def esperar(cfg, rid, limite):
    """Consulta o 16 até o motor acabar. Devolve ("fim", rc) | ("sumiu", None) | ("sem-resposta", None) | ("prazo", None). SUMIU (nem rc nem processo) só vale na 2ª vez seguida: o rc é
    gravado um instante depois de o motor sair. Um TERM nosso pede o TERM ao motor do 16 (`parar`: o 16 pode não ter ouvido, e a resposta vai ao resumo), que tem 40 s para parar."""
    falhas = sumiu = consultas = 0
    parou, t0 = False, time.monotonic()
    while True:
        if _PARAR[0] and not parou:
            parou = True
            parar(cfg, rid)
            limite = min(limite, time.monotonic() + 40)
        if time.monotonic() > limite:
            return "prazo", None
        est, rc = consultar(cfg, rid)
        consultas += 1
        falhas = falhas + 1 if est == "nao-sei" else 0
        sumiu = sumiu + 1 if est == "sumiu" else 0
        if est == "fim":
            return est, rc
        if sumiu >= 2:
            return "sumiu", None
        if falhas >= cfg.max_falhas:
            return "sem-resposta", None
        if est == "vivo" and consultas % 30 == 0:   # o .err do launchd mostra de meia em meia hora que a rodada segue
            sys.stderr.write("hq-selftests-16: a rodada %s segue no 16 (%d min)\n" % (rid, (time.monotonic() - t0) // 60))
        if parou:
            time.sleep(min(1.0, cfg.sonda_s))   # o pedido de TERM ao 16 já foi feito (`parar`, que pode não ter chegado): o `dormir` voltaria na hora, e a consulta viraria laço sem pausa nos 40 s de espera
        else:
            dormir(min(5.0, cfg.sonda_s) if est == "sumiu" else cfg.sonda_s)


def runs_locais(caminho):
    """Os `run` que o results.jsonl do 64 já tem. vazio (o arquivo não existe) → conjunto vazio; falhou/ilegível (existe e não abre, ou bytes que não são UTF-8) → None: sem como conferir o que já
    está lá NÃO se acrescenta nada. Linha torta (JSON ruim, sem `run`) não é rodada conhecida e não derruba a leitura."""
    try:
        with open(caminho, encoding="utf-8") as f:
            texto = f.read()
    except FileNotFoundError:
        return set()
    except (OSError, UnicodeDecodeError):
        return None
    ids = set()
    for linha in texto.splitlines():
        try:
            ids.add(json.loads(linha)["run"])
        except (ValueError, KeyError, TypeError):
            pass
    return ids


def sincronizar(cfg, linhas):
    """Acrescenta ao results.jsonl do 64 as linhas do 16 cujo `run` ele ainda não tem (idempotente: repetir não duplica). Devolve (quantas entraram, aviso); aviso != "" = não gravei.
    `linhas` None = o 16 achou o histórico dele e não conseguiu lê-lo: é aviso, nunca «0 linhas novas» (a próxima noite traz a linha, que o `run` deduplica)."""
    if linhas is None:
        return 0, "o 16 não conseguiu ler o results.jsonl dele: nada foi acrescentado"
    caminho = os.path.join(cfg.estado, "results.jsonl")
    conhecidos = runs_locais(caminho)
    if conhecidos is None:
        return 0, "o results.jsonl do 64 (%s) não abre: nada foi acrescentado" % caminho
    novas = []
    for linha in linhas:
        try:
            d = json.loads(linha)
            run = d["run"]
        except (ValueError, KeyError, TypeError):
            continue   # linha torta do 16 não entra, e não derruba as outras
        if isinstance(run, str) and run not in conhecidos:
            novas.append(linha)
            conhecidos.add(run)
    if not novas:
        return 0, ""
    try:
        os.makedirs(cfg.estado, exist_ok=True)
        fd = os.open(caminho, os.O_WRONLY | os.O_APPEND | os.O_CREAT, 0o644)
        try:
            os.write(fd, ("\n".join(novas) + "\n").encode("utf-8"))
        finally:
            os.close(fd)
    except OSError as e:
        return 0, "não gravei o histórico do 16 em %s: %s" % (caminho, e)
    return len(novas), ""


def coletar_do_16(cfg, rid):
    """Lê do 16 a saída do motor, o fim do stderr e o fim do histórico. Devolve (out, err, linhas) | None quando não deu para ler (ssh caiu, resposta sem a marca final): None nunca vira «vazio».
    `linhas` é uma lista (vazia = o 16 ainda não tem histórico) ou None (@@HIST-ILEGIVEL: o arquivo existe e o `tail` falhou); o resumo do motor chega do mesmo jeito."""
    rc, txt, _ = rsh(cfg, "sh -s", roteiro(COLETA, rid), timeout=120, tentativas=3)
    partes, atual = {}, None
    for linha in txt.splitlines():
        if linha in ("@@OUT", "@@ERR", "@@HIST", "@@FIM"):
            atual = linha
            partes[atual] = []
        elif atual:
            partes[atual].append(linha)
    if rc != 0 or "@@FIM" not in partes or "@@HIST" not in partes:
        return None
    hist = None if "@@HIST-ILEGIVEL" in partes["@@HIST"] else [l for l in partes["@@HIST"] if l.strip() and not l.startswith("@@")]
    return "\n".join(partes.get("@@OUT", [])).rstrip("\n"), "\n".join(partes.get("@@ERR", [])), hist   # o rstrip tira a linha em branco que o `echo` antes da marca deixa no fim da saída (o 64 imprime a saída: a última linha é o resumo)


def trazer(cfg, rid, rc_motor):
    """O fim da rodada: traz o que o motor imprimiu e o histórico. Devolve o rc que este processo sai. A linha de resumo do motor sai como ele a imprimiu; sem ela, o resumo é nosso."""
    lido = coletar_do_16(cfg, rid)
    if lido is None:
        return propria(rid, "16-coleta-falhou", 3, rc_motor=rc_motor)
    out, err, hist = lido
    n, aviso = sincronizar(cfg, hist)
    sys.stderr.write("hq-selftests-16: %d linha(s) nova(s) do histórico do 16 no results.jsonl do 64%s\n" % (n, "; AVISO: " + aviso if aviso else ""))
    if SUMARIO in out:
        sys.stdout.write(out + "\n")
        sys.stdout.flush()
        return rc_motor if rc_motor is not None else 3
    return propria(rid, "16-motor-sem-resumo", rc_motor if rc_motor else 3, rc_motor=rc_motor, stderr=limpar(err))


def cmd_run(args):
    cfg = Cfg()
    rid = time.strftime("%Y%m%dT%H%M%SZ", time.gmtime()) + "-%d" % os.getpid()
    env = os.environ
    try:
        orcamento = inteiro("--budget-s/HQ_SELFTESTS_BUDGET_S", args.budget_s or env.get("HQ_SELFTESTS_BUDGET_S"), BUDGET_16_S)
        por_teste = inteiro("--per-test-s/HQ_SELFTEST_TIMEOUT", args.per_test_s or env.get("HQ_SELFTEST_TIMEOUT"), POR_TESTE_S)
    except ValueError as e:
        return propria(rid, "config-invalida", 2, motivo=str(e))
    # vazio (o motor com 0 bytes) ou falhou/ilegível (não abre) → 16-sem-motor: não há o que enviar, e nada é feito no 16
    try:
        with open(cfg.motor, "rb") as f:
            motor = f.read()
    except OSError as e:
        return propria(rid, "16-sem-motor", 3, motivo=str(e))
    if not motor:
        return propria(rid, "16-sem-motor", 3, motivo="o motor tem 0 bytes")
    signal.signal(signal.SIGTERM, lambda s, f: _PARAR.__setitem__(0, s))
    signal.signal(signal.SIGINT, lambda s, f: _PARAR.__setitem__(0, s))
    rc, out, err = rsh(cfg, ENVIA, motor, timeout=180, tentativas=3)
    if rc != 0:
        return propria(rid, "16-ssh-falhou" if rc == 255 else "16-envio-falhou", 3, rc=rc, motivo=limpar(err))
    rc, out, err = rsh(cfg, "sh -s", roteiro(PREPARA, rid, HASH=hashlib.sha256(motor).hexdigest(), PAUSA="%g" % cfg.espera_s), timeout=2400)   # a 1ª noite traz a história inteira da main: minutos
    if rc != 0:
        return propria(rid, "16-ssh-falhou" if rc == 255 else "16-preparo-falhou", 3, passo=rc, motivo=limpar(out + err))
    if _PARAR[0]:   # o TERM chegou durante o preparo (minutos, na 1ª noite): o motor nem chega a ser lançado
        return propria(rid, "interrompido", 128 + _PARAR[0])
    # o que o motor recebe: a rodada fixa daqui (estado, espelho, nome, prioridade, id) e o que o plist define (jobs, janela, prazo, disco); o 16 ganha só a janela de 6 h e o teto de memória
    ambiente = ['HQ64_STATE="$S"', 'HQ64_REPO="$M"', "HQ64_HOST=" + HOST, "HQ64_RUN_ID=" + shlex.quote(rid), "HQ64_PRIORIDADE=" + shlex.quote(cfg.prio)]
    for k, padrao in (("HQ_SELFTESTS_JOBS", ""), ("HQ_SELFTESTS_BUDGET_S", str(BUDGET_16_S)), ("HQ_SELFTEST_TIMEOUT", ""), ("HQ_SELFTESTS_RSS_CEILING_MB", str(RSS_16_MB)), ("DISK_PUSH_STOP_MB", "")):
        if env.get(k) or padrao:
            ambiente.append("%s=%s" % (k, shlex.quote(env.get(k) or padrao)))
    pedido = ["run"] + (["--sha", args.sha] if args.sha else []) + (["--forcar"] if args.forcar else []) + [x for k, v in (("--jobs", args.jobs), ("--budget-s", args.budget_s), ("--per-test-s", args.per_test_s)) if v for x in (k, v)]
    rc, out, err = rsh(cfg, "sh -s", roteiro(LANCA, rid, ENV=" ".join(ambiente), ARGS=" ".join(shlex.quote(a) for a in pedido)), timeout=90, tentativas=3)
    if rc != 0 or "LANCADO" not in out:
        return propria(rid, "16-ssh-falhou" if rc == 255 else "16-lancamento-falhou", 3, rc=rc, motivo=limpar(out + err))
    est, rc_motor = esperar(cfg, rid, time.monotonic() + orcamento + por_teste + FOLGA_S)
    if est == "fim":
        return trazer(cfg, rid, rc_motor)   # o rc do motor (um TERM nosso o fez sair 143 com a linha «interrompido»)
    if est == "prazo":
        parar(cfg, rid)   # estourou a folga: a rodada não fica de pé de dia (se o 16 não ouviu, o resumo diz parar=nao-repassado)
    parcial = coletar_do_16(cfg, rid)   # melhor esforço: o histórico do que o 16 já gravou entra mesmo sem rc
    if parcial is not None:
        sincronizar(cfg, parcial[2])
    if _PARAR[0]:
        return propria(rid, "interrompido", 128 + _PARAR[0], **parado())
    return propria(rid, {"sumiu": "16-motor-sumiu", "sem-resposta": "16-sem-resposta", "prazo": "16-prazo"}[est], 3, stderr=limpar(parcial[1]) if parcial else "", **parado())


def cmd_coletar(args):
    cfg = Cfg()
    lido = coletar_do_16(cfg, "nenhuma")
    if lido is None:
        sys.stderr.write("hq-selftests-16: não consegui ler o histórico do 16\n")
        return 3
    n, aviso = sincronizar(cfg, lido[2])
    sys.stdout.write("coletar: %d linha(s) nova(s)%s\n" % (n, "; AVISO: " + aviso if aviso else ""))
    return 3 if aviso else 0


def main(argv):
    ap = argparse.ArgumentParser(prog="hq-selftests-16.py")
    sub = ap.add_subparsers(dest="cmd")
    sp = sub.add_parser("run", help="uma rodada no mini 16 (os argumentos são os do motor)")
    sp.add_argument("--jobs")
    sp.add_argument("--budget-s", dest="budget_s")
    sp.add_argument("--per-test-s", dest="per_test_s")
    sp.add_argument("--sha")
    sp.add_argument("--forcar", action="store_true")
    sp.set_defaults(fn=cmd_run)
    sp = sub.add_parser("coletar", help="traz do 16 as linhas do histórico que o 64 ainda não tem")
    sp.set_defaults(fn=cmd_coletar)
    args = ap.parse_args(argv)
    if not getattr(args, "fn", None):
        ap.print_usage(sys.stderr)
        return 2
    return args.fn(args)


if __name__ == "__main__":
    try:
        sys.exit(main(sys.argv[1:]))
    except Exception as e:  # nunca um Traceback solto (o apport do Ubuntu gasta 20 s de CPU nele): o wrapper lê o rc e manda o mail
        sys.stderr.write("hq-selftests-16: %s: %s\n" % (type(e).__name__, e))
        sys.exit(3)
