#!/usr/bin/env python3
"""testes-noturnos-run.py — UM lote da suíte noturna do WA no mini 64 (macOS): sem rede, escrita só no scratch, teto de memória por vigia (ga-ke5w2ie.23). Python 3.9+, só biblioteca padrão.

## Contents
  Contrato · Prova antes de rodar · Teto de memória · Códigos de saída · Ambiente

CONTRATO: é o HZN_RUN do hetzner-nightly-tests.sh (testes-noturnos.sh o aponta): RUN --host linux --repo wa --dir ÁRVORE -- ARGS-DO-PYTEST, com HETZNER_ISOLATE=1 e MBP_RUN_TIMEOUT_S = prazo do lote.
  A noite lê a SAÍDA deste lote: `GTN-ISO: isolado ...` e `GTN-CAP: MemoryMax=... MemorySwapMax=0 ...` (sem as duas o lote vira «sem prova» e a noite FALHOU), o resumo do pytest e as linhas GTN-FAIL do plugin.
PROVA ANTES DE RODAR, tudo sob o perfil do GATE (gate_base_test_sandbox_profile, lido do quality-gate-guard.sh em modo lib-only: nada de perfil copiado que envelheça): (1) escrita dentro do scratch passa e fora
  é barrada; (2) connect TCP/UDP a IPs externos falha com EPERM/EACCES (conectou ou recusou = VAZAMENTO, `GTN-ISO: nao-isolado`; falhou por outro errno = não provei, `inerte`); (3) o vigia de memória MATA um
  filho que passa do teto (prova a cada lote). Falhou qualquer uma = o pytest NÃO roda. NÃO provado, e pode escapar do perfil (não medi): DNS (o resolvedor roda fora do processo) e escrita por IPC (cfprefsd); mac-only fica fora da rodada.
TETO DE MEMÓRIA: macOS não tem cgroup. livre = memory_pressure (% livre) × hw.memsize; teto = min(livre − reserva, teto máximo); workers = min((teto − base) / por-worker, máximo, núcleos − reserva de CPU). Leitura que
  falha ou memória que não cabe um worker = `GTN-CAP: inerte` (o lote não roda; nunca um número padrão). O vigia soma o RSS do GRUPO do pytest a cada 1 s e mata o grupo acima do teto (rc 137). `MemoryMax` e `MemorySwapMax=0`
  são os NOMES de campo que o nightly exige na linha: aqui o teto é só de RSS e o swap do sistema NÃO é limitado (o macOS não limita swap por processo). O pico fica em `GTN-PEAK:` para recalibrar com uma noite real.
COLETA RÁPIDA (ga-svly3kb.2.4): o pytest recebe `-p gtn_fastcollect` (scripts/mini64/gtn_fastcollect.py, copiado para o scratch como o gtn_stable_ids): sem ele cada worker varre tests/ (~6000 entradas) UMA VEZ POR ARQUIVO do
  lote antes de o 1º teste rodar, e os 12 lotes de 03/12 e 04/12 não chegaram a rodar teste nenhum em 3600 s. O plugin é só otimização (coleta correta mesmo inerte): se o arquivo faltar o lote SEGUE sem ele e diz
  `GTN-RUN: AVISO` (não recusa: um lote lento ainda é um lote); a linha `GTN-COLLECT: ativo|inerte: <motivo>` do resumo do pytest diz se a troca valeu.
CÓDIGOS: o do pytest (0/1 = rodou) · 124 prazo do lote · 137 teto de RSS · 97 NÃO rodou (a linha GTN-ISO/GTN-CAP diz por quê; ps cego 3 s seguidos no meio do lote também) · 143 SIGTERM (a order foi morta).
AMBIENTE: HZN_WA_REPO (rig do WA: o venv vem dele) · T64_PYTHON · T64_RUN_ROOT (onde nasce o scratch de cada lote; padrão ~/.cache/m64n) · T64_GUARD · T64_PLUGIN · T64_FASTCOLLECT · T64_SANDBOX_EXEC · T64_MEMORY_PRESSURE · T64_SYSCTL ·
  T64_RESERVE_MB (16384) · T64_CEIL_MAX_MB (16384) · T64_BASE_MB (2048) · T64_PERWORKER_MB (1200) · T64_MAX_WORKERS (8) · T64_CPU_RESERVE (4). Base e por-worker vêm do nó (ga-84gkpab); reserva, teto máximo e máximo de
  workers são escolha minha para 64 GB. O macOS conta RSS diferente: recalibrar com GTN-PEAK."""
import os
import re
import shutil
import signal
import subprocess
import sys
import tempfile
import time

E = os.environ
HERE = os.path.dirname(os.path.realpath(__file__))
GUARD = E.get("T64_GUARD") or os.path.join(HERE, "..", "..", "packs", "town-deltas", "assets", "quality-gate-guard.sh")
PLUGIN = E.get("T64_PLUGIN") or os.path.join(HERE, "..", "gtn_stable_ids.py")
FASTCOLLECT = E.get("T64_FASTCOLLECT") or os.path.join(HERE, "gtn_fastcollect.py")
SBX = E.get("T64_SANDBOX_EXEC", "/usr/bin/sandbox-exec")
KDEF = {"T64_RESERVE_MB": 16384, "T64_CEIL_MAX_MB": 16384, "T64_BASE_MB": 2048, "T64_PERWORKER_MB": 1200, "T64_MAX_WORKERS": 8, "T64_CPU_RESERVE": 4}
PROBE = """
import errno, socket
leak, odd, den = [], [], 0
for kind, ip, port in (("tcp", "1.1.1.1", 53), ("tcp", "8.8.8.8", 443), ("tcp", "9.9.9.9", 443), ("udp", "1.1.1.1", 53)):
    try:
        s = socket.socket(socket.AF_INET, socket.SOCK_STREAM if kind == "tcp" else socket.SOCK_DGRAM)
        s.settimeout(3)
        s.connect((ip, port)) if kind == "tcp" else s.sendto(b"x", (ip, port))
        leak.append("%s:%s:%d" % (kind, ip, port))
    except OSError as e:
        if e.errno in (errno.EPERM, errno.EACCES):
            den += 1
        elif e.errno == errno.ECONNREFUSED:
            leak.append("%s:%s:%d=refused" % (kind, ip, port))
        else:
            odd.append("%s:%s=%s" % (kind, ip, errno.errorcode.get(e.errno, e.errno)))
print("GTN-PROBE:", "leak " + " ".join(leak) if leak else "unproven " + " ".join(odd) if odd or not den else "isolated %d" % den)
"""


def say(s):
    print(s, flush=True)


def stop(line, rc=97):
    say(line)
    sys.exit(rc)


def sh(cmd, timeout=30, env=None, cwd=None):
    """Saída do comando. Vazio → ''; falhou (não executou, estourou o prazo, rc != 0) → None: quem chama recusa, nunca lê como vazio."""
    try:
        r = subprocess.run(cmd, capture_output=True, text=True, errors="replace", timeout=timeout, env=env, cwd=cwd)
    except (OSError, subprocess.TimeoutExpired):
        return None
    return r.stdout if r.returncode == 0 else None


def seen(p):
    """True (há algo no caminho) | False (o stat diz ENOENT: nada) | None (não consegui ver: ELOOP, ENOTDIR, EACCES, EIO). os.path.exists dá False nos quatro: «não vi» virava «não há»."""
    try:
        os.stat(p)
    except FileNotFoundError:
        return False
    except OSError:
        return None
    return True


def resources():
    """((total_mb, livre_pct, ncpu), None) | (None, motivo). Só lê: memory_pressure sem argumentos imprime e sai, nunca gera pressão."""
    mp = sh([E.get("T64_MEMORY_PRESSURE", "memory_pressure")])
    m = re.search(r"System-wide memory free percentage:\s*(\d+)%", mp or "")
    tot, cpu = (sh([E.get("T64_SYSCTL", "sysctl"), "-n", k]) for k in ("hw.memsize", "hw.ncpu"))
    try:
        r = (int(tot) // 1048576, int(m.group(1)), int(cpu))
    except (TypeError, ValueError, AttributeError):
        return None, "memory_pressure %s; hw.memsize=%r hw.ncpu=%r" % ("sem a linha System-wide memory free percentage" if mp else "nao respondeu", tot, cpu)
    return (r, None) if r[0] > 0 and 0 < r[1] <= 100 and r[2] > 0 else (None, "valores fora da faixa %r" % (r,))


def profile(scratch):
    """Perfil Seatbelt do gate para o scratch. Falhou/ilegível (guard sem a função, perfil sem o deny de rede ou sem UMA só permissão de escrita, no scratch) → None."""
    o = sh(["bash", "-c", 'GATE_GUARD_LIB_ONLY=1 . "$1" || exit 3; set +e; gate_base_test_sandbox_profile "$2" "$3"', "_", GUARD, scratch, E.get("HOME", "")])
    lines = [x for x in (o or "").split("\n") if x.startswith("(")]
    w = [x for x in lines if x.startswith("(allow file-write*")]
    ok = "(deny network*)" in lines and len(w) == 1 and '(subpath "%s")' % scratch in w[0]
    return "\n".join(lines) + "\n" if ok else None


def canary(prof, scratch, py, env):
    """('isolado'|'nao-isolado'|'inerte', texto). Escrita dentro passa e fora é barrada; todo connect externo falha por EPERM/EACCES."""
    sb, inside, outside = [SBX, "-p", prof], scratch + "/.probe-in", os.path.dirname(scratch) + "/.t64-probe-out.%d" % os.getpid()
    if not os.access(SBX, os.X_OK):
        return "inerte", "sandbox-exec-ausente (%s)" % SBX
    sh(sb + ["/usr/bin/touch", inside])
    sh(sb + ["/usr/bin/touch", outside])
    # vazio (ENOENT: o touch não criou nada) → False; falhou (o stat não respondeu) → None → inerte: nunca «não vazou», que a prova de isolamento leria como barrado
    wrote_in, wrote_out = seen(inside), seen(outside)
    for p in (inside, outside):
        try:
            os.unlink(p)
        except OSError:   # nada nasceu (o esperado fora do scratch) ou não deu para apagar: o scratch inteiro some no fim, e o que vazou o veredito abaixo já nomeia
            pass
    if wrote_in is None or wrote_out is None:
        return "inerte", "nao consegui ver o resultado do touch da sonda (o stat de %s falhou)" % (inside if wrote_in is None else outside)
    if wrote_out:
        return "nao-isolado", "escrita fora do scratch passou (%s)" % outside
    if not wrote_in:
        return "inerte", "escrita no scratch barrada: o perfil nao prova nada"
    pr = sh(sb + [py, "-I", "-c", PROBE], timeout=60, env=env) or ""
    m = re.search(r"^GTN-PROBE: (leak|unproven|isolated)\s*(.*)$", pr, re.M)
    if m and m.group(1) == "isolated" and m.group(2).isdigit() and int(m.group(2)) >= 1:
        return "isolado", "sonda barrou %s tentativas de rede por EPERM; escrita fora do scratch barrada; perfil do gate" % m.group(2)
    if m and m.group(1) == "leak":
        return "nao-isolado", m.group(2)
    return "inerte", "sonda sem veredito de isolamento (%s)" % (m.group(0) if m else "sem linha GTN-PROBE")


def group_rss_kb(pgid):
    """RSS somado (KB) do grupo de processos. Vazio (ninguém do grupo) → 0; falhou/ilegível (ps não responde, linha estranha) → None."""
    o = sh(["ps", "-A", "-o", "pgid=,rss="], timeout=15)
    if o is None:
        return None
    tot = 0
    for ln in o.split("\n"):
        f = ln.split()
        if f and not (len(f) == 2 and f[0].isdigit() and f[1].isdigit()):
            return None
        tot += int(f[1]) if f and int(f[0]) == pgid else 0
    return tot


def kill(p, sig):
    try:
        os.killpg(p.pid, sig)
    except OSError:   # o grupo já acabou: é o que se queria
        pass


def supervise(cmd, env, cwd, cap_kb, budget_s):
    """Roda cmd num grupo próprio e o vigia a cada 1 s: RSS do grupo acima do teto → mata, 137; passou do prazo → 124; ps cego 3 vezes seguidas → 97 (teto que não se mede não vale). → (rc, pico_kb)"""
    p = subprocess.Popen(cmd, env=env, cwd=cwd, start_new_session=True)
    t0, peak, blind, verdict = time.time(), 0, 0, None
    try:
        while verdict is None:
            try:
                p.wait(timeout=1)
                break
            except subprocess.TimeoutExpired:
                pass
            used = group_rss_kb(p.pid)
            blind, peak = (blind + 1 if used is None else 0), max(peak, used or 0)
            verdict = 97 if blind >= 3 else 137 if (used or 0) > cap_kb else 124 if time.time() - t0 > budget_s else None
        if verdict is not None:
            kill(p, signal.SIGTERM)
            try:
                p.wait(timeout=5)
            except subprocess.TimeoutExpired:
                kill(p, signal.SIGKILL)
                p.wait()
        rc = verdict if verdict is not None else p.returncode if p.returncode >= 0 else 128 - p.returncode
    finally:
        kill(p, signal.SIGKILL)   # o que um teste deixou vivo no grupo
    return rc, peak


def child_env(scratch, workers):
    return {"PATH": "/opt/homebrew/opt/node@22/bin:/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin", "HOME": scratch + "/home", "TMPDIR": scratch + "/tmp", "LANG": "en_US.UTF-8",
            "PYTHONDONTWRITEBYTECODE": "1", "PYTHONHASHSEED": "0", "PYTHONPATH": scratch + "/plugin", "WA_PYTEST_MAX_WORKERS": str(workers), "CI": "1", "NO_COLOR": "1",
            "GIT_CONFIG_NOSYSTEM": "1", "GIT_AUTHOR_NAME": "mini64-noturnos", "GIT_AUTHOR_EMAIL": "mini64-noturnos@invalid", "GIT_COMMITTER_NAME": "mini64-noturnos", "GIT_COMMITTER_EMAIL": "mini64-noturnos@invalid"}


def wipe(path):
    sh(["chmod", "-R", "u+rwx", path])   # um teste que trancou uma pasta (modo 000) travaria o rmtree
    shutil.rmtree(path, ignore_errors=True)
    # vazio (ENOENT: sumiu) → nada a dizer; ainda lá ou o stat não respondeu → AVISO
    if seen(path) is not False:
        say("GTN-RUN: AVISO: nao consegui apagar (ou ver se apaguei) o scratch %s" % path)


def interpreter():
    """Python do venv do WA que importa pytest, xdist e pytest_timeout (o que a noite usa). Vazio/falhou → None."""
    rig = E.get("HZN_WA_REPO") or "/Users/athos/gt/whatsapp_automation"
    for c in ([E["T64_PYTHON"]] if E.get("T64_PYTHON") else [rig + "/venv/bin/python", rig + "/.venv/bin/python"]):
        if os.access(c, os.X_OK) and sh([c, "-I", "-c", "import pytest, xdist, pytest_timeout"], timeout=60) is not None:
            return c
    return None


def run(tree, pargs, prazo, t0):
    bad = [k for k in KDEF if not E.get(k, str(KDEF[k])).isdigit() or int(E.get(k, str(KDEF[k]))) < 1]
    if bad:
        stop("GTN-CAP: inerte constante-invalida (%s: precisa ser inteiro >= 1)" % ", ".join(bad))
    k = {n: int(E.get(n, v)) for n, v in KDEF.items()}
    res, why = resources()
    if res is None:
        stop("GTN-CAP: inerte memoria-ilegivel (%s)" % why)
    total, pct, ncpu = res
    avail = total * pct // 100
    ceil = min(avail - k["T64_RESERVE_MB"], k["T64_CEIL_MAX_MB"])
    if ceil < k["T64_BASE_MB"] + k["T64_PERWORKER_MB"]:
        stop("GTN-CAP: inerte memoria-insuficiente (livre %dM = %d%% de %dM, reserva %dM: um worker precisa de base %dM + %dM)" % (avail, pct, total, k["T64_RESERVE_MB"], k["T64_BASE_MB"], k["T64_PERWORKER_MB"]))
    workers = min((ceil - k["T64_BASE_MB"]) // k["T64_PERWORKER_MB"], k["T64_MAX_WORKERS"], max(1, ncpu - k["T64_CPU_RESERVE"]))
    py = interpreter()
    if py is None:
        stop("GTN-RUN: sem python do venv do WA com pytest+xdist+pytest_timeout (HZN_WA_REPO/T64_PYTHON)")
    if not os.path.isfile(PLUGIN):
        stop("GTN-RUN: sem o plugin %s" % PLUGIN)
    root = E.get("T64_RUN_ROOT") or os.path.join(os.path.expanduser("~"), ".cache", "m64n")   # curto: soquete unix de teste tem teto de 104 caracteres no macOS
    os.makedirs(root, mode=0o700, exist_ok=True)
    scratch = os.path.realpath(tempfile.mkdtemp(prefix="m64.", dir=root))
    try:
        for d in ("home", "tmp", "plugin"):
            os.mkdir(scratch + "/" + d)
        shutil.copy(PLUGIN, scratch + "/plugin/")
        # vazio (o plugin não existe: stat ENOENT) → o lote segue sem a coleta rápida, com AVISO; falhou/ilegível (o stat não respondeu, ou a cópia falhou) → o mesmo, com o motivo no AVISO. É só otimização: nunca recusa o lote
        fast = False
        if seen(FASTCOLLECT) is True:
            try:
                shutil.copy(FASTCOLLECT, scratch + "/plugin/gtn_fastcollect.py")   # nome fixo: o `-p gtn_fastcollect` abaixo não depende do nome do arquivo de origem
                fast = True
            except OSError as e:
                say("GTN-RUN: AVISO: nao consegui copiar %s (%s): o lote roda SEM a coleta rapida (varre tests/ a cada arquivo; pode estourar o prazo)" % (FASTCOLLECT, e))
        else:
            say("GTN-RUN: AVISO: sem o plugin %s (nao existe ou nao consegui ver): o lote roda SEM a coleta rapida (varre tests/ a cada arquivo; pode estourar o prazo)" % FASTCOLLECT)
        flags = "-cR" if sys.platform == "darwin" else "-R"   # APFS clone: a árvore inteira em instantes
        if sh(["cp", flags, tree + "/.", scratch + "/tree"], timeout=600) is None and sh(["cp", "-R", tree + "/.", scratch + "/tree"], timeout=600) is None:
            stop("GTN-RUN: nao consegui copiar %s para o scratch" % tree)
        os.makedirs(scratch + "/tree/logs", exist_ok=True)   # o import de daemons/admin_dashboard.py abre logs/admin_dashboard.log
        env, prof = child_env(scratch, workers), profile(scratch)
        if prof is None:
            stop("GTN-ISO: inerte perfil-do-gate (nao li gate_base_test_sandbox_profile de %s, ou o perfil nao tem o deny de rede / UMA so permissao de escrita no scratch)" % GUARD)
        verdict, txt = canary(prof, scratch, py, env)
        say("GTN-ISO: %s %s" % (verdict, txt) if verdict != "isolado" else "GTN-ISO: isolado (%s)" % txt)
        if verdict != "isolado":
            return 97
        rc, _ = supervise([sys.executable, "-c", "import time; b = b'x' * (96 << 20); time.sleep(30)"], env, None, 32 * 1024, 20)
        if rc != 137:
            stop("GTN-CAP: inerte vigia-sem-prova (um filho de 96M sob teto de 32M terminou com rc=%d em vez de 137: o teto de memoria nao esta sendo cobrado)" % rc)
        say("GTN-CAP: MemoryMax=%dM MemorySwapMax=0 workers=%d (mac: vigia de RSS do grupo do pytest, provado agora; swap do sistema NAO limitado; memory_pressure %d%% livre de %dM = %dM, reserva=%dM base=%dM por-worker=%dM cpus=%d)"
            % (ceil, workers, pct, total, avail, k["T64_RESERVE_MB"], k["T64_BASE_MB"], k["T64_PERWORKER_MB"], ncpu))
        a = list(pargs)
        for i in range(len(a) - 1):
            if a[i] == "-n" and a[i + 1] == "auto":
                a[i + 1] = str(workers)   # o conftest do WA corta `-n auto` em WA_PYTEST_MAX_WORKERS; explícito não depende dele
        if fast:
            a += ["-p", "gtn_fastcollect"]   # o xdist repassa o -p aos workers, que são quem coleta (ga-svly3kb.2.4)
        try:
            rc, peak = supervise(["nice", "-n", "10", SBX, "-p", prof, py, "-m", "pytest", "-p", "no:cacheprovider"] + a, env, scratch + "/tree", ceil * 1024, max(10, prazo - (time.time() - t0)))
        except OSError as e:
            stop("GTN-RUN: nao consegui iniciar o pytest (%s)" % e)
        say("GTN-PEAK: rss_max=%dM teto=%dM rc=%d" % (peak // 1024, ceil, rc))
        return rc
    finally:
        wipe(scratch)


def main():
    t0 = time.time()
    signal.signal(signal.SIGTERM, lambda *_: sys.exit(143))   # a order morta (prazo): o finally mata o grupo do pytest e apaga o scratch
    a, prazo = sys.argv[1:], E.get("MBP_RUN_TIMEOUT_S", "")
    if len(a) < 7 or (a[0], a[2], a[3], a[4], a[6]) != ("--host", "--repo", "wa", "--dir", "--") or E.get("HETZNER_ISOLATE") != "1" or not prazo.isdigit() or int(prazo) < 1:
        stop("GTN-RUN: uso invalido (RUN --host H --repo wa --dir ARVORE -- ARGS-DO-PYTEST, com HETZNER_ISOLATE=1 e MBP_RUN_TIMEOUT_S >= 1)")
    if not os.path.isdir(a[5]):
        stop("GTN-RUN: --dir %s nao e uma pasta" % a[5])
    return run(a[5], a[7:], int(prazo), t0)


if __name__ == "__main__":
    sys.exit(main())
