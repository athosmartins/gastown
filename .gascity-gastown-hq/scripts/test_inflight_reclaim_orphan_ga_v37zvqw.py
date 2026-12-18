"""ga-v37zvqw (2) — an in_progress bead whose pool session no longer exists goes back to the queue in <= 15 min.

18/12/2026: six WA beads (wa-v8itpj.2, .2.1, wa-tbn894.5.3, wa-a0puse, wa-96h0if, wa-dwtdqs.3) sat in_progress with their session gone
until the Mayor returned them by hand. What the guard's own log shows:

  * the fast path for a provably-dead concrete adhoc claimant (`wa-worker-adhoc-<hex>`) waits for RECLAIM_TTL = 25 min of stranding that
    the GUARD itself observed, so it needs a first cycle to start the clock and a second one 25+ min later (the clocks started 14:33-14:39Z);
  * every stranded bead ran `git fetch origin --prune` on BOTH repos by itself (30 s timeout each, 416+ crew branches, load 45-60), and those
    timeouts repeat all through cycles whose `cycle:` lines are 40 and 55 min apart (13:13Z -> 13:53Z -> 14:48Z): the next look came an hour later.

The race the 25 min protects is a FRESH claim whose session is not in `gc session list` yet (wa-og36j); it closes in seconds to low
minutes, and a claim that has not been touched on the bead for minutes is not fresh. Everything below is pure or stubbed.
"""
import importlib.util
import subprocess
import sys
from pathlib import Path

HERE = Path(__file__).resolve()
SCRIPT = HERE.parent / "inflight-reclaim-guard.py"


def _fresh():
    """A new copy of the guard module: whatever a test leaves in its module-level state (a fetch memo, say) dies with the copy."""
    spec = importlib.util.spec_from_file_location("inflight_reclaim_guard_under_test_v37", SCRIPT)
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    return mod


irg = _fresh()

FIFTEEN_MIN = 15 * 60


def test_a_provably_dead_adhoc_claimant_is_reclaimed_well_inside_fifteen_minutes():
    # The claimant's session is absent from `gc session list`; the guard has seen the bead stranded for 6 min.
    assert irg.should_apply_provably_dead_fast_path(
        is_bare_pool_zombie=False, is_adhoc_pool_zombie=True, has_suspended_owner=False,
        claimant_dead=True, seconds_stranded=6 * 60.0) is True, \
        "ga-v37zvqw: the adhoc floor is still RECLAIM_TTL (25 min): one orphan bead = a full cycle + 25 min of waiting"


def test_the_race_with_a_fresh_claim_is_still_closed():
    # A claim stranded for seconds is exactly the born-stale race (the new session is not listed yet): no fast path.
    assert irg.should_apply_provably_dead_fast_path(
        is_bare_pool_zombie=False, is_adhoc_pool_zombie=True, has_suspended_owner=False,
        claimant_dead=True, seconds_stranded=20.0) is False
    # A live (or suspended) owner never gets it, whatever the clock says.
    assert irg.should_apply_provably_dead_fast_path(False, True, False, False, 3600.0) is False
    assert irg.should_apply_provably_dead_fast_path(False, True, True, True, 3600.0) is False


def test_one_fetch_per_repo_serves_every_stranded_bead_of_a_cycle(monkeypatch):
    """The branch rail used to fetch both repos for EACH bead: N stranded beads = 2N fetches of 30 s each when git is slow."""
    fetches = []

    def fake_run(cmd, *a, **kw):
        if cmd[:2] == ["git", "-C"] and "fetch" in cmd:
            fetches.append(cmd[2])
            return subprocess.CompletedProcess(cmd, 0, "", "")
        if cmd[:2] == ["git", "-C"] and "for-each-ref" in cmd:
            return subprocess.CompletedProcess(cmd, 0, "", "")      # no remote branch at all: nothing recent
        raise AssertionError(f"unexpected command {cmd}")

    g = _fresh()
    monkeypatch.setattr(g.subprocess, "run", fake_run)
    monkeypatch.setattr(g, "REPOS", ["/repo/hq", "/repo/wa"])
    for bead in ("wa-aaaa", "wa-bbbb", "wa-cccc", "wa-dddd", "wa-eeee"):
        assert g.get_branch_recent(bead, fetch=True) is False
    assert sorted(set(fetches)) == ["/repo/hq", "/repo/wa"]
    assert len(fetches) <= 2, f"ga-v37zvqw: {len(fetches)} fetches for 5 beads on 2 repos: {fetches}"


def test_a_fetch_that_failed_is_not_retried_for_every_bead_and_still_blocks_the_reclaim(monkeypatch):
    fetches = []

    def fake_run(cmd, *a, **kw):
        if "fetch" in cmd:
            fetches.append(cmd[2])
            raise subprocess.TimeoutExpired(cmd, 30)
        raise AssertionError(f"unexpected command {cmd}")

    g = _fresh()
    monkeypatch.setattr(g.subprocess, "run", fake_run)
    monkeypatch.setattr(g, "REPOS", ["/repo/hq", "/repo/wa"])
    answers = [g.get_branch_recent(b, fetch=True) for b in ("wa-aaaa", "wa-bbbb", "wa-cccc")]
    assert answers == [True, True, True]            # fail-safe unchanged: could not look = "a branch might exist" = do not reclaim
    assert len(fetches) <= 1, f"ga-v37zvqw: a failing fetch cost 30 s again for every bead: {fetches}"


if __name__ == "__main__":
    sys.exit("run with: python3 -m pytest -q " + str(HERE))
