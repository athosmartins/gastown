# ga-8iup13o — `gc session list`: no dead runtime probe, bounded-parallel liveness

## Contents

- What changed
- Tests run
- Risks
- How to build
- How to verify after swap
- Rollback

Patch: `docs/pending-engine-window/ga-8iup13o-session-list-probes.patch` (`git format-patch c6adf3afa7..HEAD`, 2 commits: test, then fix).
Base: `consolidated/engine-window-20261215` @ `c6adf3afa7`. `git apply --check` passes on `engine-window-1215`.
**Status: NOT applied. No `go build`, no binary swap, no supervisor kickstart was done.** Waits for the engine window.

## What changed

Only `internal/session/manager.go` (+ the new test file `internal/session/list_probe_test.go`).

1. `Manager.transportForBead` ended with
   `if m.sp != nil && m.sp.IsRunning(name) { return "", false }; return "", false`.
   Both branches return the same value, so the answer was thrown away, but every non-closed session paid
   one runtime round trip: one `gc-session-ssh is-running` (python + ssh) per remote session on the
   hybrid/exec provider, a StateCache lookup (and a `list-panes -a` + 2x `ps -eo` refetch every 2 s) on tmux.
   The probe is deleted; the function now returns `"", false` with a comment saying why.
2. `Manager.ListFullFromBeads` did filter + `infoFromBead` (IsRunning stale-heal, IsAttached, GetLastActivity,
   each a subprocess or ssh) one session after the other. It now filters first (cheap, in order) and builds the
   `Info` list in `infosFromBeads` with up to `listProbeConcurrency = 8` workers. Results are written by index
   (order identical to before), a panic in a worker is re-raised in the caller after `Wait()`, and with
   <= 1 selected bead the loop stays serial.

### Why the listing is slow (finding for the bead)

Measured on the live city, load avg 83-107, 66 non-closed session beads (8 `-remote-`, ~24 active local):

- `gc session list` does NOT go through the supervisor API in this city: `GC_DEBUG=1` prints
  `route=fallback reason=controller-down`. `apiClient()` sees a live controller socket, takes the standalone
  branch, finds no `[api]` port in `city.toml` and returns nil, so it never reaches `supervisorCityAPIClient`.
  Each CLI call therefore runs `doSessionListFallback` in-process with a cold tmux StateCache.
- PATH-shim count of one full list, ~100 external calls: 58 tmux (8 `list-panes -a`, ~24 `list-windows` from
  GetLastActivity, ~24 `display-message session_attached` from IsAttached), 20 `ps -eo` (StateCache refreshes),
  22 `gc-session-ssh` (15 `is-running` = 7 active remote x 2 + 1 asleep remote x 1, plus 7 `get-last-activity`),
  1 `bd context`, 1-3 ssh. The 15 `is-running` are the dead probe plus the stale-heal probe.
- `--state active` is fast only because it selects 3 beads. `--state awake` (0 results) takes ~10 s: that is
  the fixed baseline (CLI start, config, store open, bead list) under this load. `--state active` with 27 active
  sessions took 21.5 s, i.e. cost is per probed session, not per bead.

## Tests run

All on the MBP via `mbp-run.sh --exec --go --push go.mod --push go.sum --push internal --push cmd --push third_party --push examples`
(`third_party` and `examples` are needed: `go.mod` replaces beads with `./third_party/beads` and
`internal/builtinpacks` embeds `examples/...`).

- RED on `c6adf3afa7` + test commit (`go test ./internal/session/ -run TestListFullFromBeads`):
  - `TestListFullFromBeadsDoesNotProbeRuntimeForInactiveSessions`: asleep beads got IsRunning x1 (want 0); active beads x2 (want 1).
  - `TestListFullFromBeadsProbesActiveSessionsConcurrently`: max concurrent probes = 1 (want >= 2).
  - `TestListFullFromBeadsKeepsBeadOrderAndStates`: guard, passes before and after.
- GREEN with the fix: `go vet ./internal/session/` clean; `go test -race -count=1 ./internal/session/...` ok.
- `go test -race ./internal/worker/... ./internal/api/...`: 4 failures, all identical on the untouched baseline
  `c6adf3afa7` (re-run there on the MBP), so not caused by this patch:
  `worker.TestFactoryTranscriptMethodsUseConfiguredSearchPaths` (`/var` vs `/private/var` on macOS),
  `api.TestStreamSessionPeekAcceptsPeekCapability` (data race in the test itself),
  `api.TestOpenAPISpecInSync` and `api.TestEventsSchemaPublished` (`docs/schema/*.json` not pushed to the MBP).
  Everything else in those packages passes.

The 5 s goal for 65-100 sessions was **not measured**: the host runs at load ~90, which swamps wall-clock.
Expected effect by call count: -15 `is-running` per list for the current city (every `-remote-` session loses
one ssh; asleep ones lose all), and the remaining per-session probes of ~24 active local + 7 active remote
sessions run 8 at a time instead of one at a time.

## Risks

- Parallel provider calls: `runtime.Fake` and `auto.Provider` (RouteACP) are mutex-protected; the tmux provider's
  StateCache is mutex-protected; the transport resolvers are read-only closures (`internal/worker/factory.go`).
  The reconciler, API handlers and CLI already call providers concurrently. Hybrid/exec spawn independent processes.
- Up to 8 concurrent subprocesses (tmux/ssh) per list instead of 1. Under load this trades latency for a short burst
  of spawns; `listProbeConcurrency` is a const at the top of `ListFullFromBeads` if it needs tuning.
- `ListFullFromBeads` callers that relied on the serial order of provider calls (none found in-tree; tests with
  `runtime.Fake` count calls by name, not by order) would see them interleaved. The returned slice order is unchanged.
- Removing the dead probe changes no returned value; it can only remove side effects of `IsRunning`
  (tmux StateCache refresh), and those are re-triggered by the stale-heal probe for active sessions.

## How to build

Engine window only, by the Mayor: apply `docs/pending-engine-window/ga-8iup13o-session-list-probes.patch` with
`git am` on `engine-window-20261215` (or `git apply`), run the usual engine-window build and swap.
Not done here.

## How to verify after swap

```bash
time gc session list --json >/dev/null          # before: 29-72 s at load ~90; expect a clear drop
GC_DEBUG=1 gc session list --json 2>&1 >/dev/null | grep route=   # still route=fallback (separate finding below)
```
Count the wrapper calls with a PATH shim or `ps` sampling: `gc-session-ssh is-running` per list should fall from
15 to 7 or fewer (active remote only), `get-last-activity` stays at 7.

Separate findings, NOT in this patch (follow-up beads for the Mayor):

1. `apiClient()` (`cmd/gc/apiroute.go`): with a live controller socket and no `[api]` port in `city.toml`, it returns
   nil and `gc session list` falls back to in-process even though the supervisor API at 127.0.0.1:8372 is up.
   Routing it through `supervisorCityAPIClient` would reuse the supervisor's warm StateCache. Affects every CLI
   command's routing, hence not bundled here.
2. `IsAttached` and `GetLastActivity` for local active sessions cost ~48 tmux spawns per list; both could be read from
   the StateCache snapshot (`list-panes -a -F '#{session_attached} #{window_activity}'`).
3. Each remote op is a python start (~0.7-1.0 s at this load) plus an ssh; a batched `list` op in `gc-session-ssh`
   would answer all remote sessions in one call.

## Rollback

`git revert` the two commits (or `git apply -R` the patch) and rebuild; or swap the symlink back to the previous
`gc-1.1.1-engwin1215b` binary. No data or schema changes.
