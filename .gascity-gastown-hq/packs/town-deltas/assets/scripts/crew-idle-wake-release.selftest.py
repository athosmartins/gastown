#!/usr/bin/env python3
"""Selftest da soltura de bead P0/P1 e da espera declarada do crew-idle-wake (ga-tnd1fg2). O que reproduz o defeito está em crew-idle-wake-open-p01.selftest.py (travado).

## Contents
- O que prova · Uso

O que prova (runner falso: sem tmux, sem bd, sem relógio; o bd falso guarda o estado das beads e o reclaim falso só muda a bead quando o modo diz):
  A  aceite: bead open P0 de crew ociosa → ordem; 2 ordens sem efeito + 1 h ociosa → a NOTA de contexto é chamada, DEPOIS o reclaim UMA vez, a bead é relida (open, sem dono), o comentário
     «saiu do crew X por ociosidade» é gravado; P2 nunca solta; espera declarada vigente nunca recebe ordem (vencida, sem motivo ou ilegível: volta a receber); aguarda/next-action: não recebe.
  S  três estados: nota que não gravou (rc 3/4/5/sem resposta) → nada solta; reclaim que não tirou a bead da crew → «não solta» e mail uma vez na 2ª falha; bd/tmux/tela/store ilegível → nada solta;
     uma soltura por passada; --dry-run não toca em nada; comentário que falha não desfaz a soltura.

Uso: python3 crew-idle-wake-release.selftest.py   (exit 0 = passou)
"""
import importlib.util
import json
import os
import re
import sys
import tempfile
import time
from pathlib import Path

AQUI = Path(__file__).resolve().parent
TMP = Path(tempfile.mkdtemp())
os.environ.update(CREW_IDLE_WAKE_STATE=str(TMP / "st"), CREW_IDLE_WAKE_LOG=str(TMP / "log"),
                  CREW_IDLE_WAKE_STORES=str(TMP), CREW_IDLE_WAKE_IDLE_SEC="600", GC_CITY_PATH=str(TMP),
                  CREW_IDLE_WAKE_NOTE_SCRIPT="/x/crew-context-note.py", CREW_IDLE_WAKE_RECLAIM_SCRIPT="/x/pilot-manual-reclaim.sh")
spec = importlib.util.spec_from_file_location("ciw", os.environ.get("CIW_MODULE") or AQUI / "crew-idle-wake.py")
ciw = importlib.util.module_from_spec(spec)
spec.loader.exec_module(ciw)
ciw.time.sleep = lambda *_: None
(TMP / "agents" / "oracle-wa").mkdir(parents=True)
(TMP / "agents" / "oracle-wa" / "agent.toml").write_text('work_dir = "/x/whatsapp_automation/crew/oracle"\nmax_active_sessions = 1\n')
(TMP / "agents" / "peter-wa").mkdir(parents=True)
(TMP / "agents" / "peter-wa" / "agent.toml").write_text('work_dir = "/x/whatsapp_automation/crew/peter"\nmax_active_sessions = 1\n')

OCUPADA = "✳ Twisting… (5m)\n───────\n❯ \n───────\n  ⏵⏵ bypass permissions on · esc to interrupt\n"
PERGUNTA = "☐ Reboot hoje\n❯ 1. Reboot + eu acordo\n  2. Segurar\nEnter to select · ↑/↓ to navigate · Esc to cancel\n"
OCIOSA = "⏺ Combinado, deixei essa pergunta de lado.\n\n───────\n❯ \n───────\n  [Opus 5.5] ctx: 9%\n  ⏵⏵ bypass permissions on\n"
SESS = "oracle-wa-gawispgux5v0"
SESS2 = "peter-wa-gawisp0abc123"
PASSO = 601
T0 = int(time.time())   # relógio de verdade: «2020» é passado e «2099» é futuro nas esperas declaradas
ok = 0
bad = 0


def check(cond, nome, extra=""):
    global ok, bad
    if cond:
        ok += 1
        print("  ok:", nome)
    else:
        bad += 1
        print("  BAD:", nome, extra)


class Runner:
    def __init__(self, beads, nota_rc=0, reclaim="solta", falha_abertas=False, falha_andamento=False, falha_show=False, tela_ok=True, falha_comment=False, sessoes=None):
        self.sessoes = sessoes or [SESS]
        self.tela = OCIOSA
        self.beads = {b["id"]: dict(b) for b in beads}
        self.nota_rc, self.reclaim_modo = nota_rc, reclaim
        self.falha_abertas, self.falha_andamento, self.falha_show, self.tela_ok, self.falha_comment = falha_abertas, falha_andamento, falha_show, tela_ok, falha_comment
        self.enviados, self.mails, self.chamadas, self.comentarios = [], [], [], []
        self.saida_abertas = self.saida_show = None   # texto cru que o bd devolve (rc 0) em vez do JSON: vazio, corrompido, que não é lista

    def ordens(self):
        return [t for t in self.enviados if t != "Enter"]

    def __call__(self, cmd, timeout=30):
        if cmd[0] == "tmux":
            sub = cmd[3]
            if sub == "ls":
                return 0, "\n".join(self.sessoes), ""
            if sub == "capture-pane":
                return (0, self.tela, "") if self.tela_ok else (1, "", "no pane")
            if sub == "send-keys":
                self.enviados.append(cmd[-1])
                return 0, "", ""
        if cmd[0] == "bd":
            sub = cmd[3]
            if sub == "list":
                status = cmd[cmd.index("--status") + 1]
                if (status == "open" and self.falha_abertas) or (status == "in_progress" and self.falha_andamento):
                    return 1, "", "dolt down"
                if status == "open" and self.saida_abertas is not None:
                    return 0, self.saida_abertas, ""
                return 0, json.dumps([b for b in self.beads.values() if b.get("status") == status]), ""
            if sub == "show":
                if self.falha_show:
                    return 1, "", "dolt down"
                if self.saida_show is not None:
                    return 0, self.saida_show, ""
                return 0, json.dumps([self.beads[cmd[4]]]), ""
            if sub == "update":
                bid = cmd[4]
                self.chamadas.append(("update", bid, cmd[5:]))
                alvo = cmd[cmd.index("--if-assignee") + 1]
                if self.beads[bid].get("assignee") == alvo:
                    self.beads[bid]["assignee"] = None
                    return 0, "", ""
                return 13, "", "assignee mismatch"
            if sub == "comment":
                if self.falha_comment:
                    return 1, "", "dolt down"
                self.comentarios.append((cmd[4], cmd[5]))
                return 0, "", ""
        if len(cmd) > 1 and str(cmd[1]).endswith("crew-context-note.py"):
            self.chamadas.append(("nota", cmd[2], cmd[3]))
            return self.nota_rc, "{}", ""
        if cmd[0] == "bash" and str(cmd[1]).endswith("pilot-manual-reclaim.sh"):
            self.chamadas.append(("reclaim", cmd[2]))
            if self.reclaim_modo == "solta":
                self.beads[cmd[2]].update(status="open", assignee=None)
            return 0, "", ""
        if cmd[:3] == ["gc", "mail", "send"]:
            self.mails.append(cmd[cmd.index("-s") + 1])
            return 0, "", ""
        raise AssertionError(cmd)

    def nomes(self):
        return [c[0] for c in self.chamadas]


def limpa():
    for f in (TMP / "st").glob("*.json"):
        f.unlink()


def correr(r, ate_seg=4 * 3600, dry=False):
    """passadas a cada PASSO s (a tela é sempre igual: a ociosidade conta desde a 1ª) até `ate_seg` depois de T0"""
    limpa()
    k = 0
    while k * PASSO <= ate_seg:
        ciw.passada(dry=dry, run=r, agora=T0 + k * PASSO)
        k += 1
    return r


BASE = {"id": "wa-uyrplx", "assignee": "oracle-wa", "labels": ["exec:auto"], "updated_at": "2026-12-03T10:00:00Z", "metadata": {}, "priority": 0}
ABERTA = dict(BASE, status="open")
ANDAMENTO = dict(BASE, status="in_progress")

print("=== A1: open P0 de crew ociosa: ordens, depois nota → reclaim (1x) → dono tirado → comentário ===")
r = correr(Runner([ABERTA], reclaim="noop"))   # a bead open atribuída não tem lease: o reclaim canônico não tira o dono dela
check(len(r.ordens()) >= 2, "A1 a crew recebeu as ordens antes de soltar", str(len(r.ordens())))
check(r.nomes() == ["nota", "reclaim", "update"], "A1 a nota foi chamada ANTES, o reclaim UMA vez, e o dono da bead open foi tirado (update --if-assignee)", str(r.chamadas))
check(r.chamadas and r.chamadas[0][1:] == ("wa-uyrplx", SESS), "A1 a nota é pedida para a bead e a sessão certas")
check(r.beads["wa-uyrplx"]["assignee"] is None and r.beads["wa-uyrplx"]["status"] == "open", "A1 a bead terminou open e sem dono")
check(len(r.comentarios) == 1 and "saiu do crew oracle-wa-gawispgux5v0 por ociosidade" in r.comentarios[0][1], "A1 comentário «saiu do crew X por ociosidade»", str(r.comentarios))
check(("update", "wa-uyrplx", ["--assignee", "", "--if-assignee", "oracle-wa"]) in r.chamadas, "A1 o dono só sai se ainda é o que foi lido (--if-assignee)")

print("=== A2: in_progress P0: o reclaim canônico a solta (sem update de dono) ===")
r = correr(Runner([ANDAMENTO]))
check(r.nomes() == ["nota", "reclaim"], "A2 nota, depois reclaim UMA vez, nenhum update", str(r.chamadas))
check(len(r.comentarios) == 1, "A2 comentário gravado")

print("=== A3: P2 nunca solta ===")
r = correr(Runner([dict(ANDAMENTO, priority=2)]), ate_seg=6 * 3600)
check(r.chamadas == [] and r.comentarios == [], "A3 P2 em andamento: nem nota nem reclaim em 6 h")
check(len(r.ordens()) == 3, "A3 ...e a crew recebe as 3 ordens do teto de sempre", str(len(r.ordens())))
r = correr(Runner([dict(ANDAMENTO, priority=None)]), ate_seg=6 * 3600)
check(r.chamadas == [], "A3 prioridade ilegível não vira P0/P1: nada solto")

print("=== A4: antes de 1 h, ou com menos de 2 ordens, nada solta ===")
r = correr(Runner([ABERTA]), ate_seg=3500)
check(r.chamadas == [] and len(r.ordens()) == 3, "A4 aos 58 min: as ordens saíram e nada foi solto", str(r.chamadas))
ciw.RELEASE_AFTER_SEC = 0
r = Runner([ABERTA]); limpa()
ciw.passada(run=r, agora=T0); ciw.passada(run=r, agora=T0 + PASSO)      # 1ª ordem
check(len(r.ordens()) == 1 and r.chamadas == [], "A4 com 1 ordem só (RELEASE_AFTER_SEC=0) ainda não solta")
ciw.RELEASE_AFTER_SEC = 3600

print("=== A5: espera declarada nunca recebe ordem ===")
futuro = "2099-01-01T00:00:00Z"
r = correr(Runner([dict(ABERTA, metadata={"wait.until": futuro, "wait.reason": "gate do ga-zzz"})]))
check(r.ordens() == [] and r.chamadas == [], "A5 open P0 com espera vigente: nenhuma ordem, nada solto")
r = correr(Runner([dict(ANDAMENTO, metadata={"wait.until": "4070908800", "wait.reason": "epoch também vale"})]))
check(r.ordens() == [] and r.chamadas == [], "A5 in_progress com espera em epoch: nenhuma ordem")
r = correr(Runner([dict(ANDAMENTO, metadata={"wait.until": "2020-01-01T00:00:00Z", "wait.reason": "venceu"})]), ate_seg=1500)
check(len(r.ordens()) >= 1, "A5 espera VENCIDA: a ordem volta")
r = correr(Runner([dict(ANDAMENTO, metadata={"wait.until": futuro})]), ate_seg=1500)
check(len(r.ordens()) >= 1, "A5 wait.until sem wait.reason não é espera declarada: a ordem vale")
r = correr(Runner([dict(ANDAMENTO, metadata={"wait.until": "amanhã", "wait.reason": "x"})]), ate_seg=1500)
check(len(r.ordens()) >= 1, "A5 wait.until ilegível não vira escudo")

print("=== A6: bead que espera o Athos/outra pessoa não recebe ordem ===")
for lab in ("aguarda:athos", "next-action:athos", "needs-human", "story:needs-approval", "blocked-reason:decision"):
    r = correr(Runner([dict(ABERTA, labels=["exec:auto", lab])]), ate_seg=1500)
    check(r.ordens() == [] and r.chamadas == [], f"A6 {lab}: nenhuma ordem")
r = correr(Runner([dict(ABERTA, labels=[])]), ate_seg=1500)
check(r.ordens() == [], "A6 open P0 sem exec:auto não é do vigia")

print("=== S1: a nota não gravou → NADA solta (exit 3/4/5 ou sem resposta) ===")
for rc in (3, 4, 5, None, 2):
    r = correr(Runner([ABERTA], nota_rc=rc), ate_seg=3 * 3600)
    check("reclaim" not in r.nomes() and "update" not in r.nomes() and r.comentarios == [], f"S1 nota rc={rc}: sem reclaim, sem update, sem comentário", str(r.chamadas))
    check(r.beads["wa-uyrplx"]["assignee"] == "oracle-wa", f"S1 nota rc={rc}: a bead segue com a crew")
r = correr(Runner([ABERTA], nota_rc=3), ate_seg=3 * 3600)
check(r.nomes().count("nota") == ciw.RELEASE_FAILS_MAX, "S1 a soltura desiste depois de RELEASE_FAILS_MAX tentativas (não martela a nota)")
check(sum(1 for m in r.mails if "não consegui soltar" in m) == 1, "S1 e avisa o Mayor UMA vez", str(r.mails))

print("=== S2: o reclaim não tirou a bead da crew → «não solta», sem comentário de saída, mail na 2ª falha ===")
r = correr(Runner([ANDAMENTO], reclaim="noop"), ate_seg=3 * 3600)
check(r.comentarios == [] and r.beads["wa-uyrplx"]["status"] == "in_progress", "S2 in_progress com lease vivo: nada afirma que saiu")
check(sum(1 for m in r.mails if "não consegui soltar" in m) == 1, "S2 mail ao Mayor uma vez", str(r.mails))
check(r.nomes().count("reclaim") == ciw.RELEASE_FAILS_MAX, "S2 o reclaim não é martelado")

print("=== S3: não consegui reler a bead depois do reclaim → não sei, sem comentário ===")
r = Runner([ANDAMENTO], falha_show=True)
r = correr(r, ate_seg=3 * 3600)
check(r.comentarios == [], "S3 show que falha: nenhum «saiu do crew»")

print("=== S4: leitura que falha → nada solta ===")
r = correr(Runner([ABERTA], falha_andamento=True), ate_seg=3 * 3600)
check(r.chamadas == [], "S4 lista in_progress que falha (store ilegível): nem nota nem reclaim")
r = correr(Runner([ABERTA], falha_abertas=True), ate_seg=3 * 3600)
check(r.chamadas == [], "S4 lista open que falha (store ilegível): nem nota nem reclaim")
r = correr(Runner([ABERTA], tela_ok=False), ate_seg=3 * 3600)
check(r.chamadas == [] and r.ordens() == [], "S4 tela que não se lê: nem ordem, nem nota, nem reclaim")

print("=== S5: uma soltura por passada ===")
B2 = dict(ABERTA, id="wa-segunda")
r = correr(Runner([ABERTA, B2]), ate_seg=6 * PASSO)   # a passada em que a 1ª bead completa 1 h ociosa
check(r.nomes().count("reclaim") == 1, "S5 duas P0 da mesma crew na mesma passada: só UMA é solta", str(r.chamadas))
r = correr(Runner([ABERTA, B2]), ate_seg=8 * PASSO)
check(r.nomes().count("reclaim") == 2 and not any(b["assignee"] for b in r.beads.values()), "S5 ...e a segunda sai na passada seguinte")

print("=== S5b: duas crews ociosas, cada uma com uma P0: a soltura é UMA por passada no total (a nota leva minutos) ===")
P1 = dict(ABERTA, id="wa-do-oracle", assignee="oracle-wa")
P2 = dict(ABERTA, id="wa-do-peter", assignee="peter-wa")
r = correr(Runner([P1, P2], reclaim="noop", sessoes=[SESS, SESS2]), ate_seg=6 * PASSO)
check(r.nomes().count("reclaim") == 1, "S5b duas crews na mesma passada: só UMA soltura", str(r.chamadas))
r = correr(Runner([P1, P2], reclaim="noop", sessoes=[SESS, SESS2]), ate_seg=7 * PASSO)
check(r.nomes().count("reclaim") == 2, "S5b ...e a da outra crew sai na passada seguinte", str(r.chamadas))

print("=== S4b: com UM store ilegível nada é solto, mesmo a bead que está legível ===")
r = correr(Runner([ANDAMENTO], falha_abertas=True), ate_seg=3 * 3600)
check(r.chamadas == [] and r.comentarios == [], "S4b in_progress P0 legível + lista open que falha: nem nota nem reclaim", str(r.chamadas))

print("=== U1: pendente() sozinha ===")
check(not ciw.pendente(dict(ABERTA, priority=2), T0), "U1 open P2 não é pendente")
check(not ciw.pendente(dict(ABERTA, labels=[]), T0), "U1 open P0 sem exec:auto não é pendente")
check(not ciw.pendente(dict(ABERTA, priority=None), T0), "U1 open com prioridade ilegível não é pendente")
check(ciw.pendente(dict(ABERTA), T0), "U1 open P0 exec:auto é pendente")
check(ciw.pendente(dict(ANDAMENTO, priority=2), T0), "U1 in_progress P2 continua pendente (como sempre)")

print("=== I: o relógio da soltura é de OCIOSIDADE (gate da ga-tnd1fg2: 3 h de trabalho não são «ociosa»; o teste anterior só tinha UMA tela ociosa constante) ===")


def sequencia(r, telas):
    """uma passada por tela, a cada PASSO s; devolve quantas chamadas (nota/reclaim/update) existiam depois de cada passada"""
    limpa()
    out = []
    for k, tela in enumerate(telas):
        r.tela = tela
        ciw.passada(run=r, agora=T0 + k * PASSO)
        out.append(len(r.chamadas))
    return out


# I1: o caso do revisor — ociosa 20 min (2 ordens), TRABALHA 3 h, volta a ficar ociosa: não solta aos 20 min de ociosidade nova; solta só com 1 h ociosa ACUMULADA desde que voltou
r = Runner([ABERTA], reclaim="noop")
n = sequencia(r, [OCIOSA] * 3 + [OCUPADA] * 18 + [OCIOSA] * 9)
volta = 3 + 18                                  # índice da 1ª passada ociosa depois do trabalho
check(n[volta - 1] == 0 and n[volta + 3] == 0, "I1 3 h de trabalho no meio: nenhuma soltura nos 20 min seguintes de ociosidade nova", str(n))
check(n[volta + 5] == 0 and n[volta + 7] >= 3, "I1 ...e a soltura vem só com 1 h de ociosidade ACUMULADA depois do trabalho", str(n))
check(len(r.comentarios) == 1 and "saiu do crew" in r.comentarios[0][1], "I1 saiu uma vez, com comentário")
m = re.search(r"ociosa há ~(\d+) min", r.comentarios[0][1])
check(m is not None and 59 <= int(m.group(1)) <= 70, "I1 o comentário diz a ociosidade ACUMULADA (~1 h), não as horas de parede", r.comentarios[0][1])

# I2: o trabalho CURTO logo depois de uma ordem (a resposta à ordem) não recomeça o episódio
r = Runner([ABERTA], reclaim="noop")
n = sequencia(r, [OCIOSA, OCIOSA, OCUPADA] + [OCIOSA] * 14)
check(n[-1] >= 3 and len(r.comentarios) == 1, "I2 uma rajada de trabalho logo depois da ordem não zera o episódio: a soltura acontece", str(n))
check(len(r.ordens()) <= 3, "I2 ...e sem reiniciar o ciclo de ordens", str(len(r.ordens())))

# I3: pergunta aberta (a vez é do Athos) por horas depois das ordens: nada solta
r = Runner([ABERTA], reclaim="noop")
n = sequencia(r, [OCIOSA] * 3 + [PERGUNTA] * 24)
check(n[-1] == 0, "I3 pergunta aberta por horas: a crew não está ociosa, nada solta", str(n))

# I4: tela que não se lê no meio não soma ociosidade (não sei ≠ ociosa)
r = Runner([ABERTA], reclaim="noop")
limpa()
for k in range(3):
    ciw.passada(run=r, agora=T0 + k * PASSO)
r.tela_ok = False
for k in range(3, 15):
    ciw.passada(run=r, agora=T0 + k * PASSO)
r.tela_ok = True
ciw.passada(run=r, agora=T0 + 15 * PASSO)
check(r.chamadas == [], "I4 passadas sem ler a tela não contam como ociosas (e o intervalo grande não vira 1 h)", str(r.chamadas))

# I5: intervalo gigante entre duas passadas (vigia parado) conta no máximo OCIOSO_PASSO_MAX_S
r = Runner([ABERTA], reclaim="noop")
limpa()
ciw.passada(run=r, agora=T0)
ciw.passada(run=r, agora=T0 + PASSO)
ciw.passada(run=r, agora=T0 + PASSO + 6 * 3600)         # 6 h sem passada: soma no máximo o teto
check(r.chamadas == [], "I5 6 h sem passada não viram 1 h de ociosidade", str(r.chamadas))

print("=== E: épico e prioridade ilegível ===")
r = correr(Runner([dict(ABERTA, issue_type="epic")]), ate_seg=1500)
check(r.ordens() == [], "E1 épico (issue_type) não recebe ordem")
r = correr(Runner([dict(ABERTA, title="EPIC: tudo")]), ate_seg=1500)
check(r.ordens() == [], "E1 título «EPIC:» não recebe ordem")
r = correr(Runner([dict(ABERTA, priority="alta")]), ate_seg=1500)
check(r.ordens() == [] and "prioridade ilegível" in (TMP / "log").read_text(), "E2 prioridade que não é inteiro: fora da conta, e DITO no log (não some em silêncio)")

print("=== S6: --dry-run não toca em nada; comentário que falha não desfaz ===")
r = correr(Runner([ABERTA]), dry=True)
check(r.chamadas == [] and r.comentarios == [] and r.beads["wa-uyrplx"]["assignee"] == "oracle-wa" and r.enviados == [], "S6 dry-run: nenhuma tecla, nenhuma nota, nenhum reclaim")
r = correr(Runner([ABERTA], falha_comment=True))
check(r.beads["wa-uyrplx"]["assignee"] is None and r.nomes().count("reclaim") == 1, "S6 comentário que falha: a bead continua solta e não é solta de novo")

print("=== S7: o bd responde rc 0 com lixo → «não sei», nunca «nenhuma bead» nem «soltou» ===")
for lixo in ("", "{lixo", '{"a": 1}'):
    r = Runner([ABERTA]); r.saida_abertas = lixo
    r = correr(r, ate_seg=3 * 3600)
    check(r.chamadas == [] and r.ordens() == [], f"S7 lista de beads abertas {lixo!r}: store ilegível, nenhuma ordem e nada solto")
for lixo in ("", "{lixo", "[]", "[1]"):
    r = Runner([ANDAMENTO], reclaim="solta"); r.saida_show = lixo
    r = correr(r, ate_seg=3 * 3600)
    check(r.comentarios == [] and r.nomes().count("reclaim") <= ciw.RELEASE_FAILS_MAX, f"S7 bd show {lixo!r} depois do reclaim: sem comentário de saída, sem martelar o reclaim", str(r.chamadas))

print(f"\n{ok} ok, {bad} FAIL")
sys.exit(0 if bad == 0 else 1)
