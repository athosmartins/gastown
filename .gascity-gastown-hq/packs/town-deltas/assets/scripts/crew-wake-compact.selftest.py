#!/usr/bin/env python3
"""Selftest do crew-wake-compact.py (ga-nx5cqvk.3): crew parada >4 h sem conversa humana compacta ao acordar; crew em conversa fica intocada.

## Contents
- O que prova · Uso

O que prova (sem tmux, sem gc, sem relógio: HOME e cidade temporários, `gc`/`ps` falsos, o nightly-session-compact.py REAL por baixo):
  P1-P12  o leitor de presença: fala humana <4 h = conversa; ≥4 h = ociosa; mensagem de máquina (vigia, Mayor:, gate, task-notification, system-reminder, /compact, boot) NÃO conta como presença;
          resposta a AskUserQuestion conta; texto digitado desconhecido conta (erro seguro); sem fala humana só vale «ociosa» se a janela lida alcança ≥4 h; sem timestamp / no futuro = não ociosa.
  Q1-Q14  o que o humano digita COM A CREW NO MEIO DE UM TURNO (attachment/queued_command, não é registro `user`): conta como conversa (texto, lista de blocos, imagem sozinha, origin ausente); task-notification/peer/
          prefixo de máquina/sidechain/outro attachment NÃO contam; forma de fila desconhecida = «não sei», nunca «ociosa»; timestamp do attachment vale quando o do registro falta.
  R1-R12  os dois achados RARO do gate (ga-hn472h5): origin.kind que o claude passe a gravar e que eu não conheço (ex.: Remote Control) = «não sei», nunca máquina — só task-notification e peer são máquina declarada;
          registro `user` só com imagem (sem texto) conta como fala igual ao queued_command; tool_result com imagem, origem de máquina, meta e sidechain seguem fora; paridade user × queued_command.
  C1-C12  o ciclo: conversa → nenhum /compact; ociosa+grande+parada → UM /compact e «esperar»; sem prova → «esperar» até o prazo e depois «seguir» (tentativa contada, teto 2); com compact_boundary depois do envio
          → «seguir» e registro; boundary ANTIGO não vale; contexto pequeno, Mayor, dry-run, interruptor, registro ilegível e pane com rascunho → nenhum /compact.
  C13-C15 a leitura da prova com o transcript corrompido/truncado/sumido: nunca «compactada»; linha ruim não esconde o boundary válido seguinte; sem prova no prazo → «seguir» («sem-prova», motivo «transcript ilegível»).
  C16-C19 queued_command humano recente com a crew parada (o furo do gate 1): nenhum /compact; dry-run não grava o .jsonl nem duplica o desfecho; `gc session nudge` com rc≠0 não segura a ordem 15 min (conta a tentativa) e
          nudge ilegível continua esperando.
  I1-I4   a integração no crew-idle-wake: «esperar» segura a ordem sem contar tentativa; «seguir» deixa sair; módulo ausente não segura a ordem; crew em conversa recebe a ordem normal.

Uso: python3 crew-wake-compact.selftest.py   (exit 0 = passou)
"""
import copy
import importlib.util
import json
import os
import sys
import tempfile
import time
from pathlib import Path

AQUI = Path(__file__).resolve().parent
TMP = Path(tempfile.mkdtemp(prefix="wakecmp-selftest."))
HOME = TMP / "home"
CITY = TMP / "city"
(CITY / ".gc" / "logs").mkdir(parents=True)
os.environ.update(GC_CITY_PATH=str(CITY), NSC_HOME=str(HOME), WAKECMP_LOG=str(CITY / ".gc/logs/w.log"), WAKECMP_JSONL=str(CITY / ".gc/logs/w.jsonl"),
                  CREW_IDLE_WAKE_STATE=str(TMP / "st"), CREW_IDLE_WAKE_LOG=str(TMP / "ciw.log"), CREW_IDLE_WAKE_STORES=str(TMP), CREW_IDLE_WAKE_IDLE_SEC="600")
os.environ.pop("WAKECMP_ENABLED", None)
os.environ.pop("WAKECMP_DRY_RUN", None)


def carregar(nome, arq):
    spec = importlib.util.spec_from_file_location(nome, AQUI / arq)
    m = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(m)
    return m


wc = carregar("wc", "crew-wake-compact.py")
ok = bad = 0


def check(cond, nome):
    global ok, bad
    if cond:
        ok += 1
        print("  ok:", nome)
    else:
        bad += 1
        print("  BAD:", nome)


NOW = time.time()
H = 3600


def iso(t):
    return time.strftime("%Y-%m-%dT%H:%M:%S.000Z", time.gmtime(t))


def user(t, texto, **extra):
    r = {"type": "user", "timestamp": iso(t), "message": {"role": "user", "content": texto}, "origin": {"kind": "human"}}
    r.update(extra)
    return r


def assistant(t, tokens=300000):
    return {"type": "assistant", "timestamp": iso(t), "message": {"role": "assistant", "stop_reason": "end_turn", "model": "claude-opus-5-5",
                                                                   "content": [{"type": "text", "text": "feito"}], "usage": {"input_tokens": 10, "cache_creation_input_tokens": 0, "cache_read_input_tokens": tokens}}}


def turno(t):
    return {"type": "system", "subtype": "turn_duration", "timestamp": iso(t), "durationMs": 1000}


def boundary(t, pre=300000, post=20000):
    return {"type": "system", "subtype": "compact_boundary", "timestamp": iso(t), "compactMetadata": {"preTokens": pre, "postTokens": post, "durationMs": 5000}}


def pres(registros, **kw):
    return wc.presenca(registros, 1000, NOW, **kw)


print("=== P: o leitor de presença ===")
check(pres([user(NOW - 0.5 * H, "pode seguir"), assistant(NOW - 0.4 * H)])[0] == "conversa", "P1 fala humana há 30 min = conversa")
r = pres([user(NOW - 5 * H, "pode seguir"), assistant(NOW - 4.9 * H)])
check(r[0] == "ociosa" and r[1] >= 4 * H, "P2 fala humana há 5 h = ociosa")
maquina = [user(NOW - 6 * H, "faz o item 1"),
           user(NOW - 0.2 * H, "[vigia ga-esorlre.14] Você está parado há 12 min"),
           user(NOW - 0.2 * H, "Mayor: wa-l8o1uh.2 está contigo"),
           user(NOW - 0.2 * H, "[gascity] batista-ma • 2026-12-18 # Marketing"),
           user(NOW - 0.2 * H, "Gate FAIL on wa-x: leia o GATE-FEEDBACK"),
           user(NOW - 0.2 * H, "[ga-esorlre.13 primeiro turno do boot] Sua sessão acabou de subir"),
           user(NOW - 0.2 * H, "<system-reminder> You have 3 deferred reminders"),
           user(NOW - 0.2 * H, "<command-message>compact</command-message>\n<command-name>/compact</command-name>"),
           user(NOW - 0.2 * H, "x", origin={"kind": "task-notification"}),
           user(NOW - 0.2 * H, "This session is being continued from a previous conversation", isCompactSummary=True)]
check(pres(maquina)[0] == "ociosa", "P3 vigia/Mayor:/boot/gate/system-reminder//compact/task-notification/resumo NÃO são presença (última humana há 6 h)")
resp = {"type": "user", "timestamp": iso(NOW - 1 * H), "message": {"role": "user", "content": [{"type": "tool_result", "tool_use_id": "t1",
        "content": 'User has answered your questions: "Qual?"="A". You can now continue'}]}}
check(pres([user(NOW - 9 * H, "oi"), resp])[0] == "conversa", "P4 resposta a AskUserQuestion há 1 h = conversa")
comum = {"type": "user", "timestamp": iso(NOW - 0.1 * H), "message": {"role": "user", "content": [{"type": "tool_result", "tool_use_id": "t2", "content": "arquivo lido"}]}}
check(pres([user(NOW - 9 * H, "oi"), comum])[0] == "ociosa", "P4b tool_result comum NÃO é presença")
check(pres([assistant(NOW - 6 * H), turno(NOW - 5.9 * H)]) == ("ociosa", None), "P5 nenhuma fala humana e a janela alcança 6 h = ociosa")
check(pres([assistant(NOW - 2 * H)])[0] == "nao-sei", "P6 nenhuma fala humana mas a janela cobre só 2 h = não sei (nunca ociosa)")
sem_ts = user(NOW - 9 * H, "oi")
del sem_ts["timestamp"]
check(pres([assistant(NOW - 9 * H), sem_ts])[0] == "nao-sei", "P7 fala humana sem timestamp legível = não sei")
check(pres([user(NOW + 2 * H, "relógio torto")])[0] == "conversa", "P8 timestamp no futuro = conversa (nunca ociosa)")
check(pres([user(NOW - 0.2 * H, "ok, segue"), user(NOW - 9 * H, "x")])[0] == "conversa", "P9 texto digitado que não se reconhece como máquina = conversa (erro seguro)")
check(pres([user(NOW - 0.2 * H, "side", isSidechain=True), user(NOW - 0.2 * H, "meta", isMeta=True), user(NOW - 9 * H, "x")])[0] == "ociosa", "P10 sidechain e meta não são presença")
check(pres([{"type": "assistant", "message": {}}])[0] == "nao-sei", "P11 nenhum timestamp na janela = não sei")
check(pres([user(NOW - 5 * H, "oi")], limite_s=6 * H)[0] == "conversa", "P12 o limite é o configurado (6 h: fala de 5 h ainda é conversa)")

def fila(t, prompt="faz o item 2", origin="humano", **extra):
    """o que o claude grava quando o humano digita com a crew no meio de um turno (medido nos transcripts do Mayor)."""
    a = {"type": "queued_command", "prompt": prompt, "commandMode": "prompt", "humanTurn": True, "timestamp": iso(t)}
    if origin == "humano":
        a["origin"] = {"kind": "human"}
    elif origin is not None:
        a["origin"] = origin
    r = {"type": "attachment", "timestamp": iso(t), "attachment": a}
    r.update(extra)
    return r


print("=== Q: fala digitada com a crew no meio de um turno (attachment/queued_command) ===")
# a sonda do revisor: fala humana antiga + nudge de máquina há 1 h + queued_command humano há 18 min
sonda = [user(NOW - 48 * H, "o principal que quero de voce"), user(NOW - 1 * H, "[vigia ga-esorlre.14] Você está parado"), fila(NOW - 0.3 * H, "agora faz assim")]
check(wc.humano(sonda[2]) is True and pres(sonda)[0] == "conversa", "Q1 queued_command humano há 18 min = conversa (a sonda do gate: antes dava «ociosa» 48 h)")
check(pres([user(NOW - 48 * H, "oi"), fila(NOW - 0.3 * H, [{"type": "text", "text": "olha isso"}, {"type": "image", "source": {}}])])[0] == "conversa", "Q2 prompt em lista de blocos (texto + imagem) = conversa")
check(pres([user(NOW - 48 * H, "oi"), fila(NOW - 0.3 * H, [{"type": "image", "source": {}}])])[0] == "conversa", "Q3 imagem sozinha, de origem humana = conversa")
check(pres([user(NOW - 48 * H, "oi"), fila(NOW - 0.3 * H, origin=None)])[0] == "conversa", "Q4 queued_command sem origin = conversa (erro seguro)")
check(pres([user(NOW - 9 * H, "oi"), fila(NOW - 0.3 * H, "<task-notification> <task-id>x</task-id>", origin={"kind": "task-notification"})])[0] == "ociosa", "Q5 queued_command de task-notification NÃO é presença")
check(pres([user(NOW - 9 * H, "oi"), fila(NOW - 0.3 * H, '<cross-session-message from="uds:/x">oi</cross-session-message>', origin={"kind": "peer"})])[0] == "ociosa", "Q6 queued_command de peer (outro agente) NÃO é presença")
check(pres([user(NOW - 9 * H, "oi"), fila(NOW - 0.3 * H, "[vigia ga-esorlre.14] Você está parado há 12 min"), fila(NOW - 0.2 * H, "<system-reminder> You have a deferred reminder")])[0] == "ociosa", "Q7 queued_command com prefixo de máquina NÃO é presença")
check(pres([user(NOW - 9 * H, "oi"), fila(NOW - 0.3 * H, "x", isSidechain=True), {"type": "attachment", "timestamp": iso(NOW - 0.3 * H), "attachment": {"type": "hook_success", "content": "oi"}}])[0] == "ociosa", "Q8 sidechain e outros attachments (hook_success) NÃO são presença")
desconhecida = fila(NOW - 0.3 * H, {"inesperado": 1})
check(pres([user(NOW - 9 * H, "oi"), desconhecida])[0] == "nao-sei" and wc.humano(desconhecida) is False, "Q9 queued_command de forma desconhecida depois da última fala comprovada = «não sei», nunca «ociosa»")
check(pres([fila(NOW - 12 * H, {"inesperado": 1}), user(NOW - 9 * H, "oi")])[0] == "ociosa", "Q9b a dúvida MAIS ANTIGA que a última fala comprovada não muda nada")
check(pres([assistant(NOW - 6 * H), desconhecida])[0] == "nao-sei", "Q9c sem nenhuma fala comprovada e com forma desconhecida na janela = «não sei» (não «ociosa» pela janela de 6 h)")
check(pres([user(NOW - 9 * H, "oi"), fila(NOW - 0.3 * H, "x", origin="solto")])[0] == "nao-sei", "Q9d origin que não é objeto = forma desconhecida = «não sei»")
so_att = fila(NOW - 0.3 * H)
del so_att["timestamp"]
check(pres([user(NOW - 48 * H, "oi"), so_att])[0] == "conversa", "Q10 sem timestamp no registro, vale o do attachment")
sem_nada = fila(NOW - 0.3 * H)
del sem_nada["timestamp"]
del sem_nada["attachment"]["timestamp"]
check(pres([user(NOW - 48 * H, "oi"), sem_nada])[0] == "nao-sei", "Q11 queued_command humano sem timestamp nenhum = «não sei»")
check(pres([user(NOW - 48 * H, "oi"), fila(NOW + 2 * H, "relógio torto")])[0] == "conversa", "Q12 queued_command no futuro = conversa")
check(pres([fila(NOW - 9 * H, "oi"), assistant(NOW - 8 * H)])[0] == "ociosa", "Q13 queued_command humano há 9 h = ociosa (a idade vale como na fala normal)")
check(wc.humano({"type": "attachment", "timestamp": iso(NOW), "attachment": "texto solto"}) is False, "Q14 attachment que nem é objeto não quebra a leitura")

print("=== R: origin desconhecido e imagem sozinha (ga-hn472h5) ===")
# medido nos transcripts do Mayor (18/12): origin.kind só human, task-notification e peer; um kind novo (ex.: Remote Control) não pode contar como máquina — o Athos pode estar falando


def com_origin(f, kind):
    return f(NOW - 0.3 * H, "agora faz assim", origin={"kind": kind})      # user() e fila() aceitam `origin=` e ele vale por cima do padrão


for kind in ("remote-control", "channel", ""):
    q, u = com_origin(fila, kind), com_origin(user, kind)
    check(wc.fala(q) is None and pres([user(NOW - 48 * H, "oi"), q])[0] == "nao-sei", f"R1 queued_command com origin.kind {kind!r} desconhecido = «não sei» (nunca máquina, nunca ociosa)")
    check(wc.fala(u) is None and pres([user(NOW - 48 * H, "oi"), u])[0] == "nao-sei", f"R2 registro user com origin.kind {kind!r} desconhecido = «não sei»")
for kind in (["peer"], 7, {"k": 1}):
    check(wc.fala(com_origin(fila, kind)) is None and wc.fala(com_origin(user, kind)) is None, f"R3 origin.kind que nem é texto ({kind!r}) = «não sei», sem quebrar a leitura")
check(pres([user(NOW - 9 * H, "oi"), com_origin(user, "remote-control")])[0] == "nao-sei", "R4 fala de origem desconhecida depois da última fala comprovada = «não sei», não «ociosa» (a crew não é compactada)")
check(pres([user(NOW - 12 * H, "agora faz assim", origin={"kind": "remote-control"}), user(NOW - 9 * H, "oi")])[0] == "ociosa", "R4b a dúvida MAIS ANTIGA (12 h) que a última fala comprovada (9 h) não muda nada")
for kind in ("task-notification", "peer"):
    check(wc.fala(com_origin(fila, kind)) is False and wc.fala(com_origin(user, kind)) is False, f"R5 origin.kind {kind!r} segue sendo máquina declarada (False) nos dois caminhos")
check(wc.fala(com_origin(fila, "human")) is True and wc.fala(com_origin(user, "human")) is True, "R5b origin.kind 'human' segue sendo fala")


def so_blocos(blocos, t=NOW - 0.3 * H, **extra):
    r = {"type": "user", "timestamp": iso(t), "message": {"role": "user", "content": blocos}, "origin": {"kind": "human"}}
    r.update(extra)
    return r


IMG = {"type": "image", "source": {}}
check(wc.fala(so_blocos([IMG])) is True and pres([user(NOW - 48 * H, "oi"), so_blocos([IMG])])[0] == "conversa", "R6 registro user só com imagem (humano) = fala = conversa, como no queued_command")
check(wc.fala(so_blocos([{"type": "text", "text": "   "}, IMG])) is True, "R7 texto em branco + imagem = fala")
check(wc.fala(so_blocos([IMG], origin={"kind": "task-notification"})) is False and wc.fala(so_blocos([IMG], isMeta=True)) is False and wc.fala(so_blocos([IMG], isSidechain=True)) is False, "R8 imagem sozinha de máquina, meta ou sidechain NÃO é fala")
tool_img = so_blocos([{"type": "tool_result", "tool_use_id": "t9", "content": [IMG]}])
check(wc.fala(tool_img) is False and pres([user(NOW - 9 * H, "oi"), tool_img])[0] == "ociosa", "R9 imagem DENTRO de tool_result (print de uma ferramenta) NÃO é fala")
check(wc.fala(so_blocos([])) is False and wc.fala(so_blocos([{"type": "text", "text": ""}])) is False, "R10 lista vazia / texto vazio sem imagem = nada falado")
check(wc.fala(so_blocos([{"type": "text", "text": "[vigia ga-esorlre.14] Você está parado"}, IMG])) is False, "R11 imagem junto de texto de máquina segue sendo máquina")
# paridade: o MESMO conteúdo vale igual como registro `user` e como attachment/queued_command (a classe do achado, não só o exemplo)
for blocos in ([IMG], [{"type": "text", "text": "olha"}, IMG], [{"type": "text", "text": ""}, IMG], [], [{"type": "text", "text": ""}], [{"type": "text", "text": "[nudge] x"}, IMG], [{"type": "text", "text": "oi"}]):
    check(wc.fala(so_blocos(blocos)) == wc.fala(fila(NOW - 0.3 * H, blocos)), f"R12 paridade user × queued_command para {[b.get('type') for b in blocos]} {[b.get('text') for b in blocos if b.get('text')]}")

print("=== C: o ciclo (nightly-session-compact.py real, gc/ps falsos) ===")
SESS = "crew-fake"
SID = "11111111-2222-3333-4444-555555555555"
TR = HOME / ".claude" / "projects" / "proj" / f"{SID}.jsonl"
REG = HOME / ".claude" / "sessions" / f"{os.getpid()}.json"


class IO:
    """gc/ps/tmux falsos; `now` é o relógio de verdade para o mtime do transcript bater."""

    def __init__(self, pane="algo\n❯ \n"):
        self.calls, self.pane = [], pane

    now = staticmethod(time.time)
    sleep = staticmethod(lambda *_: None)

    def run(self, argv, timeout):
        self.calls.append(argv)
        if argv[0] == "ps":
            return 0, "claude"
        if "peek" in argv:
            return 0, self.pane
        if "nudge" in argv:
            return 0, json.dumps({"ok": True, "outcome": "delivered"})
        return 0, ""

    def nudges(self):
        return [c for c in self.calls if "nudge" in c and "/compact" in c]


def monta(registros, registro=True):
    for p in (TR.parent, REG.parent):
        p.mkdir(parents=True, exist_ok=True)
    TR.write_text("".join(json.dumps(r) + "\n" for r in registros))
    os.utime(TR, (NOW - 1 * H, NOW - 1 * H))
    if registro:
        REG.write_text(json.dumps({"sessionId": SID, "pid": os.getpid(), "kind": "interactive", "tmux": SESS + ":0.0", "cwd": str(TMP), "status": "idle",
                                   "statusUpdatedAt": int((NOW - 1 * H) * 1000), "startedAt": int((NOW - 8 * H) * 1000)}))
    elif REG.exists():
        REG.unlink()


def base(humano_h=5, tokens=300000):
    return [boundary(NOW - 30 * H), user(NOW - humano_h * H, "faz o item 1"), assistant(NOW - (humano_h - 0.1) * H, tokens), turno(NOW - (humano_h - 0.1) * H)]


def ciclo(st=None, io=None, sess=SESS, dry=False, agora=None):
    st = {} if st is None else st
    io = io or IO()
    r = wc.ciclo(sess, st, agora or time.time(), dry=dry, io=io)
    return r, st, io


monta(base(humano_h=0.5))
r, st, io = ciclo()
check(r == "seguir" and not io.nudges(), "C1 conversa (fala humana há 30 min): a ordem segue, NENHUM /compact")

monta(base(humano_h=5))
r, st, io = ciclo()
check(r == "esperar" and len(io.nudges()) == 1, "C2 ociosa há 5 h, 300k tokens, parada: UM /compact e «esperar»")
check(isinstance(st.get("wc", {}).get("pendente"), dict) and st["wc"]["pendente"]["offset"] == TR.stat().st_size, "C2b o estado guarda o ponto de partida (offset = tamanho do transcript no envio)")

r2, _, io2 = ciclo(st=st)
check(r2 == "esperar" and not io2.nudges(), "C3 sem compact_boundary dentro do prazo: continua «esperar», sem 2º /compact")

with open(TR, "a") as fh:
    fh.write(json.dumps(boundary(time.time(), 300000, 25000)) + "\n")
r3, _, io3 = ciclo(st=st)
check(r3 == "seguir" and st["wc"].get("feita") and "pendente" not in st["wc"] and not io3.nudges(), "C4 compact_boundary depois do envio: «seguir», registrada, sem novo /compact")
rec = [json.loads(x) for x in (CITY / ".gc/logs/w.jsonl").read_text().splitlines()]
check(rec and rec[-1]["result"] == "compactada" and rec[-1]["tokens_after"] == 25000 and rec[-1]["tokens_before"] == 300000, "C4b o .jsonl registra preTokens/postTokens")
r3b, _, io3b = ciclo(st=st)
check(r3b == "seguir" and not io3b.nudges(), "C4c depois de compactada não compacta de novo no mesmo episódio")

monta(base(humano_h=5))
with open(TR, "a") as fh:
    pass
st = {}
r, st, io = ciclo(st=st)
t_env = st["wc"]["pendente"]["enviado"]
r4, _, io4 = ciclo(st=st, agora=t_env + wc.CONFIRM_S + 1)
check(r4 == "seguir" and st["wc"].get("tent") == 1 and "pendente" not in st["wc"], "C5 sem prova no prazo: «seguir» (a ordem não fica refém), tentativa 1/2 contada")
r5, _, io5 = ciclo(st=st)
check(r5 == "esperar" and len(io5.nudges()) == 1, "C5b a 2ª tentativa envia de novo")
t_env = st["wc"]["pendente"]["enviado"]
ciclo(st=st, agora=t_env + wc.CONFIRM_S + 1)
r6, _, io6 = ciclo(st=st)
check(r6 == "seguir" and st["wc"].get("tent") == 2 and not io6.nudges(), "C5c teto de 2 tentativas: nada mais é enviado")

monta(base(humano_h=5, tokens=50000))
r, st, io = ciclo()
check(r == "seguir" and not io.nudges() and "pendente" not in st.get("wc", {}), "C6 contexto pequeno (50k < 250k): nenhum /compact")

monta(base(humano_h=5))
r, st, io = ciclo(sess="gastown.mayor")
check(r == "seguir" and not io.nudges(), "C7 o Mayor fica fora")

r, st, io = ciclo(dry=True)
check(r == "seguir" and not io.nudges(), "C8 dry-run: decide e não digita")

os.environ["WAKECMP_ENABLED"] = "0"
r, st, io = ciclo()
del os.environ["WAKECMP_ENABLED"]
check(r == "seguir" and not io.nudges(), "C9 interruptor WAKECMP_ENABLED=0: nenhum /compact")

monta(base(humano_h=5), registro=False)
r, st, io = ciclo()
check(r == "seguir" and not io.nudges(), "C10 sem registro do processo claude: não sei, nenhum /compact")

monta(base(humano_h=5))
r, st, io = ciclo(io=IO(pane="algo\n❯ rascunho do Athos\n"))
check(r == "seguir" and not io.nudges(), "C11 pane com texto na caixa de entrada (rascunho humano): nenhum /compact")

# boundary ANTIGO (antes do envio) não prova nada: o transcript de base() já tem um boundary de 30 h atrás
monta(base(humano_h=5))
st = {}
ciclo(st=st)
r, _, _ = ciclo(st=st)
check(r == "esperar", "C12 o boundary antigo do transcript não confirma a compactação nova")

# C13-C15: a leitura da prova (crew-wake-compact.py, _novos_desde/confirmar) com o transcript CORROMPIDO ou ilegível — o estado inerte é «sem boundary» (nunca «compactada»)
monta(base(humano_h=5))
st = {}
ciclo(st=st)
with open(TR, "a") as fh:
    fh.write("{isto não é json\n" + '{"type": "system", "subtype": "compact_bou' + "\n" + "\x00\x01lixo binário\n")
t_env = st["wc"]["pendente"]["enviado"]
r13, _, io13 = ciclo(st=st, agora=t_env + 60)
check(r13 == "esperar" and not io13.nudges() and "pendente" in st["wc"] and not st["wc"].get("feita"),
      "C13 JSON corrompido/truncado depois do envio: NÃO conta como compactada; continua «esperar» sem 2º /compact")
r13b, _, _ = ciclo(st=st, agora=t_env + wc.CONFIRM_S + 1)
rec = [json.loads(x) for x in (CITY / ".gc/logs/w.jsonl").read_text().splitlines()]
check(r13b == "seguir" and st["wc"].get("tent") == 1 and rec[-1]["result"] == "sem-prova", "C13b corrompido até o prazo: «seguir» com resultado «sem-prova», tentativa contada")

monta(base(humano_h=5))
st = {}
ciclo(st=st)
with open(TR, "a") as fh:
    fh.write("{isto não é json\n" + json.dumps(boundary(time.time(), 300000, 22000)) + "\n")
r14, _, _ = ciclo(st=st)
check(r14 == "seguir" and st["wc"].get("feita"), "C14 uma linha corrompida NÃO esconde o compact_boundary válido que vem depois dela")

monta(base(humano_h=5))
st = {}
ciclo(st=st)
t_env = st["wc"]["pendente"]["enviado"]
TR.unlink()
r15, _, io15 = ciclo(st=st, agora=t_env + 60)
check(r15 == "esperar" and not io15.nudges() and not st["wc"].get("feita"), "C15 transcript sumiu (ilegível) dentro do prazo: não é «compactada», segue «esperar»")
r15b, _, _ = ciclo(st=st, agora=t_env + wc.CONFIRM_S + 1)
rec = [json.loads(x) for x in (CITY / ".gc/logs/w.jsonl").read_text().splitlines()]
check(r15b == "seguir" and rec[-1]["result"] == "sem-prova" and "ilegível" in str(rec[-1]), "C15b ilegível até o prazo: «seguir», «sem-prova» e o motivo diz «transcript ilegível»")

# C16: o furo do gate 1 de ponta a ponta — o Athos escreveu com a crew no meio de um turno (queued_command) há 18 min; a ÚLTIMA fala em `user` é de 5 h
monta(base(humano_h=5) + [fila(NOW - 0.3 * H, "agora faz assim")])
r, st, io = ciclo()
check(r == "seguir" and not io.nudges() and "pendente" not in st.get("wc", {}), "C16 crew em conversa por queued_command (a última fala `user` é de 5 h): NENHUM /compact")
monta(base(humano_h=5) + [fila(NOW - 0.3 * H, "<task-notification> <task-id>x</task-id>", origin={"kind": "task-notification"})])
r, st, io = ciclo()
check(r == "esperar" and len(io.nudges()) == 1, "C16b queued_command de task-notification não é conversa: a crew parada há 5 h compacta")

# C17: dry-run (crew-idle-wake --dry-run) lê o desfecho mas NÃO grava no .jsonl (a passada real o gravaria de novo)
monta(base(humano_h=5))
st = {}
ciclo(st=st)
with open(TR, "a") as fh:
    fh.write(json.dumps(boundary(time.time(), 300000, 24000)) + "\n")
antes = (CITY / ".gc/logs/w.jsonl").read_text()
r, _, _ = ciclo(st=copy.deepcopy(st), dry=True)
check(r == "seguir" and (CITY / ".gc/logs/w.jsonl").read_text() == antes, "C17 dry-run sobre um /compact pendente já provado: «seguir» e o .jsonl NÃO ganha linha")
r, _, _ = ciclo(st=st)
depois = (CITY / ".gc/logs/w.jsonl").read_text()
check(r == "seguir" and depois.count("\n") == antes.count("\n") + 1, "C17b a passada real grava o desfecho UMA vez")
monta(base(humano_h=5))
st = {}
ciclo(st=st)
t_env = st["wc"]["pendente"]["enviado"]
antes = (CITY / ".gc/logs/w.jsonl").read_text()
r, _, _ = ciclo(st=copy.deepcopy(st), dry=True, agora=t_env + wc.CONFIRM_S + 1)
check(r == "seguir" and (CITY / ".gc/logs/w.jsonl").read_text() == antes, "C17c dry-run sobre um pendente sem prova no prazo também não grava")

# C18: `gc session nudge` com rc != 0 = nada foi digitado: a ordem de retomada NÃO espera 15 min por um boundary que não virá
class IOFalha(IO):
    def run(self, argv, timeout):
        if "nudge" in argv:
            self.calls.append(argv)
            return 1, ""
        return super().run(argv, timeout)


class IOIlegivel(IO):
    def run(self, argv, timeout):
        if "nudge" in argv:
            self.calls.append(argv)
            return 0, "isto não é json"
        return super().run(argv, timeout)


monta(base(humano_h=5))
r, st, io = ciclo(io=IOFalha())
rec = [json.loads(x) for x in (CITY / ".gc/logs/w.jsonl").read_text().splitlines()]
check(r == "seguir" and "pendente" not in st["wc"] and st["wc"].get("tent") == 1 and rec[-1]["result"] == "failed" and len(io.nudges()) == 1,
      "C18 nudge com rc≠0: «seguir» na hora, tentativa contada, desfecho «failed» no .jsonl")
r, st, io = ciclo(st=st, io=IOFalha())
r, st, io = ciclo(st=st, io=IOFalha())
check(r == "seguir" and st["wc"].get("tent") == 2 and not io.nudges(), "C18b o teto de 2 tentativas vale também para nudge que falha")
monta(base(humano_h=5))
r, st, io = ciclo(io=IOIlegivel())
check(r == "esperar" and isinstance(st["wc"].get("pendente"), dict), "C19 nudge com resposta ilegível (rc 0): pode ter sido digitado, continua «esperar» pela prova")

print("=== I: a integração no crew-idle-wake ===")
ciw = carregar("ciw", "crew-idle-wake.py")
ciw.time.sleep = lambda *_: None
(CITY / "agents" / "oracle-wa").mkdir(parents=True, exist_ok=True)
(CITY / "agents" / "oracle-wa" / "agent.toml").write_text('work_dir = "/x/whatsapp_automation/crew/oracle"\nmax_active_sessions = 1\n')
OCIOSA = "⏺ ok\n\n───────\n❯ \n───────\n  [Opus 5.5] ctx: 9%\n  ⏵⏵ bypass permissions on\n"
SESS2 = "oracle-wa-gawispgux5v0"
BEAD = {"id": "wa-uyrplx", "assignee": "oracle-wa", "status": "in_progress", "priority": 0, "labels": ["exec:auto"], "updated_at": "2026-12-18T10:00:00Z", "metadata": {}}


class Runner:
    def __init__(self):
        self.enviados = []

    def __call__(self, cmd, timeout=30):
        if cmd[0] == "tmux":
            sub = cmd[3]
            if sub == "ls":
                return 0, SESS2, ""
            if sub == "capture-pane":
                return 0, OCIOSA, ""
            if sub == "send-keys":
                self.enviados.append(cmd[-1])
                return 0, "", ""
        if cmd[0] == "bd":
            status = cmd[cmd.index("--status") + 1] if "--status" in cmd else ""
            return 0, json.dumps([BEAD] if BEAD["status"] == status else []), ""
        raise AssertionError(cmd)


class FakeWC:
    def __init__(self, acao):
        self.acao, self.chamadas = acao, []

    def ciclo(self, sess, st, agora, dry=False):
        self.chamadas.append(sess)
        st["wc"] = {"x": 1}
        return self.acao


def duas_passadas(modulo):
    for f in (TMP / "st").glob("*.json"):
        f.unlink()
    ciw._WC_CACHE["mod"] = modulo
    r = Runner()
    ciw.passada(run=r, agora=1000)
    ciw.passada(run=r, agora=1000 + 601)
    return r, len([t for t in r.enviados if t != "Enter"])


fake = FakeWC("esperar")
r, ordens = duas_passadas(fake)
check(ordens == 0 and fake.chamadas == [SESS2], "I1 «esperar»: a ordem de retomada NÃO sai")
st = json.loads((TMP / "st" / f"{SESS2}.json").read_text())
check(st.get("tentativas", 0) == 0 and st.get("wc") == {"x": 1}, "I1b «esperar» não conta tentativa e o estado wc é gravado")
fake = FakeWC("seguir")
r, ordens = duas_passadas(fake)
check(ordens == 1 and fake.chamadas == [SESS2], "I2 «seguir»: a ordem sai, e o ciclo foi consultado antes (1ª ordem do episódio)")
r, ordens = duas_passadas(None)
check(ordens == 1, "I3 módulo de compactação ausente: a ordem de retomada sai como sempre")
fake = FakeWC("seguir")
ciw._WC_CACHE["mod"] = fake
for f in (TMP / "st").glob("*.json"):
    f.unlink()
r = Runner()
for t in (1000, 1601, 2202, 2803):
    ciw.passada(run=r, agora=t)
check(len(fake.chamadas) == 1, "I4 o ciclo só é consultado na 1ª ordem do episódio (tentativas == 0), não nas seguintes")

print(f"\n{ok} ok, {bad} FAIL")
sys.exit(0 if bad == 0 else 1)
