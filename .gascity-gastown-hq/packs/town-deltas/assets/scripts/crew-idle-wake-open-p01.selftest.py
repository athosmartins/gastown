#!/usr/bin/env python3
"""Reproduz o defeito da ga-tnd1fg2 (trava de reprodução: este arquivo não muda depois do conserto; casos novos vão em crew-idle-wake-release.selftest.py).

## Contents
- O defeito · O que prova · Uso

O defeito: 03/12 o oracle-wa encerrou o turno duas vezes prometendo trabalho («I'm working on it now under wa-uyrplx») e ficou parado 34 min e ~2 h até o Athos cobrar.
O vigia de crew ociosa (crew-idle-wake, ga-esorlre.14) NÃO viu: wa-uyrplx (P0, assignee oracle-wa) estava status=open, e ele só lê bead in_progress.

O que prova (runner falso: sem tmux, sem bd, sem relógio): (R1, controle) crew ociosa com bead in_progress P0 recebe a ordem; (R2) crew ociosa com bead OPEN P0 exec:auto atribuída a ela
recebe a ordem — o caso do oracle-wa; (R3, controle) bead open P2 atribuída à crew NÃO gera ordem (o vigia não vira dono de toda bead aberta).

Uso: python3 crew-idle-wake-open-p01.selftest.py   (exit 0 = passou)
"""
import importlib.util
import json
import os
import sys
import tempfile
from pathlib import Path

AQUI = Path(__file__).resolve().parent
TMP = Path(tempfile.mkdtemp())
os.environ.update(CREW_IDLE_WAKE_STATE=str(TMP / "st"), CREW_IDLE_WAKE_LOG=str(TMP / "log"),
                  CREW_IDLE_WAKE_STORES=str(TMP), CREW_IDLE_WAKE_IDLE_SEC="600", GC_CITY_PATH=str(TMP))
spec = importlib.util.spec_from_file_location("ciw", os.environ.get("CIW_MODULE") or AQUI / "crew-idle-wake.py")
ciw = importlib.util.module_from_spec(spec)
spec.loader.exec_module(ciw)
ciw.time.sleep = lambda *_: None
(TMP / "agents" / "oracle-wa").mkdir(parents=True)
(TMP / "agents" / "oracle-wa" / "agent.toml").write_text('work_dir = "/x/whatsapp_automation/crew/oracle"\nmax_active_sessions = 1\n')

OCIOSA = "⏺ Combinado, deixei essa pergunta de lado.\n\n───────\n❯ \n───────\n  [Opus 5.5] ctx: 9%\n  ⏵⏵ bypass permissions on\n"
SESS = "oracle-wa-gawispgux5v0"
ok = 0
bad = 0


def check(cond, nome):
    global ok, bad
    if cond:
        ok += 1
        print("  ok:", nome)
    else:
        bad += 1
        print("  BAD:", nome)


class Runner:
    """tmux e bd falsos. `bd list --status X` devolve só as beads com esse status (como o de verdade)."""

    def __init__(self, beads):
        self.beads, self.enviados = beads, []

    def __call__(self, cmd, timeout=30):
        if cmd[0] == "tmux":
            sub = cmd[3]
            if sub == "ls":
                return 0, SESS, ""
            if sub == "capture-pane":
                return 0, OCIOSA, ""
            if sub == "send-keys":
                self.enviados.append(cmd[-1])
                return 0, "", ""
        if cmd[0] == "bd":
            status = cmd[cmd.index("--status") + 1] if "--status" in cmd else ""
            return 0, json.dumps([b for b in self.beads if b.get("status") == status]), ""
        raise AssertionError(cmd)


def limpa():
    for f in (TMP / "st").glob("*.json"):
        f.unlink()


def ordens(bead):
    """duas passadas, a segunda 601 s depois da primeira (a tela igual há mais que CREW_IDLE_WAKE_IDLE_SEC): quantas ordens foram digitadas"""
    limpa()
    r = Runner([bead])
    ciw.passada(run=r, agora=1000)
    ciw.passada(run=r, agora=1000 + 601)
    return len([t for t in r.enviados if t != "Enter"])   # cada ordem são dois send-keys: o texto e o Enter


BASE = {"id": "wa-uyrplx", "assignee": "oracle-wa", "labels": ["exec:auto"], "updated_at": "2026-12-03T10:00:00Z", "metadata": {}}

print("=== R1: bead in_progress P0 de crew ociosa: ordem (controle: vale antes e depois do conserto) ===")
check(ordens(dict(BASE, status="in_progress", priority=0)) == 1, "R1 in_progress P0 recebe a ordem")

print("=== R2: bead OPEN P0 exec:auto atribuída à crew ociosa: ordem (o caso wa-uyrplx do oracle-wa) ===")
check(ordens(dict(BASE, status="open", priority=0)) == 1, "R2 open P0 exec:auto atribuída à crew ociosa recebe a ordem")

print("=== R3: bead open P2 atribuída à crew: nenhuma ordem (o vigia não vira dono de toda bead aberta) ===")
check(ordens(dict(BASE, status="open", priority=2)) == 0, "R3 open P2 não gera ordem")

print(f"\n{ok} ok, {bad} FAIL")
sys.exit(0 if bad == 0 else 1)
