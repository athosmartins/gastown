#!/usr/bin/env python3
"""test_approved_state_reconciler_raro_starve_env_bordas.py — ga-6atf5aa: the edges of the ARC_RARO_STARVE_MIN reading.
The reproduction is locked in test_approved_state_reconciler_raro_starve_env.py (repro-lock); more cases go in THIS file.

Three outcomes are kept apart: absent/empty (the default, no word), `off` (exception off, on purpose), unreadable (the
default AND a WARN naming the value — the default is the side that mutes the alarm, so it must not be silent).

Run: python3 -m pytest scripts/test_approved_state_reconciler_raro_starve_env_bordas.py -q --tb=line
"""
from __future__ import annotations

import importlib.util

import pytest

from test_approved_state_reconciler_raro_de import MOD_PATH, bead, run_store

DEFAULT = 72 * 60   # minutes — the Mayor's "72 h", written out rather than read from the module
RARO = ["exec:auto", "story:approved", "raro-de:ga-src1"]


def load(monkeypatch, value):
    if value is None:
        monkeypatch.delenv("ARC_RARO_STARVE_MIN", raising=False)
    else:
        monkeypatch.setenv("ARC_RARO_STARVE_MIN", value)
    spec = importlib.util.spec_from_file_location("approved_state_reconciler_raro_starve_env_b", MOD_PATH)
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    return mod


def said(capsys):
    seen = capsys.readouterr()
    return seen.out + seen.err


@pytest.mark.parametrize("value", [None, "", "   ", "4320", "900", " 900 ", "0", "-5"])
def test_an_absent_empty_or_integer_value_says_nothing(monkeypatch, capsys, value):
    load(monkeypatch, value)
    assert "ARC_RARO_STARVE_MIN" not in said(capsys)


@pytest.mark.parametrize("value, want", [(None, DEFAULT), ("", DEFAULT), ("   ", DEFAULT), ("900", 900), (" 900 ", 900),
                                         ("0", 0), ("-5", -5)])
def test_the_values_that_were_already_read_are_read_the_same(monkeypatch, value, want):
    assert load(monkeypatch, value).RARO_STARVE_MIN == want


@pytest.mark.parametrize("value", ["off", "OFF", "Off", " off ", "\toff\n"])
def test_off_in_any_case_turns_the_exception_off_without_a_warn(monkeypatch, capsys, value):
    assert load(monkeypatch, value).RARO_STARVE_MIN == 0
    assert "ARC_RARO_STARVE_MIN" not in said(capsys)


@pytest.mark.parametrize("value", ["72h", "4320min", "on", "none", "false", "1.5", "9o", "off!", "o ff", "0x10", "--"])
def test_an_unreadable_value_keeps_the_default_and_names_itself(monkeypatch, capsys, value):
    assert load(monkeypatch, value).RARO_STARVE_MIN == DEFAULT
    text = said(capsys)
    assert "ARC_RARO_STARVE_MIN" in text and repr(value) in text, text
    assert "stays ON" in text and "off" in text   # tells the operator which side they landed on and how to get out


def test_the_warn_is_one_line_per_load(monkeypatch, capsys):
    load(monkeypatch, "72h")
    assert len([ln for ln in said(capsys).splitlines() if "ARC_RARO_STARVE_MIN" in ln]) == 1


def test_off_makes_a_raro_fix_alarm_like_a_plain_bead(monkeypatch):
    # the whole chain: env text → knob → the alarm. P3 grace is 120 min (pinned by run_store); at 1271 min a raro fix is
    # silent under the default ceiling and alarms once the exception is off.
    mod = load(monkeypatch, "off")
    from test_approved_state_reconciler_raro_de import asr
    monkeypatch.setattr(asr, "RARO_STARVE_MIN", mod.RARO_STARVE_MIN)
    out = run_store(monkeypatch, [bead("ga-raro1", RARO)], 1271)
    assert [s for s in out.mail if "ga-raro1" in s and "dispatch failing" in s], out.mail
    monkeypatch.setattr(asr, "RARO_STARVE_MIN", DEFAULT)
    out = run_store(monkeypatch, [bead("ga-raro1", RARO)], 1271)
    assert not [s for s in out.mail if "ga-raro1" in s and "dispatch failing" in s], out.mail
