# ga-bxyawq — the engine's pool-demand veto ignores `next-action:*` parks, so a bead waiting on a decision still wakes a session

## Contents

• State · Root cause · What the patch does · Tests · What it does NOT fix · Until the window · Apply / verify

Patch: `ga-bxyawq-pool-demand-next-action-veto-parity.patch` (2 files: `cmd/gc/build_desired_state.go`, `cmd/gc/build_desired_state_test.go`; +110 / -2).
Base: `consolidated/engine-window-20261023` (`8f1be0e2b3`), the base of the live binary (`gc-1.1.1-engwin1023`). ga-wtzrho's veto parity (epic, `pilot:text-veto`) is already in that base; this patch is the next member of the same class.
NOT applied. No build of the engine, no binary swap, no supervisor kickstart. The engine window stays Mayor-coordinated.

## State

Written and tested on the Hetzner node (Go 1.26.5 linux/arm64, `-tags gms_pure_go` because the node has no ICU headers), from the exact base tree. The MBP was unreachable (`mbp-run.sh` rc 98), and the mini is at ~4.9 GB free, so neither could run it. The engine source is the public fork; no city data went to the node, and the scratch dir (`~/tmp-bxyawq`) was removed afterwards.

| Run | Result |
|---|---|
| new tests on the pristine base code | `TestDefaultScaleCheckCountsExcludesNextActionParkVeto` FAIL (4 cases counted 1, want 0: `next-action:mayor`, `athos+oracle`, `athos-decide`, `constroi-later`); `TestPoolDemandVetoMirrorsWorkerProbe` FAIL (3 assertion lines) |
| same tests, patched | both pass |
| `-run 'TestDefaultScaleCheck\|TestPoolDemand'`, patched | 35 tests, all pass |
| `go vet ./cmd/gc/`, `gofmt -l` | clean |
| `git apply --check` | forward on the pristine base and `--reverse` on the patched tree both pass; the patched `build_desired_state.go` is byte-identical to the tested file |

**Not run:** the full `./cmd/gc` package, and nothing on a running patched binary.

Live size today (read-only, 29/11): 10 beads are ready, unassigned and routed to `gastown.dog`, and 0 carry any `next-action:*` label, so the bug is latent right now (it matches the P4 the Athos set on 23/10). It bites whenever a routed bead is parked with a bare `next-action:mayor`, as `ga-boftko` was on 16/09.

## Root cause

`ga-473mkh` made the dog probe refuse `next-action:*` with a jq `test("^next-action:")`, except labels ending in `constroi`, `corrige-gate` or `corrige` (refino's "ready, `<crew>` builds it"). `poolDemandBeadVetoed` (the engine's scale_check predicate) was never given that rule. `TestPoolDemandVetoMirrorsWorkerProbe`, the guard added by ga-wtzrho, scans the rendered probe only for `startswith("...")`, so it could not see a `test("^...")` veto and stayed green. A bead parked on a decision therefore counted as demand every tick, woke a dog, and the dog's probe returned `[]`.

## What the patch does

- `poolDemandNextActionVetoed(label)`: true for `next-action:*` unless the label ENDS in `constroi`, `corrige-gate` or `corrige` (`-reconstroi` ends in `constroi`, so it is routing). Called from the label loop of `poolDemandBeadVetoed`.
- It is deliberately not added to `poolDemandVetoLabelPrefixes`: a plain prefix would veto the routing labels too, and the pool would stop waking a worker for work that is ready. That is the opposite error and it is silent.
- The mirror test now also reads `test("^<prefix>")` from the probe and checks BOTH directions: `<prefix>parity-slug` must be vetoed, and `<prefix>parity-crew-<suffix>` for each exception suffix must NOT be. If the probe's shape changes so that either regex finds nothing, the test fails loudly instead of passing empty.

## Tests

- `TestDefaultScaleCheckCountsExcludesNextActionParkVeto`: 10 cases through the real default scale_check. Three park labels and `constroi-later` (suffix in the middle, still a park) must count 0; the four routing suffixes, a lookalike (`story:next-action-mentioned`) and a bead with no such label must count 1. The routing/lookalike cases are green on both sides on purpose: they pin that the fix is not a plain prefix veto.
- `TestPoolDemandVetoMirrorsWorkerProbe` extended as above.

## What it does NOT fix

Two more members of the same class, left out on purpose because each needs more than one line of engine plus a coordinated change in the repo:
- `issue_type=decision` routed beads (dog-1, 08/11): the repo side is closed (Pilot, `pool-probe.sh`), the engine side needs `--exclude-type=epic,decision` in both `bd ready` calls and a joint update of `pool-probe.golden-1c.txt` and `pool-probe.sh` (byte comparison in `pool-probe.selftest.sh` section 1). Not touched here.
- Deferred beads (dog-3, 11/10, upstream #5094): latent, 0 routed to `gastown.dog` at the time. Not touched here.
- `moleculeLiveStepFilterShell` is still not mirrored (needs a store query per bead).

Open the two above as their own beads if the Mayor wants them in the next window.

## Until the window

Nothing changes. The repo-side veto already keeps these beads out of every worker's probe; only the supervisor's wake decision is wrong, and it costs a session turn, not a wrong claim.

## Apply / verify

```bash
git -C <engine src at engine-window-20261023> apply --check docs/pending-engine-window/ga-bxyawq-pool-demand-next-action-veto-parity.patch && git apply <same>
go vet ./cmd/gc && go test ./cmd/gc -run 'TestDefaultScaleCheck|TestPoolDemand'
```
Add `-tags gms_pure_go` on a host without ICU headers. After the swap, a routed bead with a bare `next-action:mayor` must leave `scaleCheck` for its template at 0 while a routed bead with `next-action:<crew>-constroi` keeps it at 1.
