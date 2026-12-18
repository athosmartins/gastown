#!/usr/bin/env python3
"""crew-wake-compact (ga-nx5cqvk.3, decisão 5 do épico ga-nx5cqvk) — crew parada há mais de 4 h sem conversa do Athos compacta o contexto ao acordar; crew em conversa fica intocada.

## Contents
- Por que · Presença · Quando compacta · Estados · Integração · Knobs · Uso

Por que: 83% do custo em tokens é cache_creation (o contexto recarregado do zero). A crew que acorda depois de horas parada paga o contexto INTEIRO no 1º turno e em todos os seguintes.
Compactar antes da ordem de retomada troca isso por um resumo. Revoga em parte o «não mexer nas crews» de 17/12 (ga-evyp9le): só a crew parada >4 h, e só quando o Athos não está falando com ela.

Presença = a ÚLTIMA MENSAGEM HUMANA no transcript (jsonl) da crew. Conta como humana: registro `user` (não meta, não sidechain, não resumo de compactação) com `origin.kind` ausente ou `human`, de texto que NÃO começa por um
prefixo de máquina conhecido (MAQUINA: boot, vigia, gate, Mayor:, nudge, system-reminder, /compact…), a resposta a AskUserQuestion (tool_result «questions have been answered») e o que o humano digita COM A CREW NO MEIO DE UM TURNO — o
claude o grava como `attachment` com `attachment.type == queued_command` (origin.kind human/ausente; prompt em texto ou lista de blocos, imagem sozinha conta), mesmo filtro de máquina; queued_command de task-notification/peer é máquina. Só task-notification e peer são máquina declarada: um `origin.kind` que não é human, ausente nem um destes (ex.: um kind novo de Remote Control) vale «não sei» nos dois caminhos, nunca máquina presumida (ga-hn472h5). Registro `user` só com imagem (sem texto) conta como fala, igual ao queued_command; imagem dentro de tool_result é a ferramenta. Um
queued_command de forma que não reconheço (prompt nem texto nem lista de blocos, origin que não é objeto) vale «não sei», nunca «ociosa». Medido: nenhum campo do jsonl separa o Athos de um nudge
digitado no pane por outro agente (crew-context-note.py), então o filtro erra PARA O LADO SEGURO: texto digitado que não se reconhece como máquina conta como conversa e a crew NÃO é compactada.
Idade da presença = agora − timestamp da última fala humana. Fala humana sem timestamp legível, ou no futuro (relógio), é «conversa»/«não sei», nunca «ociosa».

Quando compacta (TODAS): (1) presença «ociosa» — última fala humana há >= WAKECMP_HUMAN_IDLE_S (4 h), ou NENHUMA na janela lida e a janela alcança >= 4 h para trás; (2) contexto >= WAKECMP_MIN_TOKENS (250000, o mesmo piso do
compactador noturno); (3) a crew está provadamente parada — as MESMAS provas do nightly-session-compact.py (registro do processo idle, último turno terminado, sem tarefa em segundo plano, pane num prompt vazio e sem diálogo),
reusadas por import, não copiadas; (4) não é o Mayor (o contexto dele é a story .6) e o interruptor está ligado. Uma tentativa por episódio de retomada vai a WAKECMP_MAX_TENT (2).

Estados (nunca colapsados), por decisão: compactar · conversa (última fala humana <4 h) · pequena (contexto abaixo do piso, ou já compactada) · ocupada (a prova de parada não fechou) · nao-sei (sem registro do processo, transcript
ilegível/sem timestamp, janela curta demais, forma de fila desconhecida, módulo de reuso ausente) · fora (Mayor, interruptor desligado). Só «compactar» digita; qualquer dúvida é inércia: a ordem de retomada sai como sempre.

Integração: crew-idle-wake.py chama `ciclo()` logo ANTES de digitar a 1ª ordem de retomada do episódio (a crew parada com trabalho pendente = o «acordar»). `/compact` sai por `gc session nudge --delivery immediate` e NÃO bloqueia a passada:
o estado (`st["wc"]`) guarda o ponto de partida do transcript; nas passadas seguintes a prova é um `compact_boundary` depois dele (preTokens/postTokens vão ao .jsonl). «esperar» = a ordem não sai nesta passada; «seguir» = sai.
Compactação que não se prova em WAKECMP_CONFIRM_S, falhou ou não se sabe NÃO segura a ordem: a crew volta ao caminho de sempre. Falha deste módulo nunca atrasa o vigia (o import é protegido).

Knobs: WAKECMP_ENABLED=0 ou `.gc/state/crew-wake-compact.disabled` (desliga; ilegível = desligado) · WAKECMP_HUMAN_IDLE_S (14400) · WAKECMP_MIN_TOKENS (250000) · WAKECMP_TAIL_BYTES (33554432) · WAKECMP_CONFIRM_S (900) ·
WAKECMP_MAX_TENT (2) · WAKECMP_DRY_RUN=1 · NSC_* do compactador noturno (GC, tmux, HOME, idle).
Log: .gc/logs/crew-wake-compact.log (texto) e .gc/logs/crew-wake-compact.jsonl (um registro por desfecho).
Uso: crew-wake-compact.py <sessão> [--dry-run] [--json]   (decide e imprime; só digita sem --dry-run; exit 0 = enviado ou nada a fazer, 3 = não sei)
"""
from __future__ import annotations

import argparse
import datetime
import importlib.util
import json
import os
import re
import sys
import time
from pathlib import Path

CITY = Path(os.environ.get("GC_CITY_PATH", "/Users/athos/gt/.gascity-gastown-hq"))
LOG = Path(os.environ.get("WAKECMP_LOG", CITY / ".gc/logs/crew-wake-compact.log"))
JSONL = Path(os.environ.get("WAKECMP_JSONL", CITY / ".gc/logs/crew-wake-compact.jsonl"))
KILL = CITY / ".gc/state/crew-wake-compact.disabled"
MAYORS = ("gastown__mayor", "gastown.mayor", "mayor")


def _int(nome: str, padrao: int) -> int:
    # vazio (variável ausente) → o padrão; falhou/ilegível (texto, zero, negativo) → o padrão: um knob torto nunca vira «0 s de ociosidade»
    try:
        n = int(os.environ.get(nome, "").strip())
    except ValueError:
        return padrao
    return n if n > 0 else padrao


HUMAN_IDLE_S = _int("WAKECMP_HUMAN_IDLE_S", 4 * 3600)
MIN_TOKENS = _int("WAKECMP_MIN_TOKENS", 250000)
TAIL_BYTES = _int("WAKECMP_TAIL_BYTES", 32 << 20)
CONFIRM_S = _int("WAKECMP_CONFIRM_S", 900)
MAX_TENT = _int("WAKECMP_MAX_TENT", 2)

# prefixos CONHECIDOS de texto que chega ao pane como «humano» mas é de máquina/agente (vigia, gate, boot, Mayor, nudge, hooks). É só filtro de ruído: o que NÃO está aqui conta como conversa
# (o erro seguro: nada é compactado). Lista medida nos transcripts das crews de 18/12 (ver docs/runbooks/crew-wake-compact.md).
MAQUINA = ("[vigia", "[gascity]", "[gc ", "[nudge", "[city-health-sentinel]", "[contexto-de-saida]", "[Request interrupted", "Gate FAIL", "Gate PASS", "GATE-FEEDBACK", "Mayor:",
           "DOG_DONE", "MERGE_READY", "MERGE_FAILED", "RECOVERY_NEEDED", "WORK_DONE", "LIFECYCLE:", "JSONL_EXPORT", "O mini reiniciou", "Caveat:",
           "This session is being continued", "<system-reminder>", "<task-notification>", "<local-command", "<artifact-content")
MAQUINA_RE = re.compile(r"^\[ga-[\w.]+ [^\]]{0,60}\]|<command-name>/compact|<command-message>compact</command-message>")
RESPONDIDA_RE = re.compile(r"questions? ha(?:ve|s) been answered|has answered your question", re.I)   # mesma marca do crew-context-note.py
# origin.kind que o PRÓPRIO claude declara como não-humano: só estes dois (medido nos transcripts do Mayor, 18/12: human, task-notification, peer). Um kind que não está aqui nem é human/ausente (ex.: uma fala
# digitada por Remote Control, se o claude passar a gravá-la com kind próprio) NÃO é máquina presumida: pode ser o Athos, então vale «não sei» (ga-hn472h5).
KINDS_MAQUINA = ("task-notification", "peer")


def log(msg: str) -> None:
    linha = f"[{datetime.datetime.now().strftime('%Y-%m-%d %H:%M:%S')}] {msg}"
    print(linha, flush=True)
    # falhou (pasta ausente, disco cheio) → só stderr: o log nunca é condição para decidir
    try:
        LOG.parent.mkdir(parents=True, exist_ok=True)
        with open(LOG, "a", encoding="utf-8") as fh:
            fh.write(linha + "\n")
    except OSError as ex:
        sys.stderr.write(f"WARN: log {LOG}: {ex}\n")


def registrar(rec: dict) -> None:
    rec["ts"] = datetime.datetime.now().astimezone().isoformat(timespec="seconds")
    try:
        JSONL.parent.mkdir(parents=True, exist_ok=True)
        with open(JSONL, "a", encoding="utf-8") as fh:
            fh.write(json.dumps(rec, ensure_ascii=False, sort_keys=True) + "\n")
    except OSError as ex:
        sys.stderr.write(f"WARN: jsonl {JSONL}: {ex}\n")


def carregar_nsc():
    """O módulo nightly-session-compact.py (provas de parada, registro do processo, entrega do /compact). vazio/falhou (arquivo ausente, sem a API esperada) → None: nada é compactado."""
    try:
        spec = importlib.util.spec_from_file_location("nsc_reuso", Path(__file__).with_name("nightly-session-compact.py"))
        mod = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(mod)
        for nome in ("Cfg", "RealIO", "load_registry", "match_entry", "find_transcript", "read_tail", "assess", "start", "parse_lines"):
            if not hasattr(mod, nome):
                raise AttributeError(nome)
        return mod
    except Exception as ex:  # noqa: BLE001 — qualquer falha de carga é «não sei»
        log(f"nightly-session-compact.py indisponível ({type(ex).__name__}: {ex}) — nada é compactado")
        return None


def epoch(ts) -> float | None:
    # vazio/falhou (ausente, não é texto, formato torto) → None: quem chama trata como «não sei»
    if not isinstance(ts, str):
        return None
    try:
        return datetime.datetime.fromisoformat(ts.replace("Z", "+00:00")).timestamp()
    except ValueError:
        return None


def texto_de(r: dict):
    """(texto, tem_tool_result, ha_bloco_que_nao_e_texto). O texto do registro `user`; vazio → ("", False, False). O terceiro valor é o mesmo de `_texto_fila`: imagem e afins no nível do conteúdo
    (uma imagem DENTRO de um tool_result é saída de ferramenta e não conta) — o humano mandou algo mesmo sem texto."""
    c = (r.get("message") or {}).get("content") if isinstance(r.get("message"), dict) else None
    if isinstance(c, str):
        return c, False, False
    if not isinstance(c, list):
        return "", False, False
    partes, tr, outro = [], False, False
    for b in c:
        if not isinstance(b, dict):
            continue
        if b.get("type") == "tool_result":
            tr = True
            x = b.get("content")
            partes.append(" ".join(y.get("text", "") for y in x if isinstance(y, dict)) if isinstance(x, list) else (x if isinstance(x, str) else ""))
        elif b.get("type") == "text" and isinstance(b.get("text"), str):
            partes.append(b["text"])
        else:
            outro = True      # imagem e afins, igual ao _texto_fila
    return " ".join(partes), tr, outro


def _texto_fila(p):
    """(texto, ha_bloco_que_nao_e_texto, forma_conhecida) do `prompt` de um queued_command: texto puro ou lista de blocos (texto, imagem). Forma que não reconheço → forma_conhecida False."""
    if isinstance(p, str):
        return p, False, True
    if not isinstance(p, list):
        return "", False, False
    partes, outro = [], False
    for b in p:
        if not isinstance(b, dict):
            return "", False, False
        if b.get("type") == "text" and isinstance(b.get("text"), str):
            partes.append(b["text"])
        else:
            outro = True      # imagem e afins: o humano mandou algo, mesmo sem texto
    return " ".join(partes), outro, True


def _e_maquina(t: str) -> bool:
    return t.startswith(MAQUINA) or bool(MAQUINA_RE.search(t[:200]))


def _kind_de(o: dict) -> str:
    """'humana' | 'maquina' | 'desconhecida' pelo origin.kind de um `origin` que é objeto. Ausente ou 'human' = humana; só KINDS_MAQUINA é máquina declarada; qualquer outro valor
    (kind novo, vazio, que nem é texto) é 'desconhecida' — nunca máquina presumida."""
    k = o.get("kind")
    if k is None or k == "human":
        return "humana"
    return "maquina" if isinstance(k, str) and k in KINDS_MAQUINA else "desconhecida"


def _texto_vale(kind: str, texto: str, outro: bool):
    """O veredito pelo CONTEÚDO, igual para registro `user` e para queued_command: texto vazio vale só se veio imagem e afins (`outro`); texto de máquina não é fala; o resto é fala.
    Origem 'desconhecida' rebaixa o que seria fala (True) para None = «não sei»; o que não seria fala continua False (texto de máquina não vira dúvida só por causa da origem)."""
    t = texto.strip()
    v = outro if not t else not _e_maquina(t)
    return None if (v and kind == "desconhecida") else v


def fala(r: dict):
    """True = fala humana (digitada, digitada com a crew no meio de um turno, ou resposta a AskUserQuestion) · False = não é · None = registro que PODE carregar fala humana mas cuja forma ou origem não reconheço.
    Dúvida sobre o TEXTO (não bate com prefixo de máquina) conta como humana (erro seguro); dúvida sobre a FORMA (tool_result comum, meta, sidechain) não é fala; forma de fila desconhecida e origin.kind
    desconhecido são None (quem chama trata como «não sei», nunca «ociosa»)."""
    if r.get("isSidechain") or r.get("isMeta") or r.get("isCompactSummary"):
        return False
    if r.get("type") == "attachment":
        # vazio (sem attachment, ou de outro tipo) → False: não é fala; falhou/ilegível (origin que não é objeto, prompt de forma desconhecida) → None = «não sei», nunca «não falou»
        # o que o humano digita COM A CREW NO MEIO DE UM TURNO não vira registro `user`: o claude o grava como attachment/queued_command (origin.kind human, humanTurn true) — medido nos transcripts do Mayor
        a = r.get("attachment")
        if not isinstance(a, dict) or a.get("type") != "queued_command":
            return False      # hook_success, output_style…: nunca fala
        o = a.get("origin")
        if o is not None and not isinstance(o, dict):
            return None
        kind = _kind_de(o) if isinstance(o, dict) else "humana"
        if kind == "maquina":
            return False      # task-notification, peer: máquina declarada pelo próprio claude
        texto, outro, conhecida = _texto_fila(a.get("prompt"))
        if not conhecida:
            return None
        return _texto_vale(kind, texto, outro)
    if r.get("type") != "user":
        return False
    o = r.get("origin")
    kind = _kind_de(o) if isinstance(o, dict) else "humana"      # origin ausente ou que não é objeto: humana (erro seguro, como sempre foi neste caminho)
    if kind == "maquina":
        return False       # task-notification, peer: máquina declarada pelo próprio claude
    texto, tr, outro = texto_de(r)
    if tr:
        v = bool(RESPONDIDA_RE.search(texto))      # a resposta do Athos a AskUserQuestion; qualquer outro tool_result é a ferramenta
        return None if (v and kind == "desconhecida") else v
    return _texto_vale(kind, texto, outro)


def humano(r: dict) -> bool:
    """O registro é fala humana comprovada? (`fala` é True; a forma desconhecida, None, NÃO conta aqui — presenca() a trata à parte)."""
    return fala(r) is True


def _ts(r: dict):
    """epoch do registro: o timestamp do próprio registro, senão o do attachment. vazio/ilegível → None."""
    t = epoch(r.get("timestamp"))
    a = r.get("attachment")
    return t if t is not None or not isinstance(a, dict) else epoch(a.get("timestamp"))


def presenca(registros, tamanho: int, agora: float, limite_s: int = HUMAN_IDLE_S, tail: int = TAIL_BYTES):
    """('conversa', idade_s) | ('ociosa', idade_s|None) | ('nao-sei', motivo). `registros` = o rabo do jsonl (read_tail)."""
    # vazio (nenhuma fala humana na janela lida) → «ociosa» SÓ se a janela alcança >= limite para trás (a ausência está provada); janela curta → «não sei», nunca «ociosa»;
    # falhou/ilegível (fala humana sem timestamp, nenhum timestamp na janela) → «não sei»
    # forma de fila ou origin.kind que não reconheço (fala() None) → «não sei» no lugar de «ociosa»: pode ser o Athos falando
    ultimo, primeiro, duvidas = None, None, []
    for r in registros:
        t = _ts(r)
        if t is not None and (primeiro is None or t < primeiro):
            primeiro = t
        f = fala(r)
        if f is None:
            duvidas.append(t)
        elif f:
            if t is None:
                return "nao-sei", "fala humana sem timestamp legível"
            ultimo = t if ultimo is None else max(ultimo, t)
    if ultimo is not None:
        idade = agora - ultimo
        if idade < limite_s:
            return "conversa", idade      # idade negativa (relógio) também cai em «conversa»
        mais_novas = [d for d in duvidas if d is None or d > ultimo]      # dúvida mais antiga que a última fala comprovada não muda nada
        if mais_novas:
            return "nao-sei", f"última fala humana comprovada há {int(idade // 60)} min, mas {len(mais_novas)} registro(s) de forma ou origem desconhecida (fila ou origin.kind novo) são mais novos (ou sem timestamp): pode ser fala humana"
        return "ociosa", idade
    if duvidas:
        return "nao-sei", f"{len(duvidas)} registro(s) de forma ou origem desconhecida (fila ou origin.kind novo) na janela lida: pode ser fala humana"
    if primeiro is None:
        return "nao-sei", "nenhum timestamp legível na janela lida"
    if agora - primeiro >= limite_s:
        return "ociosa", None
    cobre = " (o arquivo todo)" if tamanho <= tail else ""
    return "nao-sei", f"sem fala humana, mas a janela lida{cobre} cobre só {int((agora - primeiro) // 60)} min < {limite_s // 60} min"


def desligado() -> bool:
    # vazio (sem o arquivo .disabled) → ligado; falhou/ilegível (stat com erro que não é «não existe») → desligado: na dúvida não digita
    if os.environ.get("WAKECMP_ENABLED", "1") == "0":
        return True
    try:
        os.stat(KILL)
    except FileNotFoundError:
        return False
    except OSError:
        return True
    return True


def decidir(sess: str, nsc, cfg, io, agora: float | None = None):
    """(veredito, motivo, info). compactar | conversa | pequena | ocupada | nao-sei | fora. Só «compactar» digita."""
    agora = agora if agora is not None else io.now()
    if sess in MAYORS:
        return "fora", "o Mayor tem story própria (.6)", {}
    if desligado():
        return "fora", "desligado (WAKECMP_ENABLED=0 ou .disabled)", {}
    t = {"name": sess, "ids": [sess], "template": "", "work_dir": None}
    registry, ruins = nsc.load_registry(cfg.home)
    if registry is None:
        return "nao-sei", "o registro de sessões do claude está ilegível", {}
    e, why = nsc.match_entry(io, t, registry)
    if e is None:
        return "nao-sei", why, {}
    path = nsc.find_transcript(cfg.home, e["sessionId"])
    lido = nsc.read_tail(path, TAIL_BYTES) if path else None
    if lido is None:
        return "nao-sei", "transcript ausente ou ilegível", {}
    estado, dado = presenca(lido[0], lido[1], agora)
    if estado == "conversa":
        return "conversa", f"última fala humana há {int(dado // 60)} min (< {HUMAN_IDLE_S // 60} min)", {"idade_s": dado}
    if estado != "ociosa":
        return "nao-sei", dado, {}
    pres = {"humano_idade_s": dado}
    # as provas de parada e o tamanho do contexto são as do compactador noturno (reuso por import)
    v, motivo, info = nsc.assess(io, cfg, t, registry)
    info.update(pres)
    if v == "ready":
        return "compactar", f"parada, sem conversa humana há {'>= %d min' % (HUMAN_IDLE_S // 60) if dado is None else '%d min' % (dado // 60)}, {info.get('tokens')} tokens", info
    if v in ("small", "compacted"):
        return "pequena", motivo, info
    return ("ocupada" if v == "busy" else "nao-sei"), motivo, info


def _novos_desde(path: str, offset: int):
    """(registros, novo_offset) das linhas COMPLETAS gravadas depois de `offset`. falhou (OSError) → None; vazio → ([], offset)."""
    try:
        with open(path, "rb") as fh:
            fh.seek(offset)
            dados = fh.read()
    except OSError:
        return None
    corte = dados.rfind(b"\n") + 1
    recs = []
    for ln in dados[:corte].split(b"\n"):
        try:
            r = json.loads(ln) if ln.strip() else None
        except ValueError:
            continue
        if isinstance(r, dict):
            recs.append(r)
    return recs, offset + corte


def confirmar(pend: dict, agora: float):
    """('compactada', dados) | ('falhou', motivo) | ('pendente', '') | ('sem-prova', motivo). A prova é um compact_boundary depois do offset gravado no envio."""
    # vazio (nada novo) → «pendente» até CONFIRM_S, depois «sem-prova»; falhou (arquivo ilegível) → igual: nunca «compactada» sem o boundary
    lido = _novos_desde(pend["path"], int(pend["offset"]))
    if lido is not None:
        recs, pend["offset"] = lido
        for r in recs:
            if r.get("type") == "system" and r.get("subtype") == "compact_boundary":
                cm = r.get("compactMetadata") if isinstance(r.get("compactMetadata"), dict) else {}
                return "compactada", {"tokens_before": cm.get("preTokens", pend.get("tokens")), "tokens_after": cm.get("postTokens"), "duration_ms": cm.get("durationMs")}
            if r.get("type") == "system" and r.get("subtype") == "local_command" and "Error during compaction" in str(r.get("content")):
                return "falhou", re.sub(r"<[^>]+>", "", str(r.get("content"))).strip()[:200]
    if agora - float(pend.get("enviado", 0)) >= CONFIRM_S:
        return "sem-prova", ("transcript ilegível" if lido is None else "nenhum compact_boundary") + f" em {CONFIRM_S // 60} min"
    return "pendente", ""


def ciclo(sess: str, st: dict, agora: float, dry: bool = False, io=None, nsc=None, cfg=None) -> str:
    """Chamado pelo crew-idle-wake logo antes da 1ª ordem de retomada. Devolve «seguir» (a ordem sai) ou «esperar» (compactação em curso: a ordem fica para uma passada seguinte).
    O estado mora em st['wc'] (quem chama grava). Nunca levanta: qualquer falha daqui vira «seguir» (o vigia não depende deste módulo)."""
    try:
        return _ciclo(sess, st, agora, dry, io, nsc, cfg)
    except Exception as ex:  # noqa: BLE001
        log(f"{sess}: erro inesperado ({type(ex).__name__}: {ex}) — a ordem segue sem compactar")
        return "seguir"


def _ciclo(sess, st, agora, dry, io, nsc, cfg) -> str:
    dry = dry or os.environ.get("WAKECMP_DRY_RUN") == "1"
    wc = st.get("wc") if isinstance(st.get("wc"), dict) else {}
    nsc = nsc or carregar_nsc()
    if nsc is None:
        return "seguir"
    if cfg is None:
        cfg = nsc.Cfg(os.environ)
        cfg.min_tokens = MIN_TOKENS
    io = io or nsc.RealIO()
    pend = wc.get("pendente")
    if isinstance(pend, dict):
        res, dado = confirmar(pend, agora)
        if res == "pendente":
            st["wc"] = wc
            return "esperar"
        wc.pop("pendente", None)
        if res == "compactada":
            wc["feita"] = agora
            log(f"{sess}: COMPACTADA ({dado.get('tokens_before')} -> {dado.get('tokens_after')} tokens, {dado.get('duration_ms')} ms) — a ordem de retomada segue")
            if not dry:      # o estado não é gravado em dry-run (a passada real repete o desfecho): o .jsonl, um registro por desfecho, não pode ganhar a linha duas vezes
                registrar({"target": sess, "result": "compactada", **dado})
        else:
            wc["tent"] = wc.get("tent", 0) + 1
            log(f"{sess}: compactação {res} ({dado}) — tentativa {wc['tent']}/{MAX_TENT}; a ordem de retomada segue")
            if not dry:
                registrar({"target": sess, "result": res, "reason": dado})
        st["wc"] = wc
        return "seguir"
    if wc.get("feita") or wc.get("tent", 0) >= MAX_TENT:
        return "seguir"
    v, motivo, info = decidir(sess, nsc, cfg, io, agora)
    log(f"{sess}: {v}: {motivo}")
    if v != "compactar":
        return "seguir"
    if dry:
        log(f"{sess}: DRY-RUN compactaria agora ({info.get('tokens')} tokens)")
        return "seguir"
    t = {"name": sess, "ids": [sess], "template": "", "work_dir": None}
    f = nsc.start(io, cfg, t, info)
    if "result" in f:
        wc["tent"] = wc.get("tent", 0) + 1
        log(f"{sess}: /compact não enviado ({f.get('reason')}); a ordem segue")
        registrar({"target": sess, "result": f["result"], "reason": f.get("reason")})
        st["wc"] = wc
        return "seguir"
    if any(str(n).startswith("nudge failed") for n in f.get("notes", [])):
        # o `gc session nudge` falhou (rc != 0): nada foi digitado, esperar 15 min por um boundary que não virá só atrasa a retomada. «unreadable»/«queued» continuam esperando (podem ter sido digitados)
        wc["tent"] = wc.get("tent", 0) + 1
        log(f"{sess}: /compact não entregue ({'; '.join(f.get('notes', []))}); a ordem segue")
        registrar({"target": sess, "result": "failed", "reason": "; ".join(f.get("notes", []))})
        st["wc"] = wc
        return "seguir"
    wc["pendente"] = {"path": f["path"], "offset": f["offset"], "enviado": f["sent"], "tokens": info.get("tokens"), "notas": f.get("notes", [])}
    st["wc"] = wc
    log(f"{sess}: /compact enviado ({info.get('tokens')} tokens; {'; '.join(f.get('notes', []))}) — a ordem de retomada espera a prova (compact_boundary)")
    return "esperar"


def main(argv=None) -> int:
    ap = argparse.ArgumentParser(description="Decide (e, sem --dry-run, envia) o /compact de uma crew parada há >4 h sem conversa humana (ga-nx5cqvk.3)")
    ap.add_argument("sessao")
    ap.add_argument("--dry-run", action="store_true")
    ap.add_argument("--json", action="store_true")
    a = ap.parse_args(argv)
    nsc = carregar_nsc()
    if nsc is None:
        return 3
    cfg = nsc.Cfg(os.environ)
    cfg.min_tokens = MIN_TOKENS
    io = nsc.RealIO()
    v, motivo, info = decidir(a.sessao, nsc, cfg, io)
    if a.json:
        print(json.dumps({"sessao": a.sessao, "veredito": v, "motivo": motivo, "tokens": info.get("tokens")}, ensure_ascii=False))
    else:
        log(f"{a.sessao}: {v}: {motivo}")
    if v == "compactar" and not (a.dry_run or os.environ.get("WAKECMP_DRY_RUN") == "1"):
        t = {"name": a.sessao, "ids": [a.sessao], "template": "", "work_dir": None}
        f = nsc.start(io, cfg, t, info)
        entregue = "result" not in f and not any(str(n).startswith("nudge failed") for n in f.get("notes", []))      # nudge com rc != 0 = nada foi digitado: não é «enviado»
        log(f"{a.sessao}: /compact {'enviado' if entregue else 'NÃO entregue'}: {f.get('notes') or f}")
        return 0 if entregue else 3
    return 3 if v == "nao-sei" else 0


if __name__ == "__main__":
    sys.exit(main())
