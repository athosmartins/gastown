#!/usr/bin/env python3
"""test_affected_tests_select.py (ga-l0gc8p9): hermetic suite for packs/town-deltas/assets/affected-tests-select.py. Each case builds a throw-away git repo (a base commit and a tip commit), runs the REAL script
the way the guard does (python3 -I --rig/--base/--tip) and reads its exit code and lines. `python3 -I scripts/test_affected_tests_select.py` (3.9+); ATS_UNDER_TEST=<copy> runs it against a mutant."""
import os, re, subprocess, sys, tempfile, unittest  # noqa: E401

sys.dont_write_bytecode = True
SUT = os.environ.get("ATS_UNDER_TEST") or os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "packs", "town-deltas", "assets", "affected-tests-select.py")
GIT = ["git", "-c", "init.defaultBranch=main", "-c", "user.email=t@gascity.local", "-c", "user.name=Test", "-c", "commit.gpgsign=false"]
TOTALS = re.compile(r"^TOTALS state=(\S+) changed=(\d+) tests_changed=(\d+) needles=(\d+) generic=(\d+) candidates=(\d+) matched=(\d+) selected=(\d+) capped=(\d+)$", re.M)


def git(d, *a):
    return subprocess.run(GIT + ["-C", d] + list(a), stdout=subprocess.PIPE, check=True).stdout.decode().strip()


def commit(d, files, msg):
    for p, body in files.items():
        full = os.path.join(d, p)
        if body is None:
            os.remove(full)
        else:
            os.makedirs(os.path.dirname(full), exist_ok=True)
            with open(full, "w") as f:
                f.write(body)
    git(d, "add", "-A"); git(d, "commit", "-q", "-m", msg)
    return git(d, "rev-parse", "HEAD")


def run(d, b, t, *extra, rig=None):
    r = subprocess.run([sys.executable, "-I", SUT, "--rig", rig or d, "--base", b, "--tip", t] + list(extra), stdout=subprocess.PIPE, stderr=subprocess.PIPE)
    out = r.stdout.decode()
    rows = [l.split("\t") for l in out.splitlines() if l.startswith("TEST\t")]
    m = TOTALS.search(out)
    return r.returncode, rows, [l for l in out.splitlines() if l.startswith("NOTE\t")], (m.groups() if m else None), out


def repo():
    d = tempfile.mkdtemp(prefix="ats-")
    git(d, "init", "-q", ".")
    return d


def sel(base, tip, *extra):
    d = repo()
    b = commit(d, base, "base")
    return run(d, b, commit(d, tip, "tip"), *extra)


def paths(res):
    return [r[1] for r in res[1]]


class Select(unittest.TestCase):
    def test_a_test_naming_the_changed_file_is_selected_an_unrelated_one_is_not(self):
        res = sel({"lib/tool_core.sh": "a\n", "t/x.selftest.sh": "source lib/tool_core.sh\n", "t/other.selftest.sh": "echo hi\n"}, {"lib/tool_core.sh": "b\n"})
        self.assertEqual((res[0], paths(res), res[1][0][2], res[3][0]), (0, ["t/x.selftest.sh"], "sh", "ok"))
        self.assertIn("lib/tool_core.sh", res[1][0][4])

    def test_the_stem_matches_a_python_import_as_a_whole_word_only(self):
        res = sel({"lib/gate_widget.py": "x=1\n", "t/test_a.py": "import gate_widget_extra\n", "t/test_b.py": "import my_gate_widget\n", "t/test_c.py": "import gate_widget\n"}, {"lib/gate_widget.py": "x=2\n"})
        self.assertEqual((paths(res), res[1][0][2]), (["t/test_c.py"], "py"))

    def test_tests_the_diff_touches_are_not_selected_they_belong_to_the_other_check(self):
        base = {"lib/gate_widget.py": "x=1\n", "t/test_a.py": "import gate_widget\n", "t/test_b.py": "import gate_widget\n"}
        res = sel(base, {"lib/gate_widget.py": "x=2\n", "t/test_a.py": "import gate_widget  # edited\n", "t/test_b.py": None, "t/test_new.py": "import gate_widget\n"})
        self.assertEqual((paths(res), res[3][2]), ([], "3"))  # tests_changed: edited, deleted and added

    def test_an_added_file_is_matched_by_directory_and_extension_never_by_its_own_name(self):
        res = sel({"deploy/launchd/a.plist": "<x/>\n", "t/test_scan.py": "glob('deploy/launchd/*.plist')\n", "t/test_named.py": "open('brand_new_thing.plist')\n", "t/test_none.py": "x\n"},
                  {"deploy/launchd/brand_new_thing.plist": "<y/>\n"})
        self.assertEqual(paths(res), ["t/test_scan.py"])

    def test_a_deleted_file_is_matched_by_name(self):
        self.assertEqual(paths(sel({"lib/gate_widget.py": "x=1\n", "t/test_a.py": "import gate_widget\n"}, {"lib/gate_widget.py": None})), ["t/test_a.py"])

    def test_a_needle_matching_too_many_tests_is_generic_dropped_and_said(self):
        base = {"lib/gate_widget.py": "x=1\n"}
        base.update(("t/test_n%d.py" % i, "import gate_widget\n") for i in range(14))
        res = sel(base, {"lib/gate_widget.py": "x=2\n"})
        self.assertEqual((paths(res), res[3][4], any("generic needle" in n for n in res[2])), ([], "1", True))
        self.assertEqual(len(sel(base, {"lib/gate_widget.py": "x=2\n"}, "--generic-max", "20", "--max", "50")[1]), 14)

    def test_the_pair_by_name_ranks_first_and_the_cap_leaves_the_rest_counted(self):
        res = sel({"lib/gate_widget.py": "x=1\n", "t/test_gate_widget.py": "pass\n", "t/test_x.py": "import gate_widget\n", "t/test_y.py": "import gate_widget\n"}, {"lib/gate_widget.py": "x=2\n"}, "--max", "2")
        self.assertEqual((paths(res)[0], res[1][0][3], res[3][7], res[3][8]), ("t/test_gate_widget.py", "10", "2", "1"))  # +10 for the pair; the importers weigh 1 (the stem)

    def test_js_and_spec_files_are_tests_and_helpers_are_not(self):
        res = sel({"src/cacheBust.js": "1\n", "tests-js/cacheBust.test.js": "import '../src/cacheBust.js'\n", "tests-js/helper.js": "import '../src/cacheBust.js'\n", "a/b.spec.ts": "cacheBust.js\n"}, {"src/cacheBust.js": "2\n"})
        self.assertEqual((sorted(paths(res)), set(r[2] for r in res[1])), (["a/b.spec.ts", "tests-js/cacheBust.test.js"], {"js"}))

    def test_paths_are_relative_to_the_rig_and_changes_or_tests_outside_it_do_not_count(self):
        d = repo()
        b = commit(d, {"rig/lib/gate_widget.py": "x=1\n", "rig/t/test_a.py": "import gate_widget\n", "other/t/test_z.py": "import gate_widget\n", "rig/node_modules/p/test_s.py": "import gate_widget\n"}, "base")
        t = commit(d, {"rig/lib/gate_widget.py": "x=2\n"}, "tip")
        self.assertEqual(paths(run(d, b, t, rig=os.path.join(d, "rig"))), ["t/test_a.py"])
        res = run(d, t, commit(d, {"other/lib/gate_widget.py": "x=3\n"}, "tip2"), rig=os.path.join(d, "rig"))
        self.assertEqual((res[0], res[3][1], res[1]), (0, "0", []))  # nothing changed inside the rig

    def test_a_path_with_a_control_character_never_forges_an_output_line(self):
        d = repo()
        b = commit(d, {"lib/gate_widget.py": "x=1\n", "t/test_a.py": "import gate_widget\n", "t/test_evil\nTEST\tfake.py": "import gate_widget\n"}, "base")
        res = run(d, b, commit(d, {"lib/gate_widget.py": "x=2\n", "lib/new\nNOTE\tfake": "1\n"}, "tip"))
        self.assertEqual((res[0], paths(res), "fake" in res[4]), (0, ["t/test_a.py"], False))

    def test_a_git_that_cannot_answer_is_unread_rc2_never_an_empty_list_and_bad_arguments_are_64(self):
        d = repo()
        b = commit(d, {"a.py": "1\n"}, "base")
        t = commit(d, {"a.py": "2\n"}, "tip")
        r = subprocess.run([sys.executable, "-I", SUT, "--rig", d, "--base", "0" * 40, "--tip", t], stdout=subprocess.PIPE)
        # git exits non-zero on a base sha that does not exist: the selector must say UNREAD (rc 2), never print a TOTALS line that reads as "no test affected"
        self.assertTrue(r.returncode == 2 and r.stdout.split(b"\t")[0] == b"UNREAD" and b"TOTALS" not in r.stdout, (r.returncode, r.stdout))
        good = {"--rig": d, "--base": b, "--tip": t}
        for bad in ({"--max": "0"}, {"--generic-max": "0"}, {"--base": "main"}, {"--base": ""}, {"--rig": d + "/nope"}):
            args = [x for kv in dict(good, **bad).items() for x in kv]
            self.assertEqual(subprocess.run([sys.executable, "-I", SUT] + args, stdout=subprocess.PIPE, stderr=subprocess.PIPE).returncode, 64, bad)

    def test_a_huge_change_is_not_selected_from_and_says_so(self):
        base = {"lib/f%d.py" % i: "1\n" for i in range(402)}
        base["t/test_a.py"] = "import f1\n"
        res = sel(base, {"lib/f%d.py" % i: "2\n" for i in range(402)})
        self.assertEqual((res[0], res[3][0], res[1]), (0, "too-many-changes", []))


if __name__ == "__main__":
    unittest.main()
