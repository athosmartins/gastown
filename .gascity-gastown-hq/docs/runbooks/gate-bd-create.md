## Contents
- [What it does](#what-it-does)
- [Reading the log](#reading-the-log)
- [Knobs](#knobs)
- [Splitting the time of a slow create](#splitting-the-time-of-a-slow-create)
- [Measured in production (17/12 00:18)](#measured-in-production-1712-0018)
- [Not verified](#not-verified)
- [Transient reads that used to end the round (ga-9r7febl)](#transient-reads-that-used-to-end-the-round-ga-9r7febl)

# Gate `bd create`: the error kept, the time told, one more try (ga-l23lwma)

## What it does
14/12 17h: `bd -C HQ create --json` took 9-10 s when it worked and 26-56 s when it failed, and the dispatcher threw the error away (`2>/dev/null`)
and never tried again, so one lost create aborted the admission (Step 7: marker to `error`, run retired, a round without reviewers) or left a run
without its tracking bead (Step 6: run id `unknown`). Both creates now go through `gate_bd_create_id` (`quality-gate-dispatcher.sh`, block
`SELFTEST-EXTRACT gate-bd-create`):

1. a create that prints no id is read back after `GATE_BD_CREATE_RETRY_SLEEP` s by its labels plus a `create_token:` line in its description: a
   bead that is there is **adopted** (no duplicate: an orphan pending verdict or a second running run is swept by Phase C until its timeout);
2. read fine and not there: **one more create** (`GATE_BD_CREATE_TRIES`, 2 attempts); read **failed**: unknown is not "not there", so no second
   create and the caller decides (Step 6: the marker goes back to `ready`, its journey ends and the sweep goes on with the next queued marker, ga-gn8qv3eg and ga-gn8qv3eg.1 — it used to go on as run `unknown`; Step 7: abort) — but only after the read-back was asked `GATE_BD_READBACK_TRIES` times
   (default 3, a nap before each; ga-9r7febl: 13 admissions in 24 h on 14-15/12 aborted because the read-back failed in the SAME Dolt brown-out as the
   create and the helper stopped at the first unreadable answer). Only an ANSWERED "not there" ever lets a second create happen;
3. the last attempt is read back too, right after the failure and with no nap (the nap runs only between attempts): a bead already visible then is
   adopted; one that commits after that read is not seen and stays an orphan until Phase C sweeps it (same window as the duplicate case).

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
| `GATE_BD_READBACK_TRIES` | 3 | read-backs per failed create before it counts as `UNKNOWN`, 1-5 (1 = the old single read-back); anything else = 3 |

## Splitting the time of a slow create
The log gives the total (`secs`). To split client / server / commit, on the mini, during a slow create: `timeout 5 gc dolt sql -q "SHOW FULL
PROCESSLIST"` (is the session still running, or waiting on the commit?), `time bd -C "$GC_CITY" list -l <any label> --json --limit 1` next to
`time bd -C "$GC_CITY" create ...` (a read is < 1 s, so the difference is the write path), and whether `.beads/issues.jsonl` changes mtime or size on
every create (a full export of ~64k issues at the end of each write would fit 9-10 s). Close the probe beads you create.

## Measured in production (17/12 00:18)
Acceptance of the incident, read from `quality-gate-dispatcher.log`: the last 10 `bd-create ok` lines (17/12 00:10-00:17) are `secs` 0-1; the last
`Failed to create verdict bead` was 16/12 22:43:57, i.e. 1 h 34 min clean (it came after the two commits that matter: `--id` 2b2a1a5fc, 21:47, and the 28 s
read timeout 1ca8ca6a5, 22:00; the 16/12 21:5x and 22:43 aborts were i/o timeout and `127.0.0.1:0 can't assign requested address` brown-outs). Since 22:44: 56 creates
`ok` (secs: 0×14, 1×5, 2×16, 3×14, 4×6, 6×1), 0 `FAILED`/`GAVE UP`. Per day: 15/12 360 ok / 51 FAILED / 28 aborts; 16/12 106 ok / 4 FAILED / 2 aborts; 17/12 18 ok / 0 / 0.
Separate, NOT a create problem: `Phase C: the verdict beads could not be read` still shows ~13/h (22h, 23h on 16/12). That is the `bd sql` label-index read of
`gate_labeled_beads_json`; run by hand at 00:18 it answered in 0-1 s (load average 189), so its own speed is not the cause; why it fails in the dispatcher (load spikes, a
lock, the lib not loaded) was NOT measured. The round takes the safe path (natural order), nothing is lost. Open a bead if it must go to ~0.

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

## Transient reads that used to end the round (ga-9r7febl)
Census of 24 h of `quality-gate-dispatcher.log` (14/12 09:00 → 15/12 08:58, 542 rounds, 23.9 h of clock): 63% of the clock is rounds that admitted (avg 262 s), 37% is
rounds that ended WITHOUT admitting, and the next sweep then paid the whole pre-admission (90-130 s) again. Three of those endings were a read that failed once and
was final. Each is now asked again, bounded; every one still ends in the inert state when it stays unreadable (never a count of 0, never "raced away", never a second create).

| read | log line it used to end on | now | knobs (default; anything outside the range = the default) |
|---|---|---|---|
| global variable-session count | `cannot read the global variable-session count` (28 rounds / 98 min) | waits for the session-list refresh in flight and asks again: `GATE_VARIABLE_COUNT_WAIT_SECS`/`GATE_VARIABLE_COUNT_POLL_SECS` = 9 polls; log `Variable-session count unreadable — waiting…`, one `…still unreadable after Ns (poll i/n)` per poll that does not answer (it also re-stamps the heartbeat the watchdog reads), then `…read after Ns` | `GATE_VARIABLE_COUNT_WAIT_SECS` 90 (0-300; 0 = the old immediate fail-closed), `GATE_VARIABLE_COUNT_POLL_SECS` 10 (1-60) |
| claim `bd show` of the marker | `claim read FAILED` (24 rounds / 60 min) | up to 3 reads, a nap between; an ANSWER ("raced away", "already dispatching") is never re-read | `GATE_CLAIM_READ_TRIES` 3 (1-5; 1 = the old single read), `GATE_CLAIM_READ_RETRY_SLEEP` 8 (0-60) |
| read-back of a failed create | `bd-create UNKNOWN` → `GAVE UP … after 1 attempt(s)` (13 aborted admissions) | read-back asked up to 3 times | `GATE_BD_READBACK_TRIES` 3 (1-5; 1 = the old single read-back) |

Why the count stalled: the shim `gc-session-list-cached.sh` runs in watcher mode and serves the cached list only up to a ceiling on its age (`GATE_CAP_CACHE_MAX_AGE_SECS`); when the cached list is older (a `gc session list` refresh takes 50-79 s on the mini)
it answers UNKNOWN in ~2 s and starts the detached refresh, which publishes ~60 s later — after the round had already ended. Waiting for that publish turns the stall into an admission.
The census ran under a 120 s ceiling. `f8412622b` (15/12 09:44 -03:00, ga-byzxcno) raised the default to 300 s, after the census window closed (08:58), so some of the 28 rounds / 98 min may already be gone: count the `Variable-session count unreadable — waiting` lines after the deploy before crediting this wait with all of them.

**Known limits of this change** (low, from the gate review of 15/12):
1. With `GATE_ADMIT_INSTANCE` declared (`scripts/com.gascity.quality-gate-dispatcher-2.plist`) the claim latch (`GATE_CLAIM_LATCH_TTL`, 180 s) is held while the claim read is retried, and nothing in the code stops the retry before the TTL. With the defaults (3 reads, 2 naps of 8 s) it overshoots once a failing `bd show` costs about 55 s or more (3 x 55 + 2 x 8 >= 180). A failed Dolt read cost about 40 s in the brown-out of 14/12 (the create read-back, see "Not verified"); a failing `bd show` itself was not timed. Past the TTL another admission can retake the marker and both claim it. Before that job is turned on, `GATE_CLAIM_READ_TRIES` x that cost + the naps must stay under the TTL. Single-instance mode (`GATE_ADMIT_INSTANCE` empty, the main job) takes no latch.
2. `quality-gate-guard.sh` has its own claim read (`claim read FAILED`, its `ready` → `claimed` step) and it is NOT retried here. The census read only the dispatcher log, so how often it fails in the guard is unmeasured; count `claim read FAILED` in the guard log before copying the retry there.

**A selftest that runs the real dispatcher as a process needs `export GATE_VARIABLE_COUNT_WAIT_SECS=0 GATE_CLAIM_READ_RETRY_SLEEP=0`.** A selftest builds a draft city, and a draft city has no session-list cache: tmux answers, but the cache shim says `unknown — no cache within the ceiling` to every count read (logged on all eight suites below with wrappers in front of `tmux` and of `GATE_SESSION_LIST_SHIM`), so the count never reads and each sweep sleeps for real, up to 90 s; a claim whose `bd show` fails adds 2 x 8 s (seen in `gate-kzulj9w5-split`). Measured 15/12 on the mini 16 over the 246 selftests that name the dispatcher (hermetic env, base = origin/main; the 17 that took 10-30 s and the other candidates showed no difference): `gate-kzulj9w-review-first` 68 s on base, `gate-kzulj9w3-light-round` 84 s, `gate-kzulj9w5-split` 47 s, `gate-wvfj70r-latch-order-and-owner` 33 s, `gate-wvfj70r-latch-order-and-owner-repro` 12 s and `gate-yjrg7n6-preadmit-budget` 71 s did not finish in 300 s with the change; `gate-kzulj9w5-split-repro` went from 49 s to 188 s and `gate-kzulj9w3-light-round-repro` from 5 s to 186 s. Those eight now export the two lines (the count keeps the old immediate fail-closed, the claim keeps its re-reads without the nap) and are back to their base times. Not measured on the city's own host (the mini 64) or on the Hetzner node. `gate-9r7febl-transient-reads*.selftest.sh` are the ones that test the waits and set their own knobs.

**Selftests that match with `grep -q` read the text, not a pipe** (the 4th finding of the PASS review of ga-9r7febl). Under `set -o pipefail`, `printf '%s\n' "$log" | grep -q pat` ends in rc 141 when the log is bigger than the pipe buffer and the match is early: `grep -q` leaves at the first hit and `printf` takes SIGPIPE, so a match is read as "no match". Measured 15/12 with a 300 KB text and a hit on line 1: 20 of 20 wrong with the pipe, 0 of 20 with `grep -q pat <<<"$log"`, on bash 5.3 and on the macOS bash 3.2. In `gate-l23lwma-bd-create-retry.selftest.sh` that lets `rx` give a false red and `nrx`, its negative twin, a false green on a big log; both now use the here-string. The reviewer saw one red R1 in a full run under load ~100 (green alone) and pointed here; that this was the cause of that red is its diagnosis, not something measured on the l23 logs.

**A selftest that stubs `sleep` by adding to `$SECONDS` asserts a RANGE of seconds, never an exact figure** (found 17/12 on `gate-9r7febl-transient-reads-edges.selftest.sh`, ga-49fevsm). The stub only adds its argument; the real time of the forks around it (fake tmux, shim, jq) counts too, so the log says the nominal seconds PLUS what the machine spent. At load 90-125 on the mini an exact `after 10s` failed 9 of 12 runs (one case per run, a different one each time); with a window of the nominal figure up to nominal + 8 s the same suite passed 20 of 20 under bash 5.3 and 10 of 10 under the macOS bash 3.2, and still fails 15 of its 26 assertions against the dispatcher without the fix. A figure BELOW the nominal stays a failure (wrong clock, not a slow machine), and a missing line is a failure, never a pass. The helper is `near` in that file.

**What this does NOT fix** (each needs its own bead; the per-step seconds are the medians of this census, the 34% is dog-remote-mini16-1's count on the gate-run beads, 13 h, n=121): the admission body itself is ~200 s per round even when light (fetch 15 s, rebase/merge ~27 s, gate-run bead ~15 s,
verdict bead ~11 s, spawn ~19 s, nudge ~18-32 s — each a CLI call on a mini at load 90-120), and 34% of admissions are thrown away (infra re-queue / abort). Recovering every stall would be worth
≈ +60% (8.3 → ~13/h, an estimate: 1/0.626); the 20/h target also needs the per-admission cost cut. Measure before/after with the recipe in the comments of ga-9r7febl.
