#!/usr/bin/env python3
"""test_approved_state_reconciler_raro_starve_env.py — ga-6atf5aa: the reproduction. A hand-set ARC_RARO_STARVE_MIN that
is not an integer (`off`, or `72h`) fell back to 4320 — the side that MUTES the "buildable bead … starving" alarm for a raro
fix — without one log line, so an operator who meant to turn the exception off kept it on and was never told.

Two cases, both measured failing on the code of origin/main before the fix:
  - an unreadable value is named in a WARN (the fallback itself stays 4320, as pinned in the _bordas file);
  - `off` is accepted like the Pilot's PILOT_RARO_CAP=off, and means "exception off" (0).

Hermetic: only the module is loaded (hyphenated file, loaded by path); no bd/gc/git call, no ledger.
More cases go in test_approved_state_reconciler_raro_starve_env_bordas.py (this file is locked by repro-lock).

Run: python3 -m pytest scripts/test_approved_state_reconciler_raro_starve_env.py -q --tb=line
"""
from __future__ import annotations

import importlib.util
from pathlib import Path

MOD_PATH = Path(__file__).resolve().parent / "approved-state-reconciler.py"


def load_with_env(monkeypatch, value):
    monkeypatch.setenv("ARC_RARO_STARVE_MIN", value)
    spec = importlib.util.spec_from_file_location("approved_state_reconciler_raro_starve_env", MOD_PATH)
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)   # a typo in the env must not raise here: the reconciler would not start
    return mod


def test_an_unreadable_value_is_named_in_a_warn(monkeypatch, capsys):
    mod = load_with_env(monkeypatch, "72h")
    seen = capsys.readouterr()
    text = seen.out + seen.err
    assert mod.RARO_STARVE_MIN == 4320
    assert "ARC_RARO_STARVE_MIN" in text and "72h" in text, "the fallback to 4320 left no trace: %r" % text


def test_off_turns_the_exception_off_like_the_pilot_knob(monkeypatch):
    # 0 (or less) is the documented "exception off": the P3 priority grace alone decides, a raro fix alarms like a plain bead
    assert load_with_env(monkeypatch, "off").RARO_STARVE_MIN <= 0
