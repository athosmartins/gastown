#!/usr/bin/env python3
"""fseventsd-footprint-guard.py (ga-ind9svg) — SÓ DETECTA: alarma quando a pegada do fseventsd chega a FSG_LIMIT_MB (4096 MB).
Pegada = MEM do `top` (já inclui o comprimido), nunca o RSS do `ps`: em 08/12 o fseventsd tinha 27648 MB de pegada e 2003 MB de RSS.
Três respostas: OK, ALERT, UNKNOWN (leitura que falhou: não julga e não apaga o alarme anterior; rodadas cegas seguidas também alarmam).
Contrato, ativação e o que não está provado: docs/runbooks/fseventsd-footprint-guard.md. Sai 0 em toda rodada (só um import quebrado sai != 0)."""
import json
import os
import subprocess
import sys
import time

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import ram_owner_lib as lib

CITY = os.environ.get("GC_CITY_PATH") or "/Users/athos/gt/.gascity-gastown-hq"
STATE = os.environ.get("FSG_STATE") or os.path.join(CITY, ".gc", "fseventsd-footprint-guard.state")
LOG = os.environ.get("FSG_LOG") or os.path.join(CITY, ".gc", "logs", "fseventsd-footprint-guard.log")
LOCK = os.environ.get("FSG_LOCK") or os.path.join(CITY, ".gc", "fseventsd-footprint-guard.lock")
NOTIFY = os.environ.get("FSG_NOTIFY") or "notify"
PS_FIXTURE = os.environ.get("FSG_PS_FIXTURE")
TOP_FIXTURE = os.environ.get("FSG_TOP_FIXTURE")
CLEAR_PCT = 80       # só "recuperou" abaixo de 80% do limite: 4,05 GB ↔ 3,95 GB não repete o alarme a cada rodada
LOCK_STALE_S = 1800  # uma rodada dura segundos; lock mais velho que isso é de uma rodada morta
RUNBOOK = "docs/runbooks/fseventsd-footprint-guard.md"


def clock():
    # vazio → o relógio real; ilegível (não inteiro) → o relógio real (só o selftest usa FSG_NOW_EPOCH)
    raw = os.environ.get("FSG_NOW_EPOCH", "")
    return int(raw) if raw.isascii() and raw.isdigit() else int(time.time())


def log(level, msg):
    # escrita: se o log não grava não há onde reclamar, e o alarme (notify) segue sem ele
    try:
        os.makedirs(os.path.dirname(LOG) or ".", exist_ok=True)
        with open(LOG, "a") as f:
            f.write("%s %s %s\n" % (time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime(clock())), level, msg))
    except OSError:
        pass


def env_int(name, default):
    # vazio → o padrão; ilegível (não é inteiro >= 1 de até 9 dígitos) → o padrão + WARN: um valor torto nunca desliga o alarme
    raw = os.environ.get(name, "")
    if raw == "":
        return default
    if raw.isascii() and raw.isdigit() and len(raw) <= 9 and int(raw) >= 1:
        return int(raw)
    log("WARN", "%s=%r não é inteiro >= 1 de até 9 dígitos: usando o padrão %d" % (name, raw, default))
    return default


def num(st, key):
    v = st.get(key)
    return v if isinstance(v, (int, float)) and not isinstance(v, bool) else 0


def read_state():
    # vazio (arquivo ausente) → {} sem aviso; falhou/ilegível (JSON torto, não é objeto, erro de leitura) → {} + WARN: repetir um alarme é o lado seguro, um estado que cala não é
    try:
        with open(STATE) as f:
            st = json.load(f)
        if isinstance(st, dict):
            return st
        log("WARN", "state ilegível (não é um objeto JSON): tratado como vazio")
    except FileNotFoundError:
        pass
    except (OSError, ValueError) as e:
        log("WARN", "state ilegível (%s): tratado como vazio" % type(e).__name__)
    return {}


def write_state(st):
    # escrita, não leitura: falhou → WARN e segue; o alarme pode repetir na rodada seguinte, nunca fica calado
    try:
        os.makedirs(os.path.dirname(STATE) or ".", exist_ok=True)
        with open(STATE + ".tmp", "w") as f:
            json.dump(st, f)
        os.replace(STATE + ".tmp", STATE)
    except OSError as e:
        log("WARN", "state NÃO gravado (%s): o alarme pode repetir" % e)


def send(title, text, prio):
    # escrita: rc 0 = entregue; rc != 0, binário ausente ou timeout = NÃO entregue (quem chama não registra o alarme como enviado e a rodada seguinte tenta de novo)
    try:
        rc = subprocess.run([NOTIFY, "-t", title, "-p", str(prio), text], capture_output=True, timeout=15).returncode
        if rc == 0:
            return True
        log("WARN", "NOTIFY FAILED rc=%d: tenta de novo na próxima rodada" % rc)
    except (OSError, subprocess.SubprocessError) as e:
        log("WARN", "NOTIFY FAILED (%s): tenta de novo na próxima rodada" % type(e).__name__)
    return False


def notify_once(st, key, now, cooldown, title, text, prio):
    last = num(st, key)
    if last and now - last < cooldown:
        return
    if send(title, text, prio):
        st[key] = now


def judge(limit_mb):
    """(OK|ALERT|UNKNOWN, motivo, {pid, mem_mb, cmprs_mb})."""
    # vazio ({}: ps sem linhas) → UNKNOWN: a máquina nunca roda sem processos; falhou/ilegível → o mesmo {}
    tbl = lib.ps_snapshot(PS_FIXTURE)
    if not tbl:
        return "UNKNOWN", "ps vazio ou ilegível", {}
    # vazio (nenhuma linha cujo 1º token é o fseventsd) → UNKNOWN: o daemon do sistema sempre roda, não achá-lo é não saber
    pids = sorted(p for p, n in tbl.items() if os.path.basename((n["args_head"].split() or [""])[0]) == "fseventsd")
    if not pids:
        return "UNKNOWN", "fseventsd fora do ps", {}
    # vazio/falhou (None: top sem tabela) → UNKNOWN, nunca {}; linha ruim some da tabela e vem contada em bad
    top, bad = lib.top_mem_snapshot(TOP_FIXTURE)
    if top is None:
        return "UNKNOWN", "top ilegível", {}
    got = [(top[p][0], top[p][1], p) for p in pids if p in top]
    missing = [p for p in pids if p not in top]
    mem_kb, cmprs_kb, pid = max(got) if got else (0, 0, 0)
    info = {"pid": pid, "mem_mb": mem_kb // 1024, "cmprs_mb": cmprs_kb // 1024}
    if got and mem_kb >= limit_mb * 1024:
        return "ALERT", "", info  # um medido acima do limite basta: o que faltou no top não desfaz
    if missing:
        return "UNKNOWN", "pid %s fora do top (linhas ruins: %d)" % (missing, bad), info
    return "OK", "", info


def run():
    limit, cooldown, blind_runs = env_int("FSG_LIMIT_MB", 4096), env_int("FSG_COOLDOWN_S", 21600), env_int("FSG_BLIND_RUNS", 6)
    now, st = clock(), read_state()
    try:
        verdict, why, info = judge(limit)
    except Exception as e:  # falhou ao medir é "não sei", nunca "ok"
        verdict, why, info = "UNKNOWN", "erro ao medir (%s: %s)" % (type(e).__name__, e), {}
    if verdict == "UNKNOWN":
        st["unknown_runs"] = n = int(num(st, "unknown_runs")) + 1
        log("UNKNOWN", "%s (rodada cega %d/%d): nada julgado, alarme anterior intocado" % (why, n, blind_runs))
        if n >= blind_runs:
            notify_once(st, "blind_ts", now, cooldown, "fseventsd: guarda cego",
                        "o guarda do fseventsd não mede há %d rodadas (%s): a pegada NÃO está sendo vigiada. %s" % (n, why, RUNBOOK), 3)
    else:
        st["unknown_runs"] = 0
        log(verdict, "pid=%d pegada=%dMB comprimido=%dMB limite=%dMB" % (info["pid"], info["mem_mb"], info["cmprs_mb"], limit))
        if verdict == "ALERT":
            notify_once(st, "alert_ts", now, cooldown, "fseventsd",
                        "fseventsd com %d MB de pegada (%d MB comprimidos; limite %d MB; pid %d): se continuar, o mini entra no swap. O Mayor precisa agendar um reboot na janela 00-06. %s"
                        % (info["mem_mb"], info["cmprs_mb"], limit, info["pid"], RUNBOOK), 4)
        elif info["mem_mb"] * 100 < limit * CLEAR_PCT:
            st.pop("alert_ts", None)
    write_state(st)


def take_lock():
    for _ in range(2):
        try:
            os.mkdir(LOCK)
            return True
        except FileExistsError:
            try:  # vazio → n/a; falhou/ilegível (stat/rmdir) → trata como lock vivo: pula esta rodada
                if time.time() - os.stat(LOCK).st_mtime < LOCK_STALE_S:
                    return False
                os.rmdir(LOCK)
            except OSError:
                return False
        except OSError as e:
            log("WARN", "lock indisponível (%s): seguindo sem lock" % e)
            return True
    return False


def main():
    if not take_lock():
        log("SKIP", "outra rodada tem o lock (%s)" % LOCK)
        return 0
    try:
        run()
    except Exception as e:  # último recurso: o job nunca falha o launchd
        log("CRASH", "%s: %s" % (type(e).__name__, e))
    finally:
        try:
            os.rmdir(LOCK)
        except OSError:
            pass
    return 0


if __name__ == "__main__":
    sys.exit(main())
