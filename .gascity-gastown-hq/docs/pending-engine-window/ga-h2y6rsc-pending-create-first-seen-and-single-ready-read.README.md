# ga-h2y6rsc — a pending create is not dead until a tick has looked at it; and the tick must not take 10 min to look

## Contents

• Root cause (measured by dog-3 on the bead) · What the patch does (a: lease, b: one read per store)
• Why (b) returns the same beads · Tests and the base-vs-patch proof · Limits (read before relying on it)
• After the window: how to measure

Patch: `ga-h2y6rsc-pending-create-first-seen-and-single-ready-read.patch` (7 files, all under `cmd/gc/`:
4 edited, 3 new; 2 of the new ones are tests). NOT applied. No build, no binary swap, no supervisor
kickstart was done to produce it. The engine window stays Mayor-coordinated. Independent of
`ga-4ytmas-wake-budget-hold.patch` (it sits next to it, in the same predicate) — order does not matter.
Applies clean on `8f1be0e2b3` (engine window 10-23, what `engwin1023` runs) and on
`consolidated/engine-window-20261114` (`672f6f735c`).

## Root cause (full evidence in the bead comments of 07/12 21:22)

1. The tick is serial and lasts 10-13 min (`cycle_result` 785 / 754 / 588 s). A `gc session new --no-attach`
   made just after tick N took its session snapshot is first seen by tick N+1, 10-13 min later.
2. The never-started lease is `pendingCreateNeverStartedTimeout` = 10 min, anchored on `CreatedAt` /
   `pending_create_started_at`. By the time tick N+1 looks at the create the lease is already spent, so the
   reconcile pass rolls it back ("lease expired and no live runtime") BEFORE the start phase of that tick
   could ever try it. The supervisor log has no start line because none was ever attempted.
3. `demand_snapshot.load` is 60-65% of the tick (138-592 s): `collectAssignedWorkBeadsWithStores` runs one
   `bd ready --assignee X` subprocess per open session identity (~150) per store, serially, 3-6 s each under
   load. The rollback makes the dispatcher create a replacement, which adds a session bead, which slows the
   next tick: 159 rollbacks in ~5 h.

## What the patch does

* (a) `session_pending_create_seen.go` (new): an in-memory table `session_name -> first time a snapshot
  contained this never-started create`. `loadSessionBeadSnapshotWithPartial` (`city_runtime.go`) fills it on
  every successful snapshot load, which is the first thing a tick does, so the stuck-creating reaper (runs
  before the reconcile pass) and the reconcile pass both see it. `pendingCreateNeverStartedLeaseExpired`
  (`session_reconciler.go`) takes `max(stamp, first sighting)` as the lease anchor. Every consumer of that
  predicate follows (rollback sites, heal, pool-slot sweep, the reaper). A create a tick examined and did not
  start still expires 10 min after that tick, as before; a wake-budget-deferred one keeps ga-4ytmas's hold.
  The table is never filled by the predicate: a session no tick registered (unit tests, CLI) keeps the old
  anchor exactly. An empty snapshot changes nothing; a failed load returns before registering.
* (b) `readyAssignedWorkByAssignee` (`build_desired_state.go`): ONE live `Ready` read per store, bucketed by
  assignee, instead of one per identity. `BdStore.Ready` passes `--assignee X` to bd, then re-checks
  `bead.Assignee == X` on the client and cuts at `Limit`; the helper applies the same exact-match check and cut
  per assignee to the single unfiltered read, in assignee order. Measured on hq: 10.2 MB, 10.9 s for the one read, against
  ~150 reads of 3-6 s. Three outcomes, not folded together: answered (bucket; empty is "no assigned work");
  hard failure (no beads, ONE error so the caller marks the store partial, no 150 follow-up calls); partial
  (bd skipped a corrupt bead) falls back to the old per-assignee loop, because one corrupt ready bead would
  otherwise mark every tick partial for good, while per-assignee it only matters to its own assignee.

## Tests

* `session_pending_create_seen_test.go` (8): first sighting starts the lease and it still expires 10 min
  later; a later stamp wins; only never-started creates are registered; started / gone creates are forgotten;
  first sighting is kept across ticks; empty snapshot changes nothing; `loadSessionBeadSnapshot` registers;
  a failed load keeps the table.
* `build_desired_state_ready_by_assignee_test.go` (5): one read for N assignees in assignee order with the
  per-assignee cut; equality with the per-assignee probes for limits 0/1/2/5; hard failure = one error and one
  read; partial = fallback; 150 session identities cost one read per store.
* `build_desired_state_test.go`: two tests asserted "one probe per assignee"; they now assert one unfiltered
  read and the same collected beads, plus a ready bead behind an assignee that already has in-progress work
  that must NOT be collected (the old behaviour, now pinned).
* Base-vs-patch: with the two hooks (predicate read, snapshot-load registration) and the call in the collect
  loop reverted, 3 tests FAIL by assertion — `Ready queries = 300 for 150 session identities, want 1`;
  `a create the previous tick could not have seen reads as lease-expired in the first tick that sees it`;
  `loading the controller's session snapshot did not register the never-started pending create`.
* Run on the MBP (`mbp-run.sh --exec --go`), never on the mini. Full `go test ./cmd/gc/` (520 s): 7 FAIL, and the
  same 7 fail on unpatched `origin/main` (`TestGcBeadsBdStart{RetriesAutoPortBindConflict,UsesGCBinManagedConfigWriter,
  BindHost,ManagedHelperDoesNotInheritStartLockFD}`, `TestCmdSlingInlineBead{RigScopedBdProvider,BareTargetFromRigCwdBdProvider}`,
  `TestResolveTemplateAssignedReadyQueryUsesBD105Compatibility`): not caused by this patch. After the last edit
  (comments only) `go vet ./cmd/gc/` is clean and the targeted run (pending-create, collect, wake-budget, reconcile) is ok.

## Limits (read before relying on it)

* The tick will still be slow where (b) does not reach: `forward_pass` 96 s, `awake_set` 34 s,
  `execute_planned_starts` 30 s, `desired_state.build` ~50 s. The goal "tick < 5 min" is an estimate
  (demand_snapshot 350 s -> ~tens of seconds), NOT measured; (a) is what stops the rollbacks even if the tick
  stays long.
* (b) reads 10 MB per store per tick instead of ~150 small answers: less subprocess load, more parsing in
  the supervisor. A store with a persistently corrupt ready bead pays the unfiltered read AND the old loop.
* REMOTE sessions (provider `gc-session-ssh`, Mayor's note of 07/12 20:5x) that stay `start-pending` with
  no `op=start` line are a different symptom and are NOT covered here.
* (a) is in memory: a supervisor restart gives every pending create one more lease window.

## After the window

* Rollbacks: `grep -c 'rolling back pending create gate-reviewer' ~/.gc/supervisor.log` per hour -> ~0.
* Tick: `gc trace show --since 1h --json`, `cycle_result` and `demand_snapshot.load` (expect < 5 min and
  well under 60 s). Gate: `INFRA re-queue` lines in `quality-gate-dispatcher.log` -> ~0.
