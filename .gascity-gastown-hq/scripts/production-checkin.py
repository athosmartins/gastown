#!/usr/bin/env -S python3 -I
"""production-checkin.py — o check-in de produção como script de custo zero (ga-nx5cqvk.4, decisão 6 do épico ga-nx5cqvk). Python 3.9+, só biblioteca padrão.

Contents
  Por quê · O que faz · Anomalias · Cadência · Efeitos · Env · Códigos

POR QUÊ  O Mayor conferia a produção num cron horário: cada conferência custa tokens (leitura do funil + raciocínio) mesmo quando nada mudou. Aqui a medida é script, sem modelo; só uma ANOMALIA acorda uma sessão curta de pool, nunca o Mayor.
O QUE FAZ  Roda `production-funnel.py --json` (só lê), aplica as regras abaixo e decide, por rodada: nada a fazer · anomalia nova (bead para o pool + notify). Substitui o cron horário do Mayor quando o job estiver carregado.
ANOMALIAS  Cada regra tem TRÊS estados: anomalia · ok · não medido. «Não medido» nunca vira ok nem anomalia: não acorda ninguém, aparece no JSON com o motivo.
  zero_mergeadas      a última hora COMPLETA não teve nenhuma mergeada (normais + consertos raro-de:*). Rótulo ilegível com 0 normais = não medido (a ilegível pode ser uma normal).
  fila_baixa          a fila despachável (média da hora mais recente com leitura) está abaixo de 20.
  maquina_cheia       RAM >= 90% na hora mais recente de uma máquina medida; CPU não conta (o mini fica a 90% o dia todo, é o trabalho). Mais `disco_baixo`: < 6 GB livres na cidade (o piso do heavy-guard).
  conta_fora_do_ritmo o limitador: uma conta usou da semana mais do que a fração da semana que já passou (+5 pontos de folga). Fonte: `.gc/token-pace.json` (contrato abaixo); sem o arquivo = não medido.
CONTRATO DO RITMO  `.gc/token-pace.json` = {"gerado_em": <epoch>, "contas": {"<conta>": {"usado_pct": 0..100, "decorrido_pct": 0..100}}}. Quem o grava é o medidor da ga-nx5cqvk.1 / o freio da .5; arquivo velho (> 6 h), torto ou ausente = não medido.
CADÊNCIA  O job roda a cada 5 min e o script só mede quando passaram 60 min da última medida (o ritmo do cron antigo); `--force` mede já. A cadência por presença do Athos e o resumo do dia entram na ga-nx5cqvk.4.2.
EFEITOS  Anomalia nova ou que persiste depois de 3 h: UMA bead P0 (task, origem:production-checkin, roteada a `gastown.dog` por `gc.routed_to`, sem rótulo de aprovação; 1 aberta por vez, as seguintes viram comentário) e UM notify P4. O aviso só conta como dado se o notify saiu (rc 0): senão repete na rodada seguinte. Funil ilegível ou que não rodou = rodada CEGA: notify (1 a cada 6 h) e exit 1; silêncio aqui NÃO é produção saudável. Estado em `.gc/production-checkin/state.json` (escrita atômica, instância única por flock). `--dry-run` só calcula e imprime: não escreve estado, não cria bead, não avisa.
Env: GC_CITY_PATH · PCI_ROUTE (rota da bead, padrão gastown.dog) · de teste: PCI_FUNNEL · PCI_BD · PCI_NOTIFY · PCI_PACE_FILE · PCI_STATE_DIR · PCI_DISK_FREE_GB.
CÓDIGOS  0 rodou (ou ainda não era a hora) · 1 rodada cega · 2 uso.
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
DISCO_MIN_GB = 6.0
RITMO_FOLGA = 5.0             # pontos percentuais de uso acima da fração decorrida da semana
PACE_MAX_AGE_S = 6 * 3600
COOLDOWN_AVISO_S = 3 * 3600
COOLDOWN_CEGO_S = 6 * 3600
FUNNEL_TIMEOUT_S = 420        # o funil mediu 9 s a 43 s; o pior caso documentado passa de 6 min
CADENCIA_MIN = 60
KINDS_LABEL = "origem:production-checkin"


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


def sh(argv, timeout=60):
    """(rc, stdout, stderr). Prazo, binário ausente ou erro de SO = rc 255 com o motivo no stderr: nunca vira sucesso."""
    try:
        p = subprocess.run(argv, capture_output=True, text=True, timeout=timeout, stdin=subprocess.DEVNULL)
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


def regra_zero_mergeadas(funil):
    # vazio → sem hora completa = não medido; ilegível → célula sem número = não medido (0 só quando o funil mediu 0)
    completas = [r for r in horas_do_funil(funil) if r.get("parcial") is False]
    if not completas:
        return achado("zero_mergeadas", "nao_medido", "nenhuma hora completa na janela do funil")
    r = completas[-1]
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


def regra_maquina_cheia(funil, disco_livre_gb):
    """-> lista de achados: um por máquina medida + um do disco."""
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
            ult = [x for x in vals if x is not None]
            if not ult:
                cegas.append(nome)
                continue
            medidas += 1
            if ult[-1] >= RAM_ALTA:
                cheias.append(f"{nome} {ult[-1]:g}%")
        if cheias:
            out.append(achado("maquina_cheia", "anomalia", "RAM cheia: " + ", ".join(cheias)))
        elif medidas:
            out.append(achado("maquina_cheia", "ok", f"RAM < {RAM_ALTA:g}% em {medidas} máquina(s)" + (f"; sem leitura: {', '.join(cegas)}" if cegas else "")))
        else:
            out.append(achado("maquina_cheia", "nao_medido", "nenhuma máquina com RAM lida: " + ", ".join(cegas)))
    if disco_livre_gb is None:
        out.append(achado("disco_baixo", "nao_medido", "disco da cidade sem leitura"))
    elif disco_livre_gb < DISCO_MIN_GB:
        out.append(achado("disco_baixo", "anomalia", f"disco livre {disco_livre_gb:.1f} GB < {DISCO_MIN_GB:g} GB"))
    else:
        out.append(achado("disco_baixo", "ok", f"disco livre {disco_livre_gb:.1f} GB"))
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
        if u is None or d is None or not (0 <= u <= 100) or not (0 <= d <= 100):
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


def avaliar(funil, pace, agora, disco_livre_gb):
    achados = [regra_zero_mergeadas(funil), regra_fila_baixa(funil)]
    achados += regra_maquina_cheia(funil, disco_livre_gb)
    achados += regra_ritmo(pace[0], pace[1], agora)
    return achados


# ---------------------------------------------------------------- efeitos

def avisar(titulo, corpo, prio="4"):
    """True = o notify saiu (rc 0). Qualquer outra coisa diz no stderr e devolve False: quem chama repete, nunca dá por enviado."""
    rc, _, err = sh([NOTIFY, "-t", titulo, "-p", prio, corpo], timeout=30)
    if rc != 0:
        print(f"production-checkin: o notify falhou (rc {rc}): {one(titulo + ': ' + corpo, 140)} {one(err, 100)}", file=sys.stderr)
    return rc == 0


def bead_aberta():
    """-> id | '' (não há) | None (o bd não respondeu: não cria, repete na rodada seguinte)."""
    rc, out, _ = sh([BD, "-C", CITY, "list", "--label", KINDS_LABEL, "--status", "open", "--limit", "0", "--json"])
    if rc != 0:
        return None
    try:
        rows = json.loads(out)
    except (ValueError, RecursionError):
        return None
    if not isinstance(rows, list):
        return None
    ids = [x["id"] for x in rows if isinstance(x, dict) and isinstance(x.get("id"), str)]
    return ids[0] if ids else ""


def acordar(anomalias):
    """Bead para o pool (ou comentário na aberta). -> id | None."""
    texto = "; ".join(f"{a['kind']}: {a['texto']}" for a in anomalias)
    bid = bead_aberta()
    if bid is None:
        return None
    if bid:
        return bid if sh([BD, "-C", CITY, "comment", bid, "production-checkin: " + one(texto, 700)])[0] == 0 else None
    desc = (f"O check-in de produção (script, custo zero) mediu: {one(texto, 900)}\n\n"
            "O QUE FAZER (sessão curta, uma só): confirmar a anomalia no artefato (`python3 -I $GC_CITY_PATH/scripts/production-funnel.py` e, conforme o caso, "
            "`gate-queue-composition.sh`, `df -h /`, a fila do Pilot), achar a causa e abrir/rotear a bead que a conserta; se for o limitador, olhar `.gc/token-pace.json`. "
            "Não é para o Mayor: só `gc session nudge mayor/` se a causa estiver fora do seu alcance. Feche esta bead com o que mediu. Regras: docs/runbooks/production-checkin.md.")
    rc, out, _ = sh([BD, "-C", CITY, "create", "--title", f"Check-in de produção: {', '.join(a['kind'] for a in anomalias)}", "--type", "task", "--priority", "0",
                     "--silent", "--actor", "production-checkin", "--description", desc,
                     "--labels", f"{KINDS_LABEL},lane:small",  # sem story:approved/exec:auto: aprovação é do Athos, a rota é o `gc.routed_to`
                     "--metadata", json.dumps({"gc.routed_to": ROUTE})])
    novo = out.strip().splitlines()[-1] if rc == 0 and out.strip() else ""
    return novo if re.fullmatch(r"[A-Za-z0-9._-]+", novo) else None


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
    est, d = ler_json(os.path.join(STATE_DIR, "state.json"))
    if est == "ok" and isinstance(d, dict):
        return d, ""
    if est == "ausente":
        return {}, ""
    return {}, "estado anterior ilegível: recomeçou do zero"


def rodada(agora, forcar, dry):
    st, nota_estado = carregar_estado()
    cad = CADENCIA_MIN
    ultimo = num(st.get("ultima_rodada"))
    if not forcar and ultimo is not None and 0 <= agora - ultimo < cad * 60:
        return 0, {"rodou": False, "motivo": f"ainda não é a hora (cadência {cad} min)", "cadencia_min": cad}

    estado_f, funil = rodar_funil()
    res = {"rodou": True, "cadencia_min": cad, "dry_run": dry, "nota_estado": nota_estado}
    st["ultima_rodada"] = agora
    if estado_f == "cego":
        res.update(cego=True, motivo=funil)
        if not dry and (num(st.get("cego_avisado")) is None or agora - st["cego_avisado"] >= COOLDOWN_CEGO_S):
            if avisar("Check-in de produção CEGO", f"Não consegui ler o funil: {one(funil, 220)}. Silêncio aqui NÃO é produção saudável."):
                st["cego_avisado"] = agora
        if not dry:
            escrever_atomico(os.path.join(STATE_DIR, "state.json"), st)
        return 1, res

    disco = os.environ.get("PCI_DISK_FREE_GB")
    try:
        livre = float(disco) if disco is not None else shutil.disk_usage(CITY).free / 1e9
    except (OSError, ValueError):
        livre = None  # disco sem leitura = não medido, nunca «cheio» nem «vazio»
    achados = avaliar(funil, ler_json(PACE_FILE), agora, livre)
    anom = [a for a in achados if a["estado"] == "anomalia"]
    res["achados"] = achados

    # ciclo de vida: anomalia que sumiu = resolvida; não medido NÃO resolve (só anomalia lida como ok resolve)
    ativas = st.get("anomalias") if isinstance(st.get("anomalias"), dict) else {}
    por_estado = {a["kind"]: a["estado"] for a in achados}
    for k in list(ativas):
        if por_estado.get(k) == "ok":
            del ativas[k]
    avisar_agora = []
    for a in anom:
        reg = ativas.setdefault(a["kind"], {"desde": agora, "ultimo_aviso": None})
        ult = num(reg.get("ultimo_aviso"))
        if ult is None or agora - ult >= COOLDOWN_AVISO_S:
            avisar_agora.append(a)
    res["avisar_agora"] = [a["kind"] for a in avisar_agora]

    if avisar_agora and not dry:
        bid = acordar(avisar_agora)
        res["bead"] = bid
        corpo = "; ".join(f"{a['kind']}: {a['texto']}" for a in avisar_agora) + (f" · bead {bid}" if bid else " · bead NÃO criada (bd falhou), repito na rodada seguinte")
        if bid and avisar("Check-in de produção: anomalia", one(corpo, 400)):
            for a in avisar_agora:
                ativas[a["kind"]]["ultimo_aviso"] = agora
    st["anomalias"] = ativas
    if not dry:
        escrever_atomico(os.path.join(STATE_DIR, "state.json"), st)
    return 0, res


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
    os.makedirs(STATE_DIR, exist_ok=True) if not a.dry_run else None
    lock = None
    if not a.dry_run:
        lock = open(os.path.join(STATE_DIR, "lock"), "w")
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
        print(f"production-checkin: {'ANOMALIA ' + ','.join(anom) if anom else 'ok'} · cadência={res['cadencia_min']}min" + (f" · sem leitura: {','.join(nm)}" if nm else ""))
    return rc


if __name__ == "__main__":
    sys.exit(main())
