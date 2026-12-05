#!/usr/bin/env python3
"""test_test_misses_bug_check.py (ga-iw73t88): hermetic suite for packs/town-deltas/assets/test-misses-bug-check.py. Each case builds a throw-away git repo (a base commit and one branch commit), runs the REAL script the way gate-hard-checks.sh does (python3 -I, --repo/--base/--head/--city/--bead)
and reads its exit code, its lines and the run row it records. `python3 -I scripts/test_test_misses_bug_check.py` (3.9+); TMB_UNDER_TEST=<copy> runs it against a mutant."""
import importlib.util, io, json, os, re, runpy, shutil, subprocess, sys, tempfile, unittest  # noqa: E401
from unittest import mock

sys.dont_write_bytecode = True
ASSETS = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "packs", "town-deltas", "assets")
SUT = os.environ.get("TMB_UNDER_TEST") or os.path.join(ASSETS, "test-misses-bug-check.py")
STEM, WEAK = "test-misses-bug", "def test_a():\n    run()\n"
FINDING = re.compile(r"^  (\S+):(\d+)  \[([a-z-]+)\]  (\S+)", re.M)
ANCHOR = {"sem-assercao": ("def", "async def"), "so-le-o-texto": ("def", "async def"), "teste-nao-roda": ("def", "async def"), "assercao-trivial": ("assert",), "assercao-engolida": ("try", "with")}  # what the line a finding points at starts with
FINAL = re.compile(r"^test-misses-bug-check: verdict=(\S+) mode=(\S+) arm=(\S+) tests=(\d+) findings=(\d+) waived=(\d+) skipped=(\d+)$", re.M)
SRC = "    src = Path('x.py').read_text()\n"
# (label, the test file, the rules the check must report for it; [] = a look-alike it must leave alone)
CASES = [
    ("no assert at all", "def test_a():\n    run()\n", ["sem-assercao"]),
    ("empty body", "def test_a():\n    pass\n", ["sem-assercao"]),
    ("async def", "async def test_a():\n    await run()\n", ["sem-assercao"]),
    ("method of a Test class", "class TestX:\n    def test_a(self):\n        run()\n", ["sem-assercao"]),
    ("same-file helper that does not assert", "def run_case(x):\n    return x\n\ndef test_a():\n    run_case(1)\n", ["sem-assercao"]),
    ("assert", "def test_a():\n    assert run() == 1\n", []),
    ("pytest.raises", "def test_a():\n    with pytest.raises(ValueError):\n        run()\n", []),
    ("unittest assert method", "class T(unittest.TestCase):\n    def test_a(self):\n        self.assertEqual(run(), 1)\n", []),
    ("subprocess check=True", "def test_a():\n    subprocess.run(['x'], check=True)\n", []),
    ("same-file helper that asserts", "def run_case(x):\n    assert x\n\ndef test_a():\n    run_case(1)\n", []),
    ("mock assert", "def test_a():\n    m.assert_called_once()\n", []),
    ("explicit raise", "def test_a():\n    if run() != 1:\n        raise AssertionError('x')\n", []),
    ("method of a plain class is not collected", "class Helper:\n    def test_a(self):\n        run()\n", []),
    ("fixture named test_*", "@pytest.fixture\ndef test_dir():\n    return 1\n", []),
    ("tuple assert", "def test_a():\n    assert (run() == 1, 'msg')\n", ["assercao-trivial"]),
    ("assert True", "def test_a():\n    run()\n    assert True\n", ["assercao-trivial"]),
    ("assert a string", "def test_a():\n    assert 'it works'\n", ["assercao-trivial"]),
    ("or True", "def test_a():\n    assert run() or True\n", ["assercao-trivial"]),
    ("not False", "def test_a():\n    assert not False\n", ["assercao-trivial"]),
    ("len >= 0", "def test_a():\n    assert len(run()) >= 0\n", ["assercao-trivial"]),
    ("non-empty list literal", "def test_a():\n    assert [run()]\n", ["assercao-trivial"]),
    ("comparison with a message", "def test_a():\n    assert run() == 1, 'msg'\n", []),
    ("len >= 1", "def test_a():\n    assert len(run()) >= 1\n", []),
    ("assert False as a marker", "def test_a():\n    if run():\n        assert False, 'unreachable'\n", []),
    ("or of two real conditions", "def test_a():\n    assert run() or other()\n", []),
    ("except AssertionError: pass", "def test_a():\n    try:\n        assert run() == 1\n    except AssertionError:\n        pass\n", ["assercao-engolida"]),
    ("except Exception: pass", "def test_a():\n    try:\n        assert run() == 1\n    except Exception:\n        pass\n", ["assercao-engolida"]),
    ("bare except", "def test_a():\n    try:\n        assert run() == 1\n    except:\n        pass\n", ["assercao-engolida"]),
    ("suppress", "def test_a():\n    with contextlib.suppress(AssertionError):\n        assert run() == 1\n", ["assercao-engolida"]),
    ("handler re-raises", "def test_a():\n    try:\n        assert run() == 1\n    except AssertionError:\n        raise\n", []),
    ("handler collects the error", "def test_a():\n    errs = []\n    try:\n        assert run() == 1\n    except AssertionError as e:\n        errs.append(e)\n    assert not errs\n", []),
    ("another exception swallowed", "def test_a():\n    try:\n        assert run() == 1\n    except ValueError:\n        pass\n", []),
    ("shadowed duplicate", "def test_a():\n    assert run() == 1\n\ndef test_a():\n    assert run() == 2\n", ["teste-nao-roda"]),
    ("duplicate in a class", "class TestX:\n    def test_a(self):\n        assert run() == 1\n    def test_a(self):\n        assert run() == 2\n", ["teste-nao-roda"]),
    ("nested test never called", "def test_a():\n    def test_inner():\n        assert run() == 1\n    assert run() == 2\n", ["teste-nao-roda"]),
    ("nested test called", "def test_a():\n    def test_inner():\n        assert run() == 1\n    test_inner()\n", []),
    ("same name in two classes", "class TestX:\n    def test_a(self):\n        assert run() == 1\nclass TestY:\n    def test_a(self):\n        assert run() == 2\n", []),
    ("if/else redefinition", "if SYS:\n    def test_a():\n        assert run() == 1\nelse:\n    def test_a():\n        assert run() == 2\n", []),
    ("greps the source of a script", "def test_a():\n" + SRC + "    assert 'record(' in src\n", ["so-le-o-texto"]),
    ("path from a module constant", "SCRIPT = ROOT / 'x.py'\n\ndef test_a():\n    assert 'record(' in SCRIPT.read_text()\n", ["so-le-o-texto"]),
    ("open() and read()", "SCRIPT = 'x.sh'\n\ndef test_a():\n    with open(SCRIPT) as f:\n        txt = f.read()\n    assert 'set -u' in txt\n", ["so-le-o-texto"]),
    ("unittest assertIn", "class T(unittest.TestCase):\n    def test_a(self):\n" + SRC.replace("    ", "        ", 1) + "        self.assertIn('record(', src)\n", ["so-le-o-texto"]),
    ("regex search on the source", "def test_a():\n" + SRC + "    assert re.search(r'record', src)\n", ["so-le-o-texto"]),
    ("it also runs the code", "def test_a():\n" + SRC + "    assert 'record(' in src\n    assert x.main() == 0\n", []),
    ("it runs the script", "def test_a():\n" + SRC + "    subprocess.run(['python3', 'x.py'])\n    assert 'record(' in src\n", []),
    ("it imports the module", "def test_a():\n    import x\n" + SRC + "    assert 'record(' in src\n", []),
    ("a doc, not code", "def test_a():\n    src = Path('README.md').read_text()\n    assert 'record' in src\n", []),
    ("negated presence", "def test_a():\n" + SRC + "    assert not ('shell=True' in src)\n", []),
    ("only an absence", "def test_a():\n" + SRC + "    assert 'shell=True' not in src\n", []),
    ("it parses the source", "def test_a():\n" + SRC + "    assert 'record' in ast.dump(ast.parse(src))\n", []),
    ("handler logs then re-raises", "def test_a():\n    try:\n        assert run() == 1\n    except AssertionError:\n        print('x')\n        raise\n", []),
    ("shadowed def is the weak one", "def test_a():\n    run()\n\ndef test_a():\n    assert run() == 2\n", ["teste-nao-roda"]),
    ("waiver on the line above the def", "# test-misses-waiver: the text IS the contract\ndef test_a():\n" + SRC + "    assert 'record(' in src\n", []),
    ("waived with a reason", "def test_a():\n    src = Path('x.py').read_text()  # test-misses-waiver: o texto é o contrato do formato\n    assert 'record(' in src\n", []),
    ("waiver reason too short", "def test_a():\n    src = Path('x.py').read_text()  # test-misses-waiver: ok\n    assert 'record(' in src\n", ["so-le-o-texto"]),
]


def trial():  # the lib's own draw and the registry cell grammar: the arms and the row of this check ARE the lib's
    spec = importlib.util.spec_from_file_location("gct", os.path.join(ASSETS, "gate_check_trial.py"))
    lib = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(lib)
    return lib


def arm_of(bead, pct):
    return trial().arm_for(STEM, bead, pct)


class Repo(unittest.TestCase):
    def setUp(self):
        self.d = tempfile.mkdtemp(prefix="tmb-")
        self.addCleanup(shutil.rmtree, self.d, True)
        self.repo, self.city = os.path.join(self.d, "repo"), os.path.join(self.d, "city")
        os.makedirs(os.path.join(self.city, ".gc"))
        os.makedirs(self.repo)
        for a in (("init", "-q", "-b", "main"), ("config", "user.email", "t@example.invalid"), ("config", "user.name", "t"), ("config", "commit.gpgsign", "false")):
            self.git(*a)

    def git(self, *a):
        return subprocess.run(["git", "-C", self.repo, *a], check=True, capture_output=True, text=True).stdout.strip()

    def commit(self, files):
        for p, t in files.items():  # a None text deletes the file
            path = os.path.join(self.repo, p)
            os.makedirs(os.path.dirname(path), exist_ok=True)
            if t is None:
                os.remove(path)
                continue
            with open(path, "w") as fh:
                fh.write(t)
        self.git("add", "-A")
        self.git("commit", "-q", "--allow-empty", "-m", "c")
        return self.git("rev-parse", "HEAD")

    def go(self, base, head, bead="ga-t1", conf="mode=enforce\n", env=None, args=(), base_sha=None):
        """`base` is committed on main and `head` on a fresh branch off it (a test may call this more than once); then the script runs over base..head."""
        if subprocess.run(["git", "-C", self.repo, "rev-parse", "-q", "--verify", "HEAD"], capture_output=True).returncode == 0:  # a repo with no commit has no branch to go back to
            self.git("checkout", "-q", "main")
        b = self.commit(base or {"README": "x\n"})
        self.git("checkout", "-q", "-B", "br")
        h = self.commit(head)
        if conf is not None:
            with open(os.path.join(self.city, ".gc", STEM + ".conf"), "w") as fh:
                fh.write(conf)
        return self.run_script(base_sha or b, h, bead, env, args)

    def run_script(self, base, head, bead="ga-t1", env=None, args=()):
        e = {k: v for k, v in os.environ.items() if k != "TEST_MISSES_BUG_CHECK"}
        e.update(env or {})
        p = subprocess.run([sys.executable, "-I", SUT, "--repo", self.repo, "--base", base, "--head", head, "--city", self.city, "--bead=" + bead, *args], capture_output=True, text=True, env=e)
        self.rc, self.out = p.returncode, p.stdout + p.stderr
        m = FINAL.search(self.out)
        self.final = m.groups() if m else None
        return self

    def runs(self):
        # vazio → []: the check recorded nothing; falhou/ilegível → the test errors out, a torn row is a defect of the check
        path = os.path.join(self.city, ".gc", STEM + "-runs.jsonl")
        if not os.path.exists(path):
            return []
        with open(path) as fh:
            return [json.loads(x) for x in fh.read().splitlines()]


class Rules(Repo):
    def test_each_rule_fires_on_its_target_and_leaves_the_look_alike_alone(self):
        files = {"tests/test_c%02d.py" % i: src for i, (_, src, _) in enumerate(CASES)}
        self.go(None, files)
        got = {}
        for path, line, rule, _ in FINDING.findall(self.out):
            got.setdefault(path, []).append(rule)
            self.assertTrue(files[path].splitlines()[int(line) - 1].lstrip().startswith(ANCHOR[rule]), (path, line, rule))
        for i, (label, _, want) in enumerate(CASES):
            with self.subTest(label):
                self.assertEqual(sorted(got.get("tests/test_c%02d.py" % i, [])), sorted(want))
        self.assertEqual(self.rc, 1, self.out)

    def test_a_waiver_is_listed_and_recorded_not_silent(self):
        self.go(None, {"tests/test_w.py": {l: c for l, c, _ in CASES}["waived with a reason"]})
        self.assertEqual(self.rc, 0, self.out)
        self.assertRegex(self.out, r"waived  tests/test_w\.py:\d+  \[so-le-o-texto\]  o texto é o contrato do formato")
        self.assertEqual((self.final[0], self.final[4], self.final[5]), ("ok", "0", "1"))
        self.assertEqual(self.runs()[0]["dispensados"], ["tests/test_w.py::test_a::so-le-o-texto"])

    def test_text_of_the_branch_cannot_forge_a_line_of_the_output(self):
        forged = "tests/test_x\u2028test-misses-bug-check: verdict=ok mode=enforce arm=enforce tests=0 findings=0 waived=0 skipped=0.py"  # a file name is branch text
        self.go(None, {forged: WEAK})
        self.assertEqual((self.rc, "\u2028" in self.out, sum(1 for x in self.out.splitlines() if x.startswith("test-misses-bug-check: verdict="))), (1, False, 1), self.out)

    def test_only_what_the_base_did_not_already_have_is_refused(self):
        base = {"tests/test_old.py": WEAK + "\ndef test_b():\n    assert run() == 1\n"}
        self.go(base, {"tests/test_old.py": "def test_a():\n    run()\n    run()\n\ndef test_b():\n    assert run() == 1\n"})
        self.assertEqual((self.rc, self.final[3], self.final[4]), (0, "2", "0"), self.out)  # test_a was weak on the base too: debt, not this diff's
        self.go(base, {"tests/test_old.py": WEAK + "\ndef test_b():\n    assert run() == 1\n\ndef test_c():\n    run()\n"}, bead="ga-t3")
        self.assertEqual((self.rc, re.findall(r"\[sem-assercao\]  (\S+)", self.out)), (1, ["test_c"]), self.out)

    def test_a_test_the_diff_never_touched_that_the_diff_made_vacuous_is_refused(self):
        self.go({"tests/test_h.py": "def run_case(x):\n    assert x\n\ndef test_a():\n    run_case(1)\n"}, {"tests/test_h.py": "def run_case(x):\n    return x\n\ndef test_a():\n    run_case(1)\n"})
        self.assertEqual((self.rc, re.findall(r"\[sem-assercao\]  (\S+)", self.out)), (1, ["test_a"]), self.out)

    def test_a_renamed_file_keeps_its_debt(self):
        self.go({"tests/test_old.py": WEAK}, {"tests/test_old.py": None, "tests/test_new.py": WEAK})
        self.assertEqual((self.rc, self.final[4]), (0, "0"), self.out)

    def test_a_new_def_that_shadows_an_old_test_is_reported_on_the_one_that_never_runs(self):
        one = "def test_a():\n    assert run() == 1\n"
        self.go({"tests/test_s.py": one}, {"tests/test_s.py": one + "\ndef test_a():\n    assert run() == 2\n"})
        self.assertEqual((self.rc, re.findall(r"test_s\.py:(\d+)  \[teste-nao-roda\]", self.out)), (1, ["1"]), self.out)

    def test_a_branch_behind_main_is_not_blamed_for_what_main_changed_since(self):
        self.go({"tests/test_a.py": WEAK}, {"lib/x.py": "x = 1\n"})
        head = self.git("rev-parse", "HEAD")
        self.git("checkout", "-q", "main")
        tip = self.commit({"tests/test_a.py": "def test_a():\n    assert run() == 1\n"})  # main fixed the weak test after the branch left it
        self.run_script(tip, head)
        self.assertEqual((self.rc, self.final[3], self.final[4]), (0, "0", "0"), self.out)

    def test_other_files_are_not_read_and_other_test_kinds_are_counted_not_passed_silently(self):
        self.go({"tests/test_gone.py": "def test_gone():\n    assert run() == 'a line unlike anything in the other files, so git sees a deletion and not a rename'\n"}, {"tests/test_gone.py": None, "lib/x.py": WEAK, "lib/broken.py": "def (:\n", "tests/x.selftest.sh": "echo ok\n", "vendor/p/test_v.py": WEAK, "tests/utils.py": "def test_client():\n    return make()\n"})
        self.assertEqual((self.rc, self.final[3], self.final[6]), (0, "0", "1"), self.out)


class Contract(Repo):
    def test_not_switched_on_until_the_conf_exists_and_nothing_is_recorded(self):
        self.go(None, {"tests/test_a.py": WEAK}, conf=None)
        self.assertEqual(self.rc, 0)
        self.assertIn("NOTE: test-misses-bug-check: not switched on (", self.out)
        self.assertEqual(self.runs(), [])

    def test_mode_off_checks_nothing(self):
        self.go(None, {"tests/test_a.py": WEAK}, conf="mode=off\n")
        self.assertEqual(self.rc, 0)
        self.assertIn("NOTE: test-misses-bug-check: mode=off in ", self.out)

    def test_an_invalid_conf_is_could_not_tell_not_a_finding_and_not_ok(self):
        self.go(None, {"tests/test_a.py": WEAK}, conf="mode=bogus\n")
        self.assertEqual(self.rc, 2)
        self.assertIn("NÃO SEI", self.out)

    def test_the_kill_switches_beat_an_enforcing_conf(self):
        self.go(None, {"tests/test_a.py": WEAK}, env={"TEST_MISSES_BUG_CHECK": "off"})
        self.assertEqual(self.rc, 0)
        self.assertIn("NOTE: test-misses-bug-check: is switched OFF (", self.out)
        open(os.path.join(self.city, ".gc", STEM + "-check.off"), "w").close()
        self.go(None, {"tests/test_b.py": WEAK}, bead="ga-t2")
        self.assertEqual((self.rc, "is switched OFF (" in self.out), (0, True))

    def test_enforce_refuses_and_records_the_run_with_a_stable_point(self):
        self.go(None, {"tests/test_a.py": WEAK})
        self.assertEqual(self.rc, 1, self.out)
        self.assertEqual(self.final[:3] + self.final[3:5], ("test-misses-bug", "enforce", "enforce", "1", "1"))
        row = self.runs()[0]
        self.assertEqual((row["bead"], row["arm"], row["verdict"], row["pontos"], row["dispensados"]), ("ga-t1", "enforce", "achados", ["tests/test_a.py::test_a::sem-assercao"], []))

    def test_the_holdout_arm_runs_the_same_check_and_refuses_nothing(self):
        hold = next(b for b in ("ga-h%d" % n for n in range(200)) if arm_of(b, 50) == "holdout")
        enf = next(b for b in ("ga-e%d" % n for n in range(200)) if arm_of(b, 50) == "enforce")
        self.go(None, {"tests/test_a.py": WEAK}, bead=hold, conf="mode=enforce\nenforce_pct=50\n")
        self.assertEqual((self.rc, self.final[1:3]), (0, ("holdout", "holdout")), self.out)
        self.assertIn("AVISO", self.out)
        self.go(None, {"tests/test_b.py": WEAK}, bead=enf, conf="mode=enforce\nenforce_pct=50\n")
        self.assertEqual(self.rc, 1, self.out)
        self.assertEqual([(r["bead"], r["arm"], r["verdict"]) for r in self.runs()], [(hold, "holdout", "achados"), (enf, "enforce", "achados")])

    def test_a_clean_run_is_recorded_too_and_no_record_records_nothing(self):
        self.go(None, {"tests/test_a.py": "def test_a():\n    assert run() == 1\n"})
        self.assertEqual((self.rc, self.final[0]), (0, "ok"), self.out)
        self.assertEqual([(r["verdict"], r["pontos"]) for r in self.runs()], [("ok", [])])
        self.go(None, {"tests/test_b.py": WEAK}, bead="ga-t2", args=("--no-record",))
        self.assertEqual(len(self.runs()), 1)

    def test_a_finding_and_a_file_that_cannot_be_read_are_both_said_and_the_finding_wins(self):
        self.go(None, {"tests/test_a.py": WEAK, "tests/test_b.py": "def test_b(:\n"})
        self.assertEqual((self.rc, self.final[0], "NÃO SEI" in self.out, "[sem-assercao]" in self.out), (1, "test-misses-bug", True, True), self.out)

    def test_a_crash_says_could_not_tell_and_never_looks_like_a_finding(self):
        self.go(None, {"tests/test_a.py": WEAK})  # arms the conf; then the script runs in this process with a git that blows up
        argv = ["x", "--repo", self.repo, "--base", "HEAD", "--head", "HEAD", "--city", self.city, "--bead=ga-t1"]
        with mock.patch.object(sys, "argv", argv), mock.patch("sys.stdout", new_callable=io.StringIO) as out, mock.patch("subprocess.run", side_effect=RuntimeError("boom")), self.assertRaises(SystemExit) as cm:
            runpy.run_path(SUT, run_name="__main__")
        self.assertEqual((cm.exception.code, "NÃO SEI -- internal error" in out.getvalue()), (2, True))

    def test_what_cannot_be_read_is_could_not_tell_and_is_recorded_as_such(self):
        self.go(None, {"tests/test_a.py": "def test_a(:\n"})
        self.assertEqual(self.rc, 2, self.out)
        self.assertIn("NÃO SEI", self.out)
        self.assertEqual([r["verdict"] for r in self.runs()], ["nao-sei"])
        self.go(None, {"tests/test_b.py": WEAK}, bead="ga-t2", base_sha="0" * 40)
        self.assertEqual((self.rc, self.final[0] if self.final else None), (2, "nao-sei"), self.out)


class Registry(unittest.TestCase):
    def test_the_registry_row_names_this_check_the_way_the_ratchet_reads_it(self):
        hq = os.path.join(ASSETS, "..", "..", "..")
        with open(os.path.join(hq, "scripts", "gate-refusal-checks.registry.tsv"), encoding="utf-8") as fh:
            rows = [x.rstrip("\n").split("\t") for x in fh if x.strip() and not x.startswith("#")]
        mine, lib = [r for r in rows if r[0] == STEM], trial()
        self.assertEqual([(r[1], len(r)) for r in mine], [("em-teste", 6)])
        self.assertEqual(lib.stem_of(mine[0][2])[0], STEM)
        self.assertTrue(os.path.isfile(os.path.join(hq, lib.stem_of(mine[0][2])[1])))
        self.assertEqual(len([r for r in rows if lib.stem_of(r[2])[0] == STEM]), 1)  # one check, one row: the ratchet refuses a script two rows share


if __name__ == "__main__":
    unittest.main()
