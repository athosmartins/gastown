#!/usr/bin/env python3
"""Selftest do fechamento «sem saber, não reinicia» do witness-context-check (ga-s7n0hge: os 4 achados RARO que o gate deixou passar em ga-evyp9le.1).

## Contents
- dry-run (inspeção sem rastro) · a trava do reinício (razão honesta, gravação obrigatória, cidade) · chaves de desligar · a fórmula quando o checador não rodou · docs

Hermético como witness-context-check.selftest.py: claude home, cidade e `ps` são falsos, e este processo faz o papel do claude. Diferente dele, NÃO para no 1º caso vermelho:
cada caso é contado e o fim diz quais falharam (é o que mostra, achado por achado, o que o código de hoje faz de errado).

Uso: python3 witness-context-check-failclosed.selftest.py   (exit 0 = tudo passou; 1 = algum caso falhou; 2 = o script a testar não existe ou o ambiente não roda o teste)
WCC_UNDER_TEST=<arquivo> / WCC_FORMULA_UNDER_TEST=<arquivo> / WCC_RUNBOOK_UNDER_TEST=<arquivo> rodam o mesmo teste contra outra cópia.
"""
import atexit
import importlib.util
import json
import os
import resource
import shutil
import subprocess
import sys
import tempfile
import uuid
from pathlib import Path

try:
    import tomllib
except ImportError:  # sem tomllib (< 3.11) a seção da fórmula não tem como rodar: é falha do ambiente, não «passou»
    print("FATAL: python sem tomllib (>= 3.11): a seção da fórmula não roda", file=sys.stderr)
    sys.exit(2)

AQUI = Path(__file__).resolve().parent
HQ = AQUI.parents[3]  # .../.gascity-gastown-hq (este arquivo mora em packs/town-deltas/assets/scripts)
SCRIPT = Path(os.environ.get("WCC_UNDER_TEST") or AQUI / "witness-context-check.py")
FORMULA = Path(os.environ.get("WCC_FORMULA_UNDER_TEST") or AQUI.parent.parent / "formulas" / "mol-witness-patrol.toml")
RUNBOOK = Path(os.environ.get("WCC_RUNBOOK_UNDER_TEST") or HQ / "docs" / "runbooks" / "witness-context-restart.md")
CHECKER_REL = "packs/town-deltas/assets/scripts/witness-context-check.py"
OLD_SLUG = "same-conversation-after-restart"  # a razão antiga: dizia «o reinício aconteceu e não trocou a conversa», o que o log não sabe
NEW_SLUG = "restart-already-decided"
for need in (SCRIPT, FORMULA, RUNBOOK):
    if not need.is_file():
        print("FATAL: arquivo a testar não encontrado: %s" % need, file=sys.stderr)
        sys.exit(2)
TMP = Path(tempfile.mkdtemp(prefix="wcc-failclosed."))
atexit.register(shutil.rmtree, str(TMP), ignore_errors=True)
ROOT = os.geteuid() == 0  # chmod 000 não barra o root: os casos de permissão são pulados (e ditos)
ok, failed = 0, []


def check(cond, nome):
    global ok
    if cond:
        ok += 1
        print("  ✓", nome)
    else:
        failed.append(nome)
        print("  ✗", nome)


def usage(total, cc=1000):
    return {"input_tokens": 3, "cache_creation_input_tokens": cc, "cache_read_input_tokens": total - 3 - cc, "output_tokens": 40}


def asst(total):
    return {"type": "assistant", "message": {"id": "m%d" % total, "role": "assistant", "model": "claude-sonnet-5-5", "content": [{"type": "text", "text": "x"}], "usage": usage(total)}}


_n = [0]


class World:
    """Um claude home, uma cidade e uma conversa, num diretório só deste caso."""

    def __init__(self):
        _n[0] += 1
        self.root = TMP / ("w%d" % _n[0])
        self.home, self.city = self.root / "claude", self.root / "city"
        (self.home / "sessions").mkdir(parents=True)
        (self.home / "projects" / "p").mkdir(parents=True)
        (self.city / ".gc" / "logs").mkdir(parents=True)
        self.sid = str(uuid.uuid4())
        self.log = self.city / ".gc" / "logs" / "witness-context.log"

    def conv(self, *totals, pid=None):
        """Registra uma sessão (este processo, ou o `pid` dado) e grava uma conversa cujos requests carregaram `totals` tokens, em ordem."""
        pid = os.getpid() if pid is None else pid
        (self.home / "sessions" / ("%d.json" % pid)).write_text(json.dumps({"pid": pid, "sessionId": self.sid, "kind": "interactive"}))
        with open(self.home / "projects" / "p" / (self.sid + ".jsonl"), "w") as fh:
            for t in totals:
                fh.write(json.dumps(asst(t)) + "\n")
        return self

    def latch(self):
        """Uma linha verdict=restart deste sid no log: o reinício já foi decidido para esta conversa."""
        self.log.write_text("2026-12-17T10:00:00Z agent=x witness-context: verdict=restart reason=over-budget sid=%s\n" % self.sid)
        return self


def fresh():
    """Conversa de 65k -> 200k (acima do teto, com crescimento): o checador decide restart, se nada o segurar."""
    return World().conv(65000, 200000)


def run(w, env=None, args=(), preexec=None):
    """Roda o checador de verdade, com este processo como o claude. -> (processo, campos da linha witness-context)."""
    e = {k: v for k, v in os.environ.items() if not k.startswith(("WITNESS_CTX_", "CLAUDE_CONFIG_DIR", "GC_"))}
    e.update(CLAUDE_CONFIG_DIR=str(w.home), GC_CITY_PATH=str(w.city), WITNESS_CTX_MIN_AGE="0")
    e.update(env or {})
    p = subprocess.run([sys.executable, "-I", str(SCRIPT), *args], env=e, capture_output=True, text=True, timeout=60, preexec_fn=preexec)
    # vazio → sem linha witness-context na saída: os campos saem {} e cada caso que depende deles fica vermelho; falhou/ilegível → o mesmo (o caso nomeia o que esperava)
    line = next((ln for ln in reversed(p.stdout.splitlines()) if ln.startswith("witness-context:")), "")
    return p, dict(t.split("=", 1) for t in line[len("witness-context:"):].split() if "=" in t)


def log_text(w):
    # vazio → "" (sem log ainda: nada foi gravado); falhou/ilegível → "<ilegivel>", que nenhum caso aceita como «sem rastro»
    try:
        return w.log.read_text()
    except FileNotFoundError:
        return ""
    except OSError:
        return "<ilegivel>"


def no_trace(w):
    return not w.log.exists() or log_text(w) == ""


# ── 1. dry-run: inspecionar à mão não deixa rastro (achado 1) ──────────────────────────────────────────────────────────────────────────────────
print("1. dry-run — inspecionar à mão não muda o estado")
w = fresh()
p, r = run(w, args=["--dry-run"])
check(p.returncode == 10 and r.get("verdict") == "restart" and r.get("reason") == "over-budget" and r.get("dry_run") == "1",
      "1a. --dry-run acima do teto dá a MESMA decisão do run de verdade (restart, exit 10) e a linha diz dry_run=1, para ninguém confundir a cópia com um run real")
check(no_trace(w), "1b. o --dry-run não grava NADA no log (um run à mão dentro de um witness gravava verdict=restart com o sid dele)")
p2, r2 = run(w)
check(p2.returncode == 10 and r2.get("verdict") == "restart" and log_text(w).count("verdict=restart") == 1,
      "1c. o run de verdade logo depois ainda decide restart (o dry-run não deixou trava) e ESSE grava a linha")
w = fresh().latch()
antes = log_text(w)
p, r = run(w, args=["--dry-run"])
check(p.returncode == 0 and r.get("reason") == NEW_SLUG and log_text(w) == antes, "1d. --dry-run com a trava já gravada: diz a razão e NÃO acrescenta linha (hoje cada run acrescenta uma)")
w = World()  # nenhum registro de sessão: não dá para medir
p, r = run(w, args=["--dry-run"])
check(p.returncode == 3 and r.get("verdict") == "unknown" and r.get("dry_run") == "1" and no_trace(w), "1e. --dry-run que não consegue medir: unknown (exit 3), dry_run=1 e nada no log")
p = subprocess.run([sys.executable, "-I", str(SCRIPT), "--qualquer"], capture_output=True, text=True, timeout=30)
check(p.returncode == 2 and "--dry-run" in p.stderr, "1f. argumento desconhecido continua sendo uso errado (exit 2, nunca 10) e a mensagem de uso apresenta o --dry-run")

# ── 2. a trava do reinício diz só o que sabe (achado 2) ────────────────────────────────────────────────────────────────────────────────────────
print("2. a trava do reinício não afirma o que o log não sabe")
w = fresh().latch()
p, r = run(w)
check(p.returncode == 0 and r.get("verdict") == "stay" and r.get("reason") == NEW_SLUG,
      "2a. restart já decidido para ESTE sid: stay %s (a linha do log só prova que o reinício foi DECIDIDO, não que o pedido rodou nem que a conversa continuou igual)" % NEW_SLUG)
check(log_text(w).count("reason=" + NEW_SLUG) == 1 and OLD_SLUG not in log_text(w), "2b. o run de verdade registra a razão nova no log, e a antiga não aparece mais em linha nenhuma")

# ── 3. a linha da trava TEM de estar gravada antes de qualquer reinício (achado 3) e a cidade tem de existir (achado 4) ────────────────────────────
print("3. sem poder gravar a trava, não reinicia")
w = fresh()
shutil.rmtree(w.city / ".gc" / "logs")
p, r = run(w)
check(p.returncode == 3 and r.get("verdict") == "unknown" and r.get("reason") == "restart-log-unwritable" and r.get("sid") == w.sid and r.get("tokens") == "200000",
      "3a. sem .gc/logs: unknown restart-log-unwritable (exit 3) — a medição fica na linha, mas o reinício NÃO sai (guarda de premissa cega + nada no log = giro invisível)")
if not ROOT:
    w = fresh()
    os.chmod(w.log.parent, 0o555)
    p, r = run(w)
    os.chmod(w.log.parent, 0o755)
    check(p.returncode == 3 and r.get("reason") == "restart-log-unwritable", "3b. diretório do log sem permissão de escrita: unknown restart-log-unwritable, nunca restart")
else:
    print("  - 3b. pulado (root)")


def sem_cota_de_arquivo():
    # o log abre, mas nenhum byte cabe (RLIMIT_FSIZE = 0, o que o disco cheio faz): o erro só aparece na hora de gravar/fechar
    resource.setrlimit(resource.RLIMIT_FSIZE, (0, 0))


w = fresh()
p, r = run(w, preexec=sem_cota_de_arquivo)
check(p.returncode == 3 and r.get("reason") == "restart-log-unwritable" and r.get("verdict") == "unknown",
      "3c. o log abre mas a gravação falha (disco cheio): unknown restart-log-unwritable — o erro de gravação não é engolido")
w = fresh()
p, r = run(w, env={"GC_CITY_PATH": ""})
check(p.returncode == 3 and r.get("verdict") == "unknown" and r.get("reason") == "no-city-path" and r.get("tokens") == "200000",
      "3d. GC_CITY_PATH vazio acima do teto: unknown no-city-path (exit 3) — sem cidade não há log nem chave de arquivo para consultar, então não reinicia (hoje: restart sem rastro)")
w = World().conv(60000, 100000)
p, r = run(w, env={"GC_CITY_PATH": ""})
check(p.returncode == 0 and r.get("verdict") == "stay" and r.get("reason") == "under-budget", "3e. GC_CITY_PATH vazio e abaixo do teto: continua stay under-budget (a cidade só é exigida por quem vai reiniciar)")
w = fresh()
p, r = run(w)
check(p.returncode == 10 and r.get("verdict") == "restart" and log_text(w).count("verdict=restart") == 1 and ("sid=" + w.sid) in log_text(w),
      "3f. com o log gravável nada muda: restart (exit 10) e a linha da trava está no log quando o checador volta")

# ── 4. as chaves de desligar falham para o lado de NÃO reiniciar (achado 4) ────────────────────────────────────────────────────────────────────
print("4. chaves de desligar")
for val in ("off", "OFF", "False", "no", " 0 ", "disabled"):
    w = fresh()
    p, r = run(w, env={"WITNESS_CTX_RESTART": val})
    check(p.returncode == 0 and r.get("verdict") == "off" and r.get("reason") == "kill-switch-env" and no_trace(w), "4a. WITNESS_CTX_RESTART=%r desliga (off, exit 0, sem log)" % val)
for val in ("banana", "2", "of"):
    w = fresh()
    p, r = run(w, env={"WITNESS_CTX_RESTART": val})
    check(p.returncode == 0 and r.get("verdict") == "off" and r.get("reason") == "kill-switch-env-unrecognized" and no_trace(w),
          "4b. WITNESS_CTX_RESTART=%r não é um valor que se entenda: off com razão própria (a chave existe e não dá para ler: o estado inerte é não reiniciar)" % val)
for val in ("", "  ", "1", "on", "TRUE", "yes"):
    w = fresh()
    p, r = run(w, env={"WITNESS_CTX_RESTART": val})
    check(p.returncode == 10 and r.get("verdict") == "restart", "4c. WITNESS_CTX_RESTART=%r deixa o checador LIGADO (vazio ou um «ligado» explícito)" % val)
w = fresh()
(w.city / ".gc" / "no-witness-ctx-restart").write_text("")
p, r = run(w)
check(p.returncode == 0 and r.get("reason") == "kill-switch-file", "4d. o arquivo .gc/no-witness-ctx-restart continua desligando")

spec = importlib.util.spec_from_file_location("wcc_failclosed", SCRIPT)
m = importlib.util.module_from_spec(spec)
spec.loader.exec_module(m)
w = World().conv(65000, 200000, pid=os.getppid())  # no processo: o claude de mentira é o PAI deste teste
kill = os.path.join(str(w.city), ".gc", "no-witness-ctx-restart")
real_stat, real_lstat = os.stat, os.lstat


def nega_a_chave(real):
    def f(path, *a, **kw):
        if isinstance(path, (str, bytes, os.PathLike)) and os.fsdecode(path) == kill:
            raise PermissionError(13, "Permission denied", kill)  # a chave de arquivo existe ou não, mas este processo não consegue dizer
        return real(path, *a, **kw)
    return f


os.stat, os.lstat = nega_a_chave(real_stat), nega_a_chave(real_lstat)
try:
    # vazio → n/a; falhou/ilegível → qualquer coisa que não seja unknown aqui é o defeito (a chave ilegível lida como «ausente» deixava o reinício LIGADO)
    verdict, reason, _ = m.evaluate({"GC_CITY_PATH": str(w.city), "CLAUDE_CONFIG_DIR": str(w.home), "WITNESS_CTX_MIN_AGE": "0"})
except Exception as ex:  # um traceback aqui também é «não pôde decidir»: o caso vira vermelho com o motivo à vista
    verdict, reason = "crash", type(ex).__name__
finally:
    os.stat, os.lstat = real_stat, real_lstat
check(verdict == "unknown" and reason == "kill-switch-file-unreadable",
      "4e. a chave de arquivo existe mas NÃO dá para ler (permissão): unknown kill-switch-file-unreadable, nunca restart (lida como «ausente» deixava o reinício ligado; obtido: %s/%s)" % (verdict, reason))

# ── 5. a fórmula: o checador que não rodou tem de aparecer (achado 4, o passo 5 do next-iteration) ─────────────────────────────────────────────
print("5. a fórmula diz quando o checador não rodou")


def step5_block(path):
    # vazio → ("", motivo): a âncora «**5.» ou a cerca ```bash não existe e a seção inteira fica vermelha; falhou/ilegível → o mesmo (TOML que não parseia vira o motivo, nunca um passe)
    try:
        d = tomllib.loads(Path(path).read_text(encoding="utf-8"))
        st = next(s for s in d["steps"] if s["id"] == "next-iteration")
        lines = st["description"].split("\n")
        at = [i for i, ln in enumerate(lines) if ln.startswith("**5.")]
        if len(at) != 1:
            return "", "âncora **5. achada %d vezes" % len(at)
        out, dentro = [], False
        for ln in lines[at[0] + 1:]:
            if not dentro and ln == "```bash":
                dentro = True
                continue
            if dentro and ln == "```":
                return "\n".join(out), ""
            if dentro:
                out.append(ln)
        return "", "cerca ```bash sem fechamento"
    except (OSError, ValueError, StopIteration, KeyError) as ex:
        return "", "%s: %s" % (type(ex).__name__, ex)


block, why = step5_block(FORMULA)
check(bool(block), "5.0 o bloco do passo 5 do next-iteration foi achado%s" % ((" (" + why + ")") if why else ""))
blockfile = TMP / "step5.sh"
blockfile.write_text(block + "\n")


def run_block(rc, city_mode):
    """O bloco do passo 5 com um gc de mentira (só anota o que lhe pediram) e um checador de mentira que sai com `rc` (None = sem arquivo). -> (processo, nº de reinícios)."""
    _n[0] += 1
    d = TMP / ("blk%d" % _n[0])
    (d / "bin").mkdir(parents=True)
    gc = d / "bin" / "gc"
    gc.write_text('#!/bin/sh\nprintf "GC %s\\n" "$*" >> "$WORLD_SPY"\nexit 0\n')
    gc.chmod(0o755)
    city = d / "city"
    if rc is not None:
        (city / CHECKER_REL).parent.mkdir(parents=True)
        (city / CHECKER_REL).write_text('import sys\nprint("witness-context: verdict=stub")\nsys.exit(%d)\n' % rc)
    spy = d / "spy"
    spy.write_text("")
    env = dict(os.environ, PATH=str(d / "bin") + os.pathsep + os.environ.get("PATH", ""), WORLD_SPY=str(spy))
    env.pop("GC_CITY_PATH", None)
    if city_mode == "set":
        env["GC_CITY_PATH"] = str(city)
    elif city_mode == "empty":
        env["GC_CITY_PATH"] = ""
    p = subprocess.run(["bash", str(blockfile)], cwd=str(d), env=env, capture_output=True, text=True, timeout=60)
    # vazio → 0 reinícios (o gc de mentira nunca foi chamado); falhou/ilegível → o spy é nosso e existe: sem leitura que falhe sem derrubar o teste
    return p, spy.read_text().count("GC runtime request-restart\n")


if block:
    for mode in ("empty", "unset"):
        p, n = run_block(10, mode)
        check(n == 0 and "witness-context: verdict=unknown reason=no-city-path" in p.stdout,
              "5a. GC_CITY_PATH %s: não reinicia E diz na saída `verdict=unknown reason=no-city-path` (hoje o python sai 2 e o passo lê «fica», sem uma linha)" % ("vazio" if mode == "empty" else "ausente"))
    p, n = run_block(None, "set")
    check(n == 0 and "witness-context: verdict=unknown reason=checker-failed rc=2" in p.stdout,
          "5b. o arquivo do checador não existe: não reinicia E diz `reason=checker-failed rc=2` (era só o erro do python no stderr)")
    for rc in (1, 2, 137):
        p, n = run_block(rc, "set")
        check(n == 0 and ("witness-context: verdict=unknown reason=checker-failed rc=%d" % rc) in p.stdout, "5c. o checador sai %d: não reinicia E a saída diz `reason=checker-failed rc=%d`" % (rc, rc))
    for rc in (0, 3, 10):
        p, n = run_block(rc, "set")
        check("checker-failed" not in p.stdout and "no-city-path" not in p.stdout and n == (1 if rc == 10 else 0),
              "5d. o checador sai %d (resposta dele mesmo): a fórmula não acrescenta aviso, e reinicia %s" % (rc, "uma vez" if rc == 10 else "nunca"))

# ── 6. docs: o runbook ensina a inspecionar sem gravar e não fala mais a razão antiga ──────────────────────────────────────────────────────────
print("6. docs")
# vazio → "" (arquivo vazio: os casos abaixo ficam vermelhos); falhou/ilegível → o arquivo foi achado lá em cima; um erro de leitura derruba o teste com traceback (exit 1), nunca um passe
doc, src = RUNBOOK.read_text(encoding="utf-8"), SCRIPT.read_text(encoding="utf-8")
check("--dry-run" in doc, "6a. o runbook diz como inspecionar sem gravar (--dry-run)")
check("--dry-run" in src.split('"""')[1], "6b. o docstring do checador apresenta o --dry-run")
check(NEW_SLUG in doc and NEW_SLUG in src, "6c. a razão %s está no checador e no runbook" % NEW_SLUG)
check(OLD_SLUG not in doc and OLD_SLUG not in src, "6d. a razão antiga (%s) não sobrou em lugar nenhum: o runbook mandava olhar o wake_mode por um reinício que talvez nem tenha rodado" % OLD_SLUG)

print()
if failed:
    for nome in failed:
        print("  - " + nome[:150])
    print("SELFTEST FAIL (%d failed, %d ok)" % (len(failed), ok))  # a linha-resumo é a ÚLTIMA: é a que o --expect do repro-lock e quem lê o fim da saída enxergam
    sys.exit(1)
print("SELFTEST PASS (%d ok)" % ok)
