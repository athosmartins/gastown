#!/usr/bin/env python3
"""Repro of ga-l59yjxw (two RARO findings the gate left on ga-n4iqmbp, run ga-q9ipw94).

1. THE DEDUP STAMP DEPENDS ON A SUB-SECOND FRACTION. The expiry reads the time of the label from the events table
   and takes the server zone out inside the statement: `UNIX_TIMESTAMP(created_at) - (UNIX_TIMESTAMP(UTC_TIMESTAMP())
   - UNIX_TIMESTAMP(NOW()))`. On the live Dolt UTC_TIMESTAMP() has microseconds and NOW() has none, so that skew
   is 10800.125682, not 10800: the stamp `str(int(ts))` is raw-10801 and "asked once per parking" holds only
   because the fraction is always in (0,1). If a Dolt version gives both the same precision (the 2.3 -> 2.6 upgrade,
   ga-m1s3msd) the skew is exactly 10800, the stamp becomes raw-10800 and every bead already asked, whose
   next-action:mayor was removed, gets ONE more question.
2. A RE-READ WITHOUT A READABLE STATUS IS COUNTED AS A RACE. `status` missing / null / not text compares `!= "open"`
   and lands in race_skipped, never in nao_verificado: nothing is written (no harm), only the counter lies.

The tests run the epoch query through a small evaluator of its skew expression, so what they pin is the VALUE the
statement gives for a given fraction, not the spelling of the SQL.

This file is LOCKED by repro-lock (a bug bead's reproduction): more cases go in test_no_auto_dispatch_expiry.py.

    python3 -m pytest scripts/test_no_auto_dispatch_expiry_l59yjxw_repro.py -q
"""
import json
import math
import os
import re
import sys

import pytest

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
import no_auto_dispatch_expiry as nade  # noqa: E402
from test_no_auto_dispatch_expiry import FakeBd, H, NOW, bead, run  # noqa: E402

ZONE = 10800                                  # the server zone is SYSTEM, UTC-3: the UTC wall clock reads 3 h ahead
LOCAL_NOW = 1_800_000_000                     # UNIX_TIMESTAMP(NOW()): a whole second


def eval_epoch_sql(query, true_epoch, fraction):
    """The `ts` the statement returns for ONE label event, on a server where UNIX_TIMESTAMP(UTC_TIMESTAMP()) carries
    `fraction` seconds more than UNIX_TIMESTAMP(NOW()) beyond the zone offset. True epoch in -> `ts` out."""
    m = re.search(r"MAX\((.*)\) AS ts", query, re.S)
    assert m, "the epoch query no longer has the MAX(<expr>) AS ts shape this evaluator reads: %r" % query
    expr = m.group(1)
    expr = expr.replace("UNIX_TIMESTAMP(UTC_TIMESTAMP())", "(%r)" % (LOCAL_NOW + ZONE + fraction))
    expr = expr.replace("UNIX_TIMESTAMP(NOW())", "(%r)" % LOCAL_NOW)
    expr = expr.replace("UNIX_TIMESTAMP(created_at)", "(%r)" % (true_epoch + ZONE))
    expr = re.sub(r"TIMESTAMPDIFF\(\s*SECOND\s*,\s*NOW\(\)\s*,\s*UTC_TIMESTAMP\(\)\s*\)",
                  "(%r)" % math.floor(ZONE + fraction), expr)
    expr = expr.replace("ROUND(", "round(").replace("FLOOR(", "floor(")
    unknown = re.findall(r"[A-Z_]{3,}\(", expr)
    assert not unknown, "the evaluator does not know %s in %r" % (unknown, m.group(1))
    # eval is safe here: `expr` is the arithmetic of OUR OWN query (no input from outside the repo), and only digits,
    # operators, parentheses and the two whitelisted function names may remain in it
    assert re.fullmatch(r"(?:[0-9eE+\-*/(). ,]|round|floor)*", expr), "unexpected token in %r" % expr
    return eval(expr, {"__builtins__": {}}, {"round": round, "floor": math.floor})


class ClockFake(FakeBd):
    """FakeBd whose events query is answered by evaluating the statement against `fraction`."""
    fraction = 0.125682          # what the live Dolt gave when the finding was written

    def __call__(self, root, args):
        args = list(args)
        if args[0] == "sql" and "events" in args[-1]:
            self.calls.append(args)
            self.sql_queries.append(args[-1])
            return 0, json.dumps([{"issue_id": i, "ts": repr(eval_epoch_sql(args[-1], t, self.fraction))}
                                  for i, t in self.events.items() if "'%s'" % i in args[-1]])
        return super().__call__(root, args)


# ── 1. the stamp ──────────────────────────────────────────────────────────────
@pytest.mark.parametrize("fraction", [0.0, 0.125682, 0.5, 0.9])
def test_the_dedup_stamp_is_the_epoch_of_the_label_whatever_the_sub_second_part(fraction):
    fake = ClockFake([bead("ga-st", issue_type="epic")], {"ga-st": NOW - 30 * H})
    fake.fraction = fraction
    assert run(fake)["escalated"] == 1
    assert fake.beads["ga-st"]["metadata"][nade.ESCALATED_KEY] == str(int(NOW - 30 * H)), \
        "ga-l59yjxw: the stamp moved with the sub-second part of the skew (fraction=%r)" % fraction


@pytest.mark.parametrize("first,second", [(0.125682, 0.0), (0.0, 0.125682), (0.125682, 0.9)])
def test_a_bead_already_asked_is_not_asked_again_when_the_server_clock_precision_changes(first, second):
    fake = ClockFake([bead("ga-q", issue_type="epic")], {"ga-q": NOW - 30 * H})
    fake.fraction = first
    assert run(fake)["escalated"] == 1
    fake.beads["ga-q"]["labels"].remove("next-action:mayor")    # the Mayor answered and left the veto label: same parking
    fake.fraction = second                                      # e.g. the Dolt upgrade: both clocks now share a precision
    c = run(fake)
    assert c["already_escalated"] == 1 and c["escalated"] == 0 and len(fake.comments) == 1, \
        "ga-l59yjxw: the same parking was asked again (%d comments)" % len(fake.comments)


# ── 2. the status of the re-read ──────────────────────────────────────────────
_GONE = object()


@pytest.mark.parametrize("status", [_GONE, None, "", 7, ["open"]])
def test_a_re_read_whose_status_is_missing_or_not_text_is_nao_verificado_not_a_race(status):
    def spoil(beads, bid):
        if status is _GONE:
            beads[bid].pop("status", None)
        else:
            beads[bid]["status"] = status

    fake = FakeBd([bead("ga-rs")], {"ga-rs": NOW - 30 * H}, on_show=spoil)
    c = run(fake)
    assert c["nao_verificado"] == 1 and c["race_skipped"] == 0, "ga-l59yjxw: an unreadable status was counted as a race"
    assert c["returned"] == 0 and fake.writes() == []


def test_a_re_read_whose_status_changed_to_another_state_is_still_a_race():
    fake = FakeBd([bead("ga-rc")], {"ga-rc": NOW - 30 * H},
                  on_show=lambda beads, bid: beads[bid].update(status="in_progress"))
    c = run(fake)
    assert c["race_skipped"] == 1 and c["nao_verificado"] == 0 and fake.writes() == []
