## Contents
- [What it does](#what-it-does)
- [Reading the log](#reading-the-log)
- [Knobs](#knobs)
- [Splitting the time of a slow create](#splitting-the-time-of-a-slow-create)
- [Not verified](#not-verified)

# Gate `bd create`: the error kept, the time told, one more try (ga-l23lwma)

## What it does
14/12 17h: `bd -C HQ create --json` took 9-10 s when it worked and 26-56 s when it failed, and the dispatcher threw the error away (`2>/dev/null`)
and never tried again, so one lost create aborted the admission (Step 7: marker to `error`, run retired, a round without reviewers) or left a run
without its tracking bead (Step 6: run id `unknown`). Both creates now go through `gate_bd_create_id` (`quality-gate-dispatcher.sh`, block
`SELFTEST-EXTRACT gate-bd-create`):

1. a create that prints no id is read back after `GATE_BD_CREATE_RETRY_SLEEP` s by its labels plus a `create_token:` line in its description: a
   bead that is there is **adopted** (no duplicate: an orphan pending verdict or a second running run is swept by Phase C until its timeout);
2. read fine and not there: **one more create** (`GATE_BD_CREATE_TRIES`, 2 attempts); read **failed**: unknown is not "not there", so no second
   create and the old outcome follows (Step 6 `unknown`, Step 7 abort);
3. the last attempt is read back too, so a bead that landed is never left untracked.

## Reading the log
`grep bd-create "$GC_CITY/.gc/logs/quality-gate-dispatcher.log"`, one line per create or event: `bd-create ok: <what> id=.. secs=N attempt=n/N`,
`bd-create FAILED: <what> attempt=n/N rc=.. secs=N stderr=[..] stdout=[..]` (one line each, 300 characters), `bd-create LANDED` (adopted),
`bd-create UNKNOWN` (the read-back failed, with its own stderr), `bd-create GAVE UP`. The time series of the creates the gate lived through:
`grep -o 'bd-create ok: .*secs=[0-9]*' "$LOG" | sed -E 's/.*secs=//' | sort -n | awk '{a[NR]=$1} END {print "n="NR, "p50="a[int(NR/2)+1], "max="a[NR]}'`.
Acceptance of the incident: the last 10 `bd-create ok` lines at `secs` ≤ 3 and no `Failed to create verdict bead` in an hour of the log.

## Knobs
| env | default | meaning |
|---|---|---|
| `GATE_BD_CREATE_TRIES` | 2 | attempts per create, 1-5; anything else = 2 |
| `GATE_BD_CREATE_RETRY_SLEEP` | 5 | seconds between an attempt and its read-back/retry, 0-99 (0 = no nap); anything else = 5 |

## Splitting the time of a slow create
The log gives the total (`secs`). To split client / server / commit, on the mini, during a slow create: `timeout 5 gc dolt sql -q "SHOW FULL
PROCESSLIST"` (is the session still running, or waiting on the commit?), `time bd -C "$GC_CITY" list -l <any label> --json --limit 1` next to
`time bd -C "$GC_CITY" create ...` (a read is < 1 s, so the difference is the write path), and whether `.beads/issues.jsonl` changes mtime or size on
every create (a full export of ~64k issues at the end of each write would fit 9-10 s). Close the probe beads you create.

## Not verified
The cause of the 9-10 s was NOT measured: this change only keeps the evidence and removes the single point of failure. Written and tested on the
Linux node with a fake `bd` (`gate-l23lwma-bd-create-retry.selftest.sh`, bash 5.2 and 3.2.57, mutants in `...-mutants.selftest.sh`); not run against
the real Dolt.

**Residual duplicate window.** A create that failed client-side after 26-56 s may still commit on the server AFTER the 5 s nap, when the read-back already
said "not there". The second create then leaves an orphan pending verdict bead or a second `running` run until Phase C sweeps it (verdict timeout). "No
duplicate" holds only for the ADOPTED case (the read-back found the bead). When the read itself fails the helper does not create again (`UNKNOWN`), and
each failed read can cost ~40 s with the gate lock held (the lock heartbeat is refreshed by `log`/`warn`, so it does not go stale).

Also not covered: `quality-gate-guard.sh` (Step 6) still creates its run bead with no stderr kept and no read-back; open a bead if the 56 s seen on 14/12 came from it.
The selftest also runs on the macOS host (bash 3.2/5.x, BSD grep): R20 measures the 300-character cut with `awk length`, since BSD grep refuses `x{300}`.
