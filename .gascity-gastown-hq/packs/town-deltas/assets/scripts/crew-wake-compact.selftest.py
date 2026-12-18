#!/usr/bin/env python3
"""Selftest do crew-wake-compact.py (ga-nx5cqvk.3): crew parada >4 h sem conversa humana compacta ao acordar; crew em conversa fica intocada.

## Contents
- O que prova · Uso

O que prova (sem tmux, sem gc, sem relógio: HOME e cidade temporários, `gc`/`ps` falsos, o nightly-session-compact.py REAL por baixo):
  P1-P12  o leitor de presença: fala humana <4 h = conversa; ≥4 h = ociosa; mensagem de máquina (vigia, Mayor:, gate, task-notification, system-reminder, /compact, boot) NÃO conta como presença;
          resposta a AskUserQuestion conta; texto digitado desconhecido conta (erro seguro); sem fala humana só vale «ociosa» se a janela lida alcança ≥4 h; sem timestamp / no futuro = não ociosa.
  C1-C12  o ciclo: conversa → nenhum /compact; ociosa+grande+parada → UM /compact e «esperar»; sem prova → «esperar» até o prazo e depois «seguir» (tentativa contada, teto 2); com compact_boundary depois do envio
          → «seguir» e registro; boundary ANTIGO não vale; contexto pequeno, Mayor, dry-run, interruptor, registro ilegível e pane com rascunho → nenhum /compact.
  C13-C15 a leitura da prova com o transcript corrompido/truncado/sumido: nunca «compactada»; linha ruim não esconde o boundary válido seguinte; sem prova no prazo → «seguir» («sem-prova», motivo «transcript ilegível»).
  I1-I4   a integração no crew-idle-wake: «esperar» segura a ordem sem contar tentativa; «seguir» deixa sair; módulo ausente não segura a ordem; crew em conversa recebe a ordem normal.

Uso: python3 crew-wake-compact.selftest.py   (exit 0 = passou)
"""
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
