#!/usr/bin/env -S python3 -I
"""production-checkin.py — o check-in de produção como script de custo zero (ga-nx5cqvk.4, decisão 6 do épico ga-nx5cqvk). Python 3.9+, só biblioteca padrão.

Contents
  Por quê · O que faz · Anomalias · Cadência · Efeitos · Env · Códigos

POR QUÊ  O Mayor conferia a produção num cron horário: cada conferência custa tokens (leitura do funil + raciocínio) mesmo quando nada mudou. Aqui a medida é script, sem modelo; só uma ANOMALIA acorda uma sessão curta de pool, nunca o Mayor.
O QUE FAZ  Roda `production-funnel.py --json` (só lê), aplica as regras abaixo e decide, por rodada: nada a fazer · anomalia nova (bead para o pool + notify). Substitui o cron horário do Mayor quando o job estiver carregado.
ANOMALIAS  Cada regra tem TRÊS estados: anomalia · ok · não medido. «Não medido» nunca vira ok nem anomalia: não acorda ninguém, aparece no JSON com o motivo.
  zero_mergeadas      alguma hora COMPLETA ainda não examinada (a janela do funil tem 3 h; na primeira rodada, só a última) não teve nenhuma mergeada (normais + consertos raro-de:*). Rótulo ilegível com 0 normais = não medido (a ilegível pode ser uma normal).
  fila_baixa          a fila despachável (média da hora mais recente com leitura) está abaixo de 20.
  maquina_cheia       RAM >= 90% na hora mais recente de uma máquina medida; leitura de mais de 2 h atrás = máquina sem leitura (nunca vale como «agora»); CPU não conta (o mini fica a 90% o dia todo, é o trabalho). Mais `disco_baixo`: < 6 GiB livres na cidade (= os 6144 MB de DISK_HEAVY_MIN_MB, o piso do heavy-guard).
  conta_fora_do_ritmo o limitador: uma conta usou da semana mais do que a fração da semana que já passou (+5 pontos de folga). Fonte: `.gc/token-pace.json` (contrato abaixo); sem o arquivo = não medido.
CONTRATO DO RITMO  `.gc/token-pace.json` = {"gerado_em": <epoch>, "contas": {"<conta>": {"usado_pct": 0..100, "decorrido_pct": 0..100}}}. Quem o grava é o medidor da ga-nx5cqvk.1 / o freio da .5; arquivo velho (> 6 h), torto ou ausente = não medido.
CADÊNCIA  O job roda a cada 5 min e o script só mede quando passaram 60 min da última medida (o ritmo do cron antigo); `--force` mede já. A cadência por presença do Athos e o resumo do dia entram na ga-nx5cqvk.4.2.
EFEITOS  Anomalia nova ou que persiste depois de 3 h: UMA bead P0 (task, origem:production-checkin, roteada a `gastown.dog` por `gc.routed_to`, sem rótulo de aprovação; 1 viva por vez — aberta, em andamento, bloqueada ou adiada —, as seguintes viram comentário) e UM notify P4. O aviso só conta como dado se a bead existe E o notify CHEGOU: o script chama o notify com NOTIFY_FORCE_PUSH=1 (senão o roteador o manda ao resumo) e NOTIFY_STRICT_EXIT=1 (um rc por desfecho) e só conta rc 0 (push com 2xx) ou 10 (segurado até as 7h pelo silêncio 22h–7h; fica no history.db e o flush das 7h o empurra). 11 (dedup de mesmo título), 12 (resumo/teto), 13, 14, 1 e qualquer outro rc = NÃO chegou. Se não chegou a ninguém: a cadência NÃO anda (o tick de 5 min seguinte mede de novo), a causa vai ao stderr e o exit é 3. Se a bd falhou, o notify é tentado assim mesmo, dizendo «bead NÃO criada» (no máximo 1 a cada 3 h): o notify não depende do Dolt. Funil ilegível ou que não rodou = rodada CEGA: notify (1 a cada 6 h) e exit 1, e a próxima tentativa é na cadência (60 min); silêncio aqui NÃO é produção saudável. Estado em `.gc/production-checkin/state.json` (escrita atômica, instância única por flock; estado que não grava, ou pasta de estado/lock que não abre = exit 3, ou 1 na rodada cega). Estado que não lê (JSON torto ou de 0 bytes, editado à mão, ou que não é um objeto) = a rodada recomeça do zero (cadência, cooldowns, bead pendente e hora examinada voltam ao início) e DIZ no stderr, com a causa (o mesmo texto vai em `nota_estado` do `--json`); exit 0. Estado ausente é a 1ª rodada e não diz nada. `--dry-run` só calcula e imprime: não escreve estado, não cria bead, não avisa.
Env: GC_CITY_PATH · PCI_ROUTE (rota da bead, padrão gastown.dog) · de teste: PCI_FUNNEL · PCI_BD · PCI_NOTIFY · PCI_PACE_FILE · PCI_STATE_DIR · PCI_DISK_FREE_GB.
CÓDIGOS  0 rodou (ou ainda não era a hora) · 1 rodada cega · 2 uso · 3 anomalia que não chegou a ninguém (bd falhou, ou notify que não entregou: rc fora de 0/10) ou estado que não gravou/abriu.
"""
from __future__ import annotations

import argparse
import fcntl
import json
import math
import os
import re
import shutil
import subprocess
import sys
import time

HERE = os.path.dirname(os.path.realpath(__file__))
CITY = os.environ.get("GC_CITY_PATH") or os.path.dirname(HERE)
STATE_DIR = os.environ.get("PCI_STATE_DIR") or os.path.join(CITY, ".gc", "production-checkin")
FUNNEL = os.environ.get("PCI_FUNNEL") or os.path.join(HERE, "production-funnel.py")
BD, NOTIFY = os.environ.get("PCI_BD", "bd"), os.environ.get("PCI_NOTIFY", "notify")
PACE_FILE = os.environ.get("PCI_PACE_FILE") or os.path.join(CITY, ".gc", "token-pace.json")
ROUTE = os.environ.get("PCI_ROUTE", "gastown.dog")

META_MERGEADAS_H = 1          # mergeadas por hora abaixo disto (0) é anomalia
FILA_MIN = 20
RAM_ALTA = 90.0
DISCO_MIN_GB = 6.0            # em GiB (2**30 bytes): é o DISK_HEAVY_MIN_MB = 6144 do heavy-guard; em GB decimal (1e9) o aviso só sairia ~0,4 GB DEPOIS de o heavy-guard já ter segurado o trabalho pesado
RITMO_FOLGA = 5.0             # pontos percentuais de uso acima da fração decorrida da semana
PACE_MAX_AGE_S = 6 * 3600
COOLDOWN_AVISO_S = 3 * 3600
COOLDOWN_CEGO_S = 6 * 3600
FUNNEL_TIMEOUT_S = 420        # o funil mediu 9 s a 43 s; o pior caso documentado passa de 6 min
CADENCIA_MIN = 60
KINDS_LABEL = "origem:production-checkin"
STATUS_VIVOS = "open,in_progress,blocked,deferred"  # `bd list --status` é o status GRAVADO: só `open` perde a bead que um dog já pegou (in_progress)
RAM_VELHA_H = 2               # leitura de RAM mais velha que isto não diz como a máquina está agora
# rc do notify com NOTIFY_STRICT_EXIT=1 (cabeçalho de ~/.local/bin/notify, `policy_exit`). Só estes dois contam como «chegou»: 0 = push com 2xx; 10 = segurado até as 7h pelo silêncio 22h–7h do Athos, gravado no history.db e empurrado pelo flush das 7h.
# 11 (dedup: um push de MESMO TÍTULO saiu há < 30 min, e o título daqui é fixo: a mensagem nova de OUTRA anomalia seria calada) e 12 (resumo/teto) NÃO contam: repete no tick seguinte, e o custo é, no máximo, um push repetido depois da janela do dedup, nunca um aviso perdido.
NOTIFY_ENTREGUE = (0, 10)
NOTIFY_RC = {11: "dedup: um push de mesmo título saiu há menos de 30 min", 12: "foi só para o resumo (digest)", 13: "virou bead do autodespacho, não saiu", 14: "dropado", 1: "falha de transporte"}


# ---------------------------------------------------------------- utilidades

def num(v):
    """float se v é número finito de verdade (bool não é), senão None."""
    if isinstance(v, bool) or not isinstance(v, (int, float)):
        return None
    f = float(v)
    return f if math.isfinite(f) else None


def one(s, n=200):
    s = " ".join(str(s).split())
    return s if len(s) <= n else s[: n - 1] + "…"


def sh(argv, timeout=60, env=None):
    """(rc, stdout, stderr). Prazo, binário ausente ou erro de SO = rc 255 com o motivo no stderr: nunca vira sucesso. `env` = variáveis a MAIS sobre o ambiente atual."""
    try:
        p = subprocess.run(argv, capture_output=True, text=True, timeout=timeout, stdin=subprocess.DEVNULL, env=dict(os.environ, **env) if env else None)
    except (subprocess.TimeoutExpired, OSError) as e:
        return 255, "", f"{type(e).__name__}: {e}"
    return p.returncode, p.stdout, p.stderr


def ler_json(path):
    """-> ('ok', dado) | ('ausente', None) | ('ilegivel', motivo). Ausente e ilegível são estados DIFERENTES: quem lê decide o que cada um vale."""
    try:
        with open(path, "r", encoding="utf-8") as f:
            return "ok", json.load(f)
    except FileNotFoundError:
        return "ausente", None
    except (OSError, ValueError, RecursionError) as e:  # JSON torto ou fundo demais, permissão, diretório no lugar do arquivo
        return "ilegivel", f"{type(e).__name__}: {one(e, 80)}"


def escrever_atomico(path, obj):
    os.makedirs(os.path.dirname(path), exist_ok=True)
    tmp = f"{path}.tmp{os.getpid()}"
    with open(tmp, "w", encoding="utf-8") as f:
        json.dump(obj, f, ensure_ascii=False, indent=1, sort_keys=True)
    os.replace(tmp, path)


# ---------------------------------------------------------------- regras (puras: dado -> achados)
# Achado = {"kind", "estado": anomalia|ok|nao_medido, "texto"}

def achado(kind, estado, texto):
    return {"kind": kind, "estado": estado, "texto": texto}


def horas_do_funil(funil):
    # vazio → lista vazia (a regra vira «não medido»); funil sem `horas` ou com outra forma → idem, nunca «0 mergeadas»
    h = funil.get("horas") if isinstance(funil, dict) else None
    return [r for r in h if isinstance(r, dict)] if isinstance(h, list) else []


def completas_do_funil(funil):
    return [r for r in horas_do_funil(funil) if r.get("parcial") is False]


def regra_zero_mergeadas(funil, desde=None):
    """`desde` = rótulo da última hora completa já examinada numa rodada entregue (None = primeira vez). Examina TODA hora completa depois dela: a cadência é de 60 a 65 min e a fase deriva, então olhar só a última deixava uma hora inteira passar sem exame. Devolve o achado com `ate` = a hora até onde a marca «examinei» pode andar (nunca além de uma hora sem leitura)."""
    # vazio → sem hora completa = não medido; ilegível → célula sem número = não medido (0 só quando o funil mediu 0)
    completas = completas_do_funil(funil)
    if not completas:
        return achado("zero_mergeadas", "nao_medido", "nenhuma hora completa na janela do funil")
    novas = [r for r in completas if isinstance(desde, str) and isinstance(r.get("hora"), str) and r["hora"] > desde] or completas[-1:]
    achados = [_hora_zero(r) for r in novas]
    zeros = [a for a in achados if a["estado"] == "anomalia"]
    cegas = [a for a in achados if a["estado"] == "nao_medido"]
    # `ate` = até onde a marca «examinei» pode andar: nunca passa de uma hora sem leitura (o funil pode medi-la na próxima rodada, enquanto ela estiver na janela de 3 h)
    ate = desde if isinstance(desde, str) else None
    for r, a in zip(novas, achados):
        if a["estado"] == "nao_medido":
            break
        if isinstance(r.get("hora"), str) and (ate is None or r["hora"] > ate):
            ate = r["hora"]
    if zeros:
        res = achado("zero_mergeadas", "anomalia", "; ".join(a["texto"] for a in zeros))
    elif cegas:  # uma hora sem leitura seguida de uma hora ok NÃO é «ok»: o terceiro estado não some atrás do último
        res = achado("zero_mergeadas", "nao_medido", "; ".join(a["texto"] for a in cegas))
    else:
        res = achados[-1]
    res["ate"] = ate
    return res


def _hora_zero(r):
    c = r.get("mergeadas")
    c = c if isinstance(c, dict) else {}
    v = num(c.get("valor"))
    if v is None:
        return achado("zero_mergeadas", "nao_medido", f"mergeadas da hora {r.get('hora')}: sem leitura ({one(c.get('nota', 'célula sem valor'), 120)})")
    raros = num(c.get("raros")) or 0.0
    ileg = num(c.get("rotulo_ilegivel")) or 0.0
    if v + raros > 0:
        return achado("zero_mergeadas", "ok", f"{int(v + raros)} mergeadas na hora {r.get('hora')}")
    if ileg > 0:
        return achado("zero_mergeadas", "nao_medido", f"0 normais na hora {r.get('hora')}, mas {int(ileg)} de rótulo ilegível: pode haver mergeada")
    return achado("zero_mergeadas", "anomalia", f"0 mergeadas na hora {r.get('hora')} (hora completa)")


def regra_fila_baixa(funil):
    # vazio → sem hora com fila lida = não medido; ilegível → célula sem número = não medido (0 só quando o funil mediu 0)
    for r in reversed(horas_do_funil(funil)):
        c = r.get("fila")
        v = num(c.get("valor")) if isinstance(c, dict) else None
        if v is not None:
            if v < FILA_MIN:
                return achado("fila_baixa", "anomalia", f"fila despachável {v:g} < {FILA_MIN} (hora {r.get('hora')})")
            return achado("fila_baixa", "ok", f"fila despachável {v:g} (hora {r.get('hora')})")
    return achado("fila_baixa", "nao_medido", "fila despachável sem leitura em nenhuma hora da janela")


def regra_maquina_cheia(funil, disco_livre_gb, hora_atual):
    """-> lista de achados: um por máquina medida + um do disco. `hora_atual` = hora LOCAL (0-23) de agora: a série `horas.ram` do funil tem 24 posições, uma por hora local do dia."""
    out = []
    rec = funil.get("recursos") if isinstance(funil, dict) else None
    hosts = rec.get("hosts") if isinstance(rec, dict) and rec.get("estado") == "ok" else None
    if not isinstance(hosts, dict) or not hosts:
        out.append(achado("maquina_cheia", "nao_medido", "CPU/RAM por máquina sem leitura (recursos ausente, ilegível ou sem hosts)"))
    else:
        cheias, medidas, cegas = [], 0, []
        for nome in sorted(hosts):
            h = hosts[nome]
            serie = (h.get("horas") or {}).get("ram") if isinstance(h, dict) and h.get("estado") == "ok" and isinstance(h.get("horas"), dict) else None
            vals = [num(x) for x in serie] if isinstance(serie, list) else []
            ult = [(i, x) for i, x in enumerate(vals) if x is not None]
            # vazio → sem nenhuma leitura = sem leitura; ilegível/velha (ou de uma hora que ainda não chegou) → também sem leitura: a última leitura conhecida nunca vale como «agora»
            if not ult or not 0 <= hora_atual - ult[-1][0] <= RAM_VELHA_H:
                cegas.append(nome if not ult else f"{nome} (última leitura às {ult[-1][0]}h)")
                continue
            medidas += 1
            if ult[-1][1] >= RAM_ALTA:
                cheias.append(f"{nome} {ult[-1][1]:g}% às {ult[-1][0]}h")
        if cheias:
            out.append(achado("maquina_cheia", "anomalia", "RAM cheia: " + ", ".join(cheias)))
        elif medidas:
            out.append(achado("maquina_cheia", "ok", f"RAM < {RAM_ALTA:g}% em {medidas} máquina(s)" + (f"; sem leitura: {', '.join(cegas)}" if cegas else "")))
        else:
            out.append(achado("maquina_cheia", "nao_medido", "nenhuma máquina com RAM lida: " + ", ".join(cegas)))
    if disco_livre_gb is None:
        out.append(achado("disco_baixo", "nao_medido", "disco da cidade sem leitura"))
    elif disco_livre_gb < DISCO_MIN_GB:
        out.append(achado("disco_baixo", "anomalia", f"disco livre {disco_livre_gb:.1f} GiB < {DISCO_MIN_GB:g} GiB"))
    else:
        out.append(achado("disco_baixo", "ok", f"disco livre {disco_livre_gb:.1f} GiB"))
    return out


def regra_ritmo(estado_arq, dado, agora):
    """O limitador. estado_arq/dado vêm de ler_json(PACE_FILE)."""
    k = "conta_fora_do_ritmo"
    if estado_arq == "ausente":
        return [achado(k, "nao_medido", "limitador: sem leitura do ritmo semanal (.gc/token-pace.json não existe)")]
    if estado_arq != "ok" or not isinstance(dado, dict):
        return [achado(k, "nao_medido", f"limitador: ritmo semanal ilegível ({one(dado if estado_arq != 'ok' else 'não é objeto', 100)})")]
    g = num(dado.get("gerado_em"))
    if g is None or agora - g > PACE_MAX_AGE_S or g > agora + 300:
        return [achado(k, "nao_medido", "limitador: ritmo semanal velho ou sem carimbo válido")]
    contas = dado.get("contas")
    if not isinstance(contas, dict) or not contas:
        return [achado(k, "nao_medido", "limitador: arquivo sem contas")]
    fora, ok, cegas = [], 0, []
    for nome in sorted(contas):
        c = contas[nome]
        u = num(c.get("usado_pct")) if isinstance(c, dict) else None
        d = num(c.get("decorrido_pct")) if isinstance(c, dict) else None
        # u > 100 NÃO é «sem leitura»: a conta passou da cota, que é o pior fora-do-ritmo (inclusive 100,4 por arredondamento). Só negativo/não finito/ausente é ilegível.
        if u is None or d is None or u < 0 or not (0 <= d <= 100):
            cegas.append(str(nome))
        elif u - d > RITMO_FOLGA:
            fora.append(f"{nome} {u:g}% usado com {d:g}% da semana")
        else:
            ok += 1
    if fora:
        return [achado(k, "anomalia", "fora do ritmo: " + "; ".join(fora))]
    if ok:
        return [achado(k, "ok", f"{ok} conta(s) no ritmo" + (f"; sem leitura: {', '.join(cegas)}" if cegas else ""))]
    return [achado(k, "nao_medido", "limitador: nenhuma conta com leitura válida: " + ", ".join(cegas))]


def disco_livre_gib():
    """GiB livres na cidade. Vazio → n/a; disco que não responde ou valor torto/nan/inf do ambiente → None = «não medido», nunca «cheio» nem «vazio». GiB (2**30), a unidade do piso de 6144 MB do heavy-guard."""
    disco = os.environ.get("PCI_DISK_FREE_GB")  # de teste
    try:
        return num(float(disco)) if disco is not None else shutil.disk_usage(CITY).free / 2**30
    except (OSError, ValueError):
        return None


def avaliar(funil, pace, agora, disco_livre_gb, hora_zero_vista=None):
    achados = [regra_zero_mergeadas(funil, hora_zero_vista), regra_fila_baixa(funil)]
    achados += regra_maquina_cheia(funil, disco_livre_gb, time.localtime(agora).tm_hour)
    achados += regra_ritmo(pace[0], pace[1], agora)
    return achados


# ---------------------------------------------------------------- efeitos

def avisar(titulo, corpo, prio="4"):
    """True = o aviso chegou ao canal do humano; qualquer outra coisa diz no stderr e devolve False: quem chama repete, nunca dá por enviado.
    O notify sai 0 em todo caminho que NÃO empurrou (segurado, dedup, resumo) e roteia por palavra da mensagem, com o resumo como padrão: sozinho, rc 0 não diz nada. Por isso a chamada leva NOTIFY_FORCE_PUSH=1 (aviso de produção tem de vibrar o celular, não ir ao resumo) e NOTIFY_STRICT_EXIT=1 (um rc por desfecho)."""
    rc, _, err = sh([NOTIFY, "-t", titulo, "-p", prio, corpo], timeout=30, env={"NOTIFY_FORCE_PUSH": "1", "NOTIFY_STRICT_EXIT": "1"})
    if rc not in NOTIFY_ENTREGUE:
        print(f"production-checkin: o notify NÃO entregou (rc {rc}: {NOTIFY_RC.get(rc, 'transporte ou desfecho que não conheço')}): {one(titulo + ': ' + corpo, 140)} {one(err, 100)}", file=sys.stderr)
    return rc in NOTIFY_ENTREGUE


def falha_bd(oque, rc, err):
    print(f"production-checkin: bd {oque} falhou (rc {rc}): {one(err, 160)}", file=sys.stderr)


def bead_aberta():
    """-> id | '' (não há) | None (o bd não respondeu: não cria, o tick seguinte repete). «Viva» = qualquer status que não é fechado: a bead que um dog pegou continua sendo A bead."""
    rc, out, err = sh([BD, "-C", CITY, "list", "--label", KINDS_LABEL, "--status", STATUS_VIVOS, "--limit", "0", "--json"])
    if rc != 0:
        falha_bd("list", rc, err)
        return None
    try:
        rows = json.loads(out)
    except (ValueError, RecursionError):
        rows = None
    if not isinstance(rows, list):
        falha_bd("list", rc, "resposta que não é uma lista JSON")
        return None
    ids = [x["id"] for x in rows if isinstance(x, dict) and isinstance(x.get("id"), str)]
    if rows and not ids:  # há linhas mas nenhuma com `id` legível: o formato do --json mudou; «não há bead» seria um palpite que cria bead duplicada
        falha_bd("list", rc, "linhas sem `id` em texto: formato do --json mudou?")
        return None
    return ids[0] if ids else ""


def acordar(anomalias):
    """Bead para o pool (ou comentário na viva). -> id | None (a causa já foi ao stderr)."""
    texto = "; ".join(f"{a['kind']}: {a['texto']}" for a in anomalias)
    bid = bead_aberta()
    if bid is None:
        return None
    if bid:
        rc, _, err = sh([BD, "-C", CITY, "comment", bid, "production-checkin: " + one(texto, 700)])
        if rc != 0:
            falha_bd("comment", rc, err)
        return bid if rc == 0 else None
    desc = (f"O check-in de produção (script, custo zero) mediu: {one(texto, 900)}\n\n"
            "O QUE FAZER (sessão curta, uma só): confirmar a anomalia no artefato (`python3 -I $GC_CITY_PATH/scripts/production-funnel.py` e, conforme o caso, "
            "`gate-queue-composition.sh`, `df -h /`, a fila do Pilot), achar a causa e abrir/rotear a bead que a conserta; se for o limitador, olhar `.gc/token-pace.json`. "
            "Não é para o Mayor: só `gc session nudge mayor/` se a causa estiver fora do seu alcance. Feche esta bead com o que mediu. Regras: docs/runbooks/production-checkin.md.")
    rc, out, err = sh([BD, "-C", CITY, "create", "--title", f"Check-in de produção: {', '.join(a['kind'] for a in anomalias)}", "--type", "task", "--priority", "0",
                     "--silent", "--actor", "production-checkin", "--description", desc,
                     "--labels", f"{KINDS_LABEL},lane:small",  # sem story:approved/exec:auto: aprovação é do Athos, a rota é o `gc.routed_to`
                     "--metadata", json.dumps({"gc.routed_to": ROUTE})])
    novo = out.strip().splitlines()[-1] if rc == 0 and out.strip() else ""
    if not re.fullmatch(r"[A-Za-z0-9._-]+", novo):
        falha_bd("create", rc, err or f"id ilegível: {one(out, 80)}")
        return None
    return novo


def rodar_funil():
    """-> ('ok', funil) | ('cego', motivo). Funil que falha, estoura o prazo ou devolve outra coisa que um objeto com `horas` é rodada CEGA, nunca «nada a reportar»."""
    rc, out, err = sh([sys.executable, "-I", FUNNEL, "--json", "--dias", "1", "--horas", "3"], timeout=FUNNEL_TIMEOUT_S)
    if rc != 0:
        return "cego", f"o funil saiu com rc {rc}: {one(err, 160)}"
    try:
        d = json.loads(out)
    except (ValueError, RecursionError):
        return "cego", "o funil devolveu JSON ilegível"
    if not isinstance(d, dict) or not isinstance(d.get("horas"), list):
        return "cego", "o funil devolveu um JSON sem `horas`"
    return "ok", d


# ---------------------------------------------------------------- rodada

def carregar_estado():
    """-> (estado, nota). Três estados, nunca dois: lido = (dict, ""); arquivo ausente = ({}, ""), a 1ª rodada, sem nada a dizer; ilegível, ou lido mas não é um objeto JSON = ({}, nota com a causa). A rodada recomeça do zero e quem chama TEM de dizer isso: ela regrava o estado no fim (a menos que seja `--dry-run` ou a gravação falhe) e aí a pista some."""
    # vazio (arquivo ausente) → ({}, "") sem nota: é a 1ª rodada; falhou/ilegível (JSON torto, arquivo de 0 bytes, permissão, pasta no lugar) ou lido mas não é objeto → ({}, nota com a causa): nunca o mesmo resultado que «vazio»
    est, d = ler_json(os.path.join(STATE_DIR, "state.json"))
    if est == "ok" and isinstance(d, dict):
        return d, ""
    if est == "ausente":
        return {}, ""
    causa = d if est == "ilegivel" else f"lido, mas não é um objeto JSON: {type(d).__name__}"
    return {}, f"estado anterior ilegível ({causa}): recomeçou do zero (cadência, cooldowns dos avisos, bead pendente e hora examinada voltaram ao início)"


def gravar_estado(st):
    """True = gravou. Disco cheio ou permissão: diz no stderr e devolve False, que o chamador conta como falha visível (exit 3), nunca como sucesso."""
    try:
        escrever_atomico(os.path.join(STATE_DIR, "state.json"), st)
        return True
    except (OSError, TypeError, ValueError) as e:
        print(f"production-checkin: não gravei o estado ({type(e).__name__}: {one(e, 100)}): o cooldown pode se perder e o aviso repetir", file=sys.stderr)
        return False


def entregar(devidas, ativas, st, agora, res):
    """Leva as anomalias `devidas` a alguém: (1) bead ou comentário, UMA vez por ocorrência (o id fica em `bead` no registro até o notify sair, para o tick seguinte não comentar de novo); (2) o notify. True = chegou a quem faz alguma coisa (bead existe E notify rc 0). Se a bd falhou o notify sai assim mesmo, com «bead NÃO criada», no máximo 1 a cada 3 h (`sem_bead_avisado`): o notify não depende do Dolt; ainda assim devolve False, porque o pool não foi acordado."""
    pend = [a for a in devidas if not ativas[a["kind"]].get("bead")]
    if pend:
        bid = acordar(pend)
        for a in pend if bid else []:
            ativas[a["kind"]]["bead"] = bid
    sem_bead = [a for a in devidas if not ativas[a["kind"]].get("bead")]
    beads = sorted({ativas[a["kind"]]["bead"] for a in devidas if ativas[a["kind"]].get("bead")})
    res["bead"] = None if sem_bead else beads[0]
    texto = "; ".join(f"{a['kind']}: {a['texto']}" for a in devidas)
    if sem_bead:
        ult = num(st.get("sem_bead_avisado"))
        if (ult is None or agora - ult >= COOLDOWN_AVISO_S) and avisar("Check-in de produção: anomalia SEM bead", one(texto + " · bead NÃO criada (bd falhou): tento criar a cada 5 min; este aviso só repete em 3 h", 400)):
            st["sem_bead_avisado"] = agora
        return False
    if not avisar("Check-in de produção: anomalia", one(f"{texto} · bead {', '.join(beads)}", 400)):
        return False  # a bead existe e fica anotada: o tick seguinte repete só o notify
    for a in devidas:
        ativas[a["kind"]].update(ultimo_aviso=agora, bead=None)
    return True


def rodada(agora, forcar, dry):
    st, nota_estado = carregar_estado()
    if nota_estado:  # `res` (onde a nota também vai, em `nota_estado`) só chega a quem roda com --json; o launchd lê stdout e stderr, e sem esta linha a rodada recomeçava do zero em silêncio (ga-1dd5hvr)
        print(f"production-checkin: {nota_estado}", file=sys.stderr)
    cad = CADENCIA_MIN
    ultimo = num(st.get("ultima_rodada"))
    if not forcar and ultimo is not None and 0 <= agora - ultimo < cad * 60:
        return 0, {"rodou": False, "motivo": f"ainda não é a hora (cadência {cad} min)", "cadencia_min": cad}

    estado_f, funil = rodar_funil()
    res = {"rodou": True, "cadencia_min": cad, "dry_run": dry, "nota_estado": nota_estado}
    if estado_f == "cego":
        res.update(cego=True, motivo=funil)
        st["ultima_rodada"] = agora  # rodada cega segue a cadência de 60 min (o funil pode levar minutos; repetir a cada tick o empilharia)
        if not dry and (num(st.get("cego_avisado")) is None or agora - st["cego_avisado"] >= COOLDOWN_CEGO_S):
            if avisar("Check-in de produção CEGO", f"Não consegui ler o funil: {one(funil, 220)}. Silêncio aqui NÃO é produção saudável."):
                st["cego_avisado"] = agora
        if not dry:
            gravar_estado(st)
        return 1, res

    achados = avaliar(funil, ler_json(PACE_FILE), agora, disco_livre_gib(), st.get("hora_zero_vista"))
    anom = [a for a in achados if a["estado"] == "anomalia"]
    res["achados"] = achados

    # ciclo de vida: anomalia que sumiu = resolvida; não medido NÃO resolve (só anomalia lida como ok resolve)
    bruto = st.get("anomalias") if isinstance(st.get("anomalias"), dict) else {}
    ativas = {k: v for k, v in bruto.items() if isinstance(v, dict)}  # entrada torta recomeça: avisa de novo, nunca estoura
    por_estado = {a["kind"]: a["estado"] for a in achados}
    for k in list(ativas):
        if por_estado.get(k) == "ok":
            del ativas[k]
    devidas = []
    for a in anom:
        reg = ativas.setdefault(a["kind"], {"desde": agora, "ultimo_aviso": None})
        ult = num(reg.get("ultimo_aviso"))
        if ult is None or agora - ult >= COOLDOWN_AVISO_S:
            devidas.append(a)
    res["avisar_agora"] = [a["kind"] for a in devidas]

    entregue = True
    if devidas and not dry:
        entregue = entregar(devidas, ativas, st, agora, res)
    res["entregue"] = entregue
    if entregue:  # a cadência e as horas examinadas só andam quando o que foi medido chegou a alguém; senão o tick de 5 min seguinte mede de novo
        st["ultima_rodada"] = agora
        # vazio/sem `ate` → a marca fica onde estava; a marca nunca passa de uma hora sem leitura (a regra devolve em `ate` até onde examinou)
        ate = next((a.get("ate") for a in achados if a["kind"] == "zero_mergeadas"), None)
        if isinstance(ate, str):
            st["hora_zero_vista"] = ate
    st["anomalias"] = ativas
    if dry:
        return 0, res
    return (0 if entregue else 3) if gravar_estado(st) else 3, res


def main(argv=None):
    ap = argparse.ArgumentParser(description="check-in de produção de custo zero (ga-nx5cqvk.4)")
    ap.add_argument("--dry-run", action="store_true", help="só calcula e imprime: não escreve estado, não cria bead, não avisa")
    ap.add_argument("--force", action="store_true", help="mede agora, mesmo antes da hora da cadência")
    ap.add_argument("--json", action="store_true", help="imprime a decisão inteira em JSON")
    ap.add_argument("--agora", type=float, help="epoch do instante (teste)")
    try:
        a = ap.parse_args(argv)
    except SystemExit as e:
        return 2 if e.code else 0
    lock = None
    if not a.dry_run:
        # pasta/lock que não abrem → exit 3 com a causa; o exit 1 é só da rodada cega (funil ilegível) e um traceback não pode se passar por ele
        try:
            os.makedirs(STATE_DIR, exist_ok=True)
            lock = open(os.path.join(STATE_DIR, "lock"), "w")
        except OSError as e:
            print(f"production-checkin: NÃO MEDI: não abri a pasta de estado {STATE_DIR}: {one(e, 160)}", file=sys.stderr)
            return 3
        try:
            fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except OSError:
            print("production-checkin: outra instância está rodando")  # instância única: a outra mede, esta não repete
            return 0
    agora = a.agora if a.agora is not None else time.time()
    rc, res = rodada(agora, a.force, a.dry_run)
    if a.json:
        print(json.dumps(res, ensure_ascii=False, sort_keys=True))
    elif not res.get("rodou"):
        print(f"production-checkin: {res['motivo']}")
    elif res.get("cego"):
        print(f"production-checkin: CEGO — {one(res['motivo'], 160)}")
    else:
        anom = [x["kind"] for x in res["achados"] if x["estado"] == "anomalia"]
        nm = [x["kind"] for x in res["achados"] if x["estado"] == "nao_medido"]
        print(f"production-checkin: {'ANOMALIA ' + ','.join(anom) if anom else 'ok'} · cadência={res['cadencia_min']}min" + (f" · sem leitura: {','.join(nm)}" if nm else "")
              + ("" if res.get("entregue", True) else f" · NÃO ENTREGUE (bead={res.get('bead') or 'NÃO criada'}; a causa está no stderr)"))
    return rc


if __name__ == "__main__":
    sys.exit(main())
