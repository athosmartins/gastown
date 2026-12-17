#!/usr/bin/env python3
"""Selftest da soltura de bead P0/P1 e da espera declarada do crew-idle-wake (ga-tnd1fg2). O que reproduz o defeito está em crew-idle-wake-open-p01.selftest.py (travado).

## Contents
- O que prova · Uso

O que prova (runner falso: sem tmux, sem bd, sem relógio; o bd falso guarda o estado das beads e o reclaim falso só muda a bead quando o modo diz):
  A  aceite: bead open P0 de crew ociosa → ordem; 2 ordens sem efeito + 1 h ociosa → a NOTA de contexto é chamada, DEPOIS o reclaim UMA vez, a bead é relida (open, sem dono), o comentário
     «saiu do crew X por ociosidade» é gravado; P2 nunca solta; espera declarada vigente nunca recebe ordem (vencida, sem motivo ou ilegível: volta a receber); aguarda/next-action: não recebe.
  S  três estados: nota que não gravou (rc 3/4/5/sem resposta) → nada solta; reclaim que não tirou a bead da crew → «não solta» e mail uma vez na 2ª falha; bd/tmux/tela/store ilegível → nada solta;
     uma soltura por passada; --dry-run não toca em nada; comentário que falha não desfaz a soltura.
  G  gate da ga-tnd1fg2 (tentativa 2): o rc do pilot-manual-reclaim.sh nunca é descartado e a releitura exige a ausência das marcas do Pilot — reclaim que solta a bead e sai 1 com marcas = «encalhada»
     (sem «Volta ao pool», mail na hora, segunda rodada que cura); reclaim que estoura o prazo; marcas com rc 0; rc 1 sem mudar nada; comentário que falha vai ao log; nota rc 5 não é repetida;
     `pilot:no-auto-dispatch` nunca é solta; P0 antes de P1; mail que falhou é repetido; releitura sem etiquetas = não sei.
  I  gate da ga-tnd1fg2 (tentativa 3, 2º gate): a camada de RÓTULO do veto. Os rótulos que o Pilot recusa e a guarda lê do pilot-dispatcher.sh (`_filter_candidates`) são um PISO — cada um tem de estar vetado aqui, mas a lista
     NÃO é a cadeia inteira do Pilot (a regra é a da seção L). Mais o park canônico (scripts/park_labels.py, carregado em tempo de execução): um teste por rótulo, open e in_progress; canônico que não carrega = nada
     é solto; as marcas do trabalho da própria crew nunca vetam.
  H  gate da ga-tnd1fg2 (tentativa 3): a lista de retenção é a do PILOT (um teste por rótulo, bead open E in_progress; e a guarda que compara com o texto do pilot-dispatcher.sh); o Mayor nunca é esvaziado; a bead é
     RELIDA depois da nota e antes do reclaim (mudou = «adiada», nada tocado, sem mail); retenção que aparece depois do reclaim = «retida»; «contexto NÃO extraído» dito no log e no comentário; depois de uma soltura
     a passada para (as beads lidas no começo estão defasadas).
  L  gate da ga-tnd1fg2 (ga-8347ueg): a soltura FALHA FECHADA — só solta o que reconhece como seguro (veta_bead). Um caso por item que o revisor reproduziu como liberável (🚨 na descrição, título DECISAO, «só o Athos
     decide», story:epic-split, depends-on:*, pilot:text-veto:*, metadata pilot.sling_for, issue_type decision) e por campo presente e ilegível/de tipo errado (`metadata` e `description` AUSENTES são «vazios» — o bd omite a chave —, seção LA: a bead limpa sem elas é solta); controle: a bead limpa P0/P1 task/bug/feature é solta;
     o log diz o motivo uma vez por bead; as marcas da própria crew e pilot:reclaim-count abaixo do teto não vetam.
  M  tela que não se leu (tmux sem resposta) grava ult_estado='desconhecida': o intervalo até a próxima observação ociosa não soma em ocioso_acum.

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


def como_o_bd(b):
    """a bead do jeito que o `bd list/show --json` a devolve: a chave `metadata` (objeto vazio) e a `description` (texto vazio) SOMEM — medido em 17/12: bd list --all --limit 400 → 28/400 sem
    `metadata`, 1/400 sem `description`; bd show igual (gate ga-q0mwdbkb). `None` e outros valores ruins passam como estão (presente e ilegível ≠ ausente)."""
    return {k: v for k, v in b.items() if not ((k == "metadata" and v == {}) or (k == "description" and v == ""))}


class Runner:
    def __init__(self, beads, nota_rc=0, reclaim="solta", falha_abertas=False, falha_andamento=False, falha_show=False, tela_ok=True, falha_comment=False, sessoes=None, mail_falhas=0,
                 nota_stdout="{}", nota_efeito=None):
        self.sessoes = sessoes or [SESS]
        self.tela = OCIOSA
        self.beads = {b["id"]: dict(b) for b in beads}
        self.nota_rc, self.reclaim_modo = nota_rc, reclaim
        self.falha_abertas, self.falha_andamento, self.falha_show, self.tela_ok, self.falha_comment = falha_abertas, falha_andamento, falha_show, tela_ok, falha_comment
        self.enviados, self.mails, self.chamadas, self.comentarios = [], [], [], []
        self.saida_abertas = self.saida_show = None   # texto cru que o bd devolve (rc 0) em vez do JSON: vazio, corrompido, que não é lista
        self.mail_falhas, self.mail_tentativas, self.mail_tent = mail_falhas, 0, []
        self.nota_stdout, self.nota_efeito, self.envios_para = nota_stdout, nota_efeito, []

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
                self.envios_para.append(cmd[5])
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
                return 0, json.dumps([como_o_bd(b) for b in self.beads.values() if b.get("status") == status]), ""
            if sub == "show":
                if self.falha_show:
                    return 1, "", "dolt down"
                if self.saida_show is not None:
                    return 0, self.saida_show, ""
                return 0, json.dumps([como_o_bd(self.beads[cmd[4]])]), ""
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
            if self.nota_efeito:
                self.nota_efeito(self)         # a nota acorda a crew: ela pode mexer na bead ENQUANTO a nota é montada
            return self.nota_rc, self.nota_stdout, ""
        if cmd[0] == "bash" and str(cmd[1]).endswith("pilot-manual-reclaim.sh"):
            self.chamadas.append(("reclaim", cmd[2]))
            return self._reclaim(cmd[2])
        if cmd[:3] == ["gc", "mail", "send"]:
            self.mail_tentativas += 1
            self.mail_tent.append(cmd[cmd.index("-s") + 1])
            if self.mail_falhas > 0 and "não consegui soltar" in cmd[cmd.index("-s") + 1]:   # só o aviso da soltura falha (o «não reage» é outro mail)
                self.mail_falhas -= 1
                return 1, "", "mail: boom"
            self.mails.append(cmd[cmd.index("-s") + 1])
            return 0, "", ""
        raise AssertionError(cmd)

    def _reclaim(self, bid):
        """o pilot-manual-reclaim.sh falso. Modos: solta (rc 0, sem marcas) | noop (nada muda, rc 0) | solta-marcada-rc1 (solta a bead e sai 1 com as marcas, o wa-2txhl) |
        solta-marcada-rc1-cura (idem na 1ª rodada; a 2ª tira as marcas, rc 0) | solta-marcada-rc0 (solta, deixa as marcas, mente rc 0) | timeout-solta-marcada (solta, deixa marcas, não responde) |
        timeout-noop (não muda nada, não responde) | rc1-noop (não muda nada, sai 1) | solta-limpa-rc1 (solta, sem marcas, sai 1: o contador não confirmou)"""
        b, modo = self.beads[bid], self.reclaim_modo
        n = self.nomes().count("reclaim")
        marcas = {"labels": list(b.get("labels") or []) + ["pilot:dispatched", "story:in-flight"], "metadata": dict(b.get("metadata") or {}, **{"pilot.dispatched_at": "2026-12-05T10:00:00Z"})}
        limpa_ = {"labels": [l for l in (b.get("labels") or []) if l not in ("pilot:dispatched", "pilot:dispatching", "story:in-flight")],
                  "metadata": {k: v for k, v in (b.get("metadata") or {}).items() if k != "pilot.dispatched_at"}}
        if modo == "solta":
            b.update(status="open", assignee=None)
        elif modo == "solta-marcada-rc1":
            b.update(status="open", assignee=None, **marcas)
            return 1, "", "pilot-manual-reclaim: %s reclaimed (status=open) but could NOT confirm all Pilot claim markers cleared — still present: pilot:dispatched,story:in-flight." % bid
        elif modo == "solta-limpando-tudo":   # o reclaim de verdade: solta, tira as marcas e a metadata pilot.dispatched_at (o bd então omite a chave se era a única)
            b.update(status="open", assignee=None, **limpa_)
        elif modo == "solta-marcada-rc1-cura":
            if n == 1:
                b.update(status="open", assignee=None, **marcas)
                return 1, "", "still present: pilot:dispatched,story:in-flight"
            b.update(**limpa_)
        elif modo == "solta-marcada-rc0":
            b.update(status="open", assignee=None, **marcas)
        elif modo == "timeout-solta-marcada":
            b.update(status="open", assignee=None, **marcas)
            return None, "", ""
        elif modo == "timeout-noop":
            return None, "", ""
        elif modo == "rc1-noop":
            return 1, "", "pilot-manual-reclaim: boom"
        elif modo == "solta-limpando-marcas":
            b.update(labels=[l for l in (b.get("labels") or []) if l not in ("pilot:dispatched", "pilot:dispatching", "story:in-flight")])
        elif modo == "solta-com-retencao":
            b.update(status="open", assignee=None, labels=list(b.get("labels") or []) + ["gate:needs-human"])
        elif modo == "solta-limpa-rc1":
            b.update(status="open", assignee=None)
            return 1, "", "pilot-manual-reclaim: %s reclaimed but could NOT confirm pilot:reclaim-count:1 was set" % bid
        return 0, "", ""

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


# uma bead LIMPA, guardada com metadata {} — o Runner a serve pelo como_o_bd(): sem a chave `metadata` (o bd a omite quando vazia), igual ao bd de verdade (seção L)
BASE = {"id": "wa-uyrplx", "assignee": "oracle-wa", "labels": ["exec:auto"], "updated_at": "2026-12-03T10:00:00Z", "metadata": {}, "priority": 0,
        "issue_type": "task", "title": "Corrigir o cálculo do saldo na tela de pagamentos", "description": "O saldo soma a parcela duas vezes.\n\nAceite: o saldo da fixture 12 bate com o extrato."}
ABERTA = dict(BASE, status="open")
ANDAMENTO = dict(BASE, status="in_progress")

print("=== A1: open P0 de crew ociosa: ordens, depois nota → reclaim (1x) → dono tirado → comentário ===")
r = correr(Runner([ABERTA], reclaim="noop"))   # a bead open atribuída não tem lease: o reclaim canônico não tira o dono dela
check(len(r.ordens()) >= 2, "A1 a crew recebeu as ordens antes de soltar", str(len(r.ordens())))
check(r.nomes() == ["nota", "update"], "A1 a nota foi chamada ANTES e o dono da bead open foi tirado (update --if-assignee); SEM o script de reclaim (bead já open e sem marcas: ele só gastaria uma «greve» de pilot:reclaim-count)", str(r.chamadas))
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
check(r.nomes().count("nota") == 1, "S5 duas P0 da mesma crew na mesma passada: só UMA é solta", str(r.chamadas))
r = correr(Runner([ABERTA, B2]), ate_seg=8 * PASSO)
check(r.nomes().count("nota") == 2 and not any(b["assignee"] for b in r.beads.values()), "S5 ...e a segunda sai na passada seguinte")

print("=== S5b: duas crews ociosas, cada uma com uma P0: a soltura é UMA por passada no total (a nota leva minutos) ===")
P1 = dict(ABERTA, id="wa-do-oracle", assignee="oracle-wa")
P2 = dict(ABERTA, id="wa-do-peter", assignee="peter-wa")
r = correr(Runner([P1, P2], reclaim="noop", sessoes=[SESS, SESS2]), ate_seg=6 * PASSO)
check(r.nomes().count("nota") == 1, "S5b duas crews na mesma passada: só UMA soltura", str(r.chamadas))
r = correr(Runner([P1, P2], reclaim="noop", sessoes=[SESS, SESS2]), ate_seg=7 * PASSO)
check(r.nomes().count("nota") == 2, "S5b ...e a da outra crew sai na passada seguinte", str(r.chamadas))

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
check(n[volta + 5] == 0 and n[volta + 7] >= 2, "I1 ...e a soltura vem só com 1 h de ociosidade ACUMULADA depois do trabalho", str(n))
check(len(r.comentarios) == 1 and "saiu do crew" in r.comentarios[0][1], "I1 saiu uma vez, com comentário")
m = re.search(r"ociosa há ~(\d+) min", r.comentarios[0][1])
check(m is not None and 59 <= int(m.group(1)) <= 70, "I1 o comentário diz a ociosidade ACUMULADA (~1 h), não as horas de parede", r.comentarios[0][1])

# I2: o trabalho CURTO logo depois de uma ordem (a resposta à ordem) não recomeça o episódio
r = Runner([ABERTA], reclaim="noop")
n = sequencia(r, [OCIOSA, OCIOSA, OCUPADA] + [OCIOSA] * 14)
check(n[-1] >= 2 and len(r.comentarios) == 1, "I2 uma rajada de trabalho logo depois da ordem não zera o episódio: a soltura acontece", str(n))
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
check(r.beads["wa-uyrplx"]["assignee"] is None and r.nomes().count("nota") == 1, "S6 comentário que falha: a bead continua solta e não é solta de novo")

print("=== S7: o bd responde rc 0 com lixo → «não sei», nunca «nenhuma bead» nem «soltou» ===")
for lixo in ("", "{lixo", '{"a": 1}'):
    r = Runner([ABERTA]); r.saida_abertas = lixo
    r = correr(r, ate_seg=3 * 3600)
    check(r.chamadas == [] and r.ordens() == [], f"S7 lista de beads abertas {lixo!r}: store ilegível, nenhuma ordem e nada solto")
for lixo in ("", "{lixo", "[]", "[1]"):
    r = Runner([ANDAMENTO], reclaim="solta"); r.saida_show = lixo
    r = correr(r, ate_seg=3 * 3600)
    check(r.comentarios == [] and r.nomes().count("reclaim") <= ciw.RELEASE_FAILS_MAX, f"S7 bd show {lixo!r} depois do reclaim: sem comentário de saída, sem martelar o reclaim", str(r.chamadas))

print("=== G: gate da ga-tnd1fg2 (tentativa 2) — o rc do reclaim nunca é descartado e a releitura exige a ausência das marcas do Pilot ===")


def log_limpo():
    (TMP / "log").write_text("")


def log_texto():
    return (TMP / "log").read_text()


def avisos_de_soltura(r):
    return [m for m in r.mails if "não consegui soltar" in m]


# G1: o caso do revisor — o reclaim solta a bead e sai 1 «still present: pilot:dispatched,story:in-flight»
log_limpo()
r = correr(Runner([ANDAMENTO], reclaim="solta-marcada-rc1"), ate_seg=3 * 3600)
check(r.comentarios == [], "G1 reclaim que solta e sai 1 com marcas: NENHUM «saiu do crew / Volta ao pool» na bead", str(r.comentarios))
check("SOLTA ao pool" not in log_texto(), "G1 ...e o log não diz «SOLTA ao pool»")
check("encalhada" in log_texto() and "still present: pilot:dispatched,story:in-flight" in log_texto(), "G1 o log diz o que houve e traz o stderr do reclaim", log_texto()[-400:])
check(r.nomes().count("reclaim") == 2, "G1 uma segunda rodada do script (idempotente) e mais nada: não martela", str(r.nomes()))
check(len(avisos_de_soltura(r)) == 1, "G1 mail ao Mayor UMA vez, já na 1ª falha", str(r.mails))
b = r.beads["wa-uyrplx"]
check(b["status"] == "open" and not b["assignee"], "G1 (a bead de fato saiu da crew: é por isso que o mail pede a mão)")

# G2: a segunda rodada cura (falha transitória do bd): solta de verdade, com aviso no log e o comentário
log_limpo()
r = correr(Runner([ANDAMENTO], reclaim="solta-marcada-rc1-cura"), ate_seg=3 * 3600)
check(len(r.comentarios) == 1 and r.nomes().count("reclaim") == 2 and avisos_de_soltura(r) == [], "G2 a 2ª rodada tira as marcas: solta, comentário, nenhum mail", str(r.chamadas))
check("SOLTA ao pool" in log_texto() and "encalhada" not in log_texto(), "G2 o log diz SOLTA (o rc da rodada que confirmou é 0: nenhum aviso a carregar)")

# G3: marcas com rc 0 (script que mente ou versão antiga): a releitura decide
log_limpo()
r = correr(Runner([ANDAMENTO], reclaim="solta-marcada-rc0"), ate_seg=3 * 3600)
check(r.comentarios == [] and len(avisos_de_soltura(r)) == 1 and "encalhada" in log_texto(), "G3 rc 0 mas a bead leva as marcas do Pilot: encalhada, sem comentário, mail", str(r.mails))
# ...e cada marca sozinha basta (as 4 do script)
for marca_labels, marca_meta in ((["pilot:dispatched"], {}), (["pilot:dispatching"], {}), (["story:in-flight"], {}), ([], {"pilot.dispatched_at": "x"})):
    log_limpo()
    r = Runner([ANDAMENTO], reclaim="solta")
    def _reclaim(bid, r=r, ml=marca_labels, mm=marca_meta):
        r.beads[bid].update(status="open", assignee=None, labels=r.beads[bid]["labels"] + ml, metadata=dict(r.beads[bid]["metadata"], **mm))
        return 0, "", ""
    r._reclaim = _reclaim
    r = correr(r, ate_seg=3 * 3600)
    check(r.comentarios == [] and "encalhada" in log_texto(), f"G3 só {marca_labels or list(marca_meta)}: já basta para não ser «solta»", log_texto()[-200:])

# G4: o reclaim estoura o prazo (rc None) depois de soltar com marcas
log_limpo()
r = correr(Runner([ANDAMENTO], reclaim="timeout-solta-marcada"), ate_seg=3 * 3600)
check(r.comentarios == [] and "encalhada" in log_texto() and "não respondeu" in log_texto(), "G4 reclaim que estoura o prazo e deixa marcas: encalhada, o log diz «não respondeu»", log_texto()[-300:])
check(len(avisos_de_soltura(r)) == 1, "G4 mail ao Mayor uma vez")

# G5: reclaim que estoura o prazo sem mudar nada: «não sei», tenta de novo até o teto e avisa
log_limpo()
r = correr(Runner([ANDAMENTO], reclaim="timeout-noop"), ate_seg=3 * 3600)
check(r.comentarios == [] and "SOLTA ao pool" not in log_texto() and r.nomes().count("reclaim") == ciw.RELEASE_FAILS_MAX, "G5 timeout sem mudança: sem comentário, tenta até o teto e para", str(r.nomes()))
check(len(avisos_de_soltura(r)) == 1 and "nao-sei" in log_texto(), "G5 mail uma vez e o log chama de «nao-sei»")

# G6: reclaim sai 1 sem mudar nada: o rc e o stderr vão ao log
log_limpo()
r = correr(Runner([ANDAMENTO], reclaim="rc1-noop"), ate_seg=3 * 3600)
check(r.comentarios == [] and "pilot-manual-reclaim.sh saiu 1: pilot-manual-reclaim: boom" in log_texto(), "G6 rc 1 sem mudança: nada solto e o stderr está no log", log_texto()[-300:])

# G7: o reclaim sai 1 mas a releitura mostra a bead solta E sem marcas (só o contador não confirmou): vale, com aviso
log_limpo()
r = correr(Runner([ANDAMENTO], reclaim="solta-limpa-rc1"), ate_seg=3 * 3600)
check(len(r.comentarios) == 1 and "SOLTA ao pool" in log_texto() and "AVISO" in log_texto() and "saiu 1" in log_texto(), "G7 solta e sem marcas: vale, e o rc 1 do script fica dito no log", log_texto()[-300:])
check(avisos_de_soltura(r) == [], "G7 sem mail (a bead está visível ao Pilot)")

# G8: o comentário «saiu do crew» que falha vai ao log (a soltura vale)
log_limpo()
r = correr(Runner([ABERTA], falha_comment=True), ate_seg=3 * 3600)
check(r.beads["wa-uyrplx"]["assignee"] is None and "NÃO foi gravado" in log_texto(), "G8 comentário que falha: a soltura vale e a falha está no log", log_texto()[-300:])

# G9: nota com rc 5 («gravei, mas não sei se entrou») não é repetida às cegas
log_limpo()
r = correr(Runner([ABERTA], nota_rc=5), ate_seg=3 * 3600)
check(r.nomes().count("nota") == 1 and "reclaim" not in r.nomes(), "G9 nota rc=5: UMA chamada só, nenhum reclaim", str(r.nomes()))
check(len(avisos_de_soltura(r)) == 1 and "nota-incerta" in log_texto(), "G9 mail ao Mayor na hora")

# G10: pilot:no-auto-dispatch CONTA para a ordem e NUNCA é solta
r = correr(Runner([dict(ABERTA, labels=["exec:auto", "pilot:no-auto-dispatch"])]), ate_seg=3 * 3600)
check(len(r.ordens()) >= 2 and r.chamadas == [] and r.comentarios == [], "G10 no-auto-dispatch: a crew recebe as ordens, nada é solto", f"ordens={len(r.ordens())} chamadas={r.chamadas} comentarios={r.comentarios}")
check(not ciw.liberavel(dict(ABERTA, labels=["exec:auto", "pilot:no-auto-dispatch"])) and ciw.liberavel(ABERTA), "G10 liberavel() sozinha")

# G11: P0 antes de P1 mesmo com a P1 primeiro na ordem das listas (in_progress antes de open)
P1_ANDAMENTO = dict(ANDAMENTO, id="wa-p1", priority=1)
P0_ABERTA = dict(ABERTA, id="wa-p0", priority=0)
r = correr(Runner([P1_ANDAMENTO, P0_ABERTA], reclaim="noop"), ate_seg=3 * 3600)
primeira = next((c for c in r.chamadas if c[0] == "nota"), None)
check(primeira is not None and primeira[1] == "wa-p0", "G11 a primeira soltura é a P0, não a P1 que veio primeiro na lista", str(r.chamadas[:2]))

# G12: o mail que falhou é repetido nas passadas seguintes até sair (uma vez só quando sai)
log_limpo()
r = correr(Runner([ANDAMENTO], reclaim="noop", mail_falhas=2), ate_seg=3 * 3600)
check(len(avisos_de_soltura(r)) == 1 and sum("não consegui soltar" in a for a in r.mail_tent) == 3, "G12 mail que falha 2 vezes: tentado de novo e sai UMA vez (3 tentativas, 1 enviado)", f"mails={r.mails} tentativas={r.mail_tent}")
check("tento de novo na próxima passada" in log_texto(), "G12 e o log disse que tentaria de novo")

# G13: a releitura sem etiquetas não deixa afirmar que as marcas saíram
log_limpo()
r = Runner([ANDAMENTO], reclaim="solta")
r.saida_show = json.dumps([{"id": "wa-uyrplx", "status": "open", "assignee": None}])
r = correr(r, ate_seg=3 * 3600)
check(r.comentarios == [] and "SOLTA ao pool" not in log_texto() and ("etiquetas" in log_texto() or "depois da nota" in log_texto()), "G13 releitura sem etiquetas: não sei, sem comentário, sem SOLTA", log_texto()[-300:])
check("reclaim" not in r.nomes(), "G13 ...e o reclaim NÃO é chamado com as etiquetas ilegíveis (a releitura depois da nota é antes do reclaim)", str(r.nomes()))
check("nao-sei" in log_texto() and "ADIADA" not in log_texto(), "G13 ...e o log diz «nao-sei» (releitura ilegível), NÃO «ADIADA» (a bead mudou): são estados diferentes", log_texto()[-250:])

# G14: o texto «a bead segue com a crew» só sai quando é verdade (não no «não sei» nem no «encalhada»)
log_limpo()
r = correr(Runner([ANDAMENTO], reclaim="timeout-noop"), ate_seg=3 * 3600)
check("a bead segue com a crew" not in log_texto(), "G14 «nao-sei»: o log não afirma que a bead segue com a crew", log_texto()[-300:])
log_limpo()
r = correr(Runner([ANDAMENTO], reclaim="noop"), ate_seg=3 * 3600)
check("a bead segue com a crew" in log_texto(), "G14 «nao-solta» (lease vivo): continua dizendo que segue com a crew")

print("=== I: os rótulos do Pilot que o vigia conhece (um piso) + o park canônico (gate ga-v6va80l) ===")
PK = ciw.park_labels()
check(PK is not None, "I0 o park_labels.py canônico carregou neste ambiente de teste")

# I1: a guarda dos rótulos conhecidos, ANCORADA na cadeia de _filter_candidates (não só no bloco de _pilot_hold): lê o pilot-dispatcher.sh e confere que cada rótulo que ele recusa está vetado aqui. É um PISO: rótulo novo
# do Pilot que a guarda ainda não lê cai nas famílias não reconhecidas (seção L), e o que o vigia não entende não é solto
pt = (AQUI.parent / "pilot-dispatcher.sh").read_text(encoding="utf-8")
f0 = pt.find("_filter_candidates()")
c0 = pt.find('startswith("gate:needs-human")', f0)
c1 = pt.find(") | length) == 0", c0)
cadeia = pt[c0:c1] if f0 >= 0 and c0 > f0 and c1 > c0 else ""
lit_exatos = set(re.findall(r'\. == "([^"]+)"', cadeia))
lit_prefixos = set(re.findall(r'startswith\("([^"]+)"\)', cadeia))
quero = {"on-device", "pinned", "gt:message", "framework:engine", "story:awaiting-external-merge", "story:needs-device", "engine-window:pending", "pilot:no-auto-dispatch", "no-auto-dispatch", "story:needs-human", "story:needs-approval"}
check(quero <= lit_exatos and {"gate:needs-human", "needs-human", "pool:refused", "pilot:refused-reason:"} <= lit_prefixos,
      "I1 a guarda leu os rótulos de _filter_candidates (inclui on-device, pinned, gt:message, pool:refused, pilot:refused-reason:…)", f"{sorted(lit_exatos)} {sorted(lit_prefixos)}")
for rot in sorted(lit_exatos):
    check(bool(ciw.veta_soltura([rot])), f"I1 o rótulo «{rot}» que o Pilot recusa está vetado aqui")
for pre in sorted(lit_prefixos):
    check(bool(ciw.veta_soltura([pre + "x"])), f"I1 o prefixo «{pre}» do Pilot veta variantes")

# I2: o canônico inteiro (park_labels.py) veta; as marcas do voo próprio nunca
bases = sorted(set(PK.PARK_LABELS) | set(PK.GATE_PARK_LABELS) | {"story:done"}) if PK else []
check(len(bases) >= 20, "I2 o canônico tem uma lista grande (lido do park_labels.py, não copiado)", str(len(bases)))
for b in bases:
    if not ciw.veta_soltura([b]):
        check(False, f"I2 o rótulo canônico «{b}» veta a soltura")
check(all(ciw.veta_soltura([b]) for b in bases), "I2 todo rótulo do park canônico (PARK_LABELS + GATE_PARK_LABELS + story:done) veta a soltura")
check(ciw.veta_soltura(["story:in-flight", "pilot:dispatched", "pilot:dispatching", "exec:auto", "story:approved"]) == [], "I2 as marcas do trabalho da PRÓPRIA crew nunca vetam (o reclaim as tira)")
check(bool(ciw.veta_soltura(["pilot:reclaim-count:3"])) and not ciw.veta_soltura(["pilot:reclaim-count:1"]), "I2 o teto de reclaim (3) veta; abaixo do teto não")

# I3: um teste por rótulo, bead open E in_progress, nunca solta (as que a ordem de «retome» não adianta também não recebem ordem)
NAO_PENDENTES = ["pool:refused", "pool:refused:engine-rebuild-required", "pilot:refused-reason:oracle-named-executor", "story:needs-device", "on-device", "engine-window:pending", "framework:engine",
                 "story:awaiting-external-merge", "pinned", "gt:message", "story:blocked", "exec:manual", "ctx:thin", "story:refinement-in-progress", "pilot:held", "pilot:held-until:1999999999",
                 "blocked-on", "blocked-reason:capacity", "needs:rehome", "story:cancelled", "phone-proxy", "needs-label-review", "story:done", "next-action:athos", "waiting-on:alguem"]
PENDENTES_NAO_SOLTAS = ["pilot:no-auto-dispatch", "no-auto-dispatch", "gate:failed", "gate:needs-fix", "gate:needs-rebase", "pilot:reclaim-count:3"]
for rot in NAO_PENDENTES:
    for base in (ABERTA, ANDAMENTO):
        r = correr(Runner([dict(base, labels=["exec:auto", rot])]), ate_seg=4 * 3600)
        check(r.chamadas == [] and r.comentarios == [] and r.ordens() == [], f"I3 {rot} ({base['status']}): nenhuma soltura e nenhuma ordem (a bead está parada por outro motivo)", f"{len(r.ordens())} {r.chamadas}")
for rot in PENDENTES_NAO_SOLTAS:
    for base in (ABERTA, ANDAMENTO):
        r = correr(Runner([dict(base, labels=["exec:auto", rot])]), ate_seg=4 * 3600)
        check(r.chamadas == [] and r.comentarios == [], f"I3 {rot} ({base['status']}): conta como pendente, mas NUNCA é solta", str(r.chamadas))
        check(len(r.ordens()) >= 2, f"I3 {rot} ({base['status']}): a crew continua recebendo as ordens", str(len(r.ordens())))

# I4: o canônico que não carrega = «não sei» = nada é solto; as ordens seguem; uma linha no log
vel = (ciw.PARK_LABELS_PATH, dict(ciw._PARK_CACHE))
ciw.PARK_LABELS_PATH = Path("/nao/existe/park_labels.py")
ciw._PARK_CACHE.clear()
log_limpo()
r = correr(Runner([ABERTA]), ate_seg=4 * 3600)
check(r.chamadas == [] and r.comentarios == [] and len(r.ordens()) >= 2, "I4 park_labels.py ausente: nada é solto (nem nota, nem reclaim) e as ordens de sempre seguem", f"{r.chamadas} {len(r.ordens())}")
check("park_labels.py indisponível" in log_texto(), "I4 ...e o log diz que o canônico está indisponível", log_texto()[-250:])
ciw.PARK_LABELS_PATH = vel[0]
ciw._PARK_CACHE.clear()
ciw._PARK_CACHE.update(vel[1])
r = correr(Runner([ABERTA]), ate_seg=4 * 3600)
check(r.nomes().count("nota") == 1 and len(r.comentarios) == 1, "I4 com o canônico de volta a soltura funciona de novo (o controle)", str(r.chamadas))

print("=== H: gate da ga-tnd1fg2 (tentativa 3) — a lista de retenção é a do Pilot, o Mayor fica, a bead é relida depois da nota ===")
RETENCAO = ["gate:needs-human", "gate:needs-human:technical", "needs-human", "needs-human-decision", "needs-human-xyz", "story:needs-human", "story:needs-approval", "needs:engine-window"]
NAO_DESPACHAR = ["pilot:no-auto-dispatch", "no-auto-dispatch"]
for rot in RETENCAO:
    for base in (ABERTA, ANDAMENTO):
        r = correr(Runner([dict(base, labels=["exec:auto", rot])]), ate_seg=4 * 3600)
        check(r.chamadas == [] and r.comentarios == [] and r.ordens() == [], f"H1 {rot} ({base['status']}): retenção humana não é trabalho pendente e NUNCA é solta (nem nota, nem reclaim, nem ordem)", str(r.chamadas))
for rot in NAO_DESPACHAR:
    for base in (ABERTA, ANDAMENTO):
        r = correr(Runner([dict(base, labels=["exec:auto", rot])]), ate_seg=4 * 3600)
        check(len(r.ordens()) >= 2 and r.chamadas == [] and r.comentarios == [], f"H1 {rot} ({base['status']}): a crew recebe as ordens e a bead NUNCA é solta", f"ordens={len(r.ordens())} {r.chamadas}")
for rot in RETENCAO + NAO_DESPACHAR:
    check(not ciw.liberavel(dict(ABERTA, labels=["exec:auto", rot])), f"H1 liberavel() recusa {rot}")

# H2: todo rótulo que o Pilot trata como «não despache» (pilot-dispatcher.sh) está classificado aqui (um piso: a regra da soltura é a da seção L)
pilot_txt = (AQUI.parent / "pilot-dispatcher.sh").read_text(encoding="utf-8") if (AQUI.parent / "pilot-dispatcher.sh").exists() else ""
check(bool(pilot_txt), "H2 o pilot-dispatcher.sh está ao lado do vigia (a guarda das duas listas precisa dele)")
i0 = pilot_txt.find('. == "pilot:no-auto-dispatch"')
bloco = pilot_txt[i0 - 200:i0 + 1200] if i0 >= 0 else ""
exatos = re.findall(r'\. == "([^"]+)"', bloco)
prefixos = re.findall(r'startswith\("([^"]+)"\)', bloco)
excl = set(re.findall(r'--exclude-label "(needs:engine-window)"', pilot_txt))
check(len(exatos) >= 4 and len(prefixos) >= 2 and "needs:engine-window" in excl, "H2 a guarda leu a lista do Pilot (exatos, prefixos e needs:engine-window)", f"{exatos} {prefixos} {excl}")
for rot in exatos + sorted(excl):
    check(bool(ciw.veta_soltura([rot])), f"H2 o rótulo do Pilot «{rot}» está na lista de veto deste vigia")
for pre in prefixos:
    check(bool(ciw.veta_soltura([pre + ":variante"])), f"H2 o prefixo do Pilot «{pre}» vale aqui também")

# H3: o Mayor segue recebendo as ordens e NUNCA é esvaziado
MAYOR_SESS = "gastown__mayor"
r = correr(Runner([dict(ABERTA, assignee="mayor", id="wa-do-mayor")], sessoes=[MAYOR_SESS]), ate_seg=4 * 3600)
check(len(r.ordens()) >= 2 and r.chamadas == [] and r.comentarios == [], "H3 bead P0 do Mayor: recebe as ordens de sempre e NÃO é solta", f"ordens={len(r.ordens())} {r.chamadas}")


# H4: a nota acordou a crew e a bead mudou antes do reclaim: «adiada», nada tocado, sem mail, sem contar falha
def _espera(r):
    r.beads["wa-uyrplx"]["metadata"] = {"wait.until": "2099-01-01T00:00:00Z", "wait.reason": "gate do ga-zzz"}
def _next_action(r):
    r.beads["wa-uyrplx"]["labels"] = ["exec:auto", "next-action:athos"]
def _humano(r):
    r.beads["wa-uyrplx"]["labels"] = ["exec:auto", "gate:needs-human"]
def _outro_dono(r):
    r.beads["wa-uyrplx"]["assignee"] = "outra-crew"
def _fechou(r):
    r.beads["wa-uyrplx"]["status"] = "closed"
for nome, efeito in (("espera declarada", _espera), ("next-action", _next_action), ("retenção humana", _humano), ("outro dono", _outro_dono), ("status mudou", _fechou)):
    for base in (ABERTA, ANDAMENTO):
        log_limpo()
        r = correr(Runner([base], nota_efeito=efeito), ate_seg=4 * 3600)
        check(r.nomes().count("nota") == 1 and "reclaim" not in r.nomes() and "update" not in r.nomes() and r.comentarios == [], f"H4 {nome} ({base['status']}) durante a nota: UMA nota, nenhum reclaim, nenhum update, nenhum comentário", str(r.chamadas))
        check("ADIADA" in log_texto() and "SOLTA ao pool" not in log_texto() and avisos_de_soltura(r) == [], f"H4 {nome} ({base['status']}): o log diz ADIADA e não há mail nem «SOLTA»", log_texto()[-250:])

# H5: a retenção aparece DEPOIS do reclaim (a releitura de soltar() olha os rótulos de retenção, não só as marcas do Pilot)
log_limpo()
r = correr(Runner([ANDAMENTO], reclaim="solta-com-retencao"), ate_seg=4 * 3600)
check(r.comentarios == [] and "SOLTA ao pool" not in log_texto() and "retida" in log_texto() and len(avisos_de_soltura(r)) == 1, "H5 bead que sai da crew já com gate:needs-human: «retida», sem «Volta ao pool», mail ao Mayor uma vez", log_texto()[-300:])
check(r.nomes().count("reclaim") == 1, "H5 sem martelar o reclaim")

# H6: o rc 0 da nota inclui o caminho «nao-extraido»: o log e o comentário dizem a verdade
for stdout, quer, nao_quer in (('{"caminho":"nao-extraido","gravado":true}', "NÃO extraído", "gravada pela crew"), ('{"caminho":"crew","gravado":true}', "gravada pela crew", "NÃO extraído"),
                               ("lixo que não é JSON", "nota de contexto pedida (rc 0)", "NÃO extraído"), ("{}", "nota de contexto pedida (rc 0)", "NÃO extraído")):
    log_limpo()
    r = correr(Runner([ABERTA], nota_stdout=stdout), ate_seg=4 * 3600)
    coment = r.comentarios[0][1] if r.comentarios else ""
    check(quer in coment and nao_quer not in coment, f"H6 nota {stdout[:32]!r}: o comentário diz «{quer}»", coment[:200])
    check(quer in log_texto() or quer == "gravada pela crew" or quer == "nota de contexto pedida (rc 0)", f"H6 nota {stdout[:32]!r}: o log não afirma «gravada» quando o contexto não foi extraído")
check("gravada antes" not in log_texto(), "H6 o log não repete «nota de contexto gravada antes» (a frase prometia mais do que o rc 0 diz)")

# H7: depois de uma soltura a passada PARA: a crew seguinte não recebe ordem com a bead lida antes da nota (que levou minutos)
log_limpo()
limpa()
r = Runner([dict(ABERTA, id="wa-do-oracle", assignee="oracle-wa"), dict(ANDAMENTO, id="wa-do-peter", assignee="peter-wa", priority=2)], reclaim="noop", sessoes=[SESS, SESS2])
sig = ciw.assinatura(OCIOSA)
PROG = "2026-12-03T10:00:00Z"        # o updated_at das duas beads (o `prog` do episódio: igual = a bead não andou)
ciw.gravar_estado(SESS, {"prog": PROG, "parcial": False, "avisado": False, "sig": sig, "desde": T0 - 4000, "tentativas": 2, "ocioso_acum": 3700, "ult_obs": T0 - 120, "ult_estado": "ociosa", "ult_ordem": T0 - 3000})
ciw.gravar_estado(SESS2, {"prog": PROG, "parcial": False, "avisado": False, "sig": sig, "desde": T0 - 700, "tentativas": 0, "ocioso_acum": 0, "ult_obs": T0 - 120, "ult_estado": "ociosa"})
ciw.passada(run=r, agora=T0)
check("nota" in r.nomes() and SESS2 not in r.envios_para, "H7 a passada em que a nota foi pedida para a 1ª crew não manda ordem à 2ª (as leituras do começo estão defasadas)", f"{r.nomes()} {r.envios_para}")
ciw.passada(run=r, agora=T0 + PASSO)
check(SESS2 in r.envios_para, "H7 ...e a 2ª crew recebe a ordem na passada seguinte", str(r.envios_para))


print("=== J: o script de reclaim só quando faz falta (greve de pilot:reclaim-count) ===")
r = correr(Runner([dict(ABERTA, labels=["exec:auto", "pilot:dispatched"])], reclaim="solta-limpando-marcas"), ate_seg=4 * 3600)
check(r.nomes() == ["nota", "reclaim", "update"], "J1 bead open COM marcas do Pilot: o script de reclaim roda ANTES de tirar o dono (é ele que tira as marcas), uma vez", str(r.chamadas))
r = correr(Runner([ABERTA], reclaim="noop"), ate_seg=4 * 3600)
check("reclaim" not in r.nomes() and r.nomes() == ["nota", "update"], "J2 bead open SEM marcas: nenhum reclaim (nenhuma greve gasta), só o dono sai", str(r.chamadas))
r = correr(Runner([ANDAMENTO], reclaim="solta"), ate_seg=4 * 3600)
check(r.nomes() == ["nota", "reclaim"], "J3 bead in_progress: o reclaim é o que a solta (continua rodando)", str(r.chamadas))
print("=== K: o que o vigia diz quando não sabe (gate ga-v6va80l, achados baixos) ===")
log_limpo()
r = correr(Runner([ABERTA], nota_rc=None), ate_seg=3 * 3600)
check("não respondeu" in log_texto() and "não está gravada" not in log_texto() and "reclaim" not in r.nomes(), "K1 nota sem resposta (rc None): o log diz «não respondeu», não «não gravada», e nada é solto", log_texto()[-300:])
log_limpo()
r = correr(Runner([dict(ABERTA, metadata={"wait.until": "amanhã cedo", "wait.reason": "espera o Athos"})]), ate_seg=3 * 3600)
check("espera declarada ilegível" in log_texto() and "wait.until='amanhã cedo'" in log_texto(), "K2 wait.until ilegível: não vira escudo e a linha de log nomeia a bead e o valor torto", log_texto()[-300:])
check(ciw.espera_declarada(dict(ABERTA, metadata={"wait.until": "amanhã cedo", "wait.reason": "x"}), T0) is False, "K3 wait.until ilegível → False (a ordem continua valendo)")

print("=== L: a soltura FALHA FECHADA — só solta o que reconhece como seguro (gate ga-8347ueg; a lista de recusa do Pilot não é espelhada, cada gate achava mais um item) ===")
# controle: a bead limpa (P0 e P1, task/bug/feature, exec:auto) É solta; sem este controle «nada solta» passaria por acerto
for tipo in ("task", "bug", "feature"):
    for prio in (0, 1):
        check(ciw.liberavel(dict(ABERTA, issue_type=tipo, priority=prio)) is True, f"L0 controle: P{prio} {tipo} exec:auto limpa é liberável")
r = correr(Runner([ABERTA]), ate_seg=4 * 3600)
check(r.nomes() == ["nota", "update"] and len(r.comentarios) == 1, "L0 controle de ponta a ponta: a bead limpa é solta (nota, dono tirado, comentário)", str(r.chamadas))
# cada item que o revisor reproduziu como liberavel=True, e os que o Pilot recusa pelo texto/tipo/metadata (nada disto está num rótulo de park)
VETADAS = [
    ("🚨 na descrição", dict(description="🚨 PORTÃO DE COMPLIANCE — LGPD: não despachar sem o jurídico.\n\nAceite: x")),
    ("🚨 no título", dict(title="🚨 revisar o consentimento")),
    ("título DECISAO", dict(title="DECISAO (Athos): classificação deve pagar conexões")),
    ("título DECISÃO acentuado", dict(title="  Decisão: qual provedor")),
    ("título DECISION", dict(title="DECISION: which vendor")),
    ("«so o Athos decide» na descrição", dict(description="Escolher o provedor — so o Athos decide.")),
    ("«só o Athos decide» acentuado", dict(description="Escolher o provedor — SÓ O ATHOS DECIDE isso.")),
    ("label story:epic-split", dict(labels=["exec:auto", "story:epic-split"])),
    ("label depends-on:ga-abc", dict(labels=["exec:auto", "depends-on:ga-abc"])),
    ("label pilot:text-veto:x", dict(labels=["exec:auto", "pilot:text-veto:x"])),
    ("metadata pilot.sling_for", dict(metadata={"pilot.sling_for": "ga-pai"})),
    ("issue_type decision", dict(issue_type="decision")),
    ("issue_type Decision (caixa)", dict(issue_type="Decision")),
    ("issue_type epic", dict(issue_type="epic")),
    ("issue_type chore (fora de task/bug/feature)", dict(issue_type="chore")),
    ("issue_type ausente", dict(issue_type=None)),
    ("issue_type que não é texto", dict(issue_type=5)),
    ("metadata gc.root_bead_id (passo de fórmula)", dict(metadata={"gc.root_bead_id": "ga-wf1"})),
    ("metadata gc.formula_contract", dict(metadata={"gc.formula_contract": "v2"})),
    ("metadata pilot.qualquer-coisa-nova", dict(metadata={"pilot.novo_campo": "x"})),
    ("metadata que não é objeto", dict(metadata=["pilot.sling_for"])),
    ("rótulo gate:qualquer-coisa-nova", dict(labels=["exec:auto", "gate:novo-estado"])),
    ("rótulo pilot:qualquer-coisa-nova", dict(labels=["exec:auto", "pilot:novo-veto"])),
    ("rótulo needs-qualquer-coisa-nova", dict(labels=["exec:auto", "needs-novidade"])),
    ("rótulo needs:novidade", dict(labels=["exec:auto", "needs:novidade"])),
    ("texto «só diagnóstico»", dict(description="Levantar o que acontece — só diagnóstico, sem consertar.")),
    ("texto «não propõe implementação»", dict(description="Esta bead não propõe implementação, só o relato.")),
    ("texto pede rebuild do gascity", dict(description="Precisa de rebuild do gascity e swap do binário.")),
    ("texto «decisão de arquitetura»", dict(title="Qual é a decisão de arquitetura do cache")),
    ("descrição vazia", dict(description="")),
    ("descrição só espaços", dict(description="  \n ")),
    ("descrição null (chave presente, não é texto)", dict(description=None)),
    ("descrição que não é texto", dict(description=["x"])),
    ("título ausente", dict(title=None)),
    ("metadata null (chave presente, não é objeto)", dict(metadata=None)),
    ("metadata texto (chave presente, não é objeto)", dict(metadata="pilot.sling_for")),
]
for nome, mud in VETADAS:
    bead = dict(ABERTA, **mud)
    check(ciw.liberavel(bead) is False, f"L1 {nome}: liberavel() = False")
for nome, mud in VETADAS:
    for base in (ABERTA, ANDAMENTO):
        log_limpo()
        r = correr(Runner([dict(base, **mud)]), ate_seg=4 * 3600)
        check(r.chamadas == [] and r.comentarios == [], f"L2 {nome} ({base['status']}): nada solto (nem nota, nem reclaim, nem dono tirado, nem comentário)", f"{r.chamadas} {r.comentarios}")
# os 8 do revisor seguem recebendo as ordens (a crew é quem faz; o que muda é que o vigia não a tira) e o log diz por que não soltou
for nome, mud in VETADAS[:12]:
    log_limpo()
    r = correr(Runner([dict(ABERTA, **mud)]), ate_seg=4 * 3600)
    check(len(r.ordens()) >= 2, f"L3 {nome}: a crew continua recebendo as ordens", str(len(r.ordens())))
    check("não solta" in log_texto() and "wa-uyrplx" in log_texto(), f"L3 {nome}: o log diz que NÃO soltou e por quê (uma linha, a bead nomeada)", log_texto()[-250:])
# o log do veto é UMA linha por bead e por motivo, não uma por passada (a passada roda a cada 2 min)
log_limpo()
r = correr(Runner([dict(ABERTA, issue_type="decision")]), ate_seg=6 * 3600)
check(log_texto().count("não solta") == 1, "L4 o aviso de «não solta» sai UMA vez por bead e motivo", str(log_texto().count("não solta")))
# as marcas do trabalho da PRÓPRIA crew e o contador de reclaim abaixo do teto NÃO vetam (o reclaim as tira); o resto da família pilot:* sim
check(ciw.liberavel(dict(ABERTA, labels=["exec:auto", "pilot:dispatched", "pilot:dispatching", "story:in-flight", "story:approved", "ctx:ready"], metadata={"pilot.dispatched_at": "2026-12-03T09:00:00Z"})) is True,
      "L5 pilot:dispatched/dispatching, story:in-flight e metadata pilot.dispatched_at (as marcas da própria crew) não vetam")
check(ciw.liberavel(dict(ABERTA, labels=["exec:auto", "pilot:reclaim-count:1"])) is True and ciw.liberavel(dict(ABERTA, labels=["exec:auto", "pilot:reclaim-count:3"])) is False,
      "L5 pilot:reclaim-count abaixo do teto não veta; no teto veta")
# LA: a chave AUSENTE não é a chave ilegível. O bd OMITE `metadata` quando está vazia e `description` quando está vazia (como_o_bd, medido em 17/12: 28/400 e 1/400): «não tem» ≠ «não consegui ler»
# (gate ga-q0mwdbkb, root-class error-vs-empty). Ausente = {} / "" (lido e vazio); presente e do tipo errado continua «ilegível» (L1 acima).
sem_meta = {k: v for k, v in ABERTA.items() if k != "metadata"}
check("metadata" not in sem_meta and "metadata" not in como_o_bd(ABERTA) and "metadata" not in json.loads(Runner([ABERTA])(["bd", "-C", "x", "show", "wa-uyrplx"])[1])[0],
      "LA0 a fixture é a forma do bd: a bead limpa chega SEM a chave metadata (list e show)")
check(ciw.veta_bead(sem_meta) == [] and ciw.liberavel(sem_meta) is True, "LA1 bead limpa SEM a chave metadata: nenhum veto e liberavel() = True", str(ciw.veta_bead(sem_meta)))
check(ciw.liberavel(dict(sem_meta, priority=1)) is True and ciw.liberavel(dict(sem_meta, status="in_progress")) is True, "LA2 sem a chave metadata, P1 e in_progress também são liberáveis")
check(ciw.liberavel(dict(sem_meta, issue_type="decision")) is False and ciw.liberavel(dict(sem_meta, labels=["exec:auto", "gate:needs-human"])) is False,
      "LA3 sem a chave metadata os OUTROS vetos seguem valendo (tipo, rótulo)")
for ruim in (None, [], ["pilot.sling_for"], "texto", 5):
    check(ciw.liberavel(dict(ABERTA, metadata=ruim)) is False and ciw.veta_bead(dict(ABERTA, metadata=ruim)) == ["metadata ilegível"],
          f"LA4 metadata presente e {type(ruim).__name__} ({ruim!r}) segue «ilegível» e vetada")
sem_desc = {k: v for k, v in ABERTA.items() if k != "description"}
check(ciw.liberavel(sem_desc) is False and ciw.veta_bead(sem_desc) == ["descrição vazia (o Pilot não despacha)"],
      "LA5 sem a chave description (o bd a omite quando vazia): vetada pelo motivo certo, «descrição vazia», não «ilegível»", str(ciw.veta_bead(sem_desc)))
check(ciw.veta_bead(dict(ABERTA, description=None)) == ["descrição ilegível"], "LA6 description null (presente, não é texto) segue «descrição ilegível»")
# ponta a ponta com a bead no formato do bd (sem metadata): open E in_progress são soltas, com a nota, o dono tirado e o comentário
for base in (ABERTA, ANDAMENTO):
    log_limpo()
    r = correr(Runner([base]), ate_seg=4 * 3600)
    check(len(r.comentarios) == 1 and "Volta ao pool" in r.comentarios[0][1] and avisos_de_soltura(r) == [] and "retida" not in log_texto(),
          f"LA7 bead {base['status']} sem a chave metadata: solta de ponta a ponta (comentário «Volta ao pool», nenhum mail, nada «retida»)", f"{r.chamadas} {r.comentarios} {log_texto()[-250:]}")
# a releitura DEPOIS do reclaim: a única chave de metadata era pilot.dispatched_at, o reclaim a tira, o bd passa a omitir `metadata` → a bead que de fato saiu da crew é «solta», não «retida»
for modo in ("solta-limpando-tudo", "solta-marcada-rc1-cura"):
    log_limpo()
    r = Runner([dict(ANDAMENTO, metadata={"pilot.dispatched_at": "2026-12-03T09:00:00Z"}, labels=["exec:auto", "pilot:dispatched", "story:in-flight"])], reclaim=modo)
    r = correr(r, ate_seg=3 * 3600)
    depois = r.beads["wa-uyrplx"]
    check("metadata" not in como_o_bd(depois), f"LA8 ({modo}) depois do reclaim o bd omite a chave metadata (a fixture reproduz o caso do revisor)", str(depois.get("metadata")))
    check(len(r.comentarios) == 1 and "Volta ao pool" in r.comentarios[0][1] and avisos_de_soltura(r) == [] and "retida" not in log_texto() and "SOLTA ao pool" in log_texto(),
          f"LA8 ({modo}) bead cuja metadata ficou vazia depois do reclaim termina «solta»: comentário «Volta ao pool», nenhum mail ao Mayor, log sem «retida»", f"{r.comentarios} {r.mails} {log_texto()[-300:]}")

# a bead que não é dict / não tem nada é «não sei»: nunca levanta e nunca solta
for estranha in (None, [], "x", {}):
    try:
        res = ciw.liberavel(estranha)
    except Exception as exc:  # noqa: BLE001
        res = f"levantou {type(exc).__name__}"
    check(res is False, f"L6 liberavel({estranha!r}) = False sem levantar", str(res))

print("=== M: tela que não se leu NÃO soma ociosidade (gate ga-8347ueg, item 3) ===")
limpa()
r = Runner([ANDAMENTO], reclaim="noop")
sig = ciw.assinatura(OCIOSA)
PROG = "2026-12-03T10:00:00Z"
ciw.gravar_estado(SESS, {"prog": PROG, "parcial": False, "avisado": False, "sig": sig, "desde": T0 - 1500, "tentativas": 1, "ocioso_acum": 1000, "ult_obs": T0, "ult_estado": "ociosa", "ult_ordem": T0 - 1400})
r.tela_ok = False
ciw.passada(run=r, agora=T0 + 600)           # a tela não veio: «não sei», não é ociosa
st = ciw.ler_estado(SESS)
check(st.get("ult_estado") == "desconhecida" and st.get("ult_obs") == T0 + 600, "M1 tela ilegível: ult_estado='desconhecida' e ult_obs=agora gravados", str(st))
check(st.get("ocioso_acum") == 1000, "M1 ...e nada foi somado na passada cega", str(st.get("ocioso_acum")))
r.tela_ok = True
ciw.passada(run=r, agora=T0 + 600 + 120)     # a tela voltou, ociosa: o intervalo (cego → ocioso) NÃO soma
st = ciw.ler_estado(SESS)
check(st.get("ocioso_acum") == 1000 and st.get("ult_estado") == "ociosa", "M2 o intervalo entre a passada cega e a seguinte não soma ociosidade (não sei ≠ ociosa)", str(st))
ciw.passada(run=r, agora=T0 + 600 + 240)     # duas observações ociosas seguidas: agora soma
st = ciw.ler_estado(SESS)
check(st.get("ocioso_acum") == 1120, "M3 duas observações ociosas seguidas voltam a somar (120 s)", str(st.get("ocioso_acum")))

print(f"\n{ok} ok, {bad} FAIL")
sys.exit(0 if bad == 0 else 1)
