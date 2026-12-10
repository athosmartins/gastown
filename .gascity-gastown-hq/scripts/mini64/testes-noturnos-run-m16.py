#!/usr/bin/env python3
"""testes-noturnos-run-m16.py — UM lote da suíte noturna do WA, executado no mini 16 em vez do mini 64 (ga-c5qhbcz).

## Contents
  Por que · Contrato · O que faz · Fail-closed · Ambiente

POR QUE: a noite inteira rodava no 64 (8 processos, teto de 16 GB) junto da produção, que ali tem load 110-130 de madrugada: 11 de 13 lotes estouravam prazo ou orçamento (relatório de 12/10). O 16 fica ocioso à noite
  (o Pilot só manda construção code-only para ele). O orquestrador (hetzner-nightly-tests.sh: lotes, orçamento, relatório, comparação, confirmadas) CONTINUA no 64, sem alteração; só o PYTEST de cada lote vai para o 16.

CONTRATO: o mesmo do testes-noturnos-run.py (é o HZN_RUN do nightly): `RUN --host H --repo wa --dir ARVORE -- ARGS`, com HETZNER_ISOLATE=1 e MBP_RUN_TIMEOUT_S=<prazo do lote em s>. A saída é a do runner REAL no 16
  (as linhas GTN-ISO / GTN-CAP / GTN-PEAK / GTN-FAIL e o resumo do pytest), mais linhas `GTN-M16: ...` deste wrapper; o exit é o do runner (0/1 rodou, 97 não rodou, 124 prazo, 137 teto de RSS, 143 SIGTERM).
  Este wrapper NUNCA escreve GTN-ISO nem GTN-CAP: a prova de isolamento e de teto vem só do runner que rodou no 16 (sem ela o nightly descarta o lote como «sem prova»).

O QUE FAZ: (1) preflight por ssh: cria a pasta de trabalho, lê disco livre, trava e venv do WA no 16; (2) rsync da ÁRVORE do lote para o espelho persistente do 16 (`--delete`: o espelho é a árvore, nem mais nem menos; só o que mudou
  trafega nos lotes seguintes) e do pacote do runner (o runner, gtn_fastcollect, gtn_stable_ids e o quality-gate-guard, com o mesmo layout relativo: o runner acha os irmãos pelo próprio caminho); (3) roda o runner no 16 sob
  UMA trava (um lote por vez no 16), com o teto de memória/CPU afinado para o 16 (T64_* abaixo) e o que sobrou do prazo do lote.

FAIL-CLOSED: qualquer coisa que impeça o lote de começar COMPLETO (ssh, rsync, disco baixo, venv ausente, preflight ilegível, link que cai no meio) sai 98 com a razão na ÚLTIMA linha (o nightly a mostra) → «não rodou»,
  resultado descartado, nova tentativa; nunca verde. Erro inesperado do próprio wrapper (ssh/rsync ausente, bug) também sai 98, nunca o exit 1 de um traceback. 16 ocupado por um lote anterior que ainda corre → 95 (o nightly espera sem gastar tentativa). Prazo estourado antes de começar o pytest → 124. Não há fallback para o 64:
  a chave de voltar ao 64 é o arquivo `$CITY/.gc/testes-noturnos-local.on` (lida pelo testes-noturnos.sh, não por aqui).

AMBIENTE (todos opcionais): T64M16_SSH (athos@athoss-mac-mini-16.local) · T64M16_SSH_BIN (ssh) · T64M16_RSYNC_BIN (rsync) · T64M16_WA_REPO (/Users/athos/gt/whatsapp_automation: o venv vem dele) · T64M16_STAGE (pasta relativa à HOME do 16;
  .cache/m64n-m16) · T64M16_MIN_DISK_MB (6144) · T64M16_RESERVE_MB (2560) · T64M16_CEIL_MAX_MB (10240) · T64M16_BASE_MB (2048) · T64M16_PERWORKER_MB (1200) · T64M16_MAX_WORKERS (6) · T64M16_RETRY_S (5: espera, 0 a 600, entre as 3 tentativas do preflight) · T64M16_CPU_RESERVE (2): viram
  T64_RESERVE_MB, T64_CEIL_MAX_MB, T64_BASE_MB, T64_PERWORKER_MB, T64_MAX_WORKERS, T64_CPU_RESERVE do runner (mesma conta: workers = min((teto-base)/porworker, máx, ncpu-reserva), teto = min(livre-reserva, teto-máx)).
"""
import os
import re
import shlex
import signal
import subprocess
import sys
import time

E = os.environ
HERE = os.path.dirname(os.path.realpath(__file__))
ROOT = os.path.realpath(os.path.join(HERE, "..", ".."))   # a raiz do HQ: o layout relativo do pacote vem dela
BUNDLE = [   # tudo o que o runner lê dos irmãos (ver GUARD/PLUGIN/FASTCOLLECT em testes-noturnos-run.py)
    "scripts/mini64/testes-noturnos-run.py",
    "scripts/mini64/gtn_fastcollect.py",
    "scripts/gtn_stable_ids.py",
    "packs/town-deltas/assets/quality-gate-guard.sh",
]
SSH_OPTS = ["-o", "BatchMode=yes", "-o", "ConnectTimeout=15", "-o", "ServerAliveInterval=30", "-o", "ServerAliveCountMax=4"]
REMOTE_PATH = "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin"   # o ssh não interativo do 16 não traz /opt/homebrew/bin

CHILD = None   # o processo (grupo) em curso: o SIGTERM da order o derruba


def say(msg):
    print("GTN-M16: " + msg, flush=True)


def die(rc, msg):
    say(msg)   # a ÚLTIMA linha da saída é o que o nightly mostra como motivo
    sys.exit(rc)


def on_term(_sig, _frm):
    if CHILD is not None:
        try:
            os.killpg(CHILD.pid, signal.SIGTERM)
        except OSError:
            pass
    die(143, "SIGTERM: o lote foi interrompido no 64 (o runner no 16 acaba no prazo dele e solta a trava)")


def num(name, default):
    v = E.get(name, default)
    if not re.fullmatch(r"[0-9]+", v) or int(v) <= 0:
        die(97, "uso invalido: %s=%r não é um inteiro positivo" % (name, v))
    return int(v)


def run(cmd, timeout, capture=False):
    """Roda cmd num grupo próprio, com prazo. Devolve (rc, saída|None); rc None = prazo estourado (o grupo foi morto).
    Saída capturada vazia/ilegível é problema de quem lê: aqui só se devolve o que veio."""
    global CHILD
    CHILD = subprocess.Popen(cmd, stdin=subprocess.DEVNULL, stdout=subprocess.PIPE if capture else None,
                             stderr=subprocess.STDOUT if capture else None, start_new_session=True, universal_newlines=True)
    try:
        out, _ = CHILD.communicate(timeout=timeout)
        return CHILD.returncode, out
    except subprocess.TimeoutExpired:
        try:
            os.killpg(CHILD.pid, signal.SIGKILL)
        except OSError:
            pass
        CHILD.communicate()
        return None, None
    finally:
        CHILD = None


def main(argv):
    signal.signal(signal.SIGTERM, on_term)
    t0 = time.monotonic()
    # ---- contrato (o mesmo do runner: uso errado = 97, o pytest nem começa)
    if len(argv) < 7 or argv[0] != "--host" or argv[2] != "--repo" or argv[3] != "wa" or argv[4] != "--dir" or argv[6] != "--":
        die(97, "uso invalido: RUN --host H --repo wa --dir ARVORE -- ARGS")
    tree = argv[5]
    pargs = argv[7:]
    if E.get("HETZNER_ISOLATE") != "1":
        die(97, "uso invalido: HETZNER_ISOLATE=1 é obrigatório")
    total = num("MBP_RUN_TIMEOUT_S", "")
    if not os.path.isdir(tree):
        die(97, "uso invalido: --dir %s não é uma pasta" % tree)
    if not pargs:
        die(97, "uso invalido: sem argumentos para o pytest")
    left = lambda: total - (time.monotonic() - t0)

    ssh_target = E.get("T64M16_SSH", "athos@athoss-mac-mini-16.local")
    ssh_bin = E.get("T64M16_SSH_BIN", "ssh")
    rsync_bin = E.get("T64M16_RSYNC_BIN", "rsync")
    wa = E.get("T64M16_WA_REPO", "/Users/athos/gt/whatsapp_automation")
    stage = E.get("T64M16_STAGE", ".cache/m64n-m16")
    if not re.fullmatch(r"[A-Za-z0-9._][A-Za-z0-9._/-]*", stage) or ".." in stage.split("/"):
        die(97, "uso invalido: T64M16_STAGE=%r (pasta relativa à HOME do 16, sem ..)" % stage)
    if not re.fullmatch(r"/[A-Za-z0-9._/-]+", wa):
        die(97, "uso invalido: T64M16_WA_REPO=%r (caminho absoluto simples)" % wa)
    min_disk = num("T64M16_MIN_DISK_MB", "6144")
    try:   # vazio → 5 s (o padrão); ilegível/fora de 0..600 → 97 «uso invalido» antes de tocar na rede (um float() solto estouraria só na 2ª tentativa, com traceback e exit 1)
        retry_s = float(E.get("T64M16_RETRY_S", "5"))
        if not 0 <= retry_s <= 600:
            raise ValueError(retry_s)
    except ValueError:
        die(97, "uso invalido: T64M16_RETRY_S=%r (segundos, 0 a 600)" % E.get("T64M16_RETRY_S"))
    tun = {  # o que o runner lê (T64_*) afinado para o 16: 16 GB e 10 núcleos, com o resto do 16 (construtores, restore) a proteger
        "T64_RESERVE_MB": num("T64M16_RESERVE_MB", "2560"), "T64_CEIL_MAX_MB": num("T64M16_CEIL_MAX_MB", "10240"),
        "T64_BASE_MB": num("T64M16_BASE_MB", "2048"), "T64_PERWORKER_MB": num("T64M16_PERWORKER_MB", "1200"),
        "T64_MAX_WORKERS": num("T64M16_MAX_WORKERS", "6"), "T64_CPU_RESERVE": num("T64M16_CPU_RESERVE", "2"),
    }
    for f in BUNDLE:
        if not os.path.isfile(os.path.join(ROOT, f)):
            die(97, "uso invalido: falta %s no pacote do runner (%s)" % (f, ROOT))
    sshc = [ssh_bin] + SSH_OPTS
    sh_stage = '"$HOME"/' + shlex.quote(stage)   # a HOME é a do 16, expandida lá

    # ---- (1) preflight: pasta, disco, trava, venv. vazio/ilegível → 98 (não sei = não rodo)
    pre = ('S=%s; W=%s; mkdir -p "$S" || { echo "GTN-M16-PRE erro=mkdir"; exit 0; }; '
           'fk=$(df -k "$S" 2>/dev/null | awk \'NR==2{print $4}\'); '
           'case "$fk" in ""|*[!0-9]*) echo "GTN-M16-PRE erro=df"; exit 0 ;; esac; '
           'p=$(cat "$S/run.lock/pid" 2>/dev/null); l=free; if [ -n "$p" ] && kill -0 "$p" 2>/dev/null; then l=busy; fi; '
           'y=falta; [ -x "$W/venv/bin/python" ] && y=ok; '
           'echo "GTN-M16-PRE free_mb=$((fk/1024)) lock=$l py=$y"') % (sh_stage, shlex.quote(wa))
    for tentativa in range(3):   # o .local (mDNS) falha de vez em quando («Undefined error: 0»): 3 tentativas, 5 s entre elas, só para o que é de rede (rc 255 ou sem resposta)
        rc, out = run(sshc + [ssh_target, "bash -c " + shlex.quote(pre)], min(90, max(20, left())), capture=True)
        if rc not in (None, 255) or tentativa == 2:
            break
        time.sleep(retry_s)
    if rc is None:
        die(98, "preflight ssh sem resposta em 90s (%s)" % ssh_target)
    if rc != 0:
        die(98, "ssh para %s falhou (rc=%s): %s" % (ssh_target, rc, " ".join((out or "").split())[-160:] or "sem saída"))
    m = re.search(r"^GTN-M16-PRE free_mb=([0-9]+) lock=(free|busy) py=(ok|falta)$", out or "", re.M)
    if not m:
        why = re.search(r"^GTN-M16-PRE erro=(\w+)$", out or "", re.M)
        die(98, "preflight ilegível (%s): %s" % (why.group(1) if why else "sem a linha GTN-M16-PRE", " ".join((out or "").split())[-160:] or "sem saída"))
    free_mb, lock, py = int(m.group(1)), m.group(2), m.group(3)
    if lock == "busy":
        die(95, "16 ocupado: um lote anterior ainda corre lá (trava viva); espere, sem gastar tentativa")
    if py != "ok":
        die(98, "o venv do WA no 16 não existe (%s/venv/bin/python)" % wa)
    if free_mb < min_disk:
        die(98, "disco do 16 baixo: %d MB livres (< %d MB)" % (free_mb, min_disk))
    say("%s: %d MB de disco livre, trava livre, venv ok" % (ssh_target, free_mb))

    # ---- (2) a árvore do lote e o pacote do runner
    rs = [rsync_bin, "-a", "--timeout=120", "-e", " ".join(shlex.quote(x) for x in sshc)]
    tmo = max(60, min(900, left() * 0.5))
    rc, _ = run(rs + ["--delete", tree.rstrip("/") + "/", "%s:%s/tree/" % (ssh_target, stage)], tmo)
    if rc is None:
        die(98, "rsync da árvore estourou %ds" % tmo)
    if rc != 0:
        die(98, "rsync da árvore para o 16 falhou (rc=%s)" % rc)
    cwd = os.getcwd()
    try:
        os.chdir(ROOT)   # -R com caminhos relativos a ./ mantém o layout (scripts/mini64/..., packs/town-deltas/assets/...)
        rc, _ = run(rs + ["-R"] + ["./" + f for f in BUNDLE] + ["%s:%s/bundle/" % (ssh_target, stage)], 120)
    finally:
        os.chdir(cwd)
    if rc is None or rc != 0:
        die(98, "rsync do pacote do runner para o 16 falhou (rc=%s)" % rc)
    if left() < 60:
        die(124, "o prazo do lote (%ds) acabou antes de o pytest começar (árvore e pacote levaram %ds)" % (total, total - left()))
    say("árvore e pacote no 16 em %ds; workers e teto saem da memória livre de lá, agora" % (time.monotonic() - t0))

    # ---- (3) o lote, sob UMA trava; a trava solta quando o runner acaba (ou quando o 16 reinicia)
    run_script = (
        'S=%s; L="$S/run.lock"; '
        'if ! mkdir "$L" 2>/dev/null; then p=$(cat "$L/pid" 2>/dev/null); '
        'if [ -n "$p" ] && kill -0 "$p" 2>/dev/null; then echo "GTN-M16: 16 ocupado: trava viva (pid $p)"; exit 95; fi; '
        'rm -f "$L/pid"; rmdir "$L" 2>/dev/null; mkdir "$L" 2>/dev/null || { echo "GTN-M16: não consegui a trava $L"; exit 98; }; fi; '
        'echo $$ > "$L/pid"; trap \'rm -f "$L/pid"; rmdir "$L" 2>/dev/null\' EXIT; '
        'env PATH=%s HETZNER_ISOLATE=1 MBP_RUN_TIMEOUT_S=%d HZN_WA_REPO=%s %s '
        '%s/venv/bin/python -I "$S/bundle/scripts/mini64/testes-noturnos-run.py" --host linux --repo wa --dir "$S/tree" -- %s; '
        'rc=$?; exit $rc'
    ) % (sh_stage, shlex.quote(REMOTE_PATH), int(left()), shlex.quote(wa), " ".join("%s=%d" % kv for kv in sorted(tun.items())),
         shlex.quote(wa), " ".join(shlex.quote(a) for a in pargs))
    lim = int(left() + 180)   # o prazo restante + 180 s de folga para o runner no 16 se encerrar sozinho; o aviso abaixo cita esta mesma conta, não uma recalculada depois
    rc, _ = run(sshc + [ssh_target, "bash -c " + shlex.quote(run_script)], lim)
    if rc is None:
        die(98, "o ssh do lote não voltou em %ds (o runner no 16 acaba no prazo dele); resultado descartado" % lim)
    if rc == 255:
        die(98, "o ssh para o 16 caiu no meio do lote (rc=255); resultado descartado")
    sys.exit(rc)   # o exit do runner: 0/1 rodou, 95 ocupado, 97 não rodou, 124 prazo, 137 teto, 143 SIGTERM


if __name__ == "__main__":
    try:
        main(sys.argv[1:])
    except Exception as e:   # ssh/rsync ausente (Popen), disco do 64 cheio, bug: um traceback sairia 1 = «o pytest rodou», e sem GTN-ISO viraria «sem prova» em vez de «não rodou»
        die(98, "erro inesperado no wrapper (%s: %s); o lote não rodou" % (type(e).__name__, " ".join(str(e).split())[:160]))
