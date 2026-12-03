"""ga-kyvxdip - claude-pool-account.py: the prefer rule must not move the pool to an account whose usage reading describes a
weekly window that has already ended.

The incident (02/12, 23:00:06Z): athosmartins renewed its weekly window at exactly 23:00Z. The collector runs every ~30 min and had
not read it since, so the usage store still held the reading taken BEFORE the renewal, with `weekly_all.resets_at` already behind
the clock. The order of use ranked that account ahead of the active one, `prefer_ahead` took the rank at its word and moved the
pool; 26 min later a fresh reading (renews 09/12) put the pool back on the account that really resets first. Meanwhile 4% of the new
week was spent against the rule "use the account that still has tokens and whose weekly renewal is the closest".

The order of use is an INPUT here: the library that makes it is another repo, and it can rank such an account ahead of the active
one (it bands a window that ended as 'unknown', which still beats an account whose row says 'esgotada' - a stale 100% of the 5h
window, which it never re-reads). What the daemon owns is whether that rank is worth acting on: a reading of a window that is over is
no reading ("nao sei" until the next collection), like a failed collection (B79d) or a reading taken before a failback's reset (B45).

Hermetic: the probe and the Keychain are fakes, replaced one by one with a STRICT setattr (a renamed function fails the test, it does
not fall through to the real one).
"""
import importlib.util
import json
import sys
from datetime import datetime, timezone
from pathlib import Path
from types import SimpleNamespace

import pytest

sys.dont_write_bytecode = True
HERE = Path(__file__).resolve()
SCRIPT = HERE.parents[1] / "packs" / "town-deltas" / "assets" / "scripts" / "claude-pool-account.py"
spec = importlib.util.spec_from_file_location("claude_pool_account_under_test", SCRIPT)
daemon = importlib.util.module_from_spec(spec)
spec.loader.exec_module(daemon)

T = 1_900_000_000                         # the clock of every test (CLAUDE_POOL_NOW): 2030-03-17T17:46:40Z
DAY = 86400
A, C = "a@t.test", "c@t.test"             # the order of use is a, c; the pool is on c
TOKEN = {A: "sk-ant-oat01-TESTaaaaaaaaaaaaaaaa", C: "sk-ant-oat01-TESTcccccccccccccccc"}


def iso(epoch):
    return datetime.fromtimestamp(epoch, timezone.utc).isoformat()


def row(email, *, read_at, week_end, week=10, session=5):
    """One account of the usage store, as the collector writes it after a good collection at `read_at`."""
    return {"email": email, "ok": True, "stale": False, "collected_at": iso(read_at), "last_ok_at": iso(read_at),
            "weekly_all": {"percent": week, "resets_at": iso(week_end)}, "session": {"percent": session}}


class World:
    """The pool is on c, a and c both answer the probe, and the library ranks `order`. `run()` is one run of the daemon's decision:
    the same three steps as run_once (readings, then the order, then decide)."""

    def __init__(self, tmp_path, monkeypatch, rows, order=(A, C)):
        store = tmp_path / "usage.json"
        store.write_text(json.dumps({"updated_at": iso(T), "accounts": rows}))
        self.lib = SimpleNamespace(USAGE_STORE=str(store), ordem_das_contas=lambda: list(order), token_da_conta=TOKEN.get)
        self.probed, self.item = [], {"token": TOKEN[C]}
        self.state = {"current": C, "fingerprint": daemon.fingerprint(TOKEN[C]), "exhausted": {}}
        monkeypatch.setenv("CLAUDE_POOL_NOW", str(T))
        monkeypatch.delenv("GC_CITY_PATH", raising=False)           # the log goes to stderr, not into a real city
        monkeypatch.setenv("CLAUDE_POOL_PROBE_URL", "http://127.0.0.1:9/")   # belt and braces: a real probe could only fail here
        monkeypatch.setattr(daemon, "probe", self._probe)
        monkeypatch.setattr(daemon, "read_item_token", lambda user: ("ok", self.item["token"]))
        monkeypatch.setattr(daemon, "write_item", self._write_item)
        monkeypatch.setattr(daemon, "put_cred_file", lambda token: True)
        monkeypatch.setattr(daemon, "heal_cred_file", lambda token, email: True)

    def _probe(self, token):
        self.probed.append(next(e for e, tok in TOKEN.items() if tok == token))
        return daemon.Probe("allowed", None, "", "http=200")

    def _write_item(self, user, token):
        self.item["token"] = token
        return True

    def run(self):
        t = daemon.now()
        readings = daemon.usage_readings(self.lib, t)
        order = daemon.order_of_use(self.lib)
        daemon.decide(self.state, daemon.Keys(self.lib), order, readings, "athos", t)
        return self.state["current"]


def test_a_reading_taken_before_the_weekly_renewal_is_no_reason_to_move_the_pool(tmp_path, monkeypatch):
    w = World(tmp_path, monkeypatch, rows=[
        row(A, read_at=T - 1800, week_end=T - 300),                         # read 30 min ago; its weekly window ended 5 min ago
        row(C, read_at=T - 600, week_end=T + DAY, week=78, session=100)])   # the account in use, banded 'esgotada' by a stale 5h reading
    assert w.run() == C, "the pool moved to a@t.test on a reading whose weekly window had already ended"
    assert w.probed == [C], "the account in use is the only one asked"


def test_control_the_same_world_moves_when_the_reading_is_of_the_week_in_course(tmp_path, monkeypatch):
    w = World(tmp_path, monkeypatch, rows=[
        row(A, read_at=T - 120, week_end=T + 7 * DAY),                      # collected after the renewal: the window it describes is open
        row(C, read_at=T - 600, week_end=T + DAY, week=78, session=100)])
    assert w.run() == A, "the world cannot move at all, so the test above proves nothing"
    assert w.probed == [C, A]
