# ga-j91tsls — a niced process (every agent session) no longer recovers the managed Dolt

## Contents

• State · What was measured · What the patch does · Tests · What it does NOT fix · Apply / verify

Patch: `ga-j91tsls-dolt-nice-guard.patch` (5 files: `cmd/gc/dolt_nice_guard.go` new, `cmd/gc/bd_env.go` and `cmd/gc/beads_provider_lifecycle.go` edited, `cmd/gc/dolt_nice_guard_test.go` and `cmd/gc/dolt_nice_guard_unit_test.go` new; +544 / -1).
Base: engine commit `29dcc792c6` ("engine window 2026-12-09b"); `git apply --cached --check` passes on it and on `origin/main` as of 14/12 (same commit).
NOT applied. No build, no binary swap, no supervisor kickstart was done. The engine window stays Mayor-coordinated.

## State

Written and tested on the MBP through `mbp-run.sh --exec --go`: `go vet ./cmd/gc/` clean; the nine new tests pass. The three integration tests (`dolt_nice_guard_test.go`, real nice-15 children) were committed red first (`01dea61d88`) and are the repro of the bead. **Not run:** the rest of the `./cmd/gc` recovery tests (the MBP answered rc 98, memory pressure, twice). By construction they take the old path: an `init()` in the unit test file stubs the nice reader to 0 for every test that is not a nice-15 child, so the guard answers "allowed" there. **Not verified on a running patched binary.**

## What was measured

14/12, bead `ga-j91tsls`, from the artifacts:

- The 12:45 Dolt (pid 56223, 16-17 h) was stopped, not crashed: `dolt.log` at 12:45:02 holds only a burst of `use of closed network connection`, no panic, signal or OOM.
- A Dolt started by `gc dolt-state recover-managed` is the child of the caller; when the caller exits the Dolt is reparented to pid 1 and keeps the caller's nice. Agent sessions are born at nice 15 (supervisor: nice 0). Snapshot 12:49:53: `dolt sql-server` pid 44216 had ppid = `recover-managed` pid 9044.
- 4-6 `recover-managed` ran at once (12:46, 12:49-12:50) and `dolt.log` shows 7 `Starting server` between 12:45 and 12:52. The two doors that run inside a session process: the reactive retry in `bdCommandRunnerWithManagedRetryErr` (`bd_env.go`) and the env-setup `healthBeadsProvider`.
- `dolt-disk-floor-guard` (launchd, nice 0) also ran `gc dolt start` at 12:45:02 (rc 78); it raced the start but is not what produced nice 15.

## What the patch does

A process at nice > 0 does not recover the managed Dolt. Three states, never collapsed: nice <= 0 allowed; nice > 0 refused; nice unreadable refused (the message says so).

- `bdCommandRunnerWithManagedRetryErr`: skips the recovery silently; the plain bd retry still runs. Checked before the cooldown stamp and the saturation read, so the refusal spends neither.
- `healthBeadsProvider`: returns an error wrapping `errManagedDoltNiced` (not exit 2 "not needed", which a caller reads as success); also before the cooldown stamp.
- `runProviderOpWithEnv` with op `recover`: last line of defence behind the two call sites; one stderr notice per 10 min per process.
- Escape hatch for the day no nice-0 actor is alive: `GC_MANAGED_DOLT_ALLOW_NICED=1` (exactly `1`; `true`, `0`, empty keep the guard on).
- The nice-0 actors (controller tick, launchd guards) keep recovering through the same doors.

## Tests

`TestNicedProcessDoesNotRunProviderRecover`, `TestNicedProcessBdRetryDoesNotRecoverButStillRetries`, `TestNicedProcessHealthBeadsProviderDoesNotRecover` (real nice-15 child processes, all three doors); `TestManagedDoltNiceBlocks` (10 cases), `TestManagedDoltNicedErrorNamesTheWayOut`, `TestReadOwnNiceMatchesPS`, `TestRunProviderOpGatesOnlyRecover`, `TestHealthBeadsProviderRefusesRecoverWhenNiced`, `TestBdRetryNicedRefusalSpendsNoCooldown`. All pass on the MBP (3.5 s). The red state of the three integration tests was proved when `01dea61d88` was committed (before the fix); it was not re-run today.

## What it does NOT fix

- Why the Dolt stopped at 12:45:02 is NOT found: the first `stop` emitter is unidentified and the saturation veto (CPU >= 20%) did not hold. Hypothesis, unmeasured: at 97% CPU / 55 connections the probe times out and the recover reads "slow" as "dead". This patch removes the nice-15 consequence, not the stop.
- The gate sits in the callers, not in the hidden command: a hand-typed `gc dolt-state recover-managed` (what the provider script runs) is not gated.
- Only op `recover` is gated. An operator `gc dolt start` / `gc dolt restart` typed in a niced shell still produces a niced Dolt. Delegating the start to a nice-0 launchd job (ask 2 of the bead) is not in this patch.
- If no nice-0 actor is alive, nothing recovers a dead Dolt until someone uses the escape hatch.

## Apply / verify

`cd <engine src> && git apply --check ga-j91tsls-dolt-nice-guard.patch`, then the window's usual build. After the swap: `ps -o pid,ni,command -p <dolt pid>` shows nice 0, and a `bd` failure inside a nice-15 session no longer leaves a `gc dolt-state recover-managed` process (`pgrep -fl 'dolt-state recover-managed'` stays empty during session activity); the session prints at most one "managed dolt recovery refused from a low-priority process" line per 10 min. Not exercised on a live Dolt: that needs the window.
