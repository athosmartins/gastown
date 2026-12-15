#!/usr/bin/env -S python3 -I
"""production-funnel.py — o funil de produção contra a meta do Athos (06/12, até 20/12), por hora e por dia. ga-le91q43. Python 3.9+, só biblioteca padrão.

Contents
  Uso · Os 8 indicadores · Três estados · Saída

USO  production-funnel.py [--city DIR] [--agora ISO|epoch] [--dias N=7] [--horas N=24] [--json]
  Sem --json imprime UMA linha (o placar); com --json, o relatório (contrato do cartão do painel). Só lê: não grava nada seu (o provider das vagas guarda o próprio cache de 10 s), não escreve em bead, não manda aviso. As vagas leem o provider em modo leitura: `list-running` e `gate <host>` (o veredito de abertura do host): no host comum só quando há 0 sessões, para saber se «0 de N» é ociosidade ou freio fechado (wa-6dc94z); no notebook do Athos (`presence_gate`) SEMPRE, porque é o veredito que diz se ele está fora e o MBP conta (a regra é presença, não relógio: ga-z7wcapj).
  Dia e hora são os LOCAIS da máquina (os logs de texto carimbam hora local; os JSONL, UTC).

OS 8 INDICADORES  mergeadas 160/dia · despachadas 200 · enviadas ao gate 200 · revisadas 200 · aprovação na 1ª tentativa 80% · mergeadas no ar em ≤ 2 h 95% · fila despachável ≥ 20 · vagas ocupadas ≥ 80% por máquina.
  De onde vem cada um, a definição e o que fica de fora: docs/runbooks/production-funnel.md.
CONSERTO RARO  (ga-dnap4dj.2, decisão do Athos 11/12) a bead mergeada com rótulo `raro-de:*` conta À PARTE, fora da meta de 160: a célula `mergeadas` traz `valor` = as que NÃO são conserto raro (é ele que a meta compara), `raros` = os consertos raro-de:* ("+M") e `rotulo_ilegivel` = as mergeadas cujo rótulo não deu para ler (bead que o `bd` não devolveu, `labels` que não é lista de texto, veredito sem id de bead legível). Três estados: ilegível NÃO entra no `valor` (não vira «não é raro») e NÃO some (tem linha própria); bead SEM a chave `labels` é bead sem rótulo (o `bd` a omite quando não há), não ilegível. Nenhuma lida = `valor` null. Campos ADITIVOS: `versao` segue 1.
UNIDADE  (ga-qzosno7, decisão do Athos 13/12) `enviadas` e `revisadas` contam BEADS DIFERENTES na janela (a meta de 200 compara o `valor`); `reenvios` = os eventos que repetem bead já contada, `bead_ilegivel` = os sem id legível (fora das duas contas, mas não somem). `revisadas` traz `abortadas` (spawn_abort), `superseded` e `sem_veredito`; `despachadas` (ga-z03ze0m) conta BEADS DIFERENTES despachadas pelo Pilot (`Dispatch complete` + a sessão que o top-up do pool abriu), manda `unidade: "beads"`, `reenvios` e `despacho_sem_bead`, e traz `outro_caminho` = enviadas na janela que o Pilot não despachou nela (a chave some, nunca vira 0, se algum despacho não traz bead legível ou uma fonte não cobre a janela; com o Pilot medido e o gate sem cobrir a janela, sai `outro_caminho_nao_medido: true` no lugar dela, ga-dcjlx94). Campos ADITIVOS: `versao` segue 1.
ERRO × VAZIO  cada célula é um valor medido (0 medido incluso) ou null com a `nota` do motivo. Fonte que não abre, que não cobre a janela inteira (log girado), que falha ou que não distingue zero de «não respondeu» (lista vazia de um host que dorme, sem o veredito de presença: o provider cala o que não responde) dá null: nunca 0.
  Entrega lida só em parte (o gc ou o bd falhou): a célula do indicador 6 traz `merges` e `sem_leitura` com a `nota`, a linha do placar diz «(entregas lidas X de Y)», e com mais de 10% sem leitura a célula perde o status.
RECURSOS  `recursos` (wa-l2qcy7.1, campo ADITIVO: o contrato `versao` 1 não muda): média e pico de CPU% e RAM% de cada máquina NO DIA local (e a média por hora), lidos de .gc/host-resources.jsonl, que o
  host-resources-sampler.py grava a cada 5 min. Host que não respondeu (o MBP dorme) é `sem_leitura`, nunca 0%; `amostras` × `tentativas` dizem quantas leituras sustentam o número; RAM com pico ≥ 90% acende `pico_alto`.
SAÍDA  exit 0 = relatório impresso (células null são válidas) · 2 = uso errado · 3 = erro interno nosso (mensagem no stderr, sem traceback).
"""
from __future__ import annotations

import argparse
import bisect
import calendar
import datetime
import json
import math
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
MIN_FRAC, MIN_N, MAX_SEM, NO_AR_S, RIGS_S = 0.1, 5, 0.1, 7200, 120  # sem status: janela com <10% decorrido, % com n<5 e indicador 6 com >10% das merges sem leitura · NO_AR_S: prazo do indicador 6 · RIGS_S: prazo do `gc rig list` (21–46 s medidos pelo gate)
# As recusas do `gate` do provider que são EVIDÊNCIA POSITIVA de «o notebook está fora do jogo de propósito»: o Athos está nele, pausou ou desligou o uso (ga-z7wcapj). São as frases de `gate_check`
# em scripts/gc-session-ssh; `test_production_funnel_presenca_notebook_extras.py` confere que cada uma ainda existe lá, para o texto do provider não mudar sem este tuple mudar junto.
# A frase de PRESENÇA vai inteira, só com os 3 `presence_why` que dizem «o Athos está nele» (input recente e tela segurada por um app, que o mbp-presence.sh LEU, e `uso` forçado pelo operador): o `gate_check` escreve «Athos está no MBP (presença=…,
# motivo=…)» para TODA presença que não é `livre`, e a biblioteca cai em `uso` também quando NÃO conseguiu ler (`ilegivel:tela|ociosidade|presenca`; `presence=` vazio com `ilegivel:biblioteca` sai «presença=ilegível»).
# Isso é «não sei», não «o Athos está nele» (ga-mxmisls): motivo ilegível, ausente ou que este tuple não conhece, e presença que não é `uso`, ficam de fora e caem em `nao_medido`. Um `presence_why` positivo novo na
# biblioteca precisa entrar aqui: o extras confere que todo `presence_why` do mbp-presence.sh e do mbp-run.sh está classificado, para o vocabulário dela não mudar sem este tuple mudar junto.
# Qualquer outra recusa (sem saúde, fora do ar, veto de saúde, teto ilegível, motivo que não se lê) NÃO é escolha do Athos: o notebook segue na conta como `nao_medido`, nunca some.
MOTIVOS_DO_ATHOS = ("Athos está no MBP (presença=uso, motivo=input_recente)", "Athos está no MBP (presença=uso, motivo=tela_em_uso)", "Athos está no MBP (presença=uso, motivo=forcado)",
                    "pausa do Athos ativa", "MBP desligado ou pausado", "bandeira mbp-offload desligada")
PRESENCA_DO_ATHOS = "Athos está no MBP"  # o começo da frase de presença: o que dela não está em MOTIVOS_DO_ATHOS é «não sei» e tem nota própria em `ler_notebook`
BD_BIN, GC_BIN = os.environ.get("BD_BIN", "bd"), os.environ.get("GC_BIN", "gc")
SEMAFORO = {"verde": "🟢", "amarelo": "🟡", "vermelho": "🔴", None: "⚪"}
PILOT_TS = re.compile(r"^\[(\d{4}-\d\d-\d\d \d\d:\d\d:\d\d)\] ")
DESPACHO = re.compile(r"\[pilot-dispatcher\] +Dispatch complete(?: \([a-z-]+\))?: ")  # as 3 formas (sling, node, rig-native) são exclusivas por despacho
DESP_BEAD = re.compile(r"(?:sling_bead|bead)=(\S+)")  # o id da bead que o Pilot despachou: `sling_bead=<id>` (forma sling) ou `bead=<id>` (node e rig-native); o 1º que aparece depois do «Dispatch complete» (ga-qzosno7)
TOPUP = re.compile(r"\[pilot-dispatcher\] +ga-93yxc: pool top-up — \S+ session spawned for ")  # o top-up do pool (ga-93yxc) que ABRIU a sessão: a linha de sucesso, `… session spawned for <bead>. [ga-oa004t …]`. A de tentativa (`… — spawning.`) NÃO conta: o spawn pode falhar (13/12: 66 tentativas, 54 sessões abertas) (ga-z03ze0m)
TOPUP_BEAD = re.compile(r"(\S+?)\.(?:\s|$)")  # o id que vem depois de «session spawned for »: o ponto final da frase não faz parte dele (`wa-x.4.2.` → `wa-x.4.2`)
FILA = re.compile(r"Emitted dispatchable queue .*\(count=(\d+),")
FILA_MAX_DIGITOS, CAP_MAX = 9, 10_000  # FILA_MAX_DIGITOS: um `count=` com mais dígitos não é tamanho de fila · CAP_MAX: um `cap` de host acima dele não é vaga de sessão (hoje são 3 a 10). Os dois vêm de arquivo editável à mão e, sem teto, um número gigante virava OverflowError/ValueError que derrubava o funil inteiro (wa-v24hdn)
RAM_PICO_ALTO, LOCAL_HOST = 90.0, "mini64"  # RAM com pico a partir daqui acende `pico_alto` (decisão técnica do wa-l2qcy7, 10/12) · nome do mini local nos registros do amostrador
RARO_DE = "raro-de:"  # o rótulo do conserto de achado raro (`raro-de:<fonte>`, aberto pelo quality-gate-guard.sh, ga-5taq701): a bead mergeada que o leva sai da meta de 160 (ga-dnap4dj.2)
ID_OK = re.compile(r"[a-z0-9][a-z0-9._-]{0,63}")  # id de bead que vai em argv do bd: o que não casa não é consultado e entra em `sem_leitura`
JSON_RUIM = (ValueError, RecursionError)  # `json.loads` num texto fundo demais levanta RecursionError, que NÃO é ValueError: quem lê JSON de fora pega os dois, senão o funil inteiro cai por um texto torto (wa-0wdqt8)
ESCALAR = (str, int, float, bool, type(None))  # o que o JSON de fora tem de não aninhado: lista e objeto (fundos ou rasos) NÃO são escalares e nunca entram em `str()`, ver `_texto` (wa-0ggd8s)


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
    """O objeto JSON de `s` se for um dict, senão None (lixo, truncado, fundo demais, lista ou escalar valem o mesmo: ilegível)."""
    try:
        d = json.loads(s)
    except JSON_RUIM:
        return None
    return d if isinstance(d, dict) else None


def _texto(v):
    """`str(v)` de um valor de JSON de fora SÓ se ele é escalar; lista ou objeto vale None (ilegível), nunca um `str()`. Um aninhamento de ~100 mil níveis decodifica (o decodificador chega a ~116 mil), mas o `str()` dele estoura RecursionError depois, fora de qualquer `try` do decodificador, e antes gasta ~17 s de CPU (Python 3.14.10 no mini, 11/12) (wa-0ggd8s)."""
    return str(v) if isinstance(v, ESCALAR) else None


def _marca(v):
    """O texto de uma marca do gate (`dry_run`), ou None (ilegível) quando o valor não é o que o gate grava. O gate só grava TEXTO (`jq --arg`), e o dispatcher só trata o texto exato «1» como ensaio: texto e inteiro seguem por `_texto`, e outro texto («true» de um `DRY_RUN=true`, que roda de verdade) é rodada real, como antes. `true`/`false` e decimal (`1.0`) são escalares que o gate nunca escreve e cujo `str()` («True», «1.0») não é «1»: a leitura não sabe se quis dizer ensaio, então vale None, nunca veredito (wa-2dd69l)."""
    return None if isinstance(v, (bool, float)) else _texto(v)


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
    """pilot-dispatcher.log (hora local): despachos (`Dispatch complete` e a sessão que o top-up do pool abriu, `ga-93yxc: pool top-up — … session spawned for <bead>.`, com o id da bead ou None) e amostras da fila despachável (`Emitted dispatchable queue … count=N`)."""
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
                dm = DESPACHO.search(ln) if not m and "Dispatch complete" in ln else None
                tm = TOPUP.search(ln) if not m and not dm and "session spawned for " in ln else None
                if not m and not dm and not tm:
                    continue
                t = _local(ln[1:20])
                # despacho vale 1 e carrega o id da bead; vazio/ilegível → None (despacho sem `bead=` ou sem o id depois de «session spawned for » que o bd aceite: NÃO conta como bead e vai a `despacho_sem_bead`, e a conta de «outro caminho» deixa de ser possível, ver `despachos` e `outro_caminho`); `count=` com mais de FILA_MAX_DIGITOS dígitos não é tamanho de fila (o `int()` recusa 4301+ e a média estoura o float com 309+) → n = None: a linha entra em `ilegiveis` e não vira amostra
                if m:
                    n = int(m.group(1)) if len(m.group(1)) <= FILA_MAX_DIGITOS else None
                else:
                    b = DESP_BEAD.search(ln, dm.end()) if dm else TOPUP_BEAD.match(ln, tm.end())  # despacho do Pilot (`Dispatch complete`) ou top-up do pool (ga-z03ze0m): os dois viram o MESMO evento `despacho`, e a bead que passa pelos dois conta uma vez
                    n = b.group(1) if b and ID_OK.fullmatch(b.group(1)) else None
                if t is None or (m and n is None):
                    f.ilegiveis += 1
                else:
                    f.ev.append((t, "fila" if m else "despacho", n))
    except FileNotFoundError:
        f.estado, f.ev = "ausente", []
    except OSError:
        f.estado, f.ev = "ilegivel", []
    f.ate = _local(ult[1:20]) if ult else None
    return f


def ler_gate(path):
    """quality-gate.jsonl (UTC): `guard_queued` = enviada ao gate; `dispatcher_complete` PASS|FAIL fora do dry-run = veredito (um por gate_run e resultado); `spawn_abort` = revisão abortada no spawn; `dispatcher_superseded` = revisão substituída; qualquer outro `dispatcher_complete` fora do dry-run (ex. SKIPPED_BEAD_CLOSED) = `fecho`: encerra o envio sem ser veredito (ga-qzosno7); o mesmo com `dry_run` ilegível não é `fecho` e vai a `ilegiveis` (ga-rmb4fe5)."""
    f, runs = Fonte("gate_jsonl"), set()
    # vazio → ok sem eventos (0 medido nas janelas que o arquivo cobre); falhou/ilegível → ausente/ilegivel e nenhum evento; linha com palavra-chave que não é JSON com ts → ilegiveis, nunca omitida; veredito PASS|FAIL com `dry_run` que o gate não grava (lista/objeto, `true`/`false`, decimal) → ilegiveis e fora dos indicadores: não dá para saber se é ensaio, então não vira merge (wa-0ggd8s, wa-2dd69l); o mesmo valor numa linha que não é veredito (`fecho`) → ilegiveis e não fecha o envio (ga-rmb4fe5)
    try:
        with open(path, encoding="utf-8", errors="replace") as fh:
            for ln in fh:
                if f.desde is None:
                    d0 = _json(ln)
                    f.desde = _utc(d0.get("ts")) if d0 else None
                if '"guard_queued"' not in ln and '"dispatcher_complete"' not in ln and '"spawn_abort"' not in ln and '"dispatcher_superseded"' not in ln:
                    continue
                d = _json(ln)
                t = _utc(d.get("ts")) if d else None
                if t is None:
                    f.ilegiveis += 1
                    continue
                f.ate = t
                if d.get("event") == "guard_queued":
                    f.ev.append((t, "enviada", d))
                elif d.get("event") == "spawn_abort":
                    f.ev.append((t, "abortada", d))
                elif d.get("event") == "dispatcher_superseded":
                    f.ev.append((t, "superseded", d))
                elif d.get("event") == "dispatcher_complete" and d.get("result") not in ("PASS", "FAIL"):
                    # `dry_run` ilegível (booleano, decimal, lista, objeto: o gate nunca grava) → `ilegiveis`, como no PASS|FAIL abaixo: não dá para saber se é ensaio, então a linha não fecha o envio por palpite e também não some (ga-rmb4fe5); «1» é ensaio e fica de fora; o resto (ausente, nulo, «0», outro texto) é rodada de verdade e fecha
                    dry = _marca(d.get("dry_run"))
                    if dry is None:
                        f.ilegiveis += 1
                    elif dry != "1":
                        f.ev.append((t, "fecho", d))
                elif d.get("event") == "dispatcher_complete" and d.get("result") in ("PASS", "FAIL"):
                    dry = _marca(d.get("dry_run"))
                    if dry is None:
                        f.ilegiveis += 1
                        continue
                    if dry == "1":
                        continue
                    g = d.get("gate_run")
                    ch = (g, d["result"]) if isinstance(g, str) and g else None  # o mesmo gate_run com o MESMO resultado é um veredito só; com resultado diferente (FAIL e depois PASS) são dois, e um merge nunca some; sem gate_run legível não há como dedupar
                    if ch is None or ch not in runs:
                        runs.add(ch)
                        f.ev.append((t, "veredito", d))
                        if ch is None or not isinstance(d.get("bead"), str) or not d["bead"].strip():
                            f.ilegiveis += 1  # conta nas revisadas/mergeadas mas sem gate_run (não dedupa) ou sem bead (sem 1ª tentativa) legível: aparece em `ilegiveis`, não some
    except FileNotFoundError:
        f.estado, f.ev = "ausente", []
    except OSError:
        f.estado, f.ev = "ilegivel", []
    return f


def _rotulo(r):
    """raro | normal | ilegivel: a linha que o `bd list --json` devolveu para a bead mergeada. TRÊS estados, nunca dois (ga-dnap4dj.2)."""
    # vazio → linha sem a chave `labels` = bead sem rótulo nenhum (o `bd` a omite quando não há): normal; falhou/ilegível → ilegivel: bead que o `bd` não devolveu (r None), `labels` que não é lista de texto (null, texto solto, objeto, elemento que não é texto): não dá para saber se é raro, e nunca vira «normal»
    if not isinstance(r, dict):
        return "ilegivel"
    if "labels" not in r:
        return "normal"
    lab = r["labels"]
    if not isinstance(lab, list) or not all(isinstance(x, str) for x in lab):
        return "ilegivel"
    return "raro" if any(x.startswith(RARO_DE) and len(x) > len(RARO_DE) for x in lab) else "normal"  # `raro-de:` sem fonte não é o rótulo do guard (que exige ao menos um caractere depois dos dois pontos)


def ler_entrega(city, merges, agora):
    """merges {bead: (epoch do merge, rig)} -> ({bead: no_prazo|atrasada|pendente}, nota). Bead sem leitura NÃO entra no dict nem em lado nenhum da conta: quem chama a conta como `sem_leitura`. nota = por que o `gc rig list` não valeu (None se valeu)."""
    res, nota, _ = ler_entrega_e_rotulos(city, merges, agora)
    return res, nota


def ler_entrega_e_rotulos(city, merges, agora):
    """O mesmo de `ler_entrega`, e um terceiro valor: {bead: raro|normal|ilegivel} para TODA bead de `merges` (as linhas do `bd` que dão a entrega dão também os rótulos: uma leitura só). Bead sem linha, de rig sem store ou de rig cujo `bd` falhou é `ilegivel`."""
    paths, nota = {"gascity": city}, None
    # vazio → `rigs` [] = só o HQ tem store (os beads dos outros rigs ficam sem leitura); falhou/ilegível (prazo, saída vazia, JSON torto ou fundo demais) → `nota` com o motivo e o mesmo: sem leitura, nunca "tudo no prazo"
    rc, out = run([GC_BIN, "--city", city, "rig", "list", "--json"], RIGS_S)
    try:
        for r in json.loads(out)["rigs"]:
            paths[r["name"]] = city if r.get("hq") else r["path"]
    except (*JSON_RUIM, KeyError, TypeError, AttributeError):
        nota = "gc rig list sem resposta válida (rc %s): os rigs que ele não listou ficaram sem leitura" % rc
    por_rig, res, rot = {}, {}, {}
    for b, (t, rig) in merges.items():
        por_rig.setdefault(rig, []).append(b)
    for rig, ids in por_rig.items():
        achados = {} if paths.get(rig) else None
        for i in range(0, len(ids), 300) if achados is not None else ():
            # vazio → `[]` válido: os beads não foram achados e ficam sem leitura (não são "entregues"); falhou/ilegível (JSON torto ou fundo demais)/não-lista → o rig inteiro fica sem leitura
            rc, out = run([BD_BIN, "-C", paths[rig], "list", "--all", "--limit", "0", "--json", "--id", ",".join(ids[i:i + 300])], 60)
            try:
                lin = json.loads(out) if rc == 0 else None
            except JSON_RUIM:
                lin = None
            if not isinstance(lin, list):
                achados = None
                break
            achados.update({r["id"]: r for r in lin if isinstance(r, dict) and isinstance(r.get("id"), str)})
        for b in ids:
            r, t = (achados or {}).get(b), merges[b][0]
            rot[b] = _rotulo(r)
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
    return res, nota, rot


def ler_freio(city, h):
    """O veredito de abrir sessão NOVA no host (`gc-session-ssh gate <host>`: só lê, JSON; exit 0 libera, 1 recusa, 2 não consultou) -> (True|False|None, motivo). No host comum só com 0 sessões vivas: é ele que diz se «0 de N» é ociosidade ou host fechado (wa-6dc94z); no notebook (`presence_gate`) sempre, porque é ele que diz se o Athos está fora (`ler_notebook`, ga-z7wcapj)."""
    # vazio → saída em branco = veredito não lido (None), nunca «aberto»; falhou/ilegível (não rodou, prazo, exit fora de 0/1, não é um objeto JSON nem fundo demais pro decodificador, `ok` que não é booleano, exit que contradiz o `ok`) → (None, motivo): o inerte é não decidir; `reason` lista/objeto não vazio (vazio vale «sem motivo», como todo `reason` falso) → o veredito segue lido e só o motivo vira «motivo ilegível» (wa-0ggd8s)
    rc, out = run([os.path.join(city, "scripts", "gc-session-ssh"), "gate", h], 60, dict(os.environ, GC_SSH_HOST=h))
    try:
        v = json.loads(out)
    except JSON_RUIM:
        v = None
    if rc not in (0, 1) or not isinstance(v, dict) or not isinstance(v.get("ok"), bool) or v["ok"] != (rc == 0):
        return None, "gate sem veredito legível (rc %s)" % rc
    motivo = _texto(v.get("reason") or "sem motivo")
    return v["ok"], " ".join(("motivo ilegível" if motivo is None else motivo).split())[:160]


def ler_vivas(city, h):
    """(rc, vivas) de `gc-session-ssh list-running` no host: as linhas não vazias são as sessões vivas; rc None = não rodou ou estourou o prazo."""
    # vazio → rc 0 e 0 vivas (o host respondeu e não tem sessão: quem chama decide se é 0 medido); falhou (rc None, ou rc ≠ 0) → o rc vai junto e quem chama lê «não medido», nunca «0 vivas»
    rc, lista = run([os.path.join(city, "scripts", "gc-session-ssh"), "list-running", ""], 40, dict(os.environ, GC_SSH_HOST=h))
    return rc, sum(1 for x in lista.splitlines() if x.strip())


def ler_notebook(city, h, cap):
    """A entrada de vagas de um host de presença (`presence_gate`: o MBP, o notebook do Athos). A regra é a PRESENÇA dele, não o relógio (ga-z7wcapj): de dia, com ele fora, o MBP é capacidade que
    deveria estar ocupada; à noite, com ele usando, não é capacidade nossa. Quem diz é o `gate <host>` do provider, a MESMA regra que decide abrir sessão no MBP (bandeira, pausa, presença, saúde):
    aberto = o Athos está fora e o notebook respondeu o ssh agora, então ele está de pé e conta; recusa por evidência positiva de «o Athos está nele / pausou / desligou» (`MOTIVOS_DO_ATHOS`) =
    `fora_da_janela` (o nome do estado fica por compatibilidade com o cartão do painel: a janela agora é a ausência dele); qualquer outra recusa, inclusive a de presença que não se leu (`ilegivel:*`, ga-mxmisls),
    ou veredito ilegível = `nao_medido`, que conta no total."""
    # vazio → o veredito sempre traz `ok`: saída em branco é «não li» (None), nunca «aberto»; falhou/ilegível (gate não rodou, prazo, rc fora de 0/1, JSON torto, `ok` contraditório) → nao_medido com o motivo, nunca «livre» nem «em uso»
    aberto, motivo = ler_freio(city, h)
    if aberto is None:
        return {"estado": "nao_medido", "cap": cap, "nota": "notebook: não li o veredito de presença (%s): não sei se o Athos está nele nem se o MBP está de pé" % motivo}
    if not aberto:
        if motivo.startswith(MOTIVOS_DO_ATHOS):
            return {"estado": "fora_da_janela", "cap": cap, "nota": "notebook: fora das vagas enquanto o Athos o usa ou o uso está pausado ou desligado (%s)" % motivo}
        # vazio → motivo sem frase conhecida cai na recusa genérica abaixo (nao_medido); falhou/ilegível → a frase de PRESENÇA sem leitura positiva (`ilegivel:*`, «presença=ilegível», motivo ausente ou desconhecido, presença que
        # não é `uso`) = «não sei se o Athos está nele»: nao_medido com nota própria, que conta no total, nunca fora_da_janela (ga-mxmisls)
        if motivo.startswith(PRESENCA_DO_ATHOS):
            return {"estado": "nao_medido", "cap": cap, "nota": "notebook: presença do Athos não lida com certeza (%s): não sei se ele está nele, não medido" % motivo}
        return {"estado": "nao_medido", "cap": cap, "nota": "notebook: fechado para sessão nova por motivo que não é a presença do Athos (%s): não medido" % motivo}
    # vazio → 0 vivas MEDIDO: o `gate` que abriu acabou de falar com o MBP por ssh e leu a presença «livre», então a lista vazia de um notebook não é «fora do ar» e sim ociosidade real (o que a bead
    # quer ver no cartão); falhou (rc ≠ 0, prazo) → nao_medido, nunca 0 vivas
    rc, vivas = ler_vivas(city, h)
    if rc != 0:
        return {"estado": "nao_medido", "cap": cap, "nota": "list-running falhou (rc %s)" % rc}
    return {"estado": "ok", "vivas": vivas, "cap": cap, "pct": round(100.0 * vivas / cap, 1)}


def ler_vagas(city, agora):
    """{host: {vivas, cap, pct, estado}} do INSTANTE da execução (`agora` não entra mais na conta: o relógio deixou de decidir, ver `ler_notebook`): sessões vivas (`gc-session-ssh list-running`, uma por linha) ÷ `cap` do host. Notebook (`presence_gate`) = `ler_notebook`, pela presença do Athos. Host comum com 0 sessões só vale «0%» se o freio de admissão (`gate`) o diz ABERTO: fechado = `fechada`, veredito não lido = nao_medido (wa-6dc94z)."""
    cfg = os.environ.get("GC_SSH_CONFIG") or os.path.join(city, ".gc", "session-ssh.json")
    # vazio → config sem a chave `hosts` = {} (nada a medir); falhou/ilegível (não abre, não é JSON ou é fundo demais, `hosts` não é objeto) → nao_medido com o motivo, nunca 0 vagas ocupadas
    try:
        with open(cfg, encoding="utf-8") as fh:
            hosts = json.load(fh).get("hosts", {})
        if not isinstance(hosts, dict):
            raise ValueError("hosts não é um objeto")
    except (OSError, *JSON_RUIM, AttributeError):
        return {"_config": {"estado": "nao_medido", "nota": "config dos hosts ilegível: %s" % cfg}}
    out = {}
    for h, c in sorted(hosts.items()):
        cap = c.get("cap") if isinstance(c, dict) else None
        if not isinstance(cap, int) or isinstance(cap, bool) or not 1 <= cap <= CAP_MAX:
            out[h] = {"estado": "nao_medido", "nota": "host sem cap válido"}
        elif c.get("presence_gate"):
            out[h] = ler_notebook(city, h, cap)
        else:
            # vazio → host que NÃO dorme respondeu e não tem sessão: 0 vivas medido (se não respondesse, o provider daria erro); host que DORME (`sleeps`) sem o veredito de presença → nao_medido: o provider o tira da lista em silêncio (rc 0, sem stdout nem stderr) quando não responde e não há sessão nossa registrada, e «ligado sem sessão» sai igual (o notebook de verdade tem `presence_gate` e cai em `ler_notebook`, que tem o veredito); falhou/ilegível (rc ≠ 0, prazo) → nao_medido, nunca 0 vivas
            rc, vivas = ler_vivas(city, h)
            if rc != 0:
                out[h] = {"estado": "nao_medido", "cap": cap, "nota": "list-running falhou (rc %s)" % rc}
            elif not vivas and c.get("sleeps"):
                out[h] = {"estado": "nao_medido", "cap": cap, "nota": "notebook: lista vazia não distingue «ligado sem sessão» de «fora do ar» (o provider cala o que não responde)"}
            elif not vivas:
                # 0 sessões num host que respondeu e não dorme: ocioso OU fechado pelo freio (disco, memória, saúde, presença), e os dois saem iguais no `list-running` (mini16, 10/12: 0 de 3 vermelho com o disco abaixo do piso)
                aberto, motivo = ler_freio(city, h)
                if aberto is None:
                    out[h] = {"estado": "nao_medido", "cap": cap, "nota": "0 sessões, mas não li o veredito de abertura do host (%s): não sei se está ocioso ou fechado" % motivo}
                elif not aberto:
                    out[h] = {"estado": "fechada", "cap": cap, "nota": "0 sessões e fechado para sessão nova (%s): o 0 de %d não é ocupação" % (motivo, cap)}
                else:
                    out[h] = {"estado": "ok", "vivas": 0, "cap": cap, "pct": 0.0}
            else:
                out[h] = {"estado": "ok", "vivas": vivas, "cap": cap, "pct": round(100.0 * vivas / cap, 1)}
    return out


def _taxa(v):
    """Um percentual 0..100 numérico (bool, texto, NaN e fora da faixa valem o mesmo: ilegível)."""
    return isinstance(v, (int, float)) and not isinstance(v, bool) and 0.0 <= v <= 100.0


def _finito(x):
    """True se o número é finito E cabe em float. `math.isfinite` levanta OverflowError num inteiro de 309+ dígitos (o int de Python não tem teto, o float tem): o que não cabe é ilegível, não um crash (wa-v24hdn)."""
    try:
        return math.isfinite(x)
    except OverflowError:
        return False


def _media(xs):
    return round(sum(xs) / len(xs), 1)


def _por_hora(ok, i):
    """A média de cada hora LOCAL do dia (24 posições) do campo `i` das leituras (t, cpu, ram); hora sem leitura é None, nunca 0."""
    h = [[] for _ in range(24)]
    for x in ok:
        h[time.localtime(x[0]).tm_hour].append(x[i])
    return [_media(v) if v else None for v in h]


def ler_recursos(city, agora):
    """CPU%/RAM% de cada máquina NO DIA local de `agora`, do .gc/host-resources.jsonl do host-resources-sampler.py: {estado, desde, ate, ilegiveis, hosts: {h: {estado, amostras, tentativas, cpu, ram, horas, nota}}}. Ontem e o que vem depois de `agora` ficam fora."""
    f, por, ini = Fonte("host_resources"), {}, janelas(agora, 1, "dia")[0][1]
    # vazio → ok sem leitura (todo host «sem_leitura», amostras 0); falhou/ilegível → ausente (ENOENT) / ilegivel (outro erro) e nenhum número: todo host «sem_leitura», nunca 0%; linha torta, `ts` que não cabe em float, host torto e número fora de 0..100 → `ilegiveis`, nunca média
    try:
        with open(os.path.join(city, ".gc", "host-resources.jsonl"), encoding="utf-8", errors="replace") as fh:
            for ln in fh:
                if not ln.strip():
                    continue
                d = _json(ln)
                t, hs = (d.get("ts"), d.get("hosts")) if d else (None, None)
                if not (isinstance(t, (int, float)) and not isinstance(t, bool) and _finito(t) and isinstance(hs, dict)):
                    f.ilegiveis += 1
                    continue
                if not ini <= t <= agora:
                    continue
                f.desde, f.ate = t if f.desde is None else min(f.desde, t), t if f.ate is None else max(f.ate, t)
                for h, v in hs.items():
                    am = por.setdefault(h, {"ok": [], "tent": 0})
                    if isinstance(v, dict) and _taxa(v.get("cpu")) and _taxa(v.get("ram")):
                        am["ok"].append((t, float(v["cpu"]), float(v["ram"])))
                        am["tent"] += 1
                    elif isinstance(v, dict) and isinstance(v.get("erro"), str) and v["erro"] and "cpu" not in v and "ram" not in v:
                        am["tent"] += 1  # o host não respondeu: conta como tentativa, fica fora da média
                    else:
                        f.ilegiveis += 1
    except FileNotFoundError:
        f.estado = "ausente"
    except OSError:
        f.estado = "ilegivel"
    cfg, nota = os.environ.get("GC_SSH_CONFIG") or os.path.join(city, ".gc", "session-ssh.json"), None
    # vazio → config sem a chave `hosts` = só o mini local; falhou/ilegível (não abre, JSON torto ou fundo demais) → os hosts que o amostrador registrou hoje + o local, e a `nota` diz que a lista dos configurados não foi lida
    try:
        with open(cfg, encoding="utf-8") as fh:
            conf = json.load(fh).get("hosts", {})
        if not isinstance(conf, dict):
            raise ValueError("hosts não é um objeto")
        nomes = [LOCAL_HOST] + sorted(h for h in conf if h != LOCAL_HOST)
    except (OSError, *JSON_RUIM, AttributeError):
        nomes, nota = [LOCAL_HOST] + sorted(h for h in por if h != LOCAL_HOST), "config dos hosts ilegível (%s): só aparecem as máquinas que o amostrador registrou hoje" % cfg
    hosts = {}
    for h in nomes:
        ok, tent = por.get(h, {}).get("ok", []), por.get(h, {}).get("tent", 0)
        c = {"estado": "ok" if ok else "sem_leitura", "amostras": len(ok), "tentativas": tent}
        if ok:
            cpu, ram = [x[1] for x in ok], [x[2] for x in ok]
            c["cpu"], c["ram"] = {"media": _media(cpu), "pico": round(max(cpu), 1)}, {"media": _media(ram), "pico": round(max(ram), 1), "pico_alto": max(ram) >= RAM_PICO_ALTO}
            c["horas"] = {"cpu": _por_hora(ok, 1), "ram": _por_hora(ok, 2)}
            if len(ok) < tent:
                c["nota"] = "%d de %d leituras do dia: nas outras o host não respondeu" % (len(ok), tent)
        elif tent:
            c["nota"] = "%d tentativas hoje, nenhuma respondeu" % tent
        else:
            c["nota"] = "nenhuma leitura hoje" if f.estado == "ok" else "fonte de leituras %s" % f.estado
        hosts[h] = c
    rel = dict(f.resumo(), hosts=hosts)
    if nota:
        rel["nota"] = nota
    return rel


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


def celula(k, valor, dur, full, nota=None, n=None, sem=None, raros=None, ileg=None, extra=None, mudo=False):
    """Uma célula do relatório: valor (null = não medido), meta do DIA, status por ritmo (taxa) ou por valor (pct, nivel). sem = (merges sem leitura, merges da janela) quando a população é lida por partes: o valor sai com a contagem e, com mais de MAX_SEM sem leitura, sem status. raros = os consertos de achado raro que ficaram FORA do valor e da meta; ileg = (mergeadas de rótulo ilegível, mergeadas da janela): sai como `rotulo_ilegivel` e, com mais de MAX_SEM ilegíveis, a célula também fica sem status (ga-dnap4dj.2). extra = {campo: valor} do que fica FORA da conta ou a explica (`reenvios`, `abortadas`, `outro_caminho`…, ga-qzosno7): campo None não sai, 0 medido sai; mudo = tira o status (eventos de bead ilegível demais)."""
    meta, tp, st = METAS[k], tipo(k), None
    esp = meta * dur / 86400.0 if tp == "taxa" else float(meta)
    if valor is not None and dur / full >= MIN_FRAC and (n is None or n >= MIN_N) and not (sem and sem[0] > MAX_SEM * sem[1]) and not (ileg and ileg[0] > MAX_SEM * ileg[1]) and not mudo:
        r = valor / esp
        st = "verde" if r >= 1 else "amarelo" if r >= PISO[tp] else "vermelho"
    c = {"valor": valor, "meta": meta, "status": st}
    for nome, v in (("esperado", round(esp, 1) if tp == "taxa" else None), ("n", n), ("nota", nota), ("merges", sem and sem[1]), ("sem_leitura", sem and sem[0]), ("raros", raros), ("rotulo_ilegivel", ileg and ileg[0])) + tuple((extra or {}).items()):
        if v is not None:
            c[nome] = v
    return c


def remerge(d):
    """O gate escreve `remerge` como a string "0"|"1". O remerge reaproveita uma aprovação que revisores anteriores já deram e roda sem revisor (0 revisores, como a faixa rápida): não é tentativa nem revisão."""
    return _texto(d.get("remerge")) == "1"  # `remerge` lista/objeto: _texto dá None e não é remerge (igual ao campo ausente), sem `str()` do aninhado (wa-0ggd8s)


def primeiras(gate):
    """O 1º veredito de cada bead no arquivo INTEIRO (a definição do gate-refusal-meter), sem os remerges (não são tentativa): [(ts, "prim", aprovou)]."""
    vistos, out = set(), []
    for t, k, d in sorted((e for e in gate.ev if e[1] == "veredito" and not remerge(e[2])), key=lambda e: e[0]):
        b = d.get("bead")
        if isinstance(b, str) and b.strip() and b not in vistos:
            vistos.add(b)
            out.append((t, "prim", d.get("result") == "PASS"))
    return out


def cnt(g, pred=None):
    return None if g is None else sum(1 for d in g if pred is None or pred(d))


def pct(ok, n):
    return round(100.0 * ok / n, 1) if n else None


def bead_de(d):
    """O id de bead de um evento do gate, se for um que o bd aceita (ausente, em branco, não-texto e com lixo valem None: ilegível)."""
    b = d.get("bead")
    return b if isinstance(b, str) and ID_OK.fullmatch(b) else None


def beads(g):
    """(beads DISTINTAS, reenvios, eventos sem id de bead legível) dos eventos `g`; None quando g é None (fonte que não cobre a janela). Reenvio = o evento que repete uma bead já contada na janela: a bead conta UMA vez na meta e o resto vai à parte (decisão do Athos 13/12, ga-qzosno7)."""
    if g is None:
        return None
    ok = [b for b in map(bead_de, g) if b]
    return len(set(ok)), len(ok) - len(set(ok)), len(g) - len(ok)


def despachos(g):
    """(beads DISTINTAS, repetidos, despachos sem id de bead legível) dos despachos `g` (ids de bead ou None, como `ler_pilot` os guarda); None quando g é None (o Pilot não cobre a janela). Igual ao `beads` do gate: a bead conta UMA vez, o evento que a repete vai a `reenvios` e o sem id legível a `despacho_sem_bead`, que não entram no valor e não somem (ga-z03ze0m)."""
    if g is None:
        return None
    ok = [b for b in g if b]
    return len(set(ok)), len(ok) - len(set(ok)), len(g) - len(ok)


def ultimos(f, jans):
    """Por janela, {bead: carimbo do ÚLTIMO envio} das `enviada` dela (bead de id ilegível fica fora); None quando a fonte não cobre a janela."""
    starts, out = [j[1] for j in jans], [{} if f.cobre(j[1]) else None for j in jans]
    for t, k, d in f.ev:
        i, b = bisect.bisect_right(starts, t) - 1, bead_de(d) if k == "enviada" else None
        if b and 0 <= i and out[i] is not None and t >= out[i].get(b, t):
            out[i][b] = t
    return out


def fechos(f):
    """{bead: [carimbos, em ordem]} de tudo que encerra um envio: veredito, `dispatcher_superseded` e outro `dispatcher_complete` (fecho). A revisão ABORTADA no spawn não encerra: a bead volta à fila."""
    out = {}
    for t, k, d in sorted((e for e in f.ev if e[1] in ("veredito", "superseded", "fecho")), key=lambda e: e[0]):
        b = bead_de(d)
        if b:
            out.setdefault(b, []).append(t)
    return out


def sem_veredito(ult, fecho):
    """Quantas das beads de `ult` (o último envio de cada uma na janela) não têm NENHUM fecho depois dele, até agora. Empate de segundo não fecha: sem prova de que o fecho veio depois, a bead segue contada (ga-qzosno7)."""
    return sum(1 for b, t in ult.items() if bisect.bisect_right(fecho.get(b, ()), t) == len(fecho.get(b, ())))


def outro_caminho(desp, env):
    """Os campos de `despachadas` sobre o que o Pilot NÃO despachou: `outro_caminho` = beads distintas enviadas ao gate na janela sem despacho do Pilot (`Dispatch complete` ou top-up do pool) na janela. Despacho sem id de bead legível → NÃO dá para dizer (sai `despacho_sem_bead` com a contagem, nunca um número chutado); Pilot que não cobre a janela → {} (`despachadas` sai sem valor: já é «não medido»); gate que não cobre a janela (as enviadas não se contam) → `outro_caminho_nao_medido: True` e a chave `outro_caminho` ausente, porque `despachadas` segue medida e sem o marcador o cartão desenharia a lista do que ficou de fora vazia, igual a «0 de outro caminho» (ga-dcjlx94)."""
    # vazio → outro_caminho 0 medido (todas as enviadas passaram pelo Pilot); falhou/ilegível → a chave `outro_caminho` some, nunca vira 0, e quem lê é avisado: `despacho_sem_bead` (despacho sem bead) ou `outro_caminho_nao_medido` (gate sem cobrir a janela); só o Pilot sem cobrir fica sem aviso, e aí a célula inteira já é «não medido»
    if desp is None:
        return {}
    sem = desp.count(None)
    if sem:
        return {"despacho_sem_bead": sem}
    if env is None:
        return {"outro_caminho_nao_medido": True}
    return {"outro_caminho": len({b for b in map(bead_de, env) if b} - set(desp))}


def estado_rotulo(d, rot):
    """raro | normal | ilegivel do veredito PASS `d`: o rótulo da bead que ele mergeou. Veredito sem id de bead que o bd aceite, ou bead de que não houve leitura, é `ilegivel`: nunca «normal» (ga-dnap4dj.2)."""
    b = d.get("bead")
    return rot.get(b, "ilegivel") if isinstance(b, str) and ID_OK.fullmatch(b) else "ilegivel"


def tabela(jans, agora, pil, gate, ent, rotulos=None):
    """Uma linha por janela com os 7 indicadores de histórico (o 8º, vagas, é do instante: vai em `agora`). ent = um evento (t, "ent", no_prazo|atrasada|pendente|sem_leitura) por merge da população do indicador 6. rotulos = {bead: raro|normal|ilegivel} das beads mergeadas: separa os consertos de achado raro da meta de `mergeadas` (sem ele, nenhuma bead tem rótulo lido: tudo ilegível)."""
    rotulos = rotulos or {}  # (`rot` é o rótulo da janela no laço abaixo: outro nome)
    ver, env, prim = grupos(gate, jans, "veredito"), grupos(gate, jans, "enviada"), grupos(gate, jans, "prim", primeiras(gate))
    desp, fila, entg = grupos(pil, jans, "despacho"), grupos(pil, jans, "fila"), grupos(gate, jans, "ent", ent)
    abo, sup, ult, fecho = grupos(gate, jans, "abortada"), grupos(gate, jans, "superseded"), ultimos(gate, jans), fechos(gate)
    rows = []
    for i, (rot, ini, fim) in enumerate(jans):
        dur, full = max(min(fim, agora) - ini, 0.0), fim - ini
        r = {"dia" if len(rot) == 10 else "hora": rot, "parcial": fim > agora, "decorrido": round(dur / full, 3)}

        def cel(k, v, fonte, vazio, n=None, sem=None, **ex):  # v None = sem valor: o motivo é a fonte que não cobre a janela, ou `vazio` (a fonte cobre e não há o que medir); sem = (merges sem leitura, merges da janela): a nota diz quantas foram lidas, com ou sem valor; ex = raros/ileg da célula `mergeadas`
            nota = "entregas lidas %d de %d merges da janela" % (sem[1] - sem[0], sem[1]) if sem and sem[0] else None
            r[k] = celula(k, v, dur, full, nota or (None if v is not None else (fonte.motivo() if not fonte.cobre(ini) else vazio)), n, sem, **ex)
        def por_bead(k, b, fonte, **extra):  # b = beads(...): o `valor` conta BEADS DIFERENTES (é ele que a meta de 200 compara), `reenvios` o que repete bead já contada e `bead_ilegivel` os eventos sem id legível, que não entram em nenhum dos dois e não somem: valor + reenvios + bead_ilegivel = os eventos da janela. Nenhum evento com id legível → valor None («não medido», nunca 0); com mais de MAX_SEM ilegíveis a célula perde o status
            if b is None:
                return cel(k, None, fonte, "")
            dist, rep, sem_id = b
            nada = sem_id > 0 and dist + rep == 0
            cel(k, None if nada else dist, fonte, "nenhum dos %d eventos da janela traz id de bead legível" % sem_id if nada else "", extra=dict(extra, reenvios=None if nada else rep, bead_ilegivel=sem_id or None), mudo=sem_id > MAX_SEM * (dist + rep + sem_id))
        # mergeadas = só as que NÃO são conserto de achado raro (a meta de 160 compara o `valor`); os raros (+M) e os de rótulo ilegível (K) saem à parte e nenhuma PASS some: valor + raros + rotulo_ilegivel = as PASS da janela. Fonte que não cobre a janela (ver[i] None) → tudo None. Nenhuma PASS com rótulo lido (todas ilegíveis) → valor None («não medido», nunca 0 nem «todas normais»)
        pas = None if ver[i] is None else [estado_rotulo(d, rotulos) for d in ver[i] if d.get("result") == "PASS"]
        norm, raro, ileg = (None,) * 3 if pas is None else (pas.count("normal"), pas.count("raro"), pas.count("ilegivel"))
        nada_lido = bool(pas) and ileg == len(pas)
        cel("mergeadas", None if pas is None or nada_lido else norm, gate, "rótulo ilegível em todas as %d mergeadas da janela: nenhuma foi separada em conserto raro ou não" % ileg if nada_lido else "", raros=raro, ileg=None if pas is None else (ileg, len(pas)))
        # vazio/ilegível (campo `reviewers` ausente ou não numérico) → conta como revisada: não dá para saber e o gate sempre o grava; ficam fora o 0 numérico (a faixa rápida e o remerge rodam com 0 revisores) e a linha marcada remerge
        # revisadas/enviadas contam BEADS DIFERENTES (decisão do Athos 13/12): `reenvios` = a FAIL que voltou e a revisão repetida, `abortadas`/`superseded` = o que não virou veredito, `sem_veredito` = beads enviadas na janela que nenhum veredito, superseded ou fecho encerrou até agora; `outro_caminho` = enviadas na janela que o Pilot não despachou nela (ga-qzosno7)
        por_bead("revisadas", beads(None if ver[i] is None else [d for d in ver[i] if not remerge(d) and d.get("reviewers") != 0]), gate,
                 abortadas=cnt(abo[i]), superseded=cnt(sup[i]), sem_veredito=None if ult[i] is None else sem_veredito(ult[i], fecho))
        # despachadas conta BEADS DIFERENTES (Dispatch complete + top-up do pool, ga-z03ze0m) e manda a unidade; o evento sem id legível NÃO entra no valor e NÃO some (`despacho_sem_bead`); só ilegíveis → valor None («não medido», nunca 0); com mais de MAX_SEM ilegíveis a célula perde o status
        dd = despachos(desp[i])
        dist, rep, sem_id = dd or (None, None, 0)
        nada = dd is not None and sem_id > 0 and dist + rep == 0
        cel("despachadas", None if dd is None or nada else dist, pil, "nenhum dos %d despachos da janela traz id de bead legível" % sem_id if nada else "",
            extra=dict(outro_caminho(desp[i], env[i]), unidade="beads", reenvios=None if dd is None or nada else rep, despacho_sem_bead=sem_id or None),
            mudo=dd is not None and sem_id > MAX_SEM * (dist + rep + sem_id))
        por_bead("enviadas", beads(env[i]), gate)
        cel("fila", round(sum(fila[i]) / len(fila[i]), 1) if fila[i] else None, pil, "nenhuma amostra da fila nesta janela")
        p = prim[i] or []
        cel("aprovacao_1a", pct(sum(p), len(p)), gate, "nenhum 1º veredito nesta janela", len(p) or None)
        e = entg[i]  # None = o gate não cobre a janela; senão um estado por merge, e `sem_leitura` conta na cobertura, nunca como no prazo nem como atrasada
        dec = [x for x in e or [] if x in ("no_prazo", "atrasada")]
        cel("no_ar_2h", pct(sum(x == "no_prazo" for x in dec), len(dec)), gate, "nenhuma merge decidida (≥ 2 h) nesta janela", len(dec) or None, None if e is None else (e.count("sem_leitura"), len(e)))
        rows.append(r)
    return rows


def montar(city, agora, ndias, nhoras):
    pil = ler_pilot(os.path.join(city, ".gc", "logs", "pilot-dispatcher.log"))
    gate = ler_gate(os.path.join(city, ".gc", "quality-gate.jsonl"))
    for f in (pil, gate):  # o retrato é "até agora": com --agora no passado, o que o log tem depois dele não conta
        f.ev = [e for e in f.ev if e[0] <= agora]
    dj, hj = janelas(agora, ndias, "dia"), janelas(agora, nhoras, "hora")
    ini, merges, sem_id, rep = min(dj[0][1], hj[0][1]), {}, [], 0
    for t, k, d in sorted(gate.ev, key=lambda e: e[0]):
        b = d.get("bead")
        if k != "veredito" or d.get("result") != "PASS" or not ini <= t <= agora:
            continue
        if not isinstance(b, str) or not ID_OK.fullmatch(b):
            sem_id.append(t)  # merge sem id de bead que o bd aceite (ausente, não-string, com lixo): fica na população do indicador 6 como `sem_leitura`, nunca some
        elif b in merges:
            rep += 1  # a 2ª merge do MESMO bead: o indicador 1 a conta, o 6 mede a 1ª (o bead fecha uma vez); fica em `entregas.repetidas`, não some
        else:
            merges[b] = (t, d.get("rig") if isinstance(d.get("rig"), str) else "")
    # vazio → sem merge na janela: nada a ler, `rot` {} (e nenhuma PASS para classificar); falhou/ilegível → `ler_entrega_e_rotulos` devolve `ilegivel` para a bead de que não houve leitura, nunca «normal»
    res, nota, rot = ler_entrega_e_rotulos(city, merges, agora) if merges else ({}, None, {})
    ent = [(t, "ent", res.get(b, "sem_leitura")) for b, (t, _) in merges.items()] + [(t, "ent", "sem_leitura") for t in sem_id]
    sem = sum(e[2] == "sem_leitura" for e in ent)
    # nenhuma merge lida = não medido, nunca "todos no prazo"; lidas só em parte = parcial (a nota diz por que o gc não valeu, se foi ele)
    entregas = {"estado": "ok" if not sem else "nao_medido" if sem == len(ent) else "parcial", "merges": len(ent), "sem_leitura": sem}
    if nota:
        entregas["nota"] = nota
    if rep:
        entregas["repetidas"] = rep
    vagas = ler_vagas(city, agora)
    vagas["local"] = {"estado": "nao_medido", "nota": "vagas da máquina local: o teto é dinâmico por pool e não há número único (ver o runbook)"}
    rec = ler_recursos(city, agora)
    medidas = [v["pct"] for v in vagas.values() if v["estado"] == "ok"]
    pior = min(medidas) if medidas else None
    return {
        "versao": 1, "gerado_em": iso(agora), "meta_ate": META_ATE, "metas": METAS,
        "fontes": {"pilot_log": pil.resumo(), "gate_jsonl": gate.resumo(), "entregas": entregas, "recursos": {k: rec[k] for k in ("estado", "desde", "ate", "ilegiveis")}},
        "agora": {"vagas": vagas, "vagas_pior_pct": pior, "vagas_status": celula("vagas", pior, 1, 1)["status"], "vagas_medidas": len(medidas),
                  "vagas_total": sum(v["estado"] != "fora_da_janela" for v in vagas.values())},
        "recursos": rec, "dias": tabela(dj, agora, pil, gate, ent, rot), "horas": tabela(hj, agora, pil, gate, ent, rot),
    }


def linha_placar(rel):
    """Uma linha para o placar: o dia corrente, cada indicador `valor/meta` com o semáforo."""
    hoje, partes = rel["dias"][-1], []
    for k, rot in (("mergeadas", "merge"), ("despachadas", "desp"), ("enviadas", "gate"), ("revisadas", "rev"), ("aprovacao_1a", "1ª tentativa"), ("no_ar_2h", "no ar≤2h"), ("fila", "fila")):
        c, suf = hoje[k], "%" if tipo(k) == "pct" else ""
        v = "n/m" if c["valor"] is None else "%g%s" % (c["valor"], suf)
        lidas = " (entregas lidas %d de %d)" % (c["merges"] - c["sem_leitura"], c["merges"]) if c.get("sem_leitura") else ""  # a cobertura que a célula traz (só o indicador 6): a linha diz quantas entregas foram lidas, em vez de dar a cor como se todas tivessem sido
        # o «+M» fica fora da meta: só o `valor` dela é comparado (ga-dnap4dj.2); idem os reenvios, abortadas, superseded e sem veredito, e o «outro caminho» (ga-qzosno7)
        ext = [txt % c[ch] for ch, txt in (("raros", "+%d consertos de achado raro"), ("reenvios", "+%d reenvios"), ("abortadas", "+%d abortadas"), ("superseded", "%d superseded"), ("sem_veredito", "%d sem veredito"),
                                           ("outro_caminho", "%d enviadas vieram de outro caminho")) if c.get(ch)]
        partes.append("%s %s/%d%s %s%s%s" % (rot, v, c["meta"], suf, SEMAFORO[c["status"]], " (%s)" % ", ".join(ext) if ext else "", lidas))
        for ch, txt in (("rotulo_ilegivel", "rótulo ilegível: %d"), ("bead_ilegivel", "%s sem id de bead legível: %%d" % rot), ("despacho_sem_bead", "despacho sem bead legível: %d")):
            if c.get(ch):
                partes.append(txt % c[ch])  # mergeadas de que o rótulo não deu para ler / eventos sem id de bead / despachos sem bead: não entram no valor e não somem
        if c.get("outro_caminho_nao_medido"):
            partes.append("outro caminho: não medido")  # o gate não cobre a janela: sem esta linha a ausência do «N enviadas vieram de outro caminho» lê como «0» (ga-dcjlx94)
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
