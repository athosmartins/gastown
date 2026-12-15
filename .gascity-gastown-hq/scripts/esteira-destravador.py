#!/usr/bin/env python3
"""esteira-destravador.py — ga-hh035n2 (épico ga-etjnc38): o motor mecânico do destravador recorrente da esteira. O que o Mayor fez à mão em 12/12 (264 Travadas, 5 Aprovadas) roda sozinho: um dog, com o protocolo da formula mol-esteira-destravador, tria Travadas, Triagem e Sua vez e leva o que puder a Aprovadas. Este arquivo NÃO decide nada de bead (é o dog): cuida do que tem de ser mecânico — QUANDO uma rodada começa, que duas não se sobreponham, QUANTAS beads ela recebe e o antes/depois por coluna. Runbook: docs/runbooks/esteira-destravador.md.
  gatilho [--relogio]  fila despachável do Pilot < 20, sem rodada ativa nem recente -> `gc order run esteira-destravador`. Roda numa order exec de 5 min (piso, sem --relogio) e, se o Mayor instalar, num launchd. Com --relogio (o launchd) dispara TAMBÉM quando faz >= 2 h (ESTEIRA_RELOGIO_S) desde o início ou o disparo da última rodada, com a fila que estiver: é o relógio de parede, que não passa pelo despachante de orders (uma olhada por rodízio, ~35 min e mais com o Dolt lento: a order de formula de 2 h é um piso, não um período) nem pelo histórico de beads.
  start [--forcar] [--manual]   passo 1 da formula (a order de 2 h ou o gatilho a despacha a um dog): lease + ANTES por coluna; imprime RODADA=<n>, que lote e end exigem (--rodada <n>).
  lote COL [N]         COL = travadas | suavez | triagem: ids do painel, no máximo o que falta do teto da rodada, sem repetir o que saiu nas últimas 12 h (a bead que o dog MANTÉM não volta toda rodada).
  end [--acoes TXT]    DEPOIS por coluna, comentário na ga-etjnc38, solta a lease.      status   estado, lease, fila e as 4 colunas agora.
CONTAGEM vem do PRÓPRIO painel (GET :8202/api/data): panel_state_divergence.py explica por que reimplementar a regra das colunas já errou 240x. TRÊS ESTADOS: fila e colunas são um número ou «não sei» (arquivo velho, ausente, fora do contrato; painel mudo, parado ou servindo dado restaurado); «não sei» nunca vira 0 — o gatilho não dispara, o lote não sai, a célula do relatório diz «?».
EXIT  0 ok · 1 o disparo falhou · 2 gatilho inerte com ALARME no log (estado ilegível ou não gravável, trava do gatilho que não consegui tomar, ou disparo feito sem gravar last_fire) · 3 desligada (touch .gc/esteira.off) · 4 outra rodada ativa (ou lease que não consegui tomar: o log diz qual) · 5 sem rodada aberta / rodada trocada · 6 painel não medido · 7 relatório não postado (texto salvo) · 8 rodada recente · 64 uso · 70 exceção não prevista"""
import calendar
import fcntl
import json
import math
import os
import re
import shutil
import signal
import subprocess
import sys
import time
import urllib.request

sys.dont_write_bytecode = True
CITY = os.environ.get("GC_CITY_PATH") or "/Users/athos/gt/.gascity-gastown-hq"
ORDER, EPIC = "esteira-destravador", os.environ.get("ESTEIRA_EPIC") or "ga-etjnc38"
STATE_DIR = os.environ.get("ESTEIRA_STATE_DIR") or os.path.join(CITY, ".gc", "esteira")
STATE_FILE, VISTAS, INFO = os.path.join(STATE_DIR, "state.json"), os.path.join(STATE_DIR, "vistas.json"), os.path.join(STATE_DIR, "rodada.lock", "info.json")
LEASE, GATILHO_LOCK = os.path.dirname(INFO), os.path.join(STATE_DIR, "gatilho.lock")
OFF = os.environ.get("ESTEIRA_OFF") or os.path.join(CITY, ".gc", "esteira.off")
LOG = os.environ.get("ESTEIRA_LOG") or os.path.join(CITY, ".gc", "logs", "esteira-destravador.log")
PAINEL = (os.environ.get("ESTEIRA_PAINEL_URL") or "http://127.0.0.1:8202").rstrip("/")
PILOT_FILE = os.environ.get("PILOT_DISPATCHABLE_FILE") or os.path.join(os.environ.get("HOME") or os.path.expanduser("~"), ".gc", "pilot-dispatchable.json")
GC, BD = os.environ.get("ESTEIRA_GC") or "gc", os.environ.get("ESTEIRA_BD") or "bd"
COLUNAS = (("aprovadas", "story:approved"), ("travadas", "story:travada"), ("triagem", "esteira:auto"), ("suavez", "sua:vez"))  # chaves do quadro JÁ remapeado de painel_visibilidade._load_kanban
ROTULO = {"aprovadas": "Aprovadas", "travadas": "Travadas", "triagem": "Triagem", "suavez": "Sua vez"}
CAMPOS = ("last_start", "last_fire", "last_try")
CALL_TIMEOUT, HTTP_TIMEOUT, GATILHO_LOCK_S = 120, 30, 600


def knob(nome, padrao):
    # vazio → o padrão; ilegível (não é inteiro ASCII >= 0: «²».isdigit() é True e int() estoura) → o padrão e UMA linha no stderr (o launchd ou a order a guarda): um botão torto não pode parar a esteira nem inventar um valor
    v = os.environ.get(nome, "")
    ok = v.isascii() and v.isdigit()
    if v and not ok:
        sys.stderr.write("esteira: %s=%r ignorado (não é um inteiro >= 0), vale o padrão %s\n" % (nome, v, padrao))
    return int(v) if ok else padrao


FILA_MIN = knob("ESTEIRA_FILA_MIN", 20)  # meta do Athos: fila despachável >= 20
GAP_FILA_S = knob("ESTEIRA_GAP_FILA_S", 3600)  # entre dois disparos por fila: o arquivo do Pilot só mostra o efeito de uma rodada ~20 min depois
RETRY_S = knob("ESTEIRA_RETRY_S", 900)  # depois de um disparo que FALHOU, nova tentativa só depois disto
RELOGIO_S = knob("ESTEIRA_RELOGIO_S", 7200)  # o relógio de parede (gatilho --relogio): no máximo isto entre o início de uma rodada e o disparo da seguinte, com a fila que estiver
PICKUP_S = 1800  # um disparo que nenhum dog abriu em tanto tempo vai para o log, e é a janela em que um start conta como «aberto pelo gatilho»
START_GAP_S = knob("ESTEIRA_START_GAP_S", 2700)  # `start` recusa uma 2ª rodada tão perto da anterior (a order de 2 h e o gatilho no mesmo instante)
LEASE_S = knob("ESTEIRA_LEASE_S", 5400)  # lease sem sinal de vida (start/lote) por tanto tempo = rodada morta
LOTE_MAX = knob("ESTEIRA_LOTE_MAX", 30)  # teto de beads por rodada
VISTA_S = knob("ESTEIRA_VISTA_S", 43200)
PAINEL_IDADE_S = knob("ESTEIRA_PAINEL_IDADE_S", 1200)  # o daemon do painel mede a cada 120 s; mais velho que isto é painel parado


class Uso(Exception):
    """Erro de linha de comando: exit 64. Própria, para um ValueError que escapa de dentro do código não passar por erro de uso."""


def agora():
    return int(os.environ.get("ESTEIRA_NOW") or time.time())


def log(msg):
    linha = "[%s] [esteira] %s\n" % (time.strftime("%Y-%m-%d %H:%M:%S"), msg)  # relógio real, não `agora()`: o log é o que registra um relógio ilegível, não pode cair com ele
    try:
        os.makedirs(os.path.dirname(LOG), exist_ok=True)
        with open(LOG, "a") as f:
            f.write(linha)
    except OSError:
        sys.stderr.write(linha)  # o log falhou: stderr (o launchd/order guarda); log nunca derruba uma rodada


def ler_json(caminho):
    """-> (obj, None) | (None, None) se o arquivo não existe | (None, motivo) se ilegível."""
    # vazio → (None, None): ainda não existe; falhou/ilegível → (None, motivo): é um resultado DIFERENTE do vazio, e cada chamador escolhe o estado inerte do seu caso
    try:
        with open(caminho) as f:
            return json.load(f), None
    except FileNotFoundError:
        return None, None
    except (OSError, ValueError) as e:
        return None, "%s ilegível: %s" % (os.path.basename(caminho), e)


def gravar_json(caminho, obj):
    os.makedirs(os.path.dirname(caminho), exist_ok=True)
    tmp = "%s.tmp.%d" % (caminho, os.getpid())
    with open(tmp, "w") as f:
        json.dump(obj, f, sort_keys=True)
    os.replace(tmp, caminho)


def gravar_campos(base, **campos):
    """Grava SÓ `campos` em cima do que está em state.json AGORA, não da cópia que o chamador leu há minutos: o `gc order run` do gatilho leva até CALL_TIMEOUT e um start que gravou last_start nesse meio tempo não pode ser desfeito (gate ga-yswd1os, 1ª reprova)."""
    # vazio → zeros (o arquivo sumiu: nada a preservar); falhou/ilegível → parte de `base`, a memória que o chamador leu (é a mesma cura que o start já faz)
    atual, _ = ler_estado()
    novo = dict(base if atual is None else atual)
    novo.update(campos)
    gravar_json(STATE_FILE, novo)


def inteiro(v):
    return isinstance(v, int) and not isinstance(v, bool) and v >= 0


def ler_estado():
    """-> (estado com todos os CAMPOS, None) | (None, motivo)."""
    # vazio → tudo 0 (primeira vez: nunca houve rodada nem disparo); falhou/ilegível/campo torto/data no futuro → (None, motivo): o gatilho fica INERTE (alarme no log, exit 2) A CADA ciclo até um `start` rodar; o start diz o motivo no log, segue sem a memória do último início e a rodada que abre reescreve o arquivo. Só o despachante de orders (a porta lenta) ou um `start --forcar` à mão abre esse start: por isso o alarme é exit 2, que o launchd mostra em `last exit`
    d, erro = ler_json(STATE_FILE)
    d = {} if d is None and not erro else d
    if erro or not isinstance(d, dict) or not all(inteiro(d.get(k, 0)) and d.get(k, 0) <= agora() + 300 for k in CAMPOS):  # +300 s: o relógio anda um pouco para trás; uma data mais adiante é valor torto, e travaria todo start em «rodada recente» (e o relógio, mudo) até ela chegar
        return None, erro or "state.json ilegível: formato inesperado ou data no futuro"
    return dict({k: 0 for k in CAMPOS}, **d), None


def resumo_saida(saida, limite=300):
    """Saída de um filho para o log, com a CAUSA à vista (ga-ov8i33a): descarta as linhas `warning:` do gc (o aviso do pack dolt são ~700 caracteres no stderr, sempre antes do erro) e, do que sobra, guarda o FIM, onde o gc põe o erro. Só avisos = «(só avisos…)», nunca o vazio de uma saída sem erro; o rc é registrado à parte pelo chamador."""
    linhas = [l.strip() for l in (saida or "").splitlines() if l.strip()]
    avisos = [l for l in linhas if l.lower().startswith("warning:")]
    resto = " | ".join(l for l in linhas if not l.lower().startswith("warning:"))
    if len(resto) > limite:
        resto = "…" + resto[-limite:]
    if avisos and not resto:
        return "(só avisos do gc, %d linha(s) descartada(s): a saída não traz a causa)" % len(avisos)
    return resto + (" (+%d aviso(s) do gc descartado(s))" % len(avisos) if avisos else "")


def rodar(argv, prazo):
    """-> (rc, saída) | (None, motivo): binário ausente ou prazo estourado é falha, nunca «rodou e não disse nada»."""
    try:
        p = subprocess.Popen(argv, stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True, start_new_session=True)
        saida, _ = p.communicate(timeout=prazo)
        return p.returncode, (saida or "").strip()
    except OSError as e:
        return None, str(e)
    except subprocess.TimeoutExpired:
        try:
            os.killpg(p.pid, signal.SIGKILL)  # o grupo inteiro: um descendente que segura o pipe prenderia o communicate depois do kill
        except OSError as e:
            log("killpg %d: %s (o grupo já tinha saído?)" % (p.pid, e))
        p.communicate()
        return None, "prazo de %ds estourado" % prazo


def tomar(caminho, max_idade, t):
    """mkdir atômico como trava -> (True, None) | (False, "ativa") | (False, "ilegivel: <causa>"). "ativa" = SEI que outra instância a segura (ou acabou de largá-la na minha frente); "ilegivel" = não consegui nem tomar nem saber: o chamador NÃO pode tratar os dois como um só.
    Trava mais velha que max_idade é de quem morreu: um ladrão por vez (flock) relê a idade, tira a velha por rename e toma."""
    try:
        os.makedirs(os.path.dirname(caminho), exist_ok=True)
        os.mkdir(caminho)
        return True, None
    except FileExistsError:  # já tem dono: toma só se o dono morreu; não deu para ler a idade, ou outro ladrão chegou primeiro: «não sei», não toma
        velha = "%s.velha.%d" % (caminho, os.getpid())
        try:
            with open(caminho + ".ladrao", "w") as ladrao:
                fcntl.flock(ladrao, fcntl.LOCK_EX)  # quem espera aqui relê a idade já com a trava NOVA de quem roubou antes, e recua: sem isto dois starts sobre a mesma lease morta tomavam os dois (gate ga-hh035n2)
                if t - int(os.stat(caminho).st_mtime) <= max_idade:
                    return False, "ativa"
                os.rename(caminho, velha)
                shutil.rmtree(velha, ignore_errors=True)
                os.mkdir(caminho)
                return True, None
        except (FileNotFoundError, FileExistsError) as e:  # a trava sumiu entre o mkdir e o stat/rename, ou outro ladrão tomou entre o rename e o mkdir: perdi para uma instância de verdade
            log("tomar %s: %s (outra instância chegou primeiro)" % (os.path.basename(caminho), e))
            return False, "ativa"
        except OSError as e:  # não abri o arquivo do flock, o stat/rename falhou por permissão ou disco: NÃO sei se há dono, e dizer «ativa» esconderia a trava que ninguém consegue tomar
            log("tomar %s: %s (não consegui nem ler a idade: não toma)" % (os.path.basename(caminho), e))
            return False, "ilegivel: %s" % e
    except OSError as e:
        return False, "ilegivel: %s" % e


def estado_lease(t):
    """-> (livre | ativa | velha | ilegivel, info). A idade vem do mtime da pasta (start e lote regravam o info.json dentro dela, o que a renova): info ausente ou torta não muda a classe."""
    # vazio → ("livre", {}); falhou/ilegível → ("ilegivel", {}): não sei se há rodada, então ninguém começa outra
    try:
        idade = t - int(os.stat(LEASE).st_mtime)
    except FileNotFoundError:
        return "livre", {}
    except OSError:
        return "ilegivel", {}
    info, _ = ler_json(INFO)
    return ("velha" if idade > LEASE_S else "ativa"), (info if isinstance(info, dict) else {})


def ler_fila(t):
    """-> (n, None) | (None, motivo). O arquivo que o Pilot escreve a cada varredura: {generated_at, ttl_seconds, count, items}, com count = len(items)."""
    # vazio → 0 SÓ quando o arquivo é fresco, diz count 0 e traz 0 itens (fila vazia de verdade); ausente/velho/fora do contrato → (None, motivo): «não sei» nunca vira 0, que dispararia uma rodada à toa. count e len(items) discordando (arquivo mexido à mão, ou o `|| echo "0"` do jq que falhou em _pilot_emit_dispatchable) é fora do contrato: nenhum dos dois números vale
    d, erro = ler_json(PILOT_FILE)
    if erro or d is None:
        return None, erro or "arquivo da fila ausente"
    try:
        n, ttl, items = d["count"], d["ttl_seconds"], d["items"]
        ger = calendar.timegm(time.strptime(d["generated_at"][:19], "%Y-%m-%dT%H:%M:%S"))
    except (KeyError, TypeError, ValueError):
        return None, "arquivo da fila fora do contrato"
    if not inteiro(n) or n >= 10 ** 9 or not isinstance(items, list) or n != len(items) or isinstance(ttl, bool) or not isinstance(ttl, (int, float)) or (isinstance(ttl, float) and not math.isfinite(ttl)) or ttl <= 0:  # json lê NaN e Infinity; com eles `t - ger > ttl` nunca vale e um arquivo velho passaria por fresco para sempre
        return None, "arquivo da fila fora do contrato"
    if t - ger > ttl or ger - t > 300:
        return None, "arquivo da fila fora do prazo (gerado há %d s, ttl %d s)" % (t - ger, ttl)
    return n, None


def ler_painel(t):
    """-> ({col: lista de cards | None, 'parcial': [...], 'hora': 'HH:MM'}, None) | (None, motivo)."""
    # vazio → coluna ausente do quadro = None (não medida); falhou/ilegível/velho/restaurado → (None, motivo): o painel é a única fonte, sem ele nada é contado
    try:
        with urllib.request.urlopen(PAINEL + "/api/data", timeout=HTTP_TIMEOUT) as r:
            d = json.load(r)
    except Exception as e:  # noqa: BLE001 - rede, HTTP e JSON dão a mesma resposta: não consegui ler
        return None, "painel não respondeu: %s" % e
    if not isinstance(d, dict) or not isinstance(d.get("board"), dict) or not d["board"]:
        return None, "painel sem quadro (ainda não mediu)"
    if d.get("restaurado_de"):
        return None, "painel serve dado restaurado de %s" % d["restaurado_de"]
    try:
        hora = d["refreshed_at"]
        medido = calendar.timegm(time.strptime(hora, "%Y-%m-%d %H:%M")) + 3 * 3600  # BRT = UTC-3 fixo
    except (KeyError, TypeError, ValueError):
        return None, "painel sem refreshed_at legível"
    if t - medido > PAINEL_IDADE_S or medido - t > 300:
        return None, "painel parado (medido às %s BRT)" % hora
    rh = d["rig_health"] if isinstance(d.get("rig_health"), dict) else {}
    ruins = sorted(str(b) for b, v in rh.items() if isinstance(v, dict) and v.get("status") in ("down", "partial"))
    cols = {n: (d["board"][k] if isinstance(d["board"].get(k), list) else None) for n, k in COLUNAS}
    if ruins and not any(cols.values()):
        return None, "painel degradado (%s) e quadro vazio: indistinguível de pane" % ", ".join(ruins)
    cols["parcial"], cols["hora"] = ruins, hora[-5:]
    return cols, None


def contagem(p):
    return {n: (len(p[n]) if p[n] is not None else None) for n, _ in COLUNAS}


def mapa_stores():
    """prefixo do id -> pasta do store (HQ + cada rig de city.toml/.gc/site.toml: o idiom de nudge-on-route-gated.sh)."""
    # vazio/ilegível → só o HQ: o lote imprime «?» para um prefixo que não resolve; nunca chuta uma pasta
    mapa, caminhos, nome = {"ga": CITY}, {}, None
    try:
        with open(os.path.join(CITY, ".gc", "site.toml")) as f:
            for ln in f:
                m = re.match(r'(name|path) *= *"([^"]*)"', ln)
                if m and m.group(1) == "name":
                    nome = m.group(2)
                elif m and nome:
                    caminhos[nome] = m.group(2)
        nome = None
        with open(os.path.join(CITY, "city.toml")) as f:
            for ln in f:
                m = re.match(r'(name|prefix) *= *"([^"]*)"', ln)
                if ln.startswith("[[rigs]]"):
                    nome = None
                elif m and m.group(1) == "name":
                    nome = m.group(2)
                elif m and caminhos.get(nome):
                    mapa[m.group(2)] = caminhos[nome]
    except OSError as e:
        log("mapa de stores ilegível (%s): só o HQ resolve, o resto sai «?» no lote" % e)
    return mapa


def decidir(t, fila, est, lease, relogio=False):
    """-> ('disparar' | 'esperar', motivo). Pura: o teste a chama direto."""
    if lease in ("ativa", "ilegivel"):
        return "esperar", "rodada ativa" if lease == "ativa" else "lease ilegível"
    sem_rodada = t - max(est["last_start"], est["last_fire"])
    if relogio and sem_rodada >= RELOGIO_S:  # o relógio vale com a fila que estiver, até a desconhecida: é ele que cobre a falta dos outros sinais
        if t - est["last_try"] < RETRY_S:
            return "esperar", "relógio vencido, tentativa recente"
        return "disparar", "relógio: %d min sem rodada (>= %d)" % (sem_rodada // 60, RELOGIO_S // 60)
    if fila is None:
        return "esperar", "fila desconhecida"
    if fila >= FILA_MIN:
        return "esperar", "fila ok (%d >= %d)" % (fila, FILA_MIN)
    if sem_rodada < GAP_FILA_S:
        return "esperar", "rodada recente"
    if t - est["last_try"] < RETRY_S:
        return "esperar", "tentativa recente"
    return "disparar", "fila %d < %d" % (fila, FILA_MIN)


def cmd_gatilho(args):
    pos, op = opcoes(args, flags=("--relogio",))
    if pos:
        raise Uso(pos[0])
    t = agora()
    if os.path.exists(OFF):
        log("desligada (%s existe)" % OFF)
        return 0
    ok, motivo = tomar(GATILHO_LOCK, GATILHO_LOCK_S, t)
    if not ok:
        if motivo == "ativa":  # SEI que outra instância roda: ela decide por nós dois
            log("outra execução do gatilho em andamento — pulando")
            return 0
        log("ALARME não consegui tomar a trava do gatilho (%s) — inerte" % motivo)  # «não sei se há dono» NÃO é «há dono»: pular em silêncio com exit 0 deixava o relógio morto e o log (o heartbeat) fresco
        return 2
    try:
        est, erro = ler_estado()
        if est is None:
            log("ALARME %s — inerte; assim fica a cada ciclo até um start rodar e reescrever o arquivo" % erro)
            return 2
        fila, motivo = ler_fila(t)
        lease, _ = estado_lease(t)
        acao, porque = decidir(t, fila, est, lease, "--relogio" in op)
        sem_start = " ATENÇÃO: disparo de %d min atrás sem start" % ((t - est["last_fire"]) // 60) if est["last_fire"] > est["last_start"] and t - est["last_fire"] > PICKUP_S else ""  # disparou e ninguém abriu rodada: o modo de falha que o `gc order run` sozinho não mostra
        log("fila=%s lease=%s -> %s (%s)%s" % (fila if fila is not None else "? [%s]" % motivo, lease, acao, porque, sem_start))
        if acao != "disparar":
            return 0
        est["last_try"], est["por"] = t, "relogio" if porque.startswith("relógio") else "fila"  # `por` só rotula a rodada que este disparo abrir (o relatório diz gatilho: relogio); não decide nada
        gravar_json(STATE_FILE, est)  # antes de disparar: um crash no meio não vira tempestade de disparos
        rc, saida = rodar([GC, "--city", CITY, "order", "run", ORDER], CALL_TIMEOUT)
        log("gc order run %s: rc=%s %s" % (ORDER, rc, resumo_saida(saida)))  # primeiro: o que aconteceu com o disparo fica registrado seja qual for o destino do estado
        if rc is None:
            log("ALARME gc order run sem resposta (%s): o wisp PODE ter sido criado; a tentativa vale e last_fire não é gravado — o relógio repete em %d min, e o start (45 min entre rodadas + lease) limita a 1 sessão a mais" % (saida, RETRY_S // 60))
        if rc != 0:
            return 1  # decisão (ga-ov8i33a): rc≠0 NÃO grava last_fire, mesmo que o wisp possa ter nascido (3 dos 8 rc=1 de 15/12 criaram) — não há prova de que o disparo aconteceu, e gravar travaria o relógio por 2 h quando nada nasceu; o preço é no máximo 1 sessão a mais (last_try segura a nova tentativa por RETRY_S, e o start exige 45 min entre rodadas + lease). A causa do rc≠0 fica à vista no log acima (resumo_saida)
        try:
            gravar_campos(est, last_fire=t)  # só este campo, sobre o arquivo de AGORA: um start que gravou last_start durante o `gc order run` não é desfeito
        except OSError as e:
            log("ALARME o disparo ACONTECEU (rc=0) mas não consegui gravar last_fire (%s) — o relógio repete em %d min; o start (45 min entre rodadas + lease) limita a 1 sessão a mais" % (e, RETRY_S // 60))
            return 2
        return 0
    except OSError as e:
        log("ALARME não consegui gravar o estado (%s) — inerte" % e)
        return 2
    finally:
        shutil.rmtree(GATILHO_LOCK, ignore_errors=True)


def opcoes(args, com_valor=(), flags=()):
    """-> (posicionais, {opção: valor}). Opção desconhecida ou sem valor = Uso."""
    pos, op, it = [], {}, iter(args)
    for a in it:
        if a in flags:
            op[a] = True
        elif a in com_valor:
            op[a] = next(it, None)
            if op[a] is None:
                raise Uso(a)
        elif a.startswith("--"):
            raise Uso(a)
        else:
            pos.append(a)
    return pos, op


def cmd_start(args):
    pos, op = opcoes(args, flags=("--forcar", "--manual"))
    t = agora()
    if pos:
        raise Uso(pos[0])
    if os.path.exists(OFF):
        log("start: desligada (%s existe)" % OFF)
        print("DESLIGADA: %s existe. Encerre a rodada em silêncio." % OFF)
        return 3
    est, erro = ler_estado()
    aviso_estado = erro  # None se o estado leu; senão o motivo vai ao fim da saída do start, que é o que o dog recebe (o log fica no disco)
    if est is None:
        log("ALARME %s — start segue sem a memória do último início" % erro)
        est = {k: 0 for k in CAMPOS}
    if "--forcar" not in op and t - est["last_start"] < START_GAP_S:
        log("start: rodada recente (a anterior começou há %d min, mínimo %d) — a rodada encerra em silêncio" % ((t - est["last_start"]) // 60, START_GAP_S // 60))
        print("RODADA RECENTE: a anterior começou há %d min (mínimo %d). Encerre em silêncio." % ((t - est["last_start"]) // 60, START_GAP_S // 60))
        return 8
    painel, erro = ler_painel(t)
    if painel is None:
        log("start: PAINEL NÃO MEDIDO — %s" % erro)
        print("PAINEL NÃO MEDIDO: %s. Encerre em silêncio (a próxima rodada tenta de novo)." % erro)
        return 6
    est_lease, info_velha = estado_lease(t)  # só para saber de quem era a lease morta; quem decide a posse é o mkdir de tomar()
    ok, motivo = tomar(LEASE, LEASE_S, t)
    if not ok:
        if motivo != "ativa":  # não consegui tomar nem saber: o motivo diz isso, não «outra rodada ativa»
            log("start: não consegui tomar a lease (%s) — a rodada encerra em silêncio" % motivo)
            print("LEASE ILEGÍVEL (%s). Encerre em silêncio." % motivo)
            return 4
        log("start: outra rodada ativa (%s) — a rodada encerra em silêncio" % motivo)
        print("OUTRA RODADA ATIVA (%s). Encerre em silêncio." % motivo)
        return 4
    anterior, fila = (info_velha.get("inicio") if est_lease == "velha" else None), ler_fila(t)[0]
    por_disparo = 0 <= t - est["last_fire"] <= PICKUP_S and est["last_fire"] > est["last_start"]
    # vazio → «fila» (estado de antes do relógio: todo disparo era por fila); valor torto → «fila» também: só muda o rótulo do relatório, nunca a decisão
    gat, c = "manual" if "--manual" in op else (("relogio" if est.get("por") == "relogio" else "fila") if por_disparo else "tempo"), contagem(painel)
    try:
        gravar_json(INFO, {"inicio": t, "gatilho": gat, "antes": c, "painel_antes": painel["hora"], "parcial_antes": painel["parcial"], "fila": fila, "usados": 0, "anterior_sem_fim": anterior})
        gravar_campos(est, last_start=t)  # sobre o arquivo de AGORA: um gatilho que gravou last_try/por enquanto o start lia o painel não é desfeito
    except OSError as e:
        shutil.rmtree(LEASE, ignore_errors=True)
        log("start: não consegui gravar a rodada (%s) — lease devolvida" % e)
        print("ERRO: não consegui gravar o estado da rodada (%s). Encerre em silêncio." % e)
        return 2
    log("start: rodada %d gatilho=%s antes=%s fila=%s" % (t, gat, c, fila))
    print("RODADA=%d gatilho=%s" % (t, gat))
    print("ANTES  " + " ".join("%s=%s" % (n, "?" if c[n] is None else c[n]) for n, _ in COLUNAS) + "  (painel %s BRT%s)" % (painel["hora"], ", parcial: " + ",".join(painel["parcial"]) if painel["parcial"] else ""))
    print("FILA   pilot=%s (meta >= %d)" % ("?" if fila is None else fila, FILA_MIN))
    print("TETO   %d beads nesta rodada; uma chamada ao bd por vez. Peça: lote travadas 18 · lote suavez 6 · lote triagem 6 (sempre com --rodada %d)." % (LOTE_MAX, t))
    if anterior:
        print("AVISO  a rodada anterior (início %d) não fechou: ficou sem relatório." % anterior)
    if aviso_estado:  # só aqui, depois de gravar: o texto diz que o arquivo foi regravado
        print("AVISO  %s — esta rodada seguiu sem a memória do último início (o intervalo mínimo entre rodadas não foi conferido) e regravou o arquivo." % aviso_estado)
    return 0


def rodada_aberta(op, t):
    """-> (info, None) | (None, exit): a lease tem de ser a da rodada que o dog abriu (um start posterior que a roubou não é a dele)."""
    if "--rodada" not in op:
        raise Uso("falta --rodada")
    est, info = estado_lease(t)
    if est == "livre" or not info or str(info.get("inicio")) != str(op["--rodada"]):
        print("SEM RODADA ABERTA com --rodada %s (lease %s, ativa agora: %s). Termine sem comentar a ga-etjnc38." % (op["--rodada"], est, info.get("inicio")))
        return None, 5
    return info, None


def cmd_lote(args):
    pos, op = opcoes(args, com_valor=("--rodada",))
    t = agora()
    if not pos or pos[0] not in ("travadas", "suavez", "triagem") or len(pos) > 2 or (len(pos) == 2 and not (pos[1].isascii() and pos[1].isdigit())):  # «²».isdigit() é True e o int() abaixo estoura: dígito que não é ASCII é erro de uso (64), não exceção (70)
        raise Uso("coluna")
    info, rc = rodada_aberta(op, t)
    if info is None:
        return rc
    usados = info["usados"] if inteiro(info.get("usados")) else LOTE_MAX  # contador ilegível → teto cheio: não entrega sem saber o que já entregou
    if usados >= LOTE_MAX:
        sys.stderr.write("teto da rodada atingido (%d)\n" % LOTE_MAX)
        return 0
    painel, erro = ler_painel(t)
    if painel is None or painel[pos[0]] is None:
        print("PAINEL NÃO MEDIDO: %s" % (erro or "coluna %s ausente do quadro" % pos[0]))
        return 6
    # vazio → {} (nada visto ainda); ilegível → {}: o pior caso é rever uma bead já vista, nunca pular uma não vista
    vistas, _ = ler_json(VISTAS)
    vistas = {k: v for k, v in (vistas if isinstance(vistas, dict) else {}).items() if inteiro(v) and t - v < VISTA_S}
    sel = []
    for c in painel[pos[0]]:
        i = c.get("id") if isinstance(c, dict) else None
        if isinstance(i, str) and i and i not in vistas and len(sel) < min(int(pos[1]) if len(pos) == 2 else LOTE_MAX, LOTE_MAX - usados):
            sel.append((i, " ".join(str(c.get("title") or "").split())[:100]))
            vistas[i] = t
    info["usados"] = usados + len(sel)
    gravar_json(VISTAS, vistas)
    gravar_json(INFO, info)  # regravar o info.json dentro da lease renova o mtime dela: é o sinal de vida
    stores = mapa_stores()
    for i, titulo in sel:
        print("%s\t%s\t%s" % (i, stores.get(i.split("-")[0], "?"), titulo))
    return 0


def relatorio(info, depois, t, acoes):
    antes, dep, cel = info.get("antes") if isinstance(info.get("antes"), dict) else {}, (contagem(depois) if depois else {}), []
    for n, _ in COLUNAS:
        a, d = antes.get(n), dep.get(n)
        cel.append("%s %s → %s%s" % (ROTULO[n], "?" if a is None else a, "?" if d is None else d, " (%+d)" % (d - a) if inteiro(a) and inteiro(d) else ""))
    fila, utc = info.get("fila"), lambda e: time.strftime("%Y-%m-%d %H:%M", time.gmtime(e))
    txt = ["Esteira · rodada de %s UTC (%d min) · gatilho: %s" % (utc(info["inicio"]), (t - info["inicio"]) // 60, info.get("gatilho", "?")), " · ".join(cel),
           "Painel %s → %s BRT · fila do Pilot no início: %s (meta >= %d)" % (info.get("painel_antes", "?"), depois["hora"] if depois else "não medido", "?" if fila is None else fila, FILA_MIN),
           "Feito: %s" % (acoes or "(o dog não resumiu)")]
    ruins = sorted(set(info.get("parcial_antes") or []) | set(depois["parcial"] if depois else []))
    if ruins:
        txt.append("AVISO: leitura parcial do painel (%s): os números podem estar abaixo do real." % ", ".join(ruins))
    if inteiro(info.get("anterior_sem_fim")) and info["anterior_sem_fim"]:
        txt.append("AVISO: a rodada anterior (início %s UTC) não fechou e ficou sem relatório." % utc(info["anterior_sem_fim"]))
    return "\n".join(txt)


def cmd_end(args):
    pos, op = opcoes(args, com_valor=("--rodada", "--acoes"))
    t = agora()
    if pos:
        raise Uso(pos[0])
    info, rc = rodada_aberta(op, t)
    if info is None:
        return rc
    depois, erro = ler_painel(t)
    if depois is None:
        log("end: DEPOIS não medido — %s" % erro)
    texto = relatorio(info, depois, t, (op.get("--acoes") or "").strip())
    rc, saida = rodar([BD, "-C", CITY, "comment", EPIC, texto], CALL_TIMEOUT)
    shutil.rmtree(LEASE, ignore_errors=True)  # a rodada acabou, com ou sem comentário: nada a fazer com a lease
    print(texto)
    if rc == 0:
        log("end: rodada %s relatada em %s" % (info["inicio"], EPIC))
        return 0
    arquivo = os.path.join(STATE_DIR, "relatorios", "%s.txt" % info["inicio"])
    try:
        os.makedirs(os.path.dirname(arquivo), exist_ok=True)
        with open(arquivo, "w") as f:
            f.write(texto + "\n")
    except OSError:
        arquivo = "(não salvo)"
    log("end: bd comment %s FALHOU (rc=%s): %s — texto em %s" % (EPIC, rc, resumo_saida(saida, 200), arquivo))
    print("NÃO POSTADO em %s (%s). Texto salvo em %s: ponha-o no motivo de fechamento." % (EPIC, resumo_saida(saida, 120) or "?", arquivo))
    return 7


def cmd_status(args):
    t = agora()
    est, erro = ler_estado()
    lease, info = estado_lease(t)
    fila, motivo = ler_fila(t)
    p, perro = ler_painel(t)
    # vazio/ilegível → None («não sei», nunca 0): sem o estado não há como dizer quando o relógio vence
    venc = max(0, (RELOGIO_S - (t - max(est["last_start"], est["last_fire"]))) // 60) if est is not None else None
    print(json.dumps({"desligada": os.path.exists(OFF), "estado": est if est is not None else erro, "relogio_vence_em_min": venc, "lease": lease, "rodada": info.get("inicio"), "fila": fila, "fila_motivo": motivo,
                      "painel": dict(contagem(p), hora=p["hora"], parcial=p["parcial"]) if p else perro, "log": LOG}, sort_keys=True, indent=1))
    return 0


CMDS = {"gatilho": cmd_gatilho, "start": cmd_start, "lote": cmd_lote, "end": cmd_end, "status": cmd_status}
USAGE = "uso: esteira-destravador.py gatilho [--relogio] | start [--forcar] [--manual] | lote travadas|suavez|triagem [N] --rodada R | end --rodada R [--acoes TXT] | status"


def main(argv):
    if not argv or argv[0] not in CMDS:
        sys.stderr.write(USAGE + "\n")
        return 64
    try:
        return CMDS[argv[0]](argv[1:])
    except Uso as e:
        sys.stderr.write("argumento inválido: %s\n%s\n" % (e, USAGE))
        return 64
    except Exception as e:  # noqa: BLE001 - o que ninguém previu: log, exit 70, nunca um traceback mudo na order
        log("EXCEÇÃO %s: %s" % (type(e).__name__, e))
        sys.stderr.write("exceção não prevista: %r\n" % e)
        return 70


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
