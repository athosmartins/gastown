#!/usr/bin/env python3
"""fseventsd-footprint-guard.py (ga-ind9svg) — SÓ DETECTA: alarma quando a pegada do fseventsd chega a FSG_LIMIT_MB (4096 MB).
Pegada = MEM do `top` (já inclui o comprimido), nunca o RSS do `ps`: em 08/12 o fseventsd tinha 27648 MB de pegada e 2003 MB de RSS.
Três respostas: OK, ALERT, UNKNOWN (leitura que falhou: não julga e não apaga o alarme anterior; rodadas cegas seguidas também alarmam, e o guarda quebrado — crash, lock velho que não solta — conta como rodada cega).
O alarme só conta como entregue quando o notify (push forçado, strict exit) sai com rc 0/10/11: digest, teto e dropado saem 0 por padrão e NÃO avisam ninguém.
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
# O notify, sem isto, manda p4 para o digest (tópico INFRA mudo: o celular não vibra) e sai 0 em todo caminho que NÃO empurrou (segurado, dedup, digest, teto, autodispatch, dropado).
# NOTIFY_FORCE_PUSH=1 força o push; NOTIFY_STRICT_EXIT=1 dá um rc por desfecho: 0 empurrou (2xx), 10 segurado até as 07:00 (o flush entrega), 11 já tinha saído; 12/13/14 e o resto NÃO saíram
# (mesmo contrato do hetzner-occupancy-watch.py:send_notify e do login-rc-restore.py:ring).
NOTIFY_ENV = {"NOTIFY_STRICT_EXIT": "1", "NOTIFY_FORCE_PUSH": "1"}
NOTIFY_OK_RC = (0, 10, 11)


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
    # escrita, não leitura: True = gravou; falhou → WARN e False (o guarda segue). Sem state gravado o ALERT repete a cada rodada (alert_ts não ficou) e quem depende de uma conta
    # que só vive no state (as rodadas cegas) tem de olhar este retorno: a conta lida de volta é sempre "1ª rodada", e um push que espera a conta chegar a N nunca sai.
    try:
        os.makedirs(os.path.dirname(STATE) or ".", exist_ok=True)
        with open(STATE + ".tmp", "w") as f:
            json.dump(st, f)
        os.replace(STATE + ".tmp", STATE)
    except OSError as e:
        log("WARN", "state NÃO gravado (%s): o ALERT repete a cada rodada e a conta de rodadas cegas não vale" % e)
        return False
    return True


def send(title, text, prio):
    # escrita: só rc em NOTIFY_OK_RC (com o strict exit) = entregue; qualquer outro rc (digest/teto/autodispatch/dropado, erro), binário ausente ou timeout = NÃO entregue:
    # quem chama não registra o alarme como enviado e a rodada seguinte tenta de novo (timeout com o push já feito = aviso em dobro 10 min depois: o lado seguro)
    try:
        rc = subprocess.run([NOTIFY, "-t", title, "-p", str(prio), text], capture_output=True, timeout=15, env=dict(os.environ, **NOTIFY_ENV)).returncode
        if rc in NOTIFY_OK_RC:
            return True
        log("WARN", "NOTIFY NOT PUSHED rc=%d: tenta de novo na próxima rodada" % rc)
    except (OSError, subprocess.SubprocessError) as e:
        log("WARN", "NOTIFY NOT PUSHED (%s): tenta de novo na próxima rodada" % type(e).__name__)
    return False


def notify_once(st, key, now, cooldown, title, text, prio):
    # vazio (sem marca) → manda; ilegível/do futuro (relógio voltou, state editado à mão: delta negativo) → manda: repetir é o lado seguro, uma marca que cala não é
    last = num(st, key)
    if last and 0 <= now - last < cooldown:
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


def count_blind(st, why, now, blind_runs, cooldown):
    # uma rodada que não mediu: não julga, não apaga o alarme anterior; BLIND_RUNS seguidas = push "guarda cego" (1 por cooldown)
    st["unknown_runs"] = n = int(num(st, "unknown_runs")) + 1
    log("UNKNOWN", "%s (rodada cega %d/%d): nada julgado, alarme anterior intocado" % (why, n, blind_runs))
    # a conta só vale se sobrevive à rodada: state que não grava (08/12: swap enchendo o volume → ENOSPC, e o load 199 deixa o top lento → UNKNOWN: as duas falhas andam juntas) lê "1ª rodada cega"
    # para sempre. Não gravou = não sabe contar = trata como atingido e alarma já; sem marca gravada o cooldown também não existe, então repete a cada rodada (o lado seguro, como o ALERT)
    kept = write_state(st)
    if n >= blind_runs or not kept:
        how = ("não mede há %d rodadas" % n) if kept else "não mede e não consegue gravar o state (a conta de rodadas cegas não se sustenta)"
        notify_once(st, "blind_ts", now, cooldown, "fseventsd: guarda cego",
                    "o guarda do fseventsd %s (%s): a pegada NÃO está sendo vigiada. %s" % (how, why, RUNBOOK), 3)


def blind_round(why):
    # rodada que nem chegou a medir por culpa do PRÓPRIO guarda (crash, lock velho que não solta): conta como cega, senão guarda morto e "tudo OK" têm a mesma cara (só linha de log)
    # vazio → n/a; falhou (qualquer erro aqui) → só o log: não há como piorar o que já falhou
    try:
        st = read_state()
        count_blind(st, why, clock(), env_int("FSG_BLIND_RUNS", 6), env_int("FSG_COOLDOWN_S", 21600))
        write_state(st)
    except Exception as e:
        log("CRASH", "blind_round: %s: %s" % (type(e).__name__, e))


def run():
    limit, cooldown, blind_runs = env_int("FSG_LIMIT_MB", 4096), env_int("FSG_COOLDOWN_S", 21600), env_int("FSG_BLIND_RUNS", 6)
    now, st = clock(), read_state()
    try:
        verdict, why, info = judge(limit)
    except Exception as e:  # falhou ao medir é "não sei", nunca "ok"
        verdict, why, info = "UNKNOWN", "erro ao medir (%s: %s)" % (type(e).__name__, e), {}
    if verdict == "UNKNOWN":
        count_blind(st, why, now, blind_runs, cooldown)
    else:
        st["unknown_runs"] = 0
        st.pop("blind_ts", None)  # leitura boa encerra o episódio cego: o próximo episódio alarma de novo em vez de esperar o cooldown do anterior
        log(verdict, "pid=%d pegada=%dMB comprimido=%dMB limite=%dMB" % (info["pid"], info["mem_mb"], info["cmprs_mb"], limit))
        if verdict == "ALERT":
            notify_once(st, "alert_ts", now, cooldown, "fseventsd",
                        "fseventsd com %d MB de pegada (%d MB comprimidos; limite %d MB; pid %d): se continuar, o mini entra no swap. O Mayor precisa agendar um reboot na próxima janela 00-06 (o notify segura o push das 22h às 07h: alarme da noite chega às 07:00). %s"
                        % (info["mem_mb"], info["cmprs_mb"], limit, info["pid"], RUNBOOK), 4)
        elif info["mem_mb"] * 100 < limit * CLEAR_PCT:
            st.pop("alert_ts", None)
    write_state(st)


def take_lock():
    """True = lock meu (ou sigo sem lock); False = outra rodada viva o tem; None = lock que não consigo ler nem soltar (rodada morta que nunca mais roda)."""
    for _ in range(2):
        try:
            os.mkdir(LOCK)
            return True
        except FileExistsError:
            try:  # vazio (o lock sumiu entre o mkdir que falhou e o stat/rmdir: a outra rodada soltou) → tenta o mkdir de novo; falhou/ilegível (stat/rmdir) → None: não consigo lê-lo nem soltá-lo
                if time.time() - os.stat(LOCK).st_mtime < LOCK_STALE_S:
                    return False
                os.rmdir(LOCK)
            except FileNotFoundError:
                continue
            except OSError:
                return None
        except OSError as e:
            log("WARN", "lock indisponível (%s): seguindo sem lock" % e)
            return True
    return False


def main():
    got = take_lock()
    if got is None:
        log("WARN", "lock %s velho e não solta: rodada sem medir" % LOCK)
        blind_round("lock %s não solta" % LOCK)
        return 0
    if not got:
        log("SKIP", "outra rodada tem o lock (%s)" % LOCK)
        return 0
    try:
        run()
    except Exception as e:  # último recurso: o job nunca falha o launchd
        log("CRASH", "%s: %s" % (type(e).__name__, e))
        blind_round("crash %s" % type(e).__name__)
    finally:
        try:
            os.rmdir(LOCK)
        except OSError:
            pass
    return 0


if __name__ == "__main__":
    sys.exit(main())
