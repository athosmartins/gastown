#!/usr/bin/env -S python3 -I
"""production-funnel.py — o funil de produção contra a meta do Athos (06/12, até 20/12), por hora e por dia. ga-le91q43. Python 3.9+, só biblioteca padrão.

Contents
  Uso · Os 8 indicadores · Três estados · Saída

USO  production-funnel.py [--city DIR] [--agora ISO|epoch] [--dias N=7] [--horas N=24] [--json]
  Sem --json imprime UMA linha (o placar); com --json, o relatório (contrato do cartão do painel). Só lê: não grava nada, não escreve em bead, não manda aviso.
  Dia e hora são os LOCAIS da máquina (os logs de texto carimbam hora local; os JSONL, UTC).

OS 8 INDICADORES  mergeadas 160/dia · despachadas 200 · enviadas ao gate 200 · revisadas 200 · aprovação na 1ª tentativa 80% · mergeadas no ar em ≤ 2 h 95% · fila despachável ≥ 20 · vagas ocupadas ≥ 80% por máquina.
  De onde vem cada um, a definição e o que fica de fora: docs/runbooks/production-funnel.md.
ERRO × VAZIO  cada célula é um valor medido (0 medido incluso) ou null com a `nota` do motivo. Fonte que não abre, que não cobre a janela inteira (log girado) ou que falha dá null: nunca 0.
SAÍDA  exit 0 = relatório impresso (células null são válidas) · 2 = uso errado · 3 = erro interno nosso (mensagem no stderr, sem traceback).
"""
from __future__ import annotations

import argparse
import bisect
import calendar
import datetime
import json
import os
import re
import subprocess
import sys
import time

DEFAULT_CITY = "/Users/athos/gt/.gascity-gastown-hq"
META_ATE = "2026-12-20"
METAS = {"mergeadas": 160, "despachadas": 200, "enviadas": 200, "revisadas": 200, "aprovacao_1a": 80, "no_ar_2h": 95, "fila": 20, "vagas": 80}
TIPO = {"aprovacao_1a": "pct", "no_ar_2h": "pct", "vagas": "pct", "fila": "nivel"}  # o resto é "taxa": a meta é POR DIA e o esperado cresce com o relógio
PISO = {"taxa": 0.7, "nivel": 0.7, "pct": 0.9}  # amarelo a partir de PISO × esperado; abaixo disso, vermelho
MIN_FRAC, MIN_N, NO_AR_S, NOITE = 0.1, 5, 7200, (20, 8)  # sem status: janela com <10% decorrido e % com n<5 · NO_AR_S: prazo do indicador 6 · NOITE: o MBP só conta nas vagas das 20 às 08 h
BD_BIN, GC_BIN = os.environ.get("BD_BIN", "bd"), os.environ.get("GC_BIN", "gc")
SEMAFORO = {"verde": "🟢", "amarelo": "🟡", "vermelho": "🔴", None: "⚪"}
PILOT_TS = re.compile(r"^\[(\d{4}-\d\d-\d\d \d\d:\d\d:\d\d)\] ")
DESPACHO = re.compile(r"\[pilot-dispatcher\] +Dispatch complete(?: \([a-z-]+\))?: ")  # as 3 formas (sling, node, rig-native) são exclusivas por despacho
FILA = re.compile(r"Emitted dispatchable queue .*\(count=(\d+),")
ID_OK = re.compile(r"[a-z0-9][a-z0-9._-]{0,63}")  # id de bead que vai em argv do bd: o que não casa não é consultado e entra em `sem_leitura`


def tipo(k):
    return TIPO.get(k, "taxa")


def _local(s):
    """Epoch de um carimbo `YYYY-MM-DD HH:MM:SS` em hora local, ou None se não é data de verdade."""
    try:
        return time.mktime(time.strptime(s, "%Y-%m-%d %H:%M:%S"))
    except (TypeError, ValueError, OverflowError):
        return None


def _utc(s):
    """Epoch de um carimbo `YYYY-MM-DDTHH:MM:SSZ`, ou None."""
    try:
        return calendar.timegm(time.strptime(s, "%Y-%m-%dT%H:%M:%SZ"))
    except (TypeError, ValueError, OverflowError):
        return None


def iso(t):
    return None if t is None else time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime(t))


def _json(s):
    """O objeto JSON de `s` se for um dict, senão None (lixo, truncado, lista ou escalar valem o mesmo: ilegível)."""
    try:
        d = json.loads(s)
    except ValueError:
        return None
    return d if isinstance(d, dict) else None


def run(argv, timeout, env=None):
    """-> (rc, stdout); (None, "") quando não rodou ou estourou o prazo."""
    # vazio → (rc, ""): rodou e não imprimiu nada; falhou → (None, ""): quem chama lê "não medido", nunca resposta vazia
    try:
        p = subprocess.run(argv, capture_output=True, text=True, errors="replace", timeout=timeout, env=env)
    except (OSError, subprocess.SubprocessError):
        return None, ""
    return p.returncode, p.stdout


class Fonte:
    """Uma fonte lida. estado ok|ausente|ilegivel; desde/ate = 1º e último carimbo (epoch); ev = [(ts, tipo, dado)]."""

    def __init__(self, nome):
        self.nome, self.estado, self.desde, self.ate, self.ilegiveis, self.ev = nome, "ok", None, None, 0, []

    def cobre(self, ini):
        return self.estado == "ok" and self.desde is not None and self.desde <= ini

    def motivo(self):
        if self.estado != "ok":
            return "%s %s" % (self.nome, self.estado)
        return "%s sem registro datado" % self.nome if self.desde is None else "%s só cobre desde %s" % (self.nome, iso(self.desde))

    def resumo(self):
        return {"estado": self.estado, "desde": iso(self.desde), "ate": iso(self.ate), "ilegiveis": self.ilegiveis}


def ler_pilot(path):
    """pilot-dispatcher.log (hora local): despachos (`Dispatch complete`) e amostras da fila despachável (`Emitted dispatchable queue … count=N`)."""
    f, ult = Fonte("pilot_log"), None
    # vazio → ok sem eventos (0 medido nas janelas que o log cobre); falhou/ilegível → ausente (ENOENT) / ilegivel (outro erro) e nenhum evento: as janelas saem null
    try:
        with open(path, encoding="utf-8", errors="replace") as fh:
            for ln in fh:
                if ln[:1] != "[":
                    continue
                ult = ln
                if f.desde is None:
                    f.desde = _local(ln[1:20])
                m = FILA.search(ln) if "dispatchable queue" in ln else None
                if not m and not ("Dispatch complete" in ln and DESPACHO.search(ln)):
                    continue
                t = _local(ln[1:20])
                if t is None:
                    f.ilegiveis += 1
                else:
                    f.ev.append((t, "fila" if m else "despacho", int(m.group(1)) if m else 1))
    except FileNotFoundError:
        f.estado, f.ev = "ausente", []
    except OSError:
        f.estado, f.ev = "ilegivel", []
    f.ate = _local(ult[1:20]) if ult else None
    return f


def ler_gate(path):
    """quality-gate.jsonl (UTC): `guard_queued` = enviada ao gate; `dispatcher_complete` PASS|FAIL fora do dry-run = veredito (um por gate_run)."""
    f, runs = Fonte("gate_jsonl"), set()
    # vazio → ok sem eventos (0 medido nas janelas que o arquivo cobre); falhou/ilegível → ausente/ilegivel e nenhum evento; linha com palavra-chave que não é JSON com ts → ilegiveis, nunca omitida
    try:
        with open(path, encoding="utf-8", errors="replace") as fh:
            for ln in fh:
                if f.desde is None:
                    d0 = _json(ln)
                    f.desde = _utc(d0.get("ts")) if d0 else None
                if '"guard_queued"' not in ln and '"dispatcher_complete"' not in ln:
                    continue
                d = _json(ln)
                t = _utc(d.get("ts")) if d else None
                if t is None:
                    f.ilegiveis += 1
                    continue
                f.ate = t
                if d.get("event") == "guard_queued":
                    f.ev.append((t, "enviada", d))
                elif d.get("event") == "dispatcher_complete" and str(d.get("dry_run")) != "1" and d.get("result") in ("PASS", "FAIL"):
                    if not d.get("gate_run") or d["gate_run"] not in runs:  # o mesmo gate_run duas vezes é um veredito só; sem gate_run não há como dedupar
                        runs.add(d.get("gate_run"))
                        f.ev.append((t, "veredito", d))
                        if not isinstance(d.get("bead"), str) or not d["bead"].strip():
                            f.ilegiveis += 1  # conta nas revisadas/mergeadas mas não tem bead para a 1ª tentativa: aparece em `ilegiveis`, não some
    except FileNotFoundError:
        f.estado, f.ev = "ausente", []
    except OSError:
        f.estado, f.ev = "ilegivel", []
    return f


def ler_entrega(city, merges, agora):
    """merges {bead: (epoch do merge, rig)} -> ({bead: no_prazo|atrasada|pendente}, nº de beads sem leitura). Bead sem leitura NÃO entra em nenhum lado."""
    paths = {"gascity": city}
    # vazio → só o HQ tem store (os beads dos outros rigs ficam sem leitura); falhou/ilegível → o mesmo, nunca "tudo no prazo"
    rc, out = run([GC_BIN, "--city", city, "rig", "list", "--json"], 30)
    try:
        for r in json.loads(out)["rigs"]:
            paths[r["name"]] = city if r.get("hq") else r["path"]
    except (ValueError, KeyError, TypeError, AttributeError):
        pass
    por_rig, res, sem = {}, {}, 0
    for b, (t, rig) in merges.items():
        por_rig.setdefault(rig, []).append(b)
    for rig, ids in por_rig.items():
        achados = {} if paths.get(rig) else None
        for i in range(0, len(ids), 300) if achados is not None else ():
            # vazio → `[]` válido: os beads não foram achados e ficam sem leitura (não são "entregues"); falhou/ilegível/não-lista → o rig inteiro fica sem leitura
            rc, out = run([BD_BIN, "-C", paths[rig], "list", "--all", "--limit", "0", "--json", "--id", ",".join(ids[i:i + 300])], 60)
            try:
                lin = json.loads(out) if rc == 0 else None
            except ValueError:
                lin = None
            if not isinstance(lin, list):
                achados = None
                break
            achados.update({r["id"]: r for r in lin if isinstance(r, dict) and isinstance(r.get("id"), str)})
        for b in ids:
            r, t = (achados or {}).get(b), merges[b][0]
            st = r.get("status") if r else None  # bead que o bd não devolveu, ou linha sem status, é "sem leitura": nunca "aberta"
            if not isinstance(st, str):
                est = None
            elif st == "closed":
                c = _utc(r.get("closed_at"))
                est = None if c is None else "no_prazo" if c - t <= NO_AR_S else "atrasada"
            else:
                est = "atrasada" if t + NO_AR_S <= agora else "pendente"
            if est:
                res[b] = est
            else:
                sem += 1
    return res, sem


def noite(agora):
    h = time.localtime(agora).tm_hour
    return h >= NOITE[0] or h < NOITE[1]


def ler_vagas(city, agora):
    """{host: {vivas, cap, pct, estado}} do INSTANTE: sessões vivas (`gc-session-ssh list-running`, uma por linha) ÷ `cap` do host."""
    cfg = os.environ.get("GC_SSH_CONFIG") or os.path.join(city, ".gc", "session-ssh.json")
    # vazio → config sem a chave `hosts` = {} (nada a medir); falhou/ilegível (não abre, não é JSON, `hosts` não é objeto) → nao_medido com o motivo, nunca 0 vagas ocupadas
    try:
        with open(cfg, encoding="utf-8") as fh:
            hosts = json.load(fh).get("hosts", {})
        if not isinstance(hosts, dict):
            raise ValueError("hosts não é um objeto")
    except (OSError, ValueError, AttributeError):
        return {"_config": {"estado": "nao_medido", "nota": "config dos hosts ilegível: %s" % cfg}}
    out = {}
    for h, c in sorted(hosts.items()):
        cap = c.get("cap") if isinstance(c, dict) else None
        if not isinstance(cap, int) or isinstance(cap, bool) or cap < 1:
            out[h] = {"estado": "nao_medido", "nota": "host sem cap válido"}
        elif c.get("presence_gate") and not noite(agora):
            out[h] = {"estado": "fora_da_janela", "cap": cap, "nota": "notebook: só conta das %02d às %02d h" % NOITE}
        else:
            # vazio → host respondeu sem sessão: 0 vivas medido; falhou/ilegível (rc ≠ 0, prazo) → nao_medido, nunca 0 vivas
            rc, lista = run([os.path.join(city, "scripts", "gc-session-ssh"), "list-running", ""], 40, dict(os.environ, GC_SSH_HOST=h))
            if rc != 0:
                out[h] = {"estado": "nao_medido", "cap": cap, "nota": "list-running falhou (rc %s)" % rc}
                continue
            vivas = sum(1 for x in lista.splitlines() if x.strip())
            out[h] = {"estado": "ok", "vivas": vivas, "cap": cap, "pct": round(100.0 * vivas / cap, 1)}
    return out


def janelas(agora, n, unid):
    """As n últimas janelas locais (dia|hora), até a que contém `agora`, a mais antiga primeiro: [(rótulo, ini, fim)]."""
    lt, out = time.localtime(agora), []
    h0 = time.mktime((lt.tm_year, lt.tm_mon, lt.tm_mday, lt.tm_hour, 0, 0, 0, 0, -1))
    for i in range(n - 1, -1, -1):
        if unid == "dia":
            d = datetime.date(lt.tm_year, lt.tm_mon, lt.tm_mday) - datetime.timedelta(days=i)
            out.append((d.isoformat(), time.mktime(d.timetuple()), time.mktime((d + datetime.timedelta(days=1)).timetuple())))
        else:
            out.append((time.strftime("%Y-%m-%dT%H", time.localtime(h0 - i * 3600)), h0 - i * 3600, h0 - i * 3600 + 3600))
    return out


def grupos(f, jans, tp, evs=None):
    """-> por janela, a lista de dados dos eventos `tp` dela; None quando a fonte não cobre a janela (nunca [] no lugar de None)."""
    starts, out = [j[1] for j in jans], [[] if f.cobre(j[1]) else None for j in jans]
    for t, k, d in (f.ev if evs is None else evs):
        i = bisect.bisect_right(starts, t) - 1
        if k == tp and 0 <= i and out[i] is not None:
            out[i].append(d)
    return out


def celula(k, valor, dur, full, nota=None, n=None):
    """Uma célula do relatório: valor (null = não medido), meta do DIA, status por ritmo (taxa) ou por valor (pct, nivel)."""
    meta, tp, st = METAS[k], tipo(k), None
    esp = meta * dur / 86400.0 if tp == "taxa" else float(meta)
    if valor is not None and dur / full >= MIN_FRAC and (n is None or n >= MIN_N):
        r = valor / esp
        st = "verde" if r >= 1 else "amarelo" if r >= PISO[tp] else "vermelho"
    c = {"valor": valor, "meta": meta, "status": st}
    for nome, v in (("esperado", round(esp, 1) if tp == "taxa" else None), ("n", n), ("nota", nota)):
        if v is not None:
            c[nome] = v
    return c


def primeiras(gate):
    """O 1º veredito de cada bead no arquivo INTEIRO (a definição do gate-refusal-meter): [(ts, "prim", aprovou)]."""
    vistos, out = set(), []
    for t, k, d in sorted((e for e in gate.ev if e[1] == "veredito"), key=lambda e: e[0]):
        b = d.get("bead")
        if isinstance(b, str) and b.strip() and b not in vistos:
            vistos.add(b)
            out.append((t, "prim", d.get("result") == "PASS"))
    return out


def cnt(g, pred=None):
    return None if g is None else sum(1 for d in g if pred is None or pred(d))


def pct(ok, n):
    return round(100.0 * ok / n, 1) if n else None


def tabela(jans, agora, pil, gate, ent, aviso=None):
    """Uma linha por janela com os 7 indicadores de histórico (o 8º, vagas, é do instante: vai em `agora`). ent = eventos (t, "ent", estado) ou None (sem leitura); aviso = nota das células de entrega quando só parte dos beads foi lida."""
    ver, env, prim = grupos(gate, jans, "veredito"), grupos(gate, jans, "enviada"), grupos(gate, jans, "prim", primeiras(gate))
    desp, fila = grupos(pil, jans, "despacho"), grupos(pil, jans, "fila")
    entg = grupos(gate, jans, "ent", ent) if ent is not None else [None] * len(jans)
    rows = []
    for i, (rot, ini, fim) in enumerate(jans):
        dur, full = max(min(fim, agora) - ini, 0.0), fim - ini
        r = {"dia" if len(rot) == 10 else "hora": rot, "parcial": fim > agora, "decorrido": round(dur / full, 3)}

        def cel(k, v, fonte, vazio, n=None):  # v None = sem valor: o motivo é a fonte que não cobre a janela, ou `vazio` (a fonte cobre e não há o que medir)
            r[k] = celula(k, v, dur, full, None if v is not None else (fonte.motivo() if not fonte.cobre(ini) else vazio), n)
        cel("mergeadas", cnt(ver[i], lambda d: d.get("result") == "PASS"), gate, "")
        cel("revisadas", cnt(ver[i], lambda d: str(d.get("remerge")) != "1"), gate, "")
        cel("despachadas", cnt(desp[i]), pil, "")
        cel("enviadas", cnt(env[i]), gate, "")
        cel("fila", round(sum(fila[i]) / len(fila[i]), 1) if fila[i] else None, pil, "nenhuma amostra da fila nesta janela")
        p = prim[i] or []
        cel("aprovacao_1a", pct(sum(p), len(p)), gate, "nenhum 1º veredito nesta janela", len(p) or None)
        dec = [x for x in (entg[i] or []) if x != "pendente"]
        cel("no_ar_2h", pct(sum(x == "no_prazo" for x in dec), len(dec)), gate, "nenhuma merge decidida (≥ 2 h) nesta janela" if ent is not None else "bd/gc sem leitura das entregas", len(dec) or None)
        if aviso and r["no_ar_2h"]["valor"] is not None:
            r["no_ar_2h"]["nota"] = aviso
        rows.append(r)
    return rows


def montar(city, agora, ndias, nhoras):
    pil = ler_pilot(os.path.join(city, ".gc", "logs", "pilot-dispatcher.log"))
    gate = ler_gate(os.path.join(city, ".gc", "quality-gate.jsonl"))
    for f in (pil, gate):  # o retrato é "até agora": com --agora no passado, o que o log tem depois dele não conta
        f.ev = [e for e in f.ev if e[0] <= agora]
    dj, hj = janelas(agora, ndias, "dia"), janelas(agora, nhoras, "hora")
    ini, merges, invalidos = min(dj[0][1], hj[0][1]), {}, 0
    for t, k, d in sorted(gate.ev, key=lambda e: e[0]):
        b = d.get("bead")
        if k == "veredito" and d.get("result") == "PASS" and ini <= t <= agora and b not in merges:
            if isinstance(b, str) and ID_OK.fullmatch(b):
                merges[b] = (t, d.get("rig") if isinstance(d.get("rig"), str) else "")
            elif isinstance(b, str) and b.strip():
                invalidos += 1
    res, sem = ler_entrega(city, merges, agora) if merges else ({}, 0)
    sem += invalidos
    aviso = "parcial: %d de %d merges sem leitura de entrega ficaram fora" % (sem, len(merges) + invalidos) if res and sem else None
    ent = [(merges[b][0], "ent", est) for b, est in res.items()] if (res or not merges) else None  # merges sem NENHUMA leitura de entrega = não medido, nunca "todos no prazo"
    vagas = ler_vagas(city, agora)
    vagas["local"] = {"estado": "nao_medido", "nota": "vagas da máquina local: o teto é dinâmico por pool e não há número único (ver o runbook)"}
    medidas = [v["pct"] for v in vagas.values() if v["estado"] == "ok"]
    pior = min(medidas) if medidas else None
    return {
        "versao": 1, "gerado_em": iso(agora), "meta_ate": META_ATE, "metas": METAS,
        "fontes": {"pilot_log": pil.resumo(), "gate_jsonl": gate.resumo(), "entregas": {"estado": "nao_medido" if ent is None else "parcial" if aviso else "ok", "sem_leitura": sem}},
        "agora": {"vagas": vagas, "vagas_pior_pct": pior, "vagas_status": celula("vagas", pior, 1, 1)["status"], "vagas_medidas": len(medidas),
                  "vagas_total": sum(v["estado"] != "fora_da_janela" for v in vagas.values())},
        "dias": tabela(dj, agora, pil, gate, ent, aviso), "horas": tabela(hj, agora, pil, gate, ent, aviso),
    }


def linha_placar(rel):
    """Uma linha para o placar: o dia corrente, cada indicador `valor/meta` com o semáforo."""
    hoje, partes = rel["dias"][-1], []
    for k, rot in (("mergeadas", "merge"), ("despachadas", "desp"), ("enviadas", "gate"), ("revisadas", "rev"), ("aprovacao_1a", "1ª tentativa"), ("no_ar_2h", "no ar≤2h"), ("fila", "fila")):
        c, suf = hoje[k], "%" if tipo(k) == "pct" else ""
        v = "n/m" if c["valor"] is None else "%g%s" % (c["valor"], suf)
        partes.append("%s %s/%d%s %s" % (rot, v, c["meta"], suf, SEMAFORO[c["status"]]))
    a = rel["agora"]
    v = "n/m" if a["vagas_pior_pct"] is None else "%g%%" % a["vagas_pior_pct"]
    partes.append("vagas %s/%d%% %s%s" % (v, METAS["vagas"], SEMAFORO[a["vagas_status"]], "" if a["vagas_medidas"] == a["vagas_total"] else " (%d de %d máquinas)" % (a["vagas_medidas"], a["vagas_total"])))
    d = time.strftime("%d/%m %H:%M", time.localtime(_utc(rel["gerado_em"])))
    return "Funil %s (meta Athos até %s) · %s" % (d, time.strftime("%d/%m", time.strptime(META_ATE, "%Y-%m-%d")), " · ".join(partes))


def main(argv=None):
    ap = argparse.ArgumentParser(prog="production-funnel.py", add_help=True)
    ap.add_argument("--city", default=os.environ.get("GC_CITY_PATH") or DEFAULT_CITY)
    ap.add_argument("--agora", default=None, help="ISO 8601 com Z ou epoch (para teste)")
    ap.add_argument("--dias", type=int, default=7)
    ap.add_argument("--horas", type=int, default=24)
    ap.add_argument("--json", action="store_true")
    a = ap.parse_args(argv)
    agora = time.time() if a.agora is None else (float(a.agora) if re.fullmatch(r"\d+(\.\d+)?", a.agora) else _utc(a.agora))
    if agora is None or not (1 <= a.dias <= 90 and 1 <= a.horas <= 720):
        print("uso: production-funnel.py [--city DIR] [--agora ISO|epoch] [--dias 1..90] [--horas 1..720] [--json]", file=sys.stderr)
        return 2
    try:
        rel = montar(a.city, agora, a.dias, a.horas)
        txt = json.dumps(rel, ensure_ascii=True, indent=1) if a.json else linha_placar(rel)
    except Exception as exc:  # um traceback aqui custa 20 s de CPU no nó (apport): mensagem curta e exit 3
        print("production-funnel: erro interno: %s: %s" % (type(exc).__name__, exc), file=sys.stderr)
        return 3
    sys.stdout.buffer.write((txt + "\n").encode("utf-8"))
    return 0


if __name__ == "__main__":
    sys.exit(main())
