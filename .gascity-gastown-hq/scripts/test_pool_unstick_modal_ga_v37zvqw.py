"""ga-v37zvqw (1) — a pool session on claude's limit modal gets the Escape after an account switch.

18/12/2026 13:14Z: claude-pool-account switched the pool (terrenos.incorporacoes 429 seven_day -> athoscrypto) and 10 panes that had hit
the limit seconds before stayed on the modal for 1h+; the daemon's log had no `waiting` / `UNSTICK` / `not about the replaced credential`
line in its 10-minute window. Cause, measured on a live frozen pane of claude 2.1.352: the modal's footer is now lowercase
(`enter to confirm · esc to cancel`) and `modal_stuck` / `screen_verdict` matched the capitalised words only, so a screen that IS the
limit modal read as "no modal" and nothing was tracked, logged or pressed. The witnesses (`<rig>/gastown.witness`, on the pool item
per the wrapper's SET lines) were also never in the allow-list.

The fixture below is the tail of `tmux capture-pane -p -J` of that frozen pane (witness of property_scrapers), not an invented screen.
Everything runs on fakes: no tmux, no ps, no Keychain, no network, nothing in the real log or state.
"""
import importlib.util
from pathlib import Path

import pytest

HERE = Path(__file__).resolve()
SCRIPTS = HERE.parents[1] / "packs" / "town-deltas" / "assets" / "scripts"


def _load(name, file):
    spec = importlib.util.spec_from_file_location(name, SCRIPTS / file)
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    return mod


pool = _load("claude_pool_account_under_test", "claude-pool-account.py")
crew = _load("claude_crew_account_under_test_v37", "claude-crew-account.py")

# claude 2.1.352, weekly limit, as captured on 18/12/2026 (the separator is U+2594 repeated; the footer is lowercase).
RULE = "\u2594" * 80
MODAL_2_1_352 = (
    "  Ran 2 shell commands\n"
    "  \u23bf \u00a0You've hit your weekly limit \u00b7 resets Dec 24 at 1pm (America/Sao_Paulo)\n"
    "\n"
    "\u276f Run 'gc prime' to check worker status and begin patrol cycle.\n"
    + RULE + "\n"
    "  What do you want to do?\n"
    "\n"
    "  \u276f 1. Stop and wait for limit to reset\n"
    "    2. Wait here, then continue automatically at Dec 24 at 1pm\n"
    "    3. Switch to usage credits\n"
    "\n"
    "  enter to confirm \u00b7 esc to cancel\n"
)

PROMPT_BOX = "\u25cf Done.\n\n\u276f \n" + "\u2500" * 80 + "\n  [Sonnet 5.5] ctx: 19.0%\n"
# An agent QUOTING the modal in its transcript has its prompt box under the quote; a permission dialog has the same footer and another
# question; another dialog asks the same question without the "Stop and wait" option. None of them may be pressed, in either wording.
QUOTED = ("\u25cf The bead shows the screen:\n  > What do you want to do?\n  > 1. Stop and wait for limit to reset\n"
          "  > enter to confirm \u00b7 esc to cancel\n\n" + PROMPT_BOX)
PERMISSION = "Bash command\n  rm -rf x\n\n Do you want to proceed?\n \u276f 1. Yes\n   2. No\n\n enter to confirm \u00b7 esc to cancel\n"
OTHER_QUESTION = "What do you want to do?\n \u276f 1. Run it\n   2. Skip it\n\n enter to confirm \u00b7 esc to cancel\n"
OUTPUT_AFTER = MODAL_2_1_352 + "\n\u25cf more output came after it\n"


def test_pool_daemon_recognises_the_modal_of_claude_2_1_352():
    assert pool.modal_stuck(MODAL_2_1_352) is True, "ga-v37zvqw: the lowercase footer made the daemon blind to the real limit modal"


def test_crew_daemon_recognises_the_same_modal():
    assert crew.screen_verdict(MODAL_2_1_352) == "limit", "ga-v37zvqw: same footer match in claude-crew-account.py (its VERIFY would say ok)"


@pytest.mark.parametrize("text", [QUOTED, PERMISSION, OTHER_QUESTION, OUTPUT_AFTER, PROMPT_BOX, ""])
def test_what_is_not_the_open_limit_modal_is_still_left_alone(text):
    assert pool.modal_stuck(text) is False
    assert crew.screen_verdict(text) != "limit"


@pytest.mark.parametrize("agent", [
    "property_scrapers/gastown.witness", "lexbh/gastown.witness", "whatsapp_automation/gastown.witness", "gastown/gastown.witness",
])
def test_a_rig_witness_is_a_role_the_daemon_may_unstick(agent):
    assert pool.pool_agent(agent) is True, "ga-v37zvqw: the witness follows the pool item (wrapper SET line) and freezes on the modal like the rest"


@pytest.mark.parametrize("agent", [
    "gastown.mayor", "gastown.deacon", "gastown.boot", "oracle-wa", "thies-wa", "mila-wa", "?", "", "x/gastown.mayor",
    "../gastown.witness", "a/b/gastown.witness", "gastown.witness-extra/x", "gastown.witness", "/gastown.witness", "-x/gastown.witness",
    "property_scrapers/gastown.witness-2", "property_scrapers/gastown.witness;rm",
])
def test_mayor_crews_boot_deacon_and_odd_names_stay_out(agent):
    assert pool.pool_agent(agent) is False


def test_the_wrapper_log_line_of_a_witness_survives_the_parse_with_its_name(monkeypatch, tmp_path):
    # `/` is in the real agent name (GC_AGENT=<rig>/gastown.witness); a name that did not pass AGENT_RE became "?" and was dropped as nameless.
    (tmp_path / ".gc" / "logs").mkdir(parents=True)
    monkeypatch.setenv("GC_CITY_PATH", str(tmp_path))
    item = pool.item_service()
    lines = [
        f"2026-12-18T13:11:22Z pid=18731 agent=property_scrapers/gastown.witness wrapper POOL-ACCT SET item={item}",
        f"2026-12-18T13:13:30Z pid=86896 agent=wa-worker-adhoc-de88fe7da9 wrapper POOL-ACCT SET item={item}",
        f"2026-12-18T13:13:31Z pid=86897 agent=gastown.mayor wrapper POOL-ACCT SET item={item}",
    ]
    (tmp_path / ".gc" / "logs" / "claude-pool-account.log").write_text("\n".join(lines) + "\n")
    off = {}
    got = pool.pool_launches(off)
    assert got is not None
    assert got.get(18731, (0, ""))[1] == "property_scrapers/gastown.witness", f"ga-v37zvqw: witness launch lost or renamed: {got} off={off}"
    assert 86896 in got
    assert 86897 not in got and 86897 in off          # Mayor stays off the list, and is still SAID


# ── end to end: switch, then two runs a minute apart, on the real screen ─────────────────────────────────────────────────────
class _World:
    """Fakes for the four things unstick() reaches: tmux, ps, the wrapper's launch log and the Keychain item."""

    def __init__(self, monkeypatch, panes):
        self.sent, self.logs = [], []
        self.screens = {p["id"]: p["screen"] for p in panes}
        self.t0 = 1_800_000_000.0                      # the switch; item_at
        launched = self.t0 - 300                       # started before the rewrite, as the frozen sessions were
        self.launches = {p["pid"]: (launched, p["agent"]) for p in panes}
        self.table = {p["pid"]: (1, launched - 0.5) for p in panes}
        self.panes = panes
        monkeypatch.setattr(pool, "tmux", self.tmux)
        monkeypatch.setattr(pool, "process_table", lambda: (dict(self.table), 0))
        monkeypatch.setattr(pool, "pool_launches", lambda off=None: dict(self.launches))
        monkeypatch.setattr(pool, "read_item_token", lambda user: ("ok", "fake-token"))
        monkeypatch.setattr(pool, "log", lambda lvl, msg: self.logs.append((lvl, msg)))
        monkeypatch.setattr(pool, "unstick_disabled", lambda: None)
        monkeypatch.setattr(pool, "ITEM_WRITTEN_AT", None)
        self.st = {"current": "athoscrypto@example.invalid", "item_at": self.t0, "fingerprint": pool.fingerprint("fake-token")}

    def tmux(self, args):
        if args[0] == "list-panes":
            return 0, "".join(f"{p['id']} {p['pid']} 0\n" for p in self.panes)
        if args[0] == "capture-pane":
            return 0, self.screens[args[-1]]
        if args[0] == "display-message":
            pid = next(p["pid"] for p in self.panes if p["id"] == args[args.index("-t") + 1])
            return 0, f"{pid}\n"
        if args[0] == "send-keys":
            self.sent.append((args[args.index("-t") + 1], args[-1]))
            return 0, ""
        raise AssertionError(f"unexpected tmux call {args}")

    def run(self, at):
        pool.unstick(self.st, "login", at)


def test_every_pool_pane_on_the_modal_gets_one_escape_within_two_minutes_of_the_switch(monkeypatch):
    panes = [
        {"id": "%1", "pid": 101, "agent": "wa-worker-adhoc-aaaaaaaaaa", "screen": MODAL_2_1_352},
        {"id": "%2", "pid": 102, "agent": "gate-reviewer-adhoc-bbbbbbbbbb", "screen": MODAL_2_1_352},
        {"id": "%3", "pid": 103, "agent": "property_scrapers/gastown.witness", "screen": MODAL_2_1_352},
        {"id": "%4", "pid": 104, "agent": "gastown.dog-1", "screen": PROMPT_BOX},      # working: no key
    ]
    w = _World(monkeypatch, panes)
    w.run(w.t0 + 2)        # the run that switches presses nothing: claude has not had its ~30 s re-read
    assert w.sent == []
    w.run(w.t0 + 62)       # the next run, a minute later
    assert sorted(w.sent) == [("%1", "Escape"), ("%2", "Escape"), ("%3", "Escape")], \
        "ga-v37zvqw: panes on the real modal got no Escape; log=" + repr(w.logs[-4:])
    for pid in ("%1", "%2", "%3"):      # the key took: the panes are back on their prompt, and nothing more is sent
        w.screens[pid] = PROMPT_BOX
    w.run(w.t0 + 122)
    w.run(w.t0 + 182)
    assert len(w.sent) == 3
    assert any("UNSTICK: Escape sent to pane %3 (property_scrapers/gastown.witness)" in m for _, m in w.logs)


def test_a_pane_that_stays_on_the_modal_is_retried_three_times_and_then_left_alone(monkeypatch):
    w = _World(monkeypatch, [{"id": "%1", "pid": 101, "agent": "wa-worker-adhoc-aaaaaaaaaa", "screen": MODAL_2_1_352}])
    for k in range(1, 8):
        w.run(w.t0 + 60 * k + 2)
    assert w.sent == [("%1", "Escape")] * 3            # MAX_ESC_TRIES, one a run
    assert any("all 3 tries spent" in m for _, m in w.logs)


def test_a_modal_with_the_right_words_but_not_the_screen_is_said_and_never_pressed(monkeypatch):
    # claude changes the layout again (footer moved off the last line): the blind spot must be a log line, not silence.
    drifted = MODAL_2_1_352.replace("  enter to confirm \u00b7 esc to cancel\n", "  enter to confirm \u00b7 esc to cancel\n  (3 tasks running)\n")
    assert pool.modal_stuck(drifted) is False and pool.modal_lookalike(drifted) is True
    assert pool.modal_lookalike(MODAL_2_1_352) is False          # the real modal is stuck, not a lookalike
    assert pool.modal_lookalike(PROMPT_BOX) is False and pool.modal_lookalike("") is False
    w = _World(monkeypatch, [{"id": "%1", "pid": 101, "agent": "wa-worker-adhoc-aaaaaaaaaa", "screen": drifted},
                             {"id": "%2", "pid": 102, "agent": "gastown.mayor", "screen": drifted}])
    scan = pool.scan_panes()
    assert scan.ok and [p.agent for p in scan.panes] == ["wa-worker-adhoc-aaaaaaaaaa"]      # Mayor never enters the scan
    assert scan.panes[0].stuck is False and scan.panes[0].lookalike is True
    assert any(lvl == "WARN" and "not a screen this daemon recognises" in m for lvl, m in w.logs)
    w.run(w.t0 + 62)
    assert w.sent == []
