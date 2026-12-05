#!/usr/bin/env python3
"""test-misses-bug-check.py — ga-iw73t88 (auto-melhoria .2, root class test-misses-bug): the gate refuses a NEW or CHANGED python test that cannot fail on a defect.

Why: "a test that passes without exercising the path it claims to test, or that would still pass with the defect in place" was cited in 38 reviewer refusals in 14 days. Most of it is judgement (an assertion that cannot fail because of the text's format, a fixture that short-circuits upstream)
and stays with the reviewer. This refuses only what the test's OWN syntax proves, so a refusal is never a matter of taste. The branch's files are read as DATA (ast): nothing is imported or run. Rules:
  sem-assercao       no assertion of any kind: no assert/raise, no raises/warns/assert*/check*/expect*/fail call, no check=True, no helper of the same file that asserts
  assercao-trivial   an assert that is true by construction: a constant, a non-empty tuple/list/dict literal (assert (a, "msg")), `not <falsy>`, `<x> or <truthy>`, len(x) >= 0
  assercao-engolida  an assert inside a try whose handler (AssertionError / Exception / bare) does nothing (pass, continue, break, a bare return, print/warn), or inside contextlib.suppress of those
  teste-nao-roda     pytest never runs it: shadowed by a later def of the same name, or nested in another test and never called
  so-le-o-texto      reads the text of a CODE file (.py .sh ...), calls nothing but string/path helpers and only asserts that some text is IN it: it cannot fail when the code is wrong
It judges every test of the python test files (test_*.py, *_test.py) that `git diff base...head` adds, changes or renames and refuses only what the base file did not already have (same test, same rule). A reason on the test (any line of it, a decorator, or the line above) excuses it:
  test-misses-waiver: <reason of 10+ chars>   -- listed, never silent.
Mode, arms and runs come from gate_check_trial.py (docs/runbooks/gate-checks-ratchet.md): <state>/test-misses-bug.conf is written by the ratchet, never here (absent = not on; unreadable or invalid = NÃO SEI). Kill switch: TEST_MISSES_BUG_CHECK=off or <state>/test-misses-bug-check.off.
Exit: 0 ok / not on / warn / holdout, 1 = a test that cannot fail (file:line listed), 2 = COULD NOT TELL (a file that does not parse, a git that failed, a conf that is invalid): never printed as ok."""
import argparse
import ast
import importlib.util
import os
import re
import subprocess
import sys

sys.dont_write_bytecode = True  # loading the trial lib must not leave a __pycache__ beside the merged tools
STEM, KILL, TAG = "test-misses-bug", "test-misses-bug-check.off", "test-misses-bug-check:"
TEST_PY = re.compile(r"(^|/)(test_[^/]*|[^/]*_test)\.py$")  # pytest's default python_files (and the guard's gate_base_test_kind): a helper under tests/ named test_client() is not a test
SKIP = re.compile(r"(^|/)(vendor|node_modules|\.gc-worktrees|\.beads|dist|build|retired)/")
OTHER_TEST = re.compile(r"[.]selftest[.]sh$|[.](test|spec)[.](js|mjs|cjs|jsx|ts|tsx)$|_test[.]go$")
WAIVER = re.compile(r"test-misses-waiver:\s*(\S.{9,})")
ASSERTISH = re.compile(r"assert|^_*(check|verify|expect|ensure|validate|must|require|fail|should|raises|warns)", re.I)
BROAD, CODE = ("AssertionError", "Exception", "BaseException"), re.compile(r"[.](py|sh|bash|zsh|js|mjs|cjs|ts|go|rb|pl|rs|c|cc|cpp|h|java)$")
INERT = frozenset("len str sorted set list tuple dict any all sum min max enumerate zip range open isinstance repr int float bool bytes iter next reversed print Path PurePath".split())
TEXT = frozenset("read_text read_bytes read readlines splitlines split rsplit partition strip lstrip rstrip startswith endswith find rfind count index lower upper replace join format decode encode search match fullmatch findall finditer sub compile escape exists is_file resolve joinpath with_suffix absolute dirname basename abspath dedent".split())
DEFS = (ast.FunctionDef, ast.AsyncFunctionDef)


class Cant(Exception):
    """The check could not be decided: becomes exit 2, never ok."""


def clean(s, n=120):  # text of the branch, printed back: a character that is not printable (a line or paragraph separator, a bidi mark, a control) could start a forged line, and < > could close a fence that whoever quotes this output puts around it
    return "".join(c if c.isprintable() and c not in "<>" else "?" for c in str(s))[:n]


def git(repo, *args):
    # vazio → "" é resposta legítima (diff vazio, blob vazio); falhou (sem git, rev inexistente, objeto ausente, timeout) → Cant, nunca "vazio"
    try:
        p = subprocess.run(["git", "-C", repo, "-c", "core.quotepath=off"] + list(args), capture_output=True, timeout=120)
    except (OSError, subprocess.SubprocessError) as e:
        raise Cant("git %s could not run: %s" % (args[0], e))
    if p.returncode != 0:
        raise Cant("git %s failed (rc %d): %s" % (args[0], p.returncode, p.stderr.decode("utf-8", "replace").strip()[:160]))
    return p.stdout.decode("utf-8", "replace")


def changed(repo, mb, head):
    """-> {path at head: path on the base, or None for a new file} for the files `git diff -M` says were added, modified or renamed (a deleted file has nothing to judge)."""
    tok, files, i = git(repo, "diff", "--name-status", "-z", "-M", mb, head).split("\0"), {}, 0
    while i < len(tok) - 1:
        kind = tok[i][:1]
        if kind in ("R", "C"):
            files[tok[i + 2]], i = tok[i + 1], i + 3
        else:
            if kind != "D":
                files[tok[i + 1]] = None if kind == "A" else tok[i + 1]
            i += 2
    return files


def name_of(n):
    return n.id if isinstance(n, ast.Name) else n.attr if isinstance(n, ast.Attribute) else ""


def callee(c):
    return name_of(c.func)


def span(fn):
    return min([d.lineno for d in fn.decorator_list] + [fn.lineno]), fn.end_lineno


def asserts(node, helpers, seen=()):
    """True when something under `node` can fail a test by itself: an assert or raise, a raises/warns/assert*/check* call, check=True, or a call to a helper of the same file that does."""
    for n in ast.walk(node):
        if isinstance(n, (ast.Assert, ast.Raise)):
            return True
        if isinstance(n, ast.Call):
            h = helpers.get(callee(n))
            if ASSERTISH.search(callee(n)) or any(k.arg == "check" and getattr(k.value, "value", None) is True for k in n.keywords):
                return True
            if h is not None and h not in seen and asserts(h, helpers, seen + (h,)):
                return True
    return False


def always_true(t):
    """An assert test that cannot be false."""
    if isinstance(t, ast.Constant):
        return bool(t.value)
    if isinstance(t, (ast.Tuple, ast.List, ast.Set)):
        return bool(t.elts)
    if isinstance(t, ast.Dict):
        return bool(t.keys)
    if isinstance(t, ast.UnaryOp) and isinstance(t.op, ast.Not):
        return isinstance(t.operand, ast.Constant) and not t.operand.value
    if isinstance(t, ast.BoolOp) and isinstance(t.op, ast.Or):
        return any(always_true(v) for v in t.values)
    if isinstance(t, ast.Compare) and len(t.ops) == 1 and isinstance(t.ops[0], ast.GtE):
        c = t.comparators[0]
        return isinstance(t.left, ast.Call) and callee(t.left) == "len" and isinstance(c, ast.Constant) and c.value == 0
    return False


def swallowed(fn):
    """Line of the first try/suppress that swallows an assert of this test (handler of AssertionError/Exception/bare that only passes); 0 when none."""
    def asserting(stmts):
        return any(isinstance(n, ast.Assert) or isinstance(n, ast.Call) and callee(n).startswith("assert") for s in stmts for n in ast.walk(s))

    def idle(s):
        return isinstance(s, (ast.Pass, ast.Continue, ast.Break)) or isinstance(s, ast.Return) and s.value is None or isinstance(s, ast.Expr) and (isinstance(s.value, ast.Constant) or isinstance(s.value, ast.Call) and callee(s.value) in ("print", "warn"))
    for t in ast.walk(fn):
        if isinstance(t, ast.Try) and asserting(t.body):
            for h in t.handlers:
                types = [] if h.type is None else h.type.elts if isinstance(h.type, ast.Tuple) else [h.type]
                if (h.type is None or any(name_of(x) in BROAD for x in types)) and all(idle(s) for s in h.body):
                    return t.lineno
        if isinstance(t, ast.With) and asserting(t.body) and any(isinstance(i.context_expr, ast.Call) and callee(i.context_expr) == "suppress" and any(name_of(x) in BROAD for x in i.context_expr.args) for i in t.items):
            return t.lineno
    return 0


def lits(e, env, hops=4):
    """The string literals inside expression `e`, following Names through `env` (the assignments of the test and of the module) for a few hops."""
    out = []
    for n in ast.walk(e):
        if isinstance(n, ast.Constant) and isinstance(n.value, str):
            out.append(n.value)
        elif isinstance(n, ast.Name) and hops and n.id in env:
            out += lits(env[n.id], env, hops - 1)
    return out


def positive(t):
    """An assert test that only proves some text is present (`"x" in src`, re.search, startswith, count) and negates nothing."""
    ns = list(ast.walk(t))
    return not any(isinstance(n, ast.NotIn) or isinstance(n, ast.UnaryOp) and isinstance(n.op, ast.Not) for n in ns) and any(
        isinstance(n, ast.In) or isinstance(n, ast.Call) and callee(n) in ("search", "match", "fullmatch", "findall", "startswith", "endswith", "count") for n in ns)


def text_only(fn, consts):
    """True for a test that reads the text of a CODE file, calls nothing but string/path helpers, imports nothing and only proves some text is IN that file."""
    nodes, env = list(ast.walk(fn)), dict(consts)
    for n in nodes:
        if isinstance(n, ast.Assign) and len(n.targets) == 1 and isinstance(n.targets[0], ast.Name):
            env[n.targets[0].id] = n.value
    calls = [n for n in nodes if isinstance(n, ast.Call)]
    if any(isinstance(n, (ast.Import, ast.ImportFrom)) for n in nodes) or not all(callee(c) in INERT or callee(c) in TEXT or callee(c).startswith("assert") for c in calls):
        return False
    reads = [c.args[0] if callee(c) == "open" and c.args else c.func.value for c in calls
             if callee(c) in ("open", "read_text", "read_bytes", "read") and (callee(c) == "open" and c.args or isinstance(c.func, ast.Attribute))]
    return any(CODE.search(s) for e in reads for s in lits(e, env)) and any(
        isinstance(n, ast.Call) and callee(n) in ("assertIn", "assertRegex") or isinstance(n, ast.Assert) and positive(n.test) for n in nodes)


def verdicts(fn, helpers, consts):
    """-> [(rule, line, why)] for one collected test function."""
    out = []
    if not asserts(fn, helpers):
        out.append(("sem-assercao", fn.lineno, "no assert, raise, raises/warns, assert*/check* call or check=True anywhere in it"))
    for a in ast.walk(fn):
        if isinstance(a, ast.Assert) and always_true(a.test):
            out.append(("assercao-trivial", a.lineno, "the assert at line %d is true by construction" % a.lineno))
            break
    if sw := swallowed(fn):
        out.append(("assercao-engolida", sw, "the assert at line %d sits in a try/suppress that swallows AssertionError and does nothing" % sw))
    for g in ast.walk(fn):
        if g is not fn and isinstance(g, DEFS) and g.name.startswith("test") and not any(isinstance(x, ast.Name) and x.id == g.name for x in ast.walk(fn)):
            out.append(("teste-nao-roda", g.lineno, "%s is nested in %s: pytest never collects it and nothing calls it" % (g.name, fn.name)))
            break
    if text_only(fn, consts):
        out.append(("so-le-o-texto", fn.lineno, "it only reads the text of a code file and asserts some text is in it: it cannot fail when the code is wrong"))
    return out


def judge(src, path):
    """-> (qualified names of the collected tests, rows [(qualified name, rule, line, (first, last line of that test), why)]) for EVERY collected test of the file."""
    tree = ast.parse(src, filename=path)
    consts = {n.targets[0].id: n.value for n in tree.body if isinstance(n, ast.Assign) and len(n.targets) == 1 and isinstance(n.targets[0], ast.Name)}
    helpers = {n.name: n for n in ast.walk(tree) if isinstance(n, DEFS) and not n.name.startswith("test")}
    tests, rows = [], []

    def scan(body, prefix, collected):  # one scope: the module body or a class body (pytest collects test* functions of the module and of Test*/TestCase classes)
        seen = {}
        for n in body:
            if isinstance(n, ast.ClassDef):
                scan(n.body, prefix + n.name + ".", collected and (n.name.startswith("Test") or any(name_of(b).endswith("TestCase") for b in n.bases)))
            elif collected and isinstance(n, DEFS) and n.name.startswith("test") and not any(name_of(d.func if isinstance(d, ast.Call) else d) == "fixture" for d in n.decorator_list):
                seen.setdefault(n.name, []).append(n)
        for nm, group in seen.items():
            for d in group[:-1]:
                rows.append((prefix + nm, "teste-nao-roda", d.lineno, span(d), "shadowed by the def of the same name at line %d: pytest runs only that one" % group[-1].lineno))
            tests.append(prefix + nm)
            rows.extend((prefix + nm, r, ln, span(group[-1]), why) for r, ln, why in verdicts(group[-1], helpers, consts))
    scan(tree.body, "", True)
    return tests, rows


def analyse(repo, base, head):
    """-> (findings, waived, cant, tests judged, test files of other kinds not read). A row is (path, line, rule, qualified name, why); for a waived one `why` is the reason."""
    findings, waived, cant, tests, skipped = [], [], [], 0, 0
    try:
        # vazio → um diff vazio é legítimo (nada mudou: zero testes); falhou (sem base comum, rev inexistente, git quebrado) → NÃO SEI, nunca "diff vazio"
        mb = git(repo, "merge-base", base, head).strip()
        files = changed(repo, mb, head)
    except Cant as e:
        return findings, waived, [str(e)], 0, 0
    for path, old in sorted(files.items()):
        if OTHER_TEST.search(path):
            skipped += 1
        if not TEST_PY.search(path) or SKIP.search(path):
            continue
        try:
            # vazio → arquivo vazio = nenhum teste a julgar; falhou (objeto ausente, não parseia) → este arquivo é NÃO SEI, nunca "limpo"
            src = git(repo, "show", "%s:%s" % (head, path))
            judged, rows = judge(src, path)
            debt = {(q, r) for q, r, *_ in judge(git(repo, "show", "%s:%s" % (mb, old)), old)[1]} if old else set()
        except (Cant, SyntaxError, ValueError, RecursionError, MemoryError) as e:
            cant.append("%s: %s" % (clean(path), clean(e, 160)))
            continue
        tests += len(judged)
        lines = src.splitlines()
        for qual, rule, line, (lo, hi), why in rows:
            if (qual, rule) not in debt:
                w = WAIVER.search("\n".join(lines[max(lo - 2, 0):hi]))  # per line: the reason may not run on into the next one
                (waived if w else findings).append((path, line, rule, qual, w.group(1).strip() if w else why))
    return findings, waived, cant, tests, skipped


def killed(state):
    if os.environ.get("TEST_MISSES_BUG_CHECK") == "off":
        return "TEST_MISSES_BUG_CHECK=off"
    # vazio → flag ausente = a checagem não foi desligada; falhou/ilegível (stat negado) → roda a checagem, o lado seguro, nunca "desligada"
    try:
        os.stat(os.path.join(state, KILL))
        return "flag file " + os.path.join(state, KILL)
    except FileNotFoundError:
        return ""
    except OSError:
        print("NOTE: %s could not stat its kill-switch flag; running the check (the safe side)." % TAG)
        return ""


def load_trial():
    # vazio → n/a (um load); falhou/ilegível (lib ausente ou quebrada) → Cant: sem a régua do braço A/B não há rodada a gravar, e a checagem não finge saber
    path = os.path.join(os.path.dirname(os.path.abspath(__file__)), "gate_check_trial.py")
    try:
        spec = importlib.util.spec_from_file_location("gate_check_trial", path)
        lib = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(lib)
    except Exception as e:  # noqa: BLE001 -- any way of not loading it is "could not tell"
        raise Cant("cannot load %s: %s: %s" % (path, type(e).__name__, e))
    return lib


def main():
    ap = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    ap.add_argument("--repo", default=".")
    ap.add_argument("--base", default="origin/main")
    ap.add_argument("--head", default="HEAD")
    ap.add_argument("--bead", default="")
    ap.add_argument("--city", default=os.environ.get("GC_CITY") or os.environ.get("GC_CITY_PATH") or "/Users/athos/gt/.gascity-gastown-hq")
    ap.add_argument("--no-record", action="store_true")
    a = ap.parse_args()
    state = os.environ.get("TEST_MISSES_BUG_STATE_DIR") or os.path.join(a.city, ".gc")
    why = killed(state)
    if why:
        print("NOTE: %s is switched OFF (%s) -- nothing checked." % (TAG, why))
        return 0
    try:
        trial = load_trial()
    except Cant as e:
        print("%s NÃO SEI -- %s" % (TAG, e))
        return 2
    # vazio → conf ausente = a checagem não foi ligada (desligado); falhou/ilegível → NÃO SEI, nunca "desligado" nem "ligado"
    st, eff, arm, why = trial.resolve(state, STEM, a.bead)
    if st == "desligado":
        print("NOTE: %s %s -- nothing checked." % (TAG, "mode=off in %s.conf" % STEM if why == "mode=off" else "not switched on (%s)" % why))
        return 0
    if st != "ok":
        print("%s NÃO SEI -- %s. Fix or remove it (or kill-switch: TEST_MISSES_BUG_CHECK=off). Not ok, not refused on the code." % (TAG, why))
        return 2
    findings, waived, cant, tests, skipped = analyse(a.repo, a.base, a.head)
    verdict = "test-misses-bug" if findings else "nao-sei" if cant else "ok"
    shown = "REFUSED" if eff == "enforce" else "AVISO (mode %s, does not refuse)" % ("holdout" if arm == "holdout" else "warn")
    if findings:
        print("%s %d test(s) that cannot fail on a defect -- %s:" % (TAG, len(findings), shown))
        for p, n, r, q, w in sorted(findings):
            print("  %s:%d  [%s]  %s -- %s" % (clean(p), n, r, clean(q), clean(w, 160)))
        print("  Fix: make the test assert on behaviour the defect would change (call the code and compare what it returns or does); when a text pin or a smoke run IS the point,\n"
              "  say so on the test:  test-misses-waiver: <why it cannot lie>")
    for p, n, r, q, w in sorted(waived):
        print("  waived  %s:%d  [%s]  %s" % (clean(p), n, r, clean(w, 160)))
    for c in cant:
        print("%s NÃO SEI -- %s" % (TAG, c))
    if skipped:
        print("NOTE: %d changed test file(s) of another kind (shell selftest, js, go) NOT read: a test in them is not seen by this check." % skipped)
    point = lambda r: "%s::%s::%s" % (r[0], r[3], r[2])  # noqa: E731 -- stays the same for the same finding across runs
    if a.bead and arm in ("enforce", "holdout") and not a.no_record:
        why = trial.record_run(state, STEM, a.bead, arm, {"test-misses-bug": "achados", "nao-sei": "nao-sei", "ok": "ok"}[verdict], [point(r) for r in findings], [point(r) for r in waived])
        if why:
            print("NOTE: %s this run was NOT recorded -- %s" % (TAG, why))
    print("%s verdict=%s mode=%s arm=%s tests=%d findings=%d waived=%d skipped=%d" % (TAG, verdict, "holdout" if arm == "holdout" else eff, arm, tests, len(findings), len(waived), skipped))
    return 0 if eff != "enforce" else 1 if findings else 2 if cant else 0


if __name__ == "__main__":
    # an uncaught exception would exit 1 = "found a test that cannot fail": a crashed checker must say it could not tell (2), never look like a finding
    try:
        sys.exit(main())
    except Exception as exc:  # noqa: BLE001
        print("%s NÃO SEI -- internal error: %s: %s" % (TAG, type(exc).__name__, exc))
        sys.exit(2)
