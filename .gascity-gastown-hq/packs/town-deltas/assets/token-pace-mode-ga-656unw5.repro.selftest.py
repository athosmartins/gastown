#!/usr/bin/env python3
"""token-pace-mode-ga-656unw5.repro.selftest.py — ga-656unw5: reproduz, ANTES do conserto, os dois RAROS que o gate achou em ga-nx5cqvk.5 (token-pace-mode.py).

## Contents
  Os dois defeitos · Casos que passam hoje de propósito · Como roda

## Os dois defeitos
  1. Aviso pendurado. O `notify` do tick tinha timeout de 30 s, IGUAL ao `timeout 30` que o Pilot põe em volta do tick. Com o ntfy.sh fora do ar a mudança de nível já está gravada quando o aviso pendura:
     o Pilot mata o tick (rc 124), a varredura solta com "could not run" e o aviso se perde para sempre (o próximo tick não vê mudança). Esperado: o tick termina FOLGADO dentro do prazo do Pilot,
     devolve o nível (rc 0) e deixa uma linha WARN no log.
  2. Estado anterior inutilizável, em silêncio. `.gc/token-pace.state` que EXISTE e não dá para ler (não decodifica, sem permissão), ou que não traz um `level` 0..2 (editado à mão), faz o tick recomeçar do
     nível 0 e regravar o arquivo sem dizer nada: um P2 na faixa 120..150 é solto antes da hora e o p3_since recomeça. Esperado: uma linha WARN no log com o caminho do arquivo e o motivo.

## Casos que passam hoje de propósito
  O caso 5 (sem alarme falso) vale antes e depois do conserto: arquivo AUSENTE (a 1ª varredura) e estado SADIO não podem avisar, senão o log enche a cada varredura do Pilot. O caso 4 (nível 1/2 sem `p3_since`)
  é um irmão do defeito 2 e FALHA hoje, como os casos 2 e 3.

## Como roda
  Hermético (store de uso, estado, log e notify sintéticos), só python3: `python3 -I token-pace-mode-ga-656unw5.repro.selftest.py`. Exit 1 enquanto algum defeito existe.
  TPM_TOOL e TPM_PILOT apontam para outro token-pace-mode.py / pilot-dispatcher.sh (o do Pilot dá o `timeout N` que o tick tem de caber). Este arquivo é a TRAVA da bead (repro-lock): não se edita; mais casos vão em
  token-pace-mode.selftest.py.
"""
import datetime as dt
import json
import os
import re
import signal
import subprocess
import sys
import tempfile
import time
from pathlib import Path

HERE = Path(__file__).resolve().parent
TOOL = Path(os.environ.get("TPM_TOOL") or HERE / "token-pace-mode.py")
PILOT = Path(os.environ.get("TPM_PILOT") or HERE / "pilot-dispatcher.sh")
NOW = dt.datetime(2026, 12, 18, 12, 0, 0, tzinfo=dt.timezone.utc)
NOW_ENV = NOW.strftime("%Y-%m-%dT%H:%M:%SZ")
NOW_S = int(NOW.timestamp())

FAILS = []
N_OK = 0


def check(name, cond, detail=""):
    global N_OK
    if cond:
        N_OK += 1
        print(f"  ✓ {name}")
    else:
        FAILS.append(name)
        print(f"  ✗ {name} {detail}")


def fleet(pace, n=4):
    """n contas com a mesma projeção semanal `pace`% (metade da janela decorrida), relativas ao relógio fixo NOW."""
    ends = (NOW + dt.timedelta(hours=7 * 24 * 0.5)).strftime("%Y-%m-%dT%H:%M:%SZ")
    return [dict(label=f"c{i + 1}", ok=True, stale=False, weekly_all=dict(percent=pace * 0.5, resets_at=ends)) for i in range(n)]


class Env:
    """Um diretório hermético: store de uso, estado, log e notify falso (que só anota o que recebeu)."""

    def __init__(self, tmp, name, pace=130):
        self.d = Path(tmp) / name
        self.d.mkdir()
        self.store, self.state, self.off = self.d / "usage.json", self.d / "token-pace.state", self.d / "token-pace.off"
        self.log, self.notes = self.d / "token-pace-mode.log", self.d / "notify.log"
        self.fake = self.d / "notify-fake.sh"
        self.fake.write_text(f'#!/bin/sh\nprintf "%s\\n" "$*" >> "{self.notes}"\n')
        self.fake.chmod(0o755)
        self.extra = {}
        self.store.write_text(json.dumps(dict(updated_at=NOW_ENV, accounts=fleet(pace))))

    def env(self):
        e = dict(os.environ)
        for k in [k for k in e if k.startswith("TOKEN_PACE_") or k.startswith("MTM_")]:
            del e[k]
        e.update(MTM_USAGE_STORE=str(self.store), MTM_NOW=NOW_ENV, TOKEN_PACE_STATE_FILE=str(self.state), TOKEN_PACE_OFF_FILE=str(self.off),
                 TOKEN_PACE_LOG=str(self.log), TOKEN_PACE_NOTIFY_CMD=str(self.fake), BTM_LEDGER=str(self.d / "x"), BTM_GATE_LOG=str(self.d / "y"))
        e.update(self.extra)
        return e

    def tick(self, timeout=60):
        return subprocess.run([sys.executable, "-I", str(TOOL), "tick"], capture_output=True, text=True, env=self.env(), timeout=timeout)

    def log_lines(self):
        # vazio (nenhuma linha escrita ainda) -> []; falhou/ilegível (sem permissão, não decodifica) -> [] também, e cada caso que ESPERA uma linha falha por não achá-la: nunca passa por falta de log
        try:
            return self.log.read_text().splitlines()
        except (OSError, ValueError):
            return []

    def state_warns(self):
        """as linhas WARN do log que falam do arquivo de estado (o caminho está nelas)."""
        return [ln for ln in self.log_lines() if "WARN" in ln and str(self.state) in ln]

    def state_level(self):
        # vazio/ilegível (sem estado, sem linha level=) -> None: o caso que compara com "1" falha, nunca passa
        try:
            for ln in self.state.read_text().splitlines():
                if ln.startswith("level="):
                    return ln.split("=", 1)[1]
        except (OSError, ValueError):
            pass
        return None


def pilot_budget():
    """-> N de `timeout N python3 -I "$_tp_py" tick` no Pilot, ou None."""
    # vazio (o trecho não está mais lá) -> None e o caso FALHA dizendo isso, nunca um 30 de cabeça; falhou/ilegível (arquivo ausente, não decodifica) -> None, idem
    try:
        m = re.search(r'timeout\s+(\d+)\s+python3\s+-I\s+"\$_tp_py"\s+tick', PILOT.read_text())
    except (OSError, ValueError):
        return None
    return int(m.group(1)) if m else None


def hung_notify(d):
    """notify que PENDURA como o real com o ntfy.sh fora do ar: o wrapper (sh) segura um filho (o curl, sem --max-time) que não termina. Os pids vão para um arquivo, para o teste não deixar processo vivo."""
    pids = d / "hung.pids"
    fake = d / "notify-hung.sh"
    fake.write_text(f'#!/bin/sh\necho $$ >> "{pids}"\nsleep 600 &\necho $! >> "{pids}"\nwait\n')
    fake.chmod(0o755)
    return fake, pids


def reap(pids):
    # vazio (o notify nem chegou a rodar) -> nada a matar; falhou/ilegível (pid que já morreu, linha torta) -> segue: o objetivo é só não deixar nada vivo
    try:
        found = pids.read_text().split()
    except (OSError, ValueError):
        return
    for p in found:
        try:
            os.kill(int(p), signal.SIGKILL)
        except (OSError, ValueError):
            pass


# ------------------------------------------------------------------------------------------------ 1 · aviso pendurado
def test_hung_notify(tmp):
    print("\n[1 · notify pendurado: o tick tem de caber no `timeout` do Pilot]")
    budget = pilot_budget()
    check("premissa: o Pilot põe um `timeout N` em volta do tick (lido de pilot-dispatcher.sh)", budget is not None, f'não achei `timeout N python3 -I "$_tp_py" tick` em {PILOT}')
    if budget is None:
        return
    e = Env(tmp, "hung")
    fake, pids = hung_notify(e.d)
    e.extra["TOKEN_PACE_NOTIFY_CMD"] = str(fake)
    t0 = time.monotonic()
    try:
        r = e.tick(timeout=budget)                 # o mesmo prazo que o Pilot dá; estourar aqui é o Pilot matar o tick
    except subprocess.TimeoutExpired:
        r = None
    finally:
        reap(pids)
    elapsed = time.monotonic() - t0
    check("premissa: a mudança de nível (0 -> 1) já estava GRAVADA quando o aviso pendurou (o tick seguinte não a vê como mudança)", e.state_level() == "1", f"level={e.state_level()!r}")
    check(f"o tick termina dentro do `timeout {budget}` do Pilot com o aviso pendurado", r is not None,
          f"passou de {budget}s: o Pilot o mataria (rc 124), a varredura solta com 'could not run' e o aviso se perde para sempre")
    check("…e devolve o nível ao Pilot (rc 0, saída «1»)", r is not None and r.returncode == 0 and r.stdout.strip() == "1", f"rc={getattr(r, 'returncode', None)} out={getattr(r, 'stdout', None)!r}")
    check(f"…folgado: em menos de 3/4 do prazo do Pilot (usou {elapsed:.1f}s de {budget}s)", r is not None and elapsed < budget * 0.75, f"{elapsed:.1f}s de {budget}s")
    check("…e o aviso que se perdeu deixa uma linha WARN sobre o notify no log", any("WARN" in ln and "notify" in ln for ln in e.log_lines()), repr(e.log_lines()[-3:]))


# ------------------------------------------------------------------------------------------------ 2 · estado anterior inutilizável
def test_unreadable_state(tmp):
    print("\n[2 · estado anterior que existe e NÃO dá para ler: o tick diz que recomeçou]")
    e = Env(tmp, "undecodable")
    e.state.write_bytes(b"\xff\xfe\x00level=2\nsince=1\np3_since=1\nat=1\n")
    r = e.tick()
    w = e.state_warns()
    check("bytes que não decodificam: o tick segue (rc 0) e devolve um nível", r.returncode == 0 and r.stdout.strip() in ("0", "1", "2"), f"rc={r.returncode} out={r.stdout!r} err={r.stderr[-120:]!r}")
    check("estado anterior ilegível (bytes que não decodificam): WARN no log, com o caminho, o motivo e que recomeçou do nível 0",
          any("recomeç" in x and "UnicodeDecodeError" in x for x in w), repr(e.log_lines()[-3:]))

    if os.geteuid() == 0:                          # root lê arquivo com modo 000: o caso não se aplica
        print("  - sem permissão de leitura: pulado (rodando como root)")
        return
    e = Env(tmp, "noperm")
    e.state.write_text("level=2\nsince=1\np3_since=1\nat=1\n")
    e.state.chmod(0)
    try:
        r = e.tick()
    finally:
        e.state.chmod(0o600)
    w = e.state_warns()
    check("estado anterior sem permissão de leitura: o tick segue (rc 0)", r.returncode == 0 and r.stdout.strip() in ("0", "1", "2"), f"rc={r.returncode} out={r.stdout!r} err={r.stderr[-120:]!r}")
    check("estado anterior ilegível (sem permissão): WARN no log, com o caminho, o motivo e que recomeçou do nível 0",
          any("recomeç" in x and "PermissionError" in x for x in w), repr(e.log_lines()[-3:]))


def test_state_without_level(tmp):
    print("\n[3 · estado anterior legível mas sem `level` 0..2 (editado à mão): o tick diz que recomeçou]")
    cases = [
        ("arquivo vazio", ""),
        ("sem nenhuma linha chave=valor", "isto não é estado\n"),
        ("level fora de 0..2 (7)", "level=7\nsince=1\np3_since=1\nat=1\n"),
        ("level em branco", "level=\nat=1\n"),
        ("level em texto", "level=um\nat=1\n"),
        ("chave com erro de digitação (levl)", "levl=1\nat=1\n"),
    ]
    for i, (name, body) in enumerate(cases):
        e = Env(tmp, f"nolevel{i}")
        e.state.write_text(body)
        r = e.tick()
        check(f"estado anterior sem `level` válido ({name}): WARN no log, com o caminho e que recomeçou do nível 0",
              r.returncode == 0 and any("recomeç" in x and "level" in x for x in e.state_warns()), f"rc={r.returncode} {e.log_lines()[-3:]!r}")


def test_p3_since(tmp):
    print("\n[4 · nível 1/2 sem `p3_since` aproveitável: o tick diz que a espera do P2 recomeça]")
    cases = [
        ("p3_since em texto", "level=1\nsince=%d\np3_since=lixo\nat=%d\n" % (NOW_S - 18000, NOW_S - 60)),
        ("p3_since zero", "level=2\nsince=%d\np3_since=0\nat=%d\n" % (NOW_S - 18000, NOW_S - 60)),
        ("p3_since ausente", "level=1\nsince=%d\nat=%d\n" % (NOW_S - 18000, NOW_S - 60)),
    ]
    for i, (name, body) in enumerate(cases):
        e = Env(tmp, f"p3since{i}")
        e.state.write_text(body)
        r = e.tick()
        check(f"estado anterior com nível 1/2 e {name}: WARN no log que cita `p3_since`",
              r.returncode == 0 and any("p3_since" in x for x in e.state_warns()), f"rc={r.returncode} {e.log_lines()[-3:]!r}")


# ------------------------------------------------------------------------------------------------ 5 · sem alarme falso (passam hoje de propósito)
def test_no_false_alarm(tmp):
    print("\n[5 · sem alarme falso: estado ausente e estado sadio NÃO avisam (valem antes e depois do conserto)]")
    e = Env(tmp, "first")
    r = e.tick()
    check("1ª varredura (arquivo de estado AUSENTE): nenhuma linha WARN sobre o estado", r.returncode == 0 and e.state_warns() == [], repr(e.state_warns()))
    check("…e o estado ficou gravado (a próxima varredura o lê)", e.state_level() == "1", f"level={e.state_level()!r}")
    r = e.tick()
    check("2ª varredura (estado SADIO, nível 1): nenhuma linha WARN sobre o estado", r.returncode == 0 and e.state_warns() == [], repr(e.state_warns()))
    e = Env(tmp, "calm", pace=80)
    e.tick()
    r = e.tick()
    check("estado sadio no nível 0 (p3_since=0 é o normal do nível 0): nenhuma linha WARN sobre o estado", r.returncode == 0 and e.state_level() == "0" and e.state_warns() == [], repr(e.state_warns()))


def main():
    with tempfile.TemporaryDirectory(prefix="tpm-repro-") as d:
        test_hung_notify(d)
        test_unreadable_state(d)
        test_state_without_level(d)
        test_p3_since(d)
        test_no_false_alarm(d)
    print(f"\n{N_OK} ok, {len(FAILS)} falhas")
    for f in FAILS:
        print(f"  FALHOU: {f}")
    return 1 if FAILS else 0


if __name__ == "__main__":
    sys.exit(main())
