#!/usr/bin/env python3
"""test_cycle_vs_procs_raro.py (ga-jo3yr28): the RARO finding the gate left on ga-0o4myu8, red on the code of the day this was written.
docs/research/ga-0o4myu8-latencia-por-operacao/cycle-vs-procs.py prints the cycle table and, only when 3+ UTC hours carry BOTH cycle.finish and a sampler sample (.gc/machine-utilization.jsonl, n_reviewer_procs), the correlation. Every other way to end up with fewer paired hours (no sampler file, an empty one, torn lines, records of the measurement gap that carry no n_reviewer_procs, samples of other hours) printed nothing after the table: the output of a city with nothing to correlate, exit 0.
The fix says, on stdout next to the table, that the correlation was not computed and why (no sampler file, or how many hours were paired), and leaves the table and the exit code alone.
`python3 -B -I scripts/test_cycle_vs_procs_raro.py` (measured on 3.12). CYCLE_VS_PROCS_UNDER_TEST=<copy.py> runs it against a mutant or against the code of HEAD."""
import calendar, json, os, re, subprocess, sys, tempfile, unittest  # noqa: E401

sys.dont_write_bytecode = True
HERE = os.path.dirname(os.path.abspath(__file__))
SUT = os.environ.get("CYCLE_VS_PROCS_UNDER_TEST") or os.path.normpath(os.path.join(HERE, "..", "..", "docs", "research", "ga-0o4myu8-latencia-por-operacao", "cycle-vs-procs.py"))
CYCLE_HOURS = (10, 11, 12, 13, 14, 15)  # UTC hours of 2026-12-12 that carry cycle.finish
NOT_COMPUTED = "correlação não calculada"
TABLE = "média do ciclo (s) por hora UTC"


def epoch(hour, minute=10, day=12):
    return calendar.timegm((2026, 12, day, hour, minute, 0))


class CycleVsProcs(unittest.TestCase):
    """the REAL script, run as `python3 -I script CITY` on a fake city: two cycle.finish lines an hour for CYCLE_HOURS (150 s, +20 s each hour) and the sampler file each case writes"""

    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.city = tmp.name
        self.sampler_file = os.path.join(self.city, ".gc", "machine-utilization.jsonl")
        self.segment = os.path.join(self.city, ".gc", "runtime", "session-reconciler-trace", "segments", "2026", "12", "12", "segment-000001.jsonl")
        os.makedirs(os.path.dirname(self.segment))
        self.cycles(CYCLE_HOURS)

    def cycles(self, hours):
        with open(self.segment, "w") as f:
            for i, h in enumerate(hours):
                for m in (5, 35):
                    f.write(json.dumps({"site_code": "cycle.finish", "ts": "2026-12-12T%02d:%02d:00Z" % (h, m), "duration_ms": 150000 + 20000 * i}) + "\n")

    def sampler(self, lines):
        """one line each: a dict is written as JSON, a string as it is"""
        with open(self.sampler_file, "w") as f:
            for ln in lines:
                f.write((ln if isinstance(ln, str) else json.dumps(ln)) + "\n")

    @staticmethod
    def samples(hours, day=12):
        """two samples an hour; the reviewers grow with the hour as the cycle does, so for a prefix of CYCLE_HOURS the correlation of the paired hours is exactly 1"""
        return [{"ts": epoch(h, m, day), "n_reviewer_procs": 8 + 2 * i, "state": "productive"} for i, h in enumerate(hours) for m in (10, 40)]

    def run_sut(self):
        p = subprocess.run([sys.executable, "-I", SUT, self.city], capture_output=True, text=True, encoding="utf-8", timeout=60)
        return p.returncode, p.stdout, p.stderr

    def not_computed(self):
        """exit 0, the table is still printed, no r line, and exactly one line says the correlation was not computed: returns that line"""
        rc, out, err = self.run_sut()
        self.assertEqual(rc, 0, err)
        self.assertIn(TABLE, out)
        self.assertNotIn(" r = ", out)
        said = [ln for ln in out.splitlines() if NOT_COMPUTED in ln]
        self.assertEqual(len(said), 1, out)
        return said[0]

    def paired(self, line, n):
        self.assertRegex(line, r"(?<![0-9])%d horas? pareadas?" % n)

    def computed(self):
        """exit 0 and no 'not computed' line anywhere: returns stdout, where the callers look for the correlation line"""
        rc, out, err = self.run_sut()
        self.assertEqual(rc, 0, err)
        self.assertNotIn(NOT_COMPUTED, out)
        return out

    # --- the finding: failure output must not look like "nothing to correlate" ---

    def test_no_sampler_file_says_so_names_the_file_and_says_zero_paired_hours(self):
        line = self.not_computed()
        self.assertIn("sem amostrador", line)
        self.assertIn(".gc/machine-utilization.jsonl", line)  # which file it looked for: the next step is to find out why it is not there
        self.paired(line, 0)

    def test_a_dangling_link_at_the_sampler_path_is_no_sampler_too(self):
        os.symlink(os.path.join(self.city, "nao-existe.jsonl"), self.sampler_file)
        line = self.not_computed()
        self.assertIn("sem amostrador", line)
        self.paired(line, 0)

    def test_a_sampler_file_with_nothing_usable_says_zero_paired_hours_and_does_not_claim_there_is_no_sampler(self):
        gap = {"ts": epoch(11), "working": 0, "had_work": 0, "state": "unknown", "dolt_ok": False}  # the shape the sampler writes when it cannot reach the store (state unknown, machine-utilization-sampler.py): no n_reviewer_procs
        cases = (("an empty file", []), ("only torn lines", ["{not json", '{"ts": 17971', "###"]), ("only records of the measurement gap", [dict(gap, ts=epoch(h)) for h in CYCLE_HOURS]),
                 ("the count typed as text", [dict(s, n_reviewer_procs=str(s["n_reviewer_procs"])) for s in self.samples(CYCLE_HOURS)]), ("samples of another day", self.samples(CYCLE_HOURS, day=11)))
        for name, body in cases:
            with self.subTest(name):
                self.sampler(body)
                line = self.not_computed()
                self.assertNotIn("sem amostrador", line)
                self.paired(line, 0)

    def test_one_or_two_paired_hours_say_how_many_and_how_many_it_takes(self):
        for n in (1, 2):
            with self.subTest(n):
                self.sampler(self.samples(CYCLE_HOURS[:n]))
                line = self.not_computed()
                self.assertNotIn("sem amostrador", line)
                self.paired(line, n)
                self.assertIn("mínimo 3", line)

    def test_paired_hours_are_the_hours_both_series_share_not_the_hours_of_either(self):
        self.sampler(self.samples((14, 15, 20, 21)))  # six cycle hours, four sampled hours, two in common
        self.paired(self.not_computed(), 2)

    # --- controls: green before the fix and after it ---

    def test_three_paired_hours_still_compute_the_correlation_the_boundary_is_3_not_2_and_not_4(self):
        self.sampler(self.samples(CYCLE_HOURS[:3]))
        self.assertRegex(self.computed(), r"3 horas, r = 1\.00")

    def test_six_paired_hours_compute_the_correlation_and_the_bins(self):
        self.sampler(self.samples(CYCLE_HOURS))
        out = self.computed()
        self.assertRegex(out, r"6 horas, r = 1\.00")
        self.assertEqual(len(re.findall(r"procs: +\d+ horas, ciclo médio", out)), 3, out)

    def test_records_with_no_count_stay_out_of_the_pairing_and_do_not_count_as_zero(self):
        gap = [{"ts": epoch(h, 55), "state": "unknown", "dolt_ok": False} for h in CYCLE_HOURS]  # one in each hour of the cycle: the three good hours also carry one, the other three carry nothing else
        self.sampler(self.samples(CYCLE_HOURS[:3]) + gap)
        out = self.computed()
        self.assertRegex(out, r"3 horas, r = 1\.00")
        self.assertRegex(out, r"8-11 procs: +2 horas, ciclo médio +160 s")  # a gap record read as 0 would pair hours 13-15 as zeros and drag the means of hours 10 and 11 below 8
        self.assertRegex(out, r"12-15 procs: +1 horas, ciclo médio +190 s")

    def test_a_city_with_no_cycle_finish_still_ends_on_its_own_message(self):
        self.cycles(())
        rc, out, err = self.run_sut()
        self.assertEqual(rc, 1)
        self.assertIn("nenhum cycle.finish encontrado", err)
        self.assertNotIn(NOT_COMPUTED, out)


if __name__ == "__main__":
    unittest.main()
