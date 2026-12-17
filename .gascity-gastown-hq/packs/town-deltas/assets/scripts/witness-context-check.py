#!/usr/bin/env python3
"""witness-context-check.py — ga-evyp9le.1: at the end of a patrol cycle the witness asks THIS script whether it should start a fresh conversation.

## Contents
- Why · What it measures · Decision · Output · Knobs

## Why
A witness is one long conversation: every ~2 min cycle appends mail, the session roster and bead lists, and every turn re-reads all of it from cache (17/12, mini 64: 7 witness
sessions at ~440k tokens of context per turn, 12.9% of the day's weighted spend). The old rule ("RSS > 1500 MB or context feels heavy") measured `ps -o rss= -p $$`, the RSS of
the Bash tool's own shell, so it never fired. The whole story, the unverified premise and how to check it live: docs/runbooks/witness-context-restart.md.

## What it measures
The context of the claude session that ran this command: input + cache read + cache creation tokens of the last real request in its own transcript, and of the FIRST one. The
session is the nearest ancestor with a registry entry `<claude home>/sessions/<pid>.json` (what live-conversation-capture.py uses); the transcript is
`<claude home>/projects/*/<sessionId>.jsonl`.

## Decision (restart only if ALL hold; anything else is stay, off or unknown)
  1. tokens > WITNESS_CTX_MAX_TOKENS (150000)
  2. growth since the first request >= WITNESS_CTX_MIN_GROWTH (40000): without this floor a base context above the cap would restart every cycle (the loop of the Athos' 31/08
     compaction decision, in restart form)
  3. the claude process is >= WITNESS_CTX_MIN_AGE seconds old (600: at most 6 restarts an hour per witness)
  4. the log holds no earlier verdict=restart for THIS sessionId. That line is written when the script DECIDES, before anything is requested, so it proves "a restart was decided for
     this conversation", not "the request ran" and not "the conversation did not change" (reason=restart-already-decided); repeating it would only burn boots
  5. everything the restart leans on could be read and written: GC_CITY_PATH is set, the kill-switch file could be looked up, and the restart line was WRITTEN to the log (last, right before
     exit 10). Any "I cannot tell" or "I cannot write" is unknown, never restart: a restart cannot be undone, and without the log the premise guard (4) is blind and the age floor alone
     would loop the restart invisibly.

## Output
One line: `witness-context: verdict=<stay|off|restart|unknown> reason=<slug> tokens=.. first=.. growth=.. max=.. min_growth=.. age_s=.. min_age_s=.. sid=.. [dry_run=1]`
exit 0 stay/off · exit 10 restart (the ONLY code that makes the formula run `gc runtime request-restart`) · exit 3 unknown (could not measure, could not look something up or could not write
the restart line: never a restart; a crash is exit 3 too, never a traceback with exit 1) · exit 2 usage. unknown reasons that are about the city and not the measurement: no-city-path (GC_CITY_PATH
empty), kill-switch-file-unreadable, restart-log-unreadable, restart-log-unwritable. restart (written BEFORE exit 10, or it is not a restart), unknown and restart-already-decided are appended to
$GC_CITY_PATH/.gc/logs/witness-context.log (rotated at 1 MiB; for unknown and restart-already-decided a failed write changes nothing).

## Knobs
WITNESS_CTX_MAX_TOKENS / _MIN_GROWTH / _MIN_AGE (a bad value falls back to the default and is named in cfg_bad=, it never disables the guard);
WITNESS_CTX_RESTART: unset, empty, 1, on, true, yes = on; 0, off, false, no, disabled = verdict=off (any case, spaces ignored); ANY other value is also verdict=off with
reason=kill-switch-env-unrecognized: a switch exists to STOP restarts, so one nobody can read stops them. `touch $GC_CITY_PATH/.gc/no-witness-ctx-restart` -> verdict=off too.
--dry-run: reads, decides and prints exactly what a real run would (same exit code, plus dry_run=1) but WRITES NOTHING. Use it for every run by hand, inside a witness session or not: a real
run by hand records a restart decision for that very conversation, and the formula's own run then answers restart-already-decided and never restarts it (until max_session_age). A dry run
cannot tell whether the log would have been writable.
"""
import glob
import json
import os
import re
import subprocess
import sys
import time

# (env name, default, lowest accepted, highest accepted)
KNOBS = (
    ("WITNESS_CTX_MAX_TOKENS", 150000, 20000, 2000000),
    ("WITNESS_CTX_MIN_GROWTH", 40000, 0, 1000000),
    ("WITNESS_CTX_MIN_AGE", 600, 0, 86400),
)
HEAD_BYTES = 1 << 20  # where the first real request of a conversation is looked for
TAIL_BYTES = 4 << 20  # where the last one is (the same window live-conversation-capture.py reads)
START_SLACK_S = 3  # ps etime has 1 s resolution: a registry file may look this much older than its process and still be its own
MAX_DEPTH = 8
LOG_MAX_BYTES = 1 << 20
LOG_TAIL_BYTES = 64 << 10
RC = {"stay": 0, "off": 0, "unknown": 3, "restart": 10}
UUID_RE = re.compile(r"[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}")
ETIME_RE = re.compile(r"(?:(\d+)-)?(?:(\d+):)?(\d+):(\d+)")
ORDER = ("tokens", "first", "growth", "max", "min_growth", "age_s", "min_age_s", "sid", "dry_run", "cfg_bad", "detail")
# WITNESS_CTX_RESTART, case and outer spaces ignored: these say "on" / "off"; empty is on (the default); anything else is read as off (kill_env)
KILL_ON = ("1", "on", "true", "yes", "y", "enable", "enabled")
KILL_OFF = ("0", "off", "false", "no", "n", "disable", "disabled")
RESTART_DECIDED = "restart-already-decided"  # the log holds a verdict=restart for this sid: DECIDED, which is all that line can prove


def parse_etime(s):
    """ps etime ([[dd-]hh:]mm:ss) -> seconds, or None when it is not that shape (never 0)."""
    m = ETIME_RE.fullmatch(s) if isinstance(s, str) else None
    if not m:
        return None
    d, h, mi, se = (int(x or 0) for x in m.groups())
    return ((d * 24 + h) * 60 + mi) * 60 + se


def read_cfg(env):
    """-> ({knob: int}, [knobs whose value was not usable])."""
    vals, bad = {}, []
    for name, default, lo, hi in KNOBS:
        raw = env.get(name)
        # vazio (variável ausente ou em branco) → o padrão, sem aviso; falhou/ilegível (não é um inteiro ASCII simples, ou fora da faixa) → o padrão E o nome em cfg_bad: um valor torto nunca vira «sem limite» nem desliga a guarda
        if raw is None or raw == "":
            vals[name] = default
        elif raw.isascii() and raw.isdigit() and len(raw) <= 9 and lo <= int(raw) <= hi:
            vals[name] = int(raw)
        else:
            vals[name] = default; bad.append(name)
    return vals, bad


def kill_env(raw):
    """WITNESS_CTX_RESTART -> "on" (the check runs) / "off" (explicitly turned off) / "garbled" (a value nobody can read as on or off)."""
    # vazio (variável ausente, em branco ou só espaços) → on: o padrão é o checador ligado; falhou/ilegível (um valor que não é nem «ligado» nem «desligado») → garbled, que quem chama trata como off: a chave existe para PARAR reinícios, então a que ninguém consegue ler também para
    v = (raw or "").strip().lower()
    if v == "" or v in KILL_ON:
        return "on"
    return "off" if v in KILL_OFF else "garbled"


def kill_file(city):
    """The file switch $GC_CITY_PATH/.gc/no-witness-ctx-restart -> ("present"|"absent", None) / ("unknown", reason)."""
    # vazio (sem GC_CITY_PATH) → unknown no-city-path: sem cidade não há onde olhar a chave; arquivo ausente (ENOENT) → absent, e o resto segue; falhou/ilegível (permissão, .gc que é um arquivo, I/O) → unknown kill-switch-file-unreadable, que só trava o REINÍCIO (uma chave que não dá para consultar não pode deixá-lo ligado)
    if not city:
        return "unknown", "no-city-path"
    try:
        os.lstat(os.path.join(city, ".gc", "no-witness-ctx-restart"))  # lstat: qualquer entrada com esse nome, até um link quebrado, é a chave ligada
    except FileNotFoundError:
        return "absent", None
    except OSError:
        return "unknown", "kill-switch-file-unreadable"
    return "present", None


def ps_row(pid):
    """("ok", (ppid, age_s)) / ("gone", None) / ("unknown", reason) for one process."""
    # vazio (rc 1 sem saída e sem erro: o processo não existe mais) → gone, a árvore de pais acaba aqui; falhou/ilegível (ps ausente ou estourou o tempo, rc que não é 0/1, rc 1 com mensagem, linha que não é «ppid etime») → unknown, nunca «gone»
    try:
        p = subprocess.run(["ps", "-o", "ppid=,etime=", "-p", str(pid)], capture_output=True, text=True, timeout=10)
    except (OSError, subprocess.SubprocessError):
        return "unknown", "ps-failed"
    out = p.stdout.strip()
    if p.returncode == 1 and not out and not p.stderr.strip():
        return "gone", None
    if p.returncode != 0:
        return "unknown", "ps-failed"
    parts = out.split()
    age = parse_etime(parts[1]) if len(parts) == 2 else None
    if len(parts) != 2 or not parts[0].isdigit() or age is None:
        return "unknown", "ps-unreadable"
    return "ok", (int(parts[0]), age)


def find_claude(home):
    """("ok", {"sid", "age"}) / ("none", reason) / ("unknown", reason). The nearest ancestor with a live registry entry is the claude whose Bash tool ran this."""
    pid = os.getppid()
    for _ in range(MAX_DEPTH):
        st, row = ps_row(pid)
        if st == "gone":
            break
        if st != "ok":
            return "unknown", row
        ppid, age = row
        path = os.path.join(home, "sessions", "%d.json" % pid)
        # vazio (sem arquivo de registro: este ancestral não é um claude) → sobe um nível; falhou/ilegível (sem permissão, JSON ruim, sessionId que não é uuid, pid divergente) → unknown: sem saber se este ancestral é o claude, adivinhar mediria a conversa errada
        try:
            mtime = os.stat(path).st_mtime
        except FileNotFoundError:
            mtime = None
        except OSError:
            return "unknown", "registry-unreadable"
        # a registry file older than the process that now owns the pid is a leftover of an earlier holder: not this process's entry, keep climbing
        if mtime is not None and mtime >= time.time() - age - START_SLACK_S:
            try:
                with open(path, encoding="utf-8") as fh:
                    entry = json.load(fh)
            except (OSError, ValueError):
                return "unknown", "registry-unreadable"
            sid = entry.get("sessionId") if isinstance(entry, dict) else None
            if not isinstance(sid, str) or not UUID_RE.fullmatch(sid) or entry.get("pid") not in (None, pid):
                return "unknown", "registry-unreadable"
            return "ok", {"sid": sid, "age": age}
        if ppid <= 1:
            break
        pid = ppid
    return "none", "no-claude-in-ancestry"


def find_transcript(home, sid):
    """("ok", path) / ("unknown", reason)."""
    # vazio (nenhum arquivo <sid>.jsonl) → unknown transcript-missing (a conversa ainda não gravou nada, ou o reaper a apagou): nunca «0 tokens»; falhou/ilegível (o glob engole erro de diretório → o mesmo vazio; stat sem permissão) → unknown transcript-unreadable
    hits = glob.glob(os.path.join(glob.escape(home), "projects", "*", sid + ".jsonl"))
    if not hits:
        return "unknown", "transcript-missing"
    try:
        return "ok", max(hits, key=lambda h: os.stat(h).st_mtime)
    except OSError:
        return "unknown", "transcript-unreadable"


def usage_total(rec):
    """Context size carried by one transcript record, or None when the record is not a measurable assistant request."""
    if not isinstance(rec, dict) or rec.get("type") != "assistant" or rec.get("isSidechain") is True:
        return None
    msg = rec.get("message")
    usage = msg.get("usage") if isinstance(msg, dict) else None
    if not isinstance(usage, dict) or msg.get("model") == "<synthetic>":
        return None
    vals = [usage.get(k, 0) for k in ("input_tokens", "cache_read_input_tokens", "cache_creation_input_tokens")]
    if not all(isinstance(v, int) and not isinstance(v, bool) and v >= 0 for v in vals):
        return None
    total = sum(vals)
    return total if total > 0 else None  # a zero is the stub the CLI writes at the tail, never a request that carried context


def first_and_last(path):
    """("ok", first_total, last_total) / ("unknown", reason, None)."""
    # vazio (nenhum request real na janela da cabeça, ou nenhum na da cauda) → unknown no-usage-in-head / no-usage-in-tail, nunca 0 tokens; falhou/ilegível (sem permissão, I/O) → unknown transcript-unreadable; uma linha que não é JSON (a cortada no começo da cauda, lixo) é pulada, e se todas forem lixo cai no «vazio»
    try:
        size = os.path.getsize(path)
        with open(path, "rb") as fh:
            head = fh.read(HEAD_BYTES)
            fh.seek(max(0, size - TAIL_BYTES))
            tail = fh.read()
    except OSError:
        return "unknown", "transcript-unreadable", None
    def totals(raw):
        for ln in raw.split(b"\n"):
            try:
                rec = json.loads(ln)
            except ValueError:
                continue
            t = usage_total(rec)
            if t is not None:
                yield t
    last = None
    for last in totals(tail):
        pass
    if last is None:
        return "unknown", "no-usage-in-tail", None
    first = next(totals(head), None)
    if first is None:
        return "unknown", "no-usage-in-head", None
    return "ok", first, last


def restarted_before(log_path, sid):
    """("yes"|"no", None) / ("unknown", reason): does the log already hold a restart decision for this very conversation?"""
    # vazio (sem arquivo de log, ou nenhuma linha restart com este sid) → no: nada indica que um reinício já foi decidido para esta conversa (o piso de idade ainda limita o ritmo); sem caminho de log (GC_CITY_PATH vazio) → unknown no-city-path, o que evaluate já barra antes; falhou/ilegível (sem permissão, I/O) → unknown restart-log-unreadable: sem poder ler a guarda, o estado inerte é não reiniciar
    if not log_path:
        return "unknown", "no-city-path"
    try:
        with open(log_path, "rb") as fh:
            size = fh.seek(0, os.SEEK_END)
            fh.seek(max(0, size - LOG_TAIL_BYTES))
            raw = fh.read()
    except FileNotFoundError:
        return "no", None
    except OSError:
        return "unknown", "restart-log-unreadable"
    for ln in raw.decode("utf-8", "replace").splitlines():
        toks = ln.split()
        if "verdict=restart" in toks and ("sid=" + sid) in toks:
            return "yes", None
    return "no", None


def evaluate(env):
    """-> (verdict, reason, fields). Safety order: the kill switches before any read, every read before the decision, the restart last."""
    city = env.get("GC_CITY_PATH") or ""
    # vazio (variável ausente ou em branco) → on, o padrão; falhou/ilegível (valor que não é «ligado» nem «desligado») → off com razão própria: a chave existe para parar reinícios, então uma que ninguém consegue ler também para
    switch = kill_env(env.get("WITNESS_CTX_RESTART"))
    if switch != "on":
        return "off", "kill-switch-env" if switch == "off" else "kill-switch-env-unrecognized", {}
    # arquivo presente → off antes de qualquer leitura; ausente → segue; sem cidade ou ilegível → «não sei»: a medição segue (a linha fica mais útil) e só o REINÍCIO é barrado, lá embaixo
    killfile, kill_why = kill_file(city)
    if killfile == "present":
        return "off", "kill-switch-file", {}
    cfg, bad = read_cfg(env)
    fields = {"max": cfg["WITNESS_CTX_MAX_TOKENS"], "min_growth": cfg["WITNESS_CTX_MIN_GROWTH"], "min_age_s": cfg["WITNESS_CTX_MIN_AGE"]}
    if bad:
        fields["cfg_bad"] = ",".join(bad)
    home = env.get("CLAUDE_CONFIG_DIR") or os.path.join(os.path.expanduser("~"), ".claude")
    st, found = find_claude(home)
    if st != "ok":
        return "unknown", found, fields
    sid, age = found["sid"], found["age"]
    fields.update(sid=sid, age_s=age)
    st, path = find_transcript(home, sid)
    if st != "ok":
        return "unknown", path, fields
    st, first, tokens = first_and_last(path)
    if st != "ok":
        return "unknown", first, fields
    growth = tokens - first
    fields.update(tokens=tokens, first=first, growth=growth)
    if not tokens > cfg["WITNESS_CTX_MAX_TOKENS"]:
        return "stay", "under-budget", fields
    if growth < cfg["WITNESS_CTX_MIN_GROWTH"]:
        return "stay", "growth-below-min", fields
    if age < cfg["WITNESS_CTX_MIN_AGE"]:
        return "stay", "session-too-young", fields
    # daqui para baixo o veredito seria restart, o único que não se desfaz: tudo o que ele lê e não consegue ler (a chave de arquivo, a cidade, a trava no log) vira unknown, nunca restart
    if killfile != "absent":
        return "unknown", kill_why, fields
    seen, why = restarted_before(os.path.join(city, ".gc", "logs", "witness-context.log"), sid)
    if seen == "unknown":
        return "unknown", why, fields
    if seen == "yes":
        return "stay", RESTART_DECIDED, fields
    return "restart", "over-budget", fields


def fmt(verdict, reason, fields):
    parts = ["verdict=%s" % verdict, "reason=%s" % reason] + ["%s=%s" % (k, fields[k]) for k in ORDER if fields.get(k) is not None]
    return "witness-context: " + " ".join(parts)


def append_log(env, line):
    """Appends one stamped line to the witness-context log of the city. -> True when the line was written, False when it could not be (no city, no log directory, permission, a full disk, an error while writing or closing)."""
    # vazio (sem GC_CITY_PATH, ou sem o diretório .gc/logs) → False: nada foi gravado, e quem chama decide o que isso muda; falhou/ilegível (permissão, disco cheio, erro ao gravar ou fechar o arquivo) → False também: o erro nunca vira «gravou»
    city = env.get("GC_CITY_PATH") or ""
    if not city:
        return False
    path = os.path.join(city, ".gc", "logs", "witness-context.log")
    stamp = time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime())
    try:
        if not os.path.isdir(os.path.dirname(path)):
            return False
        try:
            if os.path.getsize(path) > LOG_MAX_BYTES:
                os.replace(path, path + ".1")
        except FileNotFoundError:
            pass
        with open(path, "a", encoding="utf-8") as fh:
            fh.write("%s agent=%s %s\n" % (stamp, (env.get("GC_AGENT") or "?").replace(" ", "_"), line))
        return True  # o `with` já fechou (e deu flush): um erro de disco cheio sobe como OSError ANTES deste return
    except (OSError, ValueError):  # ValueError: um GC_AGENT com bytes que o utf-8 não grava
        return False


def main(argv=None, env=None):
    argv = sys.argv[1:] if argv is None else argv
    env = os.environ if env is None else env
    dry = argv == ["--dry-run"]
    if argv and not dry:
        print("usage: witness-context-check.py [--dry-run]   (knobs are WITNESS_CTX_* in the environment, see the docstring; --dry-run decides the same and writes nothing)", file=sys.stderr)
        return 2
    try:
        verdict, reason, fields = evaluate(env)
    except Exception as ex:  # only exit 10 restarts a session, so a crash lands on "do nothing" and says so
        verdict, reason, fields = "unknown", "crash", {"detail": type(ex).__name__}
    if dry:
        fields = dict(fields, dry_run=1)
    line = fmt(verdict, reason, fields)
    if not dry:
        if verdict == "restart":
            # a linha do restart É a trava (a guarda de premissa lê o log): ela entra ANTES do exit 10, e sem ela não há restart — com o log cego, só o piso de idade seguraria um reinício que gira sem rastro
            if not append_log(env, line):
                verdict, reason = "unknown", "restart-log-unwritable"
                line = fmt(verdict, reason, fields)
                append_log(env, line)  # o que deu errado ao gravar a trava provavelmente dá errado aqui também: só tentativa
        elif verdict == "unknown" or reason == RESTART_DECIDED:
            append_log(env, line)  # observação, não trava: gravar ou não aqui nunca muda o veredito
    print(line)
    return RC[verdict]


if __name__ == "__main__":
    sys.exit(main())
