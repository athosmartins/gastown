#!/usr/bin/env python3
"""athos-questions.py (ga-ow5rrme): the ONE list of product questions that wait for the Athos. He does not open the Kanban (decision 12/12): the Mayor takes the questions to him in his own conversation
(AskUserQuestion, up to 4 at a time, recommendation first) and applies each answer on the bead at once. The record lives in the bead's metadata, because a remote dog can write only athos.* (a file would have a second owner):
athos.contexto (1 line), athos.pergunta (1 line, ends in ?), athos.opcoes (JSON [{opcao, efeito}], 2-4, the 1st is the recommendation, each efeito says what he gains and what he loses), athos.pergunta_em, athos.resposta, athos.resposta_em.
ask     records a question: metadata, a "Pergunta:" comment, the labels aguarda:athos + next-action:mayor where the node allows (the relay repeats the nudge from them), and a nudge to the Mayor at once (not repeated for the same question).
list    reads every store: the ready questions, the most unblocking first; --json carries the AskUserQuestion payload. A bead that waits for the Athos WITHOUT a ready question is a DEFECT of the unblocker, never a question for him.
answer  (the Mayor or a terminal ONLY: a terminal has no GC_TEMPLATE/GC_AGENT/GC_ALIAS and no GC_SESSION_*/GC_INSTANCE_TOKEN, every other session, a nameless one too, is refused: nobody else speaks for the Athos, rule Nº 4) writes his answer verbatim with the date, removes the labels one per call, checks, wakes the worker. A write that got no reply may have landed: the SAME answer again resumes what is left, a different one is refused.
STATES  every read has three (found / not found / could not read); a store that cannot be read is NÃO CONFERI (exit 1), never "no questions". EXIT 0 done · 1 not done or not read · 2 refused or usage. Runbook: docs/runbooks/athos-questions.md"""
import argparse
import calendar
import json
import os
import re
import subprocess
import sys
import time

CITY_DEFAULT = "/Users/athos/gt/.gascity-gastown-hq"
LABELS = ("aguarda:athos", "next-action:mayor")  # the pool convention (ga-ij162cl): the relay sees the 1st, the reclaim guards respect the 2nd
WAIT = LABELS + ("story:needs-approval", "blocked-reason:decision")  # + any next-action:athos*: a bead with one of these waits for a decision
GONE = LABELS + ("blocked-reason:decision",)  # what an answer lifts (+ next-action:athos*); story:needs-approval and exec:manual are other states: list keeps showing them
CTRL = re.compile(r"[\x00-\x1f\x7f-\x9f\u2028\u2029\u200e\u200f\u061c\u202a-\u202e\u2066-\u2069]")  # the node shim's own set: what it refuses to type into another session
GAIN, LOSS = re.compile(r"\bganha\b", re.I), re.compile(r"\bperde\b", re.I)
SESSION_VAR = re.compile(r"GC_SESSION_\w+|GC_INSTANCE_TOKEN")  # only a gc session has these, named or not (the node does not forward the token: absent in the session that wrote this); a terminal has none of them


class Cfg:
    def __init__(self, env):
        g = env.get
        self.city, self.bd, self.gc, self.mayor, self.call_t, self.env = g("GC_CITY_PATH") or CITY_DEFAULT, g("BD_BIN") or "bd", g("GC_BIN") or "gc", g("ATHOS_Q_MAYOR") or "gastown.mayor", 40, env

    def bd_at(self, store):
        return [self.bd] + (["-C", store] if store else [])


class RealIO:
    now = staticmethod(time.time)

    def run(self, argv, timeout):
        """(rc, stdout); None = could not start or timed out: never an empty answer"""
        try:
            p = subprocess.run(argv, stdin=subprocess.DEVNULL, capture_output=True, text=True, errors="replace", timeout=timeout)
        except (OSError, subprocess.SubprocessError):
            return None
        return p.returncode, p.stdout


def ok(r):
    return r is not None and r[0] == 0


def say(rc, msg):
    print(msg)
    return rc


def iso(t):
    return time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime(t))


def first_json(text):
    """the first JSON value that starts a line (bd may print a WARN before it, even one that begins with a bracket, or a summary after it); None = none"""
    for m in re.finditer(r"^[\[{]", text, re.M):
        try:
            return json.JSONDecoder().raw_decode(text, m.start())[0]
        except ValueError:
            continue
    return None


def read_bead(io, cfg, bead, store):
    """('found', bead) | ('missing', None) | ('unreadable', None)"""
    # vazio (lista vazia, ou o envelope «no issues found» que o bd devolve para id que a loja não tem, com rc 1 ou 0) → missing; falhou/ilegível (não rodou, rc≠0 sem o envelope, não é JSON, forma estranha) → unreadable, nunca «não existe»
    r = io.run(cfg.bd_at(store) + ["show", bead, "--json"], cfg.call_t)
    d = first_json(r[1]) if r is not None else None
    if isinstance(d, dict) and "no issue" in str(d.get("error", "")):
        return "missing", None
    if r is None or r[0] != 0 or d is None:
        return "unreadable", None
    if d == []:
        return "missing", None
    b = d[0] if isinstance(d, list) else None
    return ("found", b) if isinstance(b, dict) and b.get("id") == bead else ("unreadable", None)


def one_line(s, lo, hi, what):
    # vazio (só espaços) → o mesmo erro de tamanho; falhou/ilegível (quebra de linha, controle) → erro próprio: o valor que o nó recusaria ou que quebraria o nudge nunca é gravado
    if CTRL.search(s):
        return "%s tem de ser 1 linha, sem quebra nem caractere de controle" % what
    return None if lo <= len(s) <= hi else "%s com %d caracteres (aceito %d a %d)" % (what, len(s), lo, hi)


def check_question(contexto, pergunta, opcoes):
    """(options as stored, None) | (None, why not): the same rules for what a worker writes and for what the list reads back"""
    contexto, pergunta = (contexto or "").strip(), (pergunta or "").strip()
    errs = [one_line(contexto, 10, 240, "contexto"), one_line(pergunta, 5, 240, "pergunta")]
    if not errs[1] and not pergunta.endswith("?"):
        errs[1] = "pergunta tem de terminar em «?»: é uma escolha para o Athos, não um aviso"
    if not isinstance(opcoes, list) or not 2 <= len(opcoes) <= 4:
        errs.append("opções: 2 a 4 (a 1ª é a SUA recomendação), recebi %s" % (len(opcoes) if isinstance(opcoes, list) else "algo que não é lista"))
        opcoes = []
    seen, ops = set(), []
    for i, o in enumerate(opcoes, 1):
        o = o if isinstance(o, dict) else {}
        lab, ef = str(o.get("opcao") or "").strip(), str(o.get("efeito") or "").strip()
        for what, val, lo, hi in (("rótulo", lab, 1, 40), ("efeito", ef, 10, 260)):
            errs.append(one_line(val, lo, hi, what) and "opção %d: %s" % (i, one_line(val, lo, hi, what)))
        if lab.lower() in seen:
            errs.append("opção %d: rótulo repetido" % i)
        seen.add(lab.lower())
        if len(ef) >= 10 and not (GAIN.search(ef) and LOSS.search(ef)):
            errs.append("opção %d: o efeito tem de dizer o que ele ganha e o que perde («Ganha …; perde …»)" % i)
        ops.append({"opcao": lab, "efeito": ef})
    errs = [e for e in errs if e]
    return (None, "; ".join(errs)) if errs else (ops, None)


def cmd_ask(io, cfg, a):
    raw = [x.partition("|") for x in a.opcao]
    if not all(sep for _, sep, _ in raw):
        return say(2, "pergunta RECUSADA, nenhuma escrita feita: cada --opcao é 'rótulo | ganha …; perde …' (falta o «|» numa delas)")
    ops, err = check_question(a.contexto, a.pergunta, [{"opcao": lab, "efeito": ef} for lab, _, ef in raw])
    if err:
        return say(2, "pergunta RECUSADA, nenhuma escrita feita: " + err)
    st, b = read_bead(io, cfg, a.bead, a.store)
    if st != "found":
        return say(1, ("NÃO consegui ler a bead %s (o bd falhou ou a resposta não é legível): nenhuma escrita feita" % a.bead) if st == "unreadable"
                   else "a bead %s não existe nesta loja (bead de outro rig? use --store <pasta do rig>): nenhuma escrita feita" % a.bead)
    if b.get("status") == "closed":
        return say(1, "a bead %s está fechada: pergunta ao Athos numa bead fechada não chega a ninguém, nenhuma escrita feita" % a.bead)
    md = b.get("metadata") if isinstance(b.get("metadata"), dict) else {}
    new = {"athos.contexto": a.contexto.strip(), "athos.pergunta": a.pergunta.strip(), "athos.opcoes": json.dumps(ops, ensure_ascii=False, separators=(",", ":"))}
    bd = cfg.bd_at(a.store)
    noop = all(md.get(k) == v for k, v in new.items()) and not str(md.get("athos.resposta") or "").strip()
    if noop:
        print("pergunta já registrada em %s (igual à gravada e ainda sem resposta): metadata e comentário ficam como estão" % a.bead)
    else:
        new.update({"athos.pergunta_em": iso(io.now()), "athos.resposta": "", "athos.resposta_em": ""})
        r = io.run(bd + ["update", a.bead] + [x for k, v in new.items() for x in ("--set-metadata", "%s=%s" % (k, v))], cfg.call_t)
        if r is not None and r[0] != 0:  # the bd said no: nothing was written
            return say(1, "a escrita da metadata em %s FALHOU (rc %d): nada foi gravado, repita" % (a.bead, r[0]))
        if r is None:  # no reply (timeout): it MAY have written. vazio → n/a; falhou/ilegível (a releitura não leu, ou mostra a metadata velha) → exit 1 sem afirmar que nada foi gravado; só a pergunta já lá deixa seguir
            _, nb = read_bead(io, cfg, a.bead, a.store)
            nmd = (nb or {}).get("metadata")
            if not (isinstance(nmd, dict) and all(nmd.get(k) == v for k, v in new.items() if v)):
                return say(1, "NÃO sei se a metadata de %s foi gravada (o bd não respondeu em %ds e a releitura não a mostra): confira com bd show %s e repita; nada mais foi feito" % (a.bead, cfg.call_t, a.bead))
        lines = ["Pergunta: %s %s" % (new["athos.contexto"], new["athos.pergunta"])] + ["%d) %s%s — %s" % (i, o["opcao"], " (recomendada)" if i == 1 else "", o["efeito"]) for i, o in enumerate(ops, 1)]
        lines.append("[athos-questions ask, %s: o Mayor leva esta pergunta ao Athos por AskUserQuestion e grava a resposta aqui; técnico não vira pergunta]" % new["athos.pergunta_em"])
        if not ok(io.run(bd + ["comment", a.bead, "\n".join(lines)], cfg.call_t)):
            print("AVISO: o comentário «Pergunta:» NÃO foi gravado (a metadata está): o alerta do Mayor vai citar o texto de reserva")
    labelled = all([ok(io.run(bd + ["label", "add", a.bead, lab], cfg.call_t)) for lab in LABELS])
    msg = "ASK-ATHOS: pergunta de produto pronta em %s (%d opções, a 1ª é a recomendada): rode python3 -I $GC_CITY_PATH/scripts/athos-questions.py list --top 4" % (a.bead, len(ops))
    # the Athos wants the Mayor woken as soon as a question exists and the relay that repeats it from the labels is not proven live: every NEW question nudges; a repeat of the same one nudges only when the labels cannot go (then it is the only way to tell)
    told = (not noop or not labelled) and ok(io.run([cfg.gc, "session", "nudge", cfg.mayor, msg, "--delivery", "wait-idle"], cfg.call_t))
    if not (labelled or told):
        return say(1, "pergunta gravada em %s, mas NINGUÉM foi avisado: os rótulos não saíram e o nudge ao Mayor falhou. Avise: gc session nudge %s \"%s\"" % (a.bead, cfg.mayor, msg))
    return say(0, "pergunta registrada em %s (%d opções); rótulos %s; Mayor %s" % (a.bead, len(ops), "gravados" if labelled else "NÃO gravados (o nó não deixa)",
               "avisado por nudge" if told else "sem novo nudge (pergunta já registrada)" if noop else "NÃO avisado (o nudge falhou): só o relay, a cada 3 min e se estiver de pé, o avisa"))


def jload(io, argv, timeout):
    # vazio/falhou/ilegível: None = não rodou, rc≠0 ou sem JSON; quem chama trata None como «não li», nunca como lista vazia
    r = io.run(argv, timeout)
    return first_json(r[1]) if ok(r) else None


def stores(io, cfg):
    """([(name, path)] with the HQ first, the rig list was readable)"""
    # vazio ({"rigs": []}) → só o HQ, e é leitura boa; falhou/ilegível (rc≠0, não é JSON, forma estranha) → só o HQ e False: o chamador diz NÃO CONFERI, nunca «não há rigs»
    d = jload(io, [cfg.gc, "rig", "list", "--json"], cfg.call_t)
    rigs = d.get("rigs") if isinstance(d, dict) else d
    out = [("hq", cfg.city)]
    if not isinstance(rigs, list):
        return out, False
    for r in rigs:
        p = r.get("path") if isinstance(r, dict) and r.get("hq") is not True else None
        if isinstance(p, str) and p and all(p != o[1] for o in out):
            out.append((re.sub(r"[^\w.:@/-]", "?", str(r.get("name") or os.path.basename(p)))[:40], p))
    return out, True


def qstate(b):
    """('none', None) | ('answered', None) | ('ready', question) | ('broken', why)"""
    md = b.get("metadata") if isinstance(b.get("metadata"), dict) else {}
    perg, raw = str(md.get("athos.pergunta") or "").strip(), md.get("athos.opcoes")
    # vazio (nem athos.pergunta nem athos.opcoes) → none; falhou/ilegível (uma sem a outra, JSON torto, regra quebrada) → broken com o motivo: pergunta torta aparece como defeito, nunca some
    if not perg and not raw:
        return "none", None
    if str(md.get("athos.resposta") or "").strip():
        return "answered", None
    if not raw:
        return "broken", "athos.opcoes ausente"
    try:
        ops = json.loads(raw) if isinstance(raw, str) else raw
    except (ValueError, RecursionError):  # a bead whose JSON nests deeper than the parser takes (RecursionError) must be ONE defect, not a crash of the whole list
        return "broken", "athos.opcoes ilegível (não é JSON)"
    ctx = str(md.get("athos.contexto") or "").strip()
    ops, err = check_question(ctx, perg, ops)
    return ("broken", err) if err else ("ready", {"contexto": ctx, "pergunta": perg, "opcoes": ops, "desde": str(md.get("athos.pergunta_em") or "")})


def waiting_why(b):
    """the labels that say the bead waits for a decision (the pool convention and the painel's Sua-vez conditions); [] = it does not"""
    labels = [x for x in (b.get("labels") if isinstance(b.get("labels"), list) else []) if isinstance(x, str)]
    return [x for x in labels if x in WAIT or x.startswith("next-action:athos")] + (["exec:manual sem dono"] if "exec:manual" in labels and not b.get("assignee") else [])


def ask_payload(it):
    """the AskUserQuestion parameters, ready to paste: the recommendation is the 1st option"""
    return {"question": "%s %s" % (it["contexto"], it["pergunta"]), "header": it["id"][:12], "multiSelect": False,
            "options": [{"label": o["opcao"] + (" (Recomendada)" if i == 0 else ""), "description": o["efeito"]} for i, o in enumerate(it["opcoes"])]}


def num(v, dflt):
    return v if isinstance(v, int) else dflt


def scan(io, cfg):
    """(ready questions, defects, names of what could not be read)"""
    ready, defects, unread = [], [], []
    sts, rigs_ok = stores(io, cfg)
    if not rigs_ok:
        unread.append("rigs")
    for name, path in sts:
        # vazio ([]) → a loja não tem bead aberta; falhou/ilegível (rc≠0, não é lista, item que não é bead com id) → loja NÃO LIDA: entra em `unread`, nunca em «sem perguntas»
        d = jload(io, [cfg.bd, "-C", path, "list", "--limit", "0", "--json"], cfg.call_t)
        if not isinstance(d, list) or any(not (isinstance(b, dict) and isinstance(b.get("id"), str)) for b in d):
            unread.append(name)
            continue
        for b in d:
            if b.get("status") == "closed":
                continue
            kind, q = qstate(b)
            why = waiting_why(b)
            it = {"id": b["id"], "loja": name, "prioridade": num(b.get("priority"), 9), "destrava": num(b.get("dependent_count"), 0), "titulo": str(b.get("title") or "")[:80], "rotulos": why}
            if kind == "ready":
                it.update(q)
                it["ask"] = ask_payload(it)
                ready.append(it)
            elif kind == "broken" or why:
                it["motivo"] = ("pergunta ilegível: " + q) if kind == "broken" else ("respondida, mas ainda marcada como à espera: aplique a resposta (tire o rótulo ou faça a transição que ela pede)" if kind == "answered"
                                                                                  else "espera decisão sem pergunta pronta (o destravador decide, ou escreve a pergunta com athos-questions.py ask)")
                defects.append(it)
    ready.sort(key=lambda x: (x["prioridade"], -x["destrava"], x["desde"] or "~", x["id"]))
    defects.sort(key=lambda x: (x["prioridade"], x["id"]))
    return ready, defects, unread


def age(since, now):
    try:
        h = (now - calendar.timegm(time.strptime(since, "%Y-%m-%dT%H:%M:%SZ"))) / 3600.0
    except ValueError:
        return "há ?"
    return "há %dh" % h if h >= 1 else "há %dmin" % (h * 60)


def render(top, total, defects, unread, now):
    L = []
    if top:
        L.append("PERGUNTAS DE PRODUTO PRONTAS: %d (as %d mais destravadoras primeiro; o AskUserQuestion leva até 4 por vez, --json traz o payload)" % (total, len(top)))
        for n, it in enumerate(top, 1):
            L += ["%2d. %s  [P%s · destrava %d · %s · loja %s · visto %s]" % (n, it["id"], it["prioridade"], it["destrava"], age(it["desde"], now), it["loja"], it["desde"] or "-"), "    %s %s" % (it["contexto"], it["pergunta"])]
            L += ["    %d) %s%s — %s" % (i, o["opcao"], " (recomendada)" if i == 1 else "", o["efeito"]) for i, o in enumerate(it["opcoes"], 1)]
        L.append("Resposta do Athos: athos-questions.py answer <bead> --opcao <rótulo|n> --visto <o carimbo acima> (ou --texto \"…\" para o «Other»); o rótulo é o que o AskUserQuestion devolve")
    elif not unread:
        L.append("Nenhuma pergunta de produto pronta.")
    if defects:
        L.append("SEM PERGUNTA PRONTA (defeito do destravador, NUNCA pergunta ao Athos): %d" % len(defects))
        L += [" - %s [%s] %s — %s" % (d["id"], ", ".join(d["rotulos"]) or "-", d["titulo"], d["motivo"]) for d in defects]
    if unread:
        L.append("NÃO CONFERI: %s — a leitura falhou; isto NÃO quer dizer que não há perguntas lá" % ", ".join(unread))
    return "\n".join(L)


def cmd_list(io, cfg, a):
    ready, defects, unread = scan(io, cfg)
    top = ready[:max(1, a.top)]
    print(json.dumps({"prontas": top, "total_prontas": len(ready), "sem_pergunta": defects, "nao_conferido": unread}, ensure_ascii=False, indent=1) if a.json else render(top, len(ready), defects, unread, io.now()))
    return 1 if unread else 0


def who_am_i(env):
    # vazio (nenhuma GC_* de nome nem de sessão: terminal, o próprio Athos) → "" e pode responder; qualquer nome que não seja o Mayor (pool, crew, deacon, um papel que nenhuma lista cita) → NÃO: é lista de permissão, porque sob dúvida fica o estado inerte (regra Nº 4); o 1º de TEMPLATE/AGENT/ALIAS manda
    # falhou/ilegível (um nome que a limpeza esvazia, como «gastown.», ou GC_SESSION_*/GC_INSTANCE_TOKEN sem nome nenhum) → «?»: sessão sem nome legível não é terminal, e o answer a recusa
    raw = env.get("GC_TEMPLATE") or env.get("GC_AGENT") or env.get("GC_ALIAS") or ""
    who = raw.rstrip("/").rsplit("/", 1)[-1]
    who = who[len("gastown."):] if who.startswith("gastown.") else who
    return who or ("?" if raw or any(v and SESSION_VAR.fullmatch(k) for k, v in env.items()) else "")


def pick(arg, ops):
    arg = arg.strip()
    for cand in (arg, re.sub(r"\s*\(recomendada\)\s*$", "", arg, flags=re.I)):  # the exact label first ("2" can be a label); the payload marks the 1st option "(Recomendada)", so the suffix comes off second
        hit = next((i for i, o in enumerate(ops) if o["opcao"].lower() == cand.lower()), None)
        if hit is not None:
            return hit
    return int(arg) - 1 if arg.isdecimal() and 1 <= int(arg) <= len(ops) else None  # isdecimal, not isdigit: "²" is a digit that int() refuses


def choose(a, ops):
    """(answer, what, option index | None, None) | (None, None, None, why not): what the Mayor asked to record"""
    if a.texto is not None:
        ans = a.texto.strip()
        return (ans, "texto livre, verbatim", None, None) if ans else (None, None, None, "--texto vazio: nenhuma escrita feita")
    i = pick(a.opcao, ops)
    if i is None:
        return None, None, None, "opção %r não existe em %s: %s. Nenhuma escrita feita" % (a.opcao, a.bead, "; ".join("%d) %s" % (n, o["opcao"]) for n, o in enumerate(ops, 1)) or "a bead não tem pergunta pronta, registre a resposta com --texto")
    return ops[i]["opcao"], "opção %d" % (i + 1), i, None


def find_bead(io, cfg, bead, store):
    """(store path, bead, names that could not be read): the first store that has it"""
    sts, rigs_ok = ([("--store", store)], True) if store else stores(io, cfg)
    unread = [] if rigs_ok else ["rigs"]
    for name, path in sts:
        st, b = read_bead(io, cfg, bead, path)
        if st == "found":
            return path, b, unread
        unread += [name] if st == "unreadable" else []
    return None, None, unread


def cmd_answer(io, cfg, a):
    me = who_am_i(cfg.env)
    if me not in ("", "mayor"):
        return say(2, "answer RECUSADO: a resposta do Athos só entra pelo Mayor (ou por um terminal sem nome nem sessão GC_*); esta sessão é «%s» («?» = sem nome legível) e ninguém mais fala pelo Athos (regra Nº 4). Nenhuma escrita feita" % me[:60])
    store, b, unread = find_bead(io, cfg, a.bead, a.store)
    if b is None:
        return say(1, ("não achei %s nas lojas que li e NÃO consegui ler: %s. Nenhuma escrita feita" % (a.bead, ", ".join(unread))) if unread else "a bead %s não existe em nenhuma loja: nenhuma escrita feita" % a.bead)
    md = b.get("metadata") if isinstance(b.get("metadata"), dict) else {}
    kind, q = qstate(b)
    # vazio (athos.resposta em branco) → a pergunta aberta de sempre; falhou/ilegível (a pergunta de antes da resposta não lê) → ops vazias: só --texto pode repetir a MESMA resposta
    old = str(md.get("athos.resposta") or "").strip() if kind == "answered" else ""
    if old:  # an answer is stored: read the question as it stood before it, so --opcao can name the same option again
        kind, q = qstate({**b, "metadata": {**md, "athos.resposta": ""}})
    ops = q["opcoes"] if kind == "ready" else []
    ans, what, i, err = choose(a, ops)
    if old and ans != old:  # a different answer (or none that can be read) never replaces the first one; the same one resumes what is left
        return say(2, "bead %s já respondida (athos.resposta = %r): a resposta anterior vale e nada foi escrito; pergunta nova = ask" % (a.bead, old))
    if a.visto and kind == "ready" and a.visto != q["desde"]:
        return say(2, "a pergunta de %s MUDOU desde que você a viu (visto %s, agora %s): releia com list e responda a atual. Nenhuma escrita feita" % (a.bead, a.visto, q["desde"] or "sem carimbo"))
    if err:
        return say(2, err)
    # vazio (sem carimbo gravado) → agora; o que estiver gravado entra como está: na retomada o carimbo só enfeita o comentário-prova
    when = (str(md.get("athos.resposta_em") or "").strip() if old else "") or iso(io.now())
    bd = cfg.bd_at(store)
    what += " — RETOMADA: a gravação anterior não foi confirmada" if old else ""
    lines = ["Resposta do Athos (AskUserQuestion no chat do Mayor, %s): %s — «%s»." % (when, what, ans)]
    lines += ["Pergunta: %s %s" % (q["contexto"], q["pergunta"])] if kind == "ready" else []
    lines += ["Efeito escolhido: " + ops[i]["efeito"]] if i is not None else []
    lines.append("[athos-questions answer: prova citável da Regra Nº 4; quem retomar esta bead segue esta resposta]")
    # metadata FIRST: if the bd refuses it nothing was written and a repeat cannot duplicate the proof comment; if it gets no reply it may have landed, and the same answer again resumes (old, above); if the comment fails after it, the answer stands and the rest still runs
    if not old:
        r = io.run(bd + ["update", a.bead, "--set-metadata", "athos.resposta=" + ans, "--set-metadata", "athos.resposta_em=" + when], cfg.call_t)
        if not ok(r):
            return say(1, ("gravar athos.resposta FALHOU (rc %d): nada foi escrito, repita o comando" % r[0]) if r is not None else
                       ("NÃO sei se athos.resposta foi gravada (o bd não respondeu em %ds): confira com bd show %s e repita o MESMO comando: se a resposta entrou, ele retoma o que falta (comentário-prova, rótulos, aviso ao worker) sem regravá-la" % (cfg.call_t, a.bead)))
    note = "" if ok(io.run(bd + ["comment", a.bead, "\n".join(lines)], cfg.call_t)) else " O comentário-prova da resposta FALHOU: grave à mão com bd comment %s (a regra Nº 4 pede a citação)." % a.bead
    mine = [x for x in (b.get("labels") or []) if x in GONE or x.startswith("next-action:athos")]
    for lab in mine:  # ONE per call, checked below: a multi-label `bd label remove` has been silent before (ga-btu250l)
        io.run(bd + ["label", "remove", a.bead, lab], cfg.call_t)
    st, now_b = read_bead(io, cfg, a.bead, store)
    if st != "found":
        return say(1, "resposta gravada em %s, mas NÃO consegui reler a bead para conferir os rótulos (%s): confira com bd show %s.%s" % (a.bead, st, a.bead, note))
    left = [x for x in mine if x in (now_b.get("labels") or [])]
    if left or (now_b.get("metadata") or {}).get("athos.resposta") != ans:
        return say(1, "resposta gravada em %s, mas a conferência FALHOU: rótulo(s) que NÃO saíram: %s. Remova com bd label remove %s <rótulo>; até lá o list mostra a bead como defeito.%s" % (a.bead, ", ".join(left) or "nenhum (athos.resposta não confere)", a.bead, note))
    sess = str(md.get("gc.session_name") or "").strip()
    msg = " ".join(CTRL.sub(" ", "Athos respondeu na bead %s: %s. Releia bd show %s e siga a resposta." % (a.bead, ans[:200], a.bead)).split())
    woke = ("acordado" if ok(io.run([cfg.gc, "session", "nudge", sess, msg, "--delivery", "wait-idle"], cfg.call_t)) else "NÃO foi acordado (o nudge falhou; sessão morta?): reabra o despacho") if sess \
        else "sem sessão registrada na bead (gc.session_name): reabra o despacho se ninguém a retomar"
    return say(0 if not note else 1, "resposta registrada em %s: %s — «%s»; rótulos removidos: %s; conferido na releitura; worker %s.%s" % (a.bead, what, ans, ", ".join(mine) or "nenhum", woke, note))


def parser():
    ap = argparse.ArgumentParser(prog="athos-questions.py", description=__doc__.split("\n")[0])
    sub = ap.add_subparsers(dest="cmd", required=True)
    s = sub.add_parser("answer", help="apply the Athos's answer on the bead (the Mayor or a terminal without GC_* identity only; any other session is refused)")
    s.add_argument("bead")
    g = s.add_mutually_exclusive_group(required=True)
    g.add_argument("--opcao", help="the option number (1 = the recommendation) or its label")
    g.add_argument("--texto", help="free text (the AskUserQuestion «Other»)")
    s.add_argument("--store", help="the rig's folder; without it every store is tried")
    s.add_argument("--visto", help="the athos.pergunta_em of the question you took to the Athos (list shows it): refuses if the question changed since")
    s = sub.add_parser("list", help="the ready questions (the most unblocking first) and the defects")
    s.add_argument("--top", type=int, default=4, help="how many questions to show (default 4: one AskUserQuestion)")
    s.add_argument("--json", action="store_true", help="machine output, with the AskUserQuestion payload of each question")
    s = sub.add_parser("ask", help="record a product question on a bead")
    s.add_argument("bead")
    s.add_argument("--contexto", required=True, help="1 line: the problem and why the decision matters (product terms)")
    s.add_argument("--pergunta", required=True, help="the decision as a question, ends in ?")
    s.add_argument("--opcao", action="append", required=True, help="'rótulo | ganha …; perde …', 2-4 times, the 1st is your recommendation")
    s.add_argument("--store", help="the rig's folder, when the bead is not in the store bd resolves from here")
    return ap


def main(argv=None, env=None, io=None):
    argv = sys.argv[1:] if argv is None else list(argv)
    try:
        a = parser().parse_args(argv)
    except SystemExit as ex:
        return ex.code if isinstance(ex.code, int) else 2
    cfg, io = Cfg(os.environ if env is None else env), RealIO() if io is None else io
    try:
        return {"ask": cmd_ask, "list": cmd_list, "answer": cmd_answer}[a.cmd](io, cfg, a)
    except Exception as ex:  # a crash is the same alarm: never a silent all-clear
        return say(1, "CRASH: %r" % ex)


if __name__ == "__main__":
    sys.exit(main())
