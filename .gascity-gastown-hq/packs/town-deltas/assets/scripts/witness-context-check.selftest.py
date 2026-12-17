#!/usr/bin/env python3
"""Selftest do witness-context-check (ga-evyp9le.1). Hermético: claude home, cidade e `ps` são falsos; o PRÓPRIO processo deste teste faz o papel do claude
(o script sobe a árvore de pais até achar o registro da sessão, e o pai dele é este processo).

## Contents
- decisão · terceiro estado (cada leitura que pode falhar) · config e kill switches · guarda de premissa e log · unidade e exceção · mutantes

Uso: python3 witness-context-check.selftest.py   (exit 0 = passou; 2 = o script a testar não existe)
WCC_UNDER_TEST=<arquivo> roda o mesmo selftest contra outro arquivo (doutrina #7: um teste que só passa não prova nada; a seção «mutantes» faz isso sozinha).
"""
import atexit
import contextlib
import importlib.util
import io
import json
import os
import shutil
import subprocess
import sys
import tempfile
import uuid
from pathlib import Path

AQUI = Path(__file__).resolve().parent
SCRIPT = Path(os.environ.get("WCC_UNDER_TEST") or AQUI / "witness-context-check.py")
if not SCRIPT.is_file():
    print("FATAL: script under test not found: %s" % SCRIPT, file=sys.stderr)
    sys.exit(2)
TMP = Path(tempfile.mkdtemp(prefix="wcc-selftest."))
atexit.register(shutil.rmtree, str(TMP), ignore_errors=True)
ROOT = os.geteuid() == 0  # chmod 000 não barra o root: os casos de permissão são pulados (e ditos)
ok = 0


def check(cond, nome):
    global ok
    assert cond, nome
    print("  ✓", nome)
    ok += 1


def usage(total, cc=1000):
    return {"input_tokens": 3, "cache_creation_input_tokens": cc, "cache_read_input_tokens": total - 3 - cc, "output_tokens": 40}


def asst(total, model="claude-sonnet-5-5", **extra):
    rec = {"type": "assistant", "message": {"id": "m%d" % total, "role": "assistant", "model": model, "content": [{"type": "text", "text": "x"}], "usage": usage(total)}}
    rec.update(extra)
    return rec


def zero_usage(rec):
    rec["message"]["usage"] = {"input_tokens": 0, "cache_creation_input_tokens": 0, "cache_read_input_tokens": 0, "output_tokens": 0}
    return rec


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

    def register(self, pid=None, sid=None, mtime=None, raw=None):
        pid = os.getpid() if pid is None else pid
        p = self.home / "sessions" / ("%d.json" % pid)
        p.write_text(raw if raw is not None else json.dumps({"pid": pid, "sessionId": sid or self.sid, "kind": "interactive"}))
        if mtime is not None:
            os.utime(p, (mtime, mtime))
        return p

    def transcript(self, lines):
        p = self.home / "projects" / "p" / (self.sid + ".jsonl")
        with open(p, "wb") as fh:
            for ln in lines:
                fh.write(ln if isinstance(ln, bytes) else (ln if isinstance(ln, str) else json.dumps(ln)).encode())
                fh.write(b"\n")
        return p

    def conv(self, *totals, **reg):
        """Registra esta sessão (este processo) e grava uma conversa cujos requests carregaram `totals` tokens, em ordem."""
        self.register(**reg)
        self.transcript([asst(t) for t in totals])
        return self


def fresh():
    """Conversa de 65k -> 200k (acima do teto, com crescimento). Cada caso que REINICIA usa o seu: o restart grava o sid no log e a guarda de premissa leria isso no caso seguinte."""
    return World().conv(65000, 200000)


def run(w, env=None, via_sh=False, fake_ps=None, script=None, min_age="0", args=()):
    e = {k: v for k, v in os.environ.items() if not k.startswith(("WITNESS_CTX_", "CLAUDE_CONFIG_DIR", "GC_"))}
    e.update(CLAUDE_CONFIG_DIR=str(w.home), GC_CITY_PATH=str(w.city), WITNESS_CTX_MIN_AGE=min_age)
    if fake_ps is not None:
        (w.root / "bin").mkdir(exist_ok=True)
        f = w.root / "bin" / "ps"
        f.write_text("#!/bin/sh\n" + fake_ps + "\n")
        f.chmod(0o755)
        e["PATH"] = str(w.root / "bin") + os.pathsep + e.get("PATH", "")
    e.update(env or {})
    cmd = [sys.executable, "-I", str(script or SCRIPT), *args]
    if via_sh:
        cmd = ["sh", "-c", '"$0" "$@"; exit $?'] + cmd  # o pai do script passa a ser um sh; o claude de mentira (este processo) é o avô
    p = subprocess.run(cmd, env=e, capture_output=True, text=True, timeout=60)
    line = next((ln for ln in reversed(p.stdout.splitlines()) if ln.startswith("witness-context:")), "")
    return p, dict(t.split("=", 1) for t in line[len("witness-context:"):].split() if "=" in t)


# ── cenários reusados pelos mutantes ──────────────────────────────────────────────────────────────────────────────────────────────────────────
def sc_growth_guard(script=None):
    p, r = run(World().conv(260000, 280000), script=script)  # a base já passa do teto: sem o piso de crescimento isto reiniciaria a cada ciclo
    return p.returncode == 0 and r.get("reason") == "growth-below-min"


def sc_unknown_is_not_stay(script=None):
    p, r = run(World(), script=script)  # nenhum registro de sessão: não dá para medir
    return p.returncode == 3 and r.get("verdict") == "unknown"


def sc_synthetic_ignored(script=None):
    w = World().conv(65000, 200000)
    syn_some = asst(0, model="<synthetic>")  # sintético com usage VÁLIDO e não-zero: só o filtro de modelo o segura
    syn_some["message"]["usage"] = {"input_tokens": 5, "cache_creation_input_tokens": 0, "cache_read_input_tokens": 0, "output_tokens": 1}
    with open(w.home / "projects" / "p" / (w.sid + ".jsonl"), "a") as fh:
        for rec in (zero_usage(asst(0, model="<synthetic>")), syn_some, zero_usage(asst(0))):  # o stub real do CLI; o sintético não-zero; modelo real com usage zerado (só o filtro «contexto > 0»)
            fh.write(json.dumps(rec) + "\n")
    p, r = run(w, script=script)
    return p.returncode == 10 and r.get("tokens") == "200000"


def sc_stale_registry(script=None):
    p, r = run(World().conv(65000, 200000, mtime=1_000_000_000), script=script)  # anos mais velho que o processo: sobra de um dono antigo deste pid
    return p.returncode == 3 and r.get("reason") == "no-claude-in-ancestry"


def sc_strict_max(script=None):
    p, r = run(World().conv(60000, 150000), script=script)  # exatamente no teto: ainda cabe
    return p.returncode == 0 and r.get("reason") == "under-budget"


def sc_premise_guard(script=None):
    w = fresh()
    w.log.write_text("2026-12-17T10:00:00Z agent=x witness-context: verdict=restart reason=over-budget sid=%s\n" % w.sid)
    p, r = run(w, script=script)
    return p.returncode == 0 and r.get("reason") == "restart-already-decided"  # ga-s7n0hge: a linha só prova que o reinício foi DECIDIDO (o pedido pode nem ter rodado)


def sc_min_age(script=None):
    p, r = run(fresh(), script=script, min_age="86400")  # este processo tem segundos de vida
    return p.returncode == 0 and r.get("reason") == "session-too-young"


def sc_bad_cfg_not_off(script=None):
    p, r = run(fresh(), env={"WITNESS_CTX_MAX_TOKENS": "abc"}, script=script)  # valor torto = o padrão, não «sem limite»
    return p.returncode == 10 and r.get("cfg_bad") == "WITNESS_CTX_MAX_TOKENS"


# ── ga-s7n0hge: as guardas «sem saber, não reinicia» (a prova de que cada uma pega o seu defeito está em witness-context-check-failclosed.selftest.py; aqui ficam os mutantes) ──
def sc_latch_must_be_written(script=None):
    w = fresh()
    shutil.rmtree(w.city / ".gc" / "logs")  # sem onde gravar a trava
    p, r = run(w, script=script)
    return p.returncode == 3 and r.get("reason") == "restart-log-unwritable"


def sc_no_city_no_restart(script=None):
    p, r = run(fresh(), env={"GC_CITY_PATH": ""}, script=script)  # sem cidade não há log nem chave de arquivo
    return p.returncode == 3 and r.get("reason") == "no-city-path"


def sc_garbled_switch_stops(script=None):
    p, r = run(fresh(), env={"WITNESS_CTX_RESTART": "banana"}, script=script)  # a chave que ninguém consegue ler PARA o reinício
    return p.returncode == 0 and r.get("verdict") == "off" and r.get("reason") == "kill-switch-env-unrecognized"


def sc_dry_run_writes_nothing(script=None):
    w = fresh()
    p, r = run(w, script=script, args=["--dry-run"])
    return p.returncode == 10 and r.get("dry_run") == "1" and not w.log.exists()


print("decisão")
w = World().conv(60000, 100000)
p, r = run(w)
check(p.returncode == 0 and r["verdict"] == "stay" and r["reason"] == "under-budget" and r["tokens"] == "100000" and r["first"] == "60000" and not w.log.exists(),
      "1. abaixo do teto: stay, exit 0, e NADA no log (um ciclo parado não escreve)")
w = World().conv(65000, 120000, 181234)
p, r = run(w)
log = w.log.read_text()
check(p.returncode == 10 and r["verdict"] == "restart" and r["reason"] == "over-budget" and r["tokens"] == "181234" and r["growth"] == "116234" and r["sid"] == w.sid
      and "verdict=restart" in log and ("sid=" + w.sid) in log and log.count("\n") == 1,
      "2. acima do teto com crescimento: restart, exit 10, com tokens, crescimento e o sid; o reinício fica no log (uma linha) — é o que a guarda de premissa lê depois")
check(sc_strict_max(), "3. exatamente no teto NÃO reinicia (o teto é estrito: > e não >=)")
p, r = run(World().conv(110001, 150001))
check(p.returncode == 10 and r["growth"] == "40000", "4. crescimento exatamente no piso (40000) reinicia (>=)")
p, r = run(World().conv(110002, 150001))
check(p.returncode == 0 and r["reason"] == "growth-below-min" and r["growth"] == "39999", "5. um token abaixo do piso de crescimento: stay")
check(sc_growth_guard(), "6. base acima do teto (260k) e pouco crescimento: stay — sem isto, base > teto reiniciaria a cada ciclo (o loop de compactação de 31/08, em versão reinício)")
p, r = run(World().conv(260000, 310000))
check(p.returncode == 10 and r["growth"] == "50000", "7. base alta, mas a conversa cresceu 50k: reinicia (o piso é crescimento, não valor absoluto)")
check(sc_min_age(), "8. sessão mais nova que o mínimo (86400 s no teste): stay session-too-young — limita o ritmo de reinícios mesmo com crescimento rápido")
p, r = run(World().conv(65000, 181234), via_sh=True)
check(p.returncode == 10 and r["verdict"] == "restart", "9. o claude é o AVÔ (pai = sh da ferramenta): o registro é achado subindo a árvore")

print("terceiro estado — a leitura falha: nunca reinicia, sempre diz por quê (exit 3)")
check(sc_unknown_is_not_stay(), "10. nenhum registro de sessão em toda a árvore: unknown (exit 3), não stay e não restart")
for n, (desc, kw) in enumerate((("registro com JSON corrompido", dict(raw="{isto não é json")), ("sessionId que não é uuid (nunca vira parte de um caminho)", dict(sid="não-é-uuid")),
                                ("registro que diz outro pid", dict(raw=json.dumps({"pid": os.getpid() + 1, "sessionId": str(uuid.uuid4())})))), 11):
    p, r = run(World().conv(65000, 200000, **kw))
    check(p.returncode == 3 and r["reason"] == "registry-unreadable", "%d. %s: unknown registry-unreadable (apesar do transcrito dizer 200k)" % (n, desc))
check(sc_stale_registry(), "14. registro mais velho que o processo (sobra de um dono antigo do pid): ignorado — não mede a conversa de outro")
if not ROOT:
    w = World()
    reg = w.register()
    w.transcript([asst(65000), asst(200000)])
    os.chmod(reg, 0)
    p, r = run(w)
    reg.chmod(0o600)
    check(p.returncode == 3 and r["reason"] == "registry-unreadable", "15. registro sem permissão de leitura: unknown")
else:
    print("  - 15. pulado (root)")
w = World()
w.register()
p, r = run(w)
check(p.returncode == 3 and r["reason"] == "transcript-missing" and r["sid"] == w.sid, "16. registro ok e nenhum transcrito: unknown transcript-missing")
if not ROOT:
    w = World().conv(65000, 200000)
    tr = w.home / "projects" / "p" / (w.sid + ".jsonl")
    os.chmod(tr, 0)
    p, r = run(w)
    tr.chmod(0o600)
    check(p.returncode == 3 and r["reason"] == "transcript-unreadable", "17. transcrito sem permissão: unknown transcript-unreadable")
else:
    print("  - 17. pulado (root)")
w = World()
w.register()
w.transcript([b"\xff\xfe nao e json", "{truncado", "[1,2,3]", {"type": "user", "message": {"role": "user", "content": "oi"}}])
p, r = run(w)
check(p.returncode == 3 and r["reason"] == "no-usage-in-tail", "18. transcrito só com lixo e mensagem de usuário: unknown no-usage-in-tail (nunca «0 tokens»)")
bad, boolu, neg = asst(200000), asst(200000), asst(200000)
bad["message"]["usage"]["input_tokens"] = "3"
boolu["message"]["usage"]["cache_read_input_tokens"] = True
neg["message"]["usage"]["cache_creation_input_tokens"] = -5
w = World()
w.register()
w.transcript([bad, boolu, neg, asst(200000, model="<synthetic>")])
p, r = run(w)
check(p.returncode == 3 and r["reason"] == "no-usage-in-tail", "19. usage com tipo errado (string, bool, negativo) ou do stub <synthetic>: ignorado, não conta como medida")
check(sc_synthetic_ignored(), "20. o stub <synthetic> (zerado ou não) e o request com usage zerado na ponta NÃO sobrescrevem a última medida real (200k): o ga-esorlre.6 de novo")
w = World().conv(65000, 100000)
w.transcript([asst(65000), asst(100000), asst(400000, isSidechain=True)])
p, r = run(w)
check(p.returncode == 0 and r["tokens"] == "100000", "21. registro de subagente (isSidechain) não é o contexto desta conversa")
# transcrito grande: o 1º request só existe no começo e o último só no fim, separados por mais de 5 MiB de registros sem usage
filler = json.dumps({"type": "user", "message": {"role": "user", "content": "x" * 4000}})
w = World()
w.register()
tr = w.transcript([asst(65000)] + [filler] * 1600 + [asst(181234)])
p, r = run(w)
check(tr.stat().st_size > 5 << 20 and p.returncode == 10 and r["first"] == "65000" and r["tokens"] == "181234", "22. transcrito de >5 MiB: o 1º request vem da cabeça e o último da cauda; a linha cortada no meio da cauda é pulada")
w = World()
w.register()
w.transcript([filler] * 300 + [asst(65000)] + [filler] * 1400 + [asst(181234)])
p, r = run(w)
check(p.returncode == 3 and r["reason"] == "no-usage-in-head", "23. o 1º request cai fora da janela da cabeça (1 MiB): unknown no-usage-in-head — sem base não há piso de crescimento, então não reinicia")
w = fresh()
p, r = run(w, fake_ps="echo 'ps: boom' >&2; exit 2")
check(p.returncode == 3 and r["reason"] == "ps-failed", "24. `ps` falha (exit 2): unknown ps-failed")
p, r = run(w, fake_ps="echo 'lixo sem colunas'")
check(p.returncode == 3 and r["reason"] == "ps-unreadable", "25. `ps` responde texto que não é «ppid etime»: unknown ps-unreadable")
p, r = run(w, fake_ps="exit 1")
check(p.returncode == 3 and r["reason"] == "no-claude-in-ancestry", "26. `ps` rc 1 sem saída (o processo não existe): a árvore acabou, none — é diferente de «ps quebrou»")
p, r = run(w, env={"CLAUDE_CONFIG_DIR": "/nonexistent/claude-home"})
check(p.returncode == 3 and r["reason"] == "no-claude-in-ancestry", "26b. o claude home nem existe: unknown (o diretório sessions/ ausente não vira «0 tokens» nem restart)")

print("config e kill switches")
check(sc_bad_cfg_not_off(), "27. WITNESS_CTX_MAX_TOKENS=abc: vale o padrão (150000), a linha diz cfg_bad=... — um valor torto nem desliga a guarda nem vira «sem limite»")
p, r = run(fresh(), env={"WITNESS_CTX_MAX_TOKENS": "100"})
check(p.returncode == 10 and r.get("cfg_bad") == "WITNESS_CTX_MAX_TOKENS" and r["max"] == "150000", "28. teto abaixo do piso de 20000: padrão e cfg_bad (nunca reiniciar a todo ciclo por um teto absurdo)")
p, r = run(fresh(), env={"WITNESS_CTX_MAX_TOKENS": "250000"})
check(p.returncode == 0 and r["reason"] == "under-budget" and r["max"] == "250000", "29. teto configurado vale")
p, r = run(fresh(), env={"WITNESS_CTX_MIN_GROWTH": "٤٠"})  # dígitos árabes: str.isdigit() aceitaria
check(p.returncode == 10 and r.get("cfg_bad") == "WITNESS_CTX_MIN_GROWTH", "30. dígitos não-ASCII não são número: padrão e cfg_bad")
w = fresh()
p, r = run(w, env={"WITNESS_CTX_RESTART": "0"})
p2, r2 = run(World(), env={"WITNESS_CTX_RESTART": "0"})  # nem registro nem transcrito: o kill switch vem ANTES de qualquer leitura
check(p.returncode == 0 and r["reason"] == "kill-switch-env" and not w.log.exists() and p2.returncode == 0 and r2["verdict"] == "off",
      "31. WITNESS_CTX_RESTART=0: off, exit 0, mesmo acima do teto, sem gravar log e sem ler nada (sem registro: off, não unknown)")
w = fresh()
(w.city / ".gc" / "no-witness-ctx-restart").write_text("")
p, r = run(w)
check(p.returncode == 0 and r["verdict"] == "off" and r["reason"] == "kill-switch-file", "32. o arquivo .gc/no-witness-ctx-restart liga o off sem recarregar nada")
p = subprocess.run([sys.executable, "-I", str(SCRIPT), "--qualquer"], capture_output=True, text=True, timeout=30)
check(p.returncode == 2 and "restart" not in p.stdout, "33. argumento desconhecido: uso errado, exit 2 (nunca 10)")

print("guarda de premissa (o reinício DEVE trocar a conversa) e log")
check(sc_premise_guard(), "34. o log já tem um restart para ESTE sid: stay restart-already-decided — um reinício já foi DECIDIDO para esta conversa e ela continua (o pedido não rodou, ou rodou e não trocou a conversa: wake_mode=resume?), então não gira em falso")
w = fresh()
w.log.write_text("2026-12-17T10:00:00Z agent=x witness-context: verdict=restart reason=over-budget sid=%s\n"
                 "2026-12-17T10:01:00Z agent=x witness-context: verdict=unknown reason=ps-failed sid=%s\n" % (uuid.uuid4(), w.sid))
p, r = run(w)
check(p.returncode == 10 and w.log.read_text().count("\n") == 3,
      "35. nem o restart de OUTRO sid (a conversa já acabou) nem um unknown do MESMO sid bloqueiam: só uma linha verdict=restart com este sid conta; o novo é acrescentado")
if not ROOT:
    w = fresh()
    w.log.write_text("x\n")
    os.chmod(w.log, 0)
    p, r = run(w)
    w.log.chmod(0o600)
    check(p.returncode == 3 and r["reason"] == "restart-log-unreadable", "36. log que existe e não abre: unknown (sem poder ler a guarda, o estado inerte é não reiniciar)")
else:
    print("  - 36. pulado (root)")
w = fresh()
shutil.rmtree(w.city / ".gc" / "logs")
p, r = run(w)
check(p.returncode == 3 and r["verdict"] == "unknown" and r["reason"] == "restart-log-unwritable" and not w.log.exists(),
      "37. sem diretório de log: NÃO reinicia (ga-s7n0hge: a linha do restart é a trava e tem de estar gravada antes; sem ela a guarda de premissa fica cega e o reinício giraria sem rastro) e não quebra")
w = fresh()
w.log.write_text("velho\n" * 200000)
big = w.log.stat().st_size > 1 << 20
p, r = run(w)
check(big and p.returncode == 10 and (w.log.parent / "witness-context.log.1").exists() and w.log.read_text().count("verdict=restart") == 1 and w.log.stat().st_size < 4096,
      "38. log acima de 1 MiB é rodado para .1 antes de gravar: não cresce sem limite")
w = World()
p, r = run(w, env={"GC_AGENT": "property_scrapers/gastown.witness"})
check(p.returncode == 3 and "agent=property_scrapers/gastown.witness" in w.log.read_text() and "verdict=unknown" in w.log.read_text(), "39. unknown também vai ao log (com o agente): é como se vê, de fora, que a medição não funciona")

print("unidade e exceção")
spec = importlib.util.spec_from_file_location("wcc", SCRIPT)
m = importlib.util.module_from_spec(spec)
spec.loader.exec_module(m)
check([m.parse_etime(x) for x in ("05:03", "01:05:03", "2-01:05:03", "00:00", "", "abc", "1:2:3:4", "-5", None)] == [303, 3903, 2 * 86400 + 3903, 0] + [None] * 5,
      "40. etime: mm:ss, hh:mm:ss e d-hh:mm:ss; ilegível é None (nunca 0 segundos)")
orig = m.evaluate
m.evaluate = lambda env: (_ for _ in ()).throw(RuntimeError("boom"))
buf = io.StringIO()
with contextlib.redirect_stdout(buf), contextlib.redirect_stderr(io.StringIO()):
    rc = m.main([], {})
m.evaluate = orig
check(rc == 3 and "verdict=unknown" in buf.getvalue() and "reason=crash" in buf.getvalue() and "RuntimeError" in buf.getvalue(), "41. exceção inesperada: exit 3 e a linha diz crash — nunca traceback com exit 1")

print("mutantes — o selftest tem de falhar em cada um")
src = SCRIPT.read_text()
MUTANTS = (
    ("M1 sem o piso de crescimento", "growth < cfg[\"WITNESS_CTX_MIN_GROWTH\"]", "False", sc_growth_guard),
    ("M2 unknown sai como stay (exit 0)", '"unknown": 3', '"unknown": 0', sc_unknown_is_not_stay),
    ("M3 unknown sai como restart (exit 10)", '"unknown": 3', '"unknown": 10', sc_unknown_is_not_stay),
    ("M4 o stub <synthetic> conta como medida", 'msg.get("model") == "<synthetic>"', "False", sc_synthetic_ignored),
    ("M5 registro velho aceito", "mtime >= time.time() - age - START_SLACK_S", "True", sc_stale_registry),
    ("M6 teto >= em vez de >", 'tokens > cfg["WITNESS_CTX_MAX_TOKENS"]', 'tokens >= cfg["WITNESS_CTX_MAX_TOKENS"]', sc_strict_max),
    ("M7 sem a guarda de premissa", 'seen == "yes"', "False", sc_premise_guard),
    ("M8 sem a idade mínima", 'age < cfg["WITNESS_CTX_MIN_AGE"]', "False", sc_min_age),
    ("M9 valor torto vira teto infinito", "vals[name] = default; bad.append(name)", "vals[name] = 10 ** 12; bad.append(name)", sc_bad_cfg_not_off),
    ("M10 usage zerado conta como medida", "return total if total > 0 else None", "return total", sc_synthetic_ignored),
    ("M11 o restart sai mesmo sem conseguir gravar a trava", "if not append_log(env, line):", "if False:", sc_latch_must_be_written),
    ("M12 sem cidade, o restart sai (a chave de arquivo e o log ficam cegos)", 'return "unknown", "no-city-path"', 'return "absent", None', sc_no_city_no_restart),
    ("M13 valor ilegível da chave de desligar liga o checador", 'return "off" if v in KILL_OFF else "garbled"', 'return "off" if v in KILL_OFF else "on"', sc_garbled_switch_stops),
    ("M14 o --dry-run grava no log", "if not dry:", "if True:", sc_dry_run_writes_nothing),
)
for k, (nome, velho, novo, cenario) in enumerate(MUTANTS, 1):
    mut = TMP / ("mutante%d.py" % k)
    mut.write_text(src.replace(velho, novo))
    check(velho in src and cenario() and not cenario(script=mut), "%s: o trecho a mutar existe, o cenário passa no script e FALHA no mutante" % nome)

print("\n%d passaram" % ok)
