## Contents

- What it fixes
- What the patch changes
- What was verified
- How to land it
- How to verify after the swap
- Risks
- Rollback
- What it does not do

Patch: `ga-4gg4a72-pinned-crew-survives-runtime-death.patch`
Base: `consolidated/engine-window-20261218a` @ `34b817bef4` (also applies with `git apply --check` to `.local-patches/_src-hookfix` HEAD `64dc28fcc7`)
Status: **NOT applied**. No `go build`, no symlink swap, no supervisor restart. The Mayor schedules the engine window.

## What it fixes

On 18/12 at 03:56 a mass `pkill` (wa-02nmt1l.1) killed the crews' tmux. The
supervisor log (`~/.gc/supervisor.log`, 03:57-03:59) printed
`session reconciler: cleaned dead runtime session` for thies-wa, batista-ma,
batista-wa, digo-wa, batista-ps and oracle-wa, and none came back until the
Mayor reopened them by hand around 08:3x (bead `ga-4gg4a72`).

The six session beads were **closed**, not asleep:

| Bead | Crew | closed_at (UTC) | close_reason |
|---|---|---|---|
| ga-wisp-f2zpmkt | batista-ma | 06:57:18 | session terminated: dead-runtime |
| ga-wisp-b3bwkf | thies-wa | 06:57:22 | session terminated: dead-runtime |
| ga-wisp-nm65cm | batista-wa | 06:59:11 | session terminated: dead-runtime |
| ga-wisp-bzwivx | digo-wa | 06:59:15 | session terminated: dead-runtime |
| ga-wisp-lnjjdr | batista-ps | 06:59:19 | session terminated: dead-runtime |
| ga-wisp-i9dp0g | oracle-wa | 06:59:23 | session terminated: dead-runtime |

All six had `pin_awake=true`, `session_origin=manual`. peter-wa
(`ga-wisp-snaa2y`) was the only one that came back, and only because the Dolt
circuit breaker was open at that moment: `closeBead` failed
(`setting metadata... dolt circuit breaker is open`) and the bead stayed open.
It restarted at 06:59:46Z on a NEW conversation (`continuation_epoch=2`).

Two causes, both in the engine:

1. `cleanupDeadRuntimeSessionCorpses` (`cmd/gc/session_beads.go`) stops the dead
   pane and then `closeBead(..., "dead-runtime")` for EVERY non-named bead. The
   close was added for gastownhall/gascity#2437 (release the alias so a
   successor bead does not hit `ErrSessionAliasExists`). It never looked at
   `pin_awake`, so a crew the operator pinned was closed for good, and a closed
   bead is never revived.
2. Even for a bead that stays open, `healStatePatchWithRollback`
   (`cmd/gc/session_reconcile.go`) answers "runtime gone, no deliberate sleep
   reason" with `session_key=""`, `started_config_hash=""`,
   `continuation_reset_pending=true` (only a named `always` session is
   exempt). A crew that did come back would start a blank conversation instead
   of `--resume <session_key>`.

## What the patch changes

| File | Change |
|---|---|
| `cmd/gc/session_beads.go` | New `keepSessionBeadOpenOnRuntimeDeath(b)` = manual bead AND `pin_awake=="true"`. `cleanupDeadRuntimeSessionCorpses` still stops the dead pane (the name must be free) but, for such a bead, logs `cleaned dead runtime session <name> (pinned: bead <id> kept open for restart)` and does NOT close it. Everything else keeps the #2437 close. |
| `cmd/gc/session_reconcile.go` | `healStatePatchWithRollback` no longer wipes `session_key` / `started_config_hash` / sets `continuation_reset_pending` for such a bead when the runtime is merely missing. A stale-create rollback still resets (that conversation never ran). A failed wake still clears the key (`recordWakeFailure`), so a corrupt conversation self-heals. |
| `cmd/gc/session_beads_test.go` | `TestCleanupDeadRuntimeSessionCorpsesKeepsPinnedManualBeadOpen` (pinned kept open + key untouched; unpinned control closed; `pin_awake=yes` closed). |
| `cmd/gc/session_reconcile_test.go` | Two new cases in `TestHealState_ClearsStaleResumeMetadata` (pinned manual keeps the conversation; unpinned manual control still resets). |
| `cmd/gc/session_model_phase2_pin_spec_test.go` | `TestPhase2PinnedManualCrewSurvivesRuntimeDeathAndWakes`: dead pane + pinned manual bead, then sweep, then one reconcile tick. The crew is running again, the bead is open, and `session_key` is preserved. The unpinned control stays closed. |

New reads carry the E12 comment (`vazio → ...; falhou/ilegível → ...`): empty or
any value other than the exact string `true` is "not pinned" = the old behaviour.

## What was verified

All Go runs were on the MBP via `scripts/mbp-run.sh --exec --go` (never the
mini). Base = `34b817bef4` plus only the new tests.

A/B (red before the fix, green after):

| Test | Base + tests | With fix |
|---|---|---|
| `TestCleanupDeadRuntimeSessionCorpsesKeepsPinnedManualBeadOpen/pinned_manual_crew_stays_open` | FAIL: `bead status = "closed"`, log `cleaned dead runtime session thies-wa-gawispb3bwkf` | PASS |
| `TestHealState_ClearsStaleResumeMetadata/pinned_manual_awake...preserved` | FAIL: `session_key should be preserved as "abc-123", got ""` (and `started_config_hash`) | PASS |
| `TestPhase2PinnedManualCrewSurvivesRuntimeDeathAndWakes/pinned_crew_comes_back` | FAIL: `after sweep status="closed", want open=true` | PASS (4.0s) |
| the three unpinned/`yes` control subtests | PASS | PASS |

Neighbouring tests (`-run "CleanupDeadRuntime|HealState|Phase2|ReconcileSessionBeads|Chaos"`):
the only failure is `TestPhase2InitialInputDelivery` (restart prompt payload
`[gascity] Sessão retomada na mesma conversa...`), and it fails identically on
the base without the patch, so it is not caused by this change.

`git apply --check` passes on the window HEAD `34b817bef4` and on
`.local-patches/_src-hookfix` HEAD `64dc28fcc7`. `gofmt -l` is clean on the five
files.

Full `./cmd/gc` package: NOT run at the time of writing (the MBP answered rc 98, memory pressure, on the last checks). Only the targeted set above ran. Run it before landing (step 2 below).

NOT verified: the live acceptance (1) of the bead (kill the tmux of a pinned
crew, see it active in under 5 min). It needs the patched binary, so it can only
run after the engine window. See the next section.

## How to land it

1. In the window tree: `git apply docs/pending-engine-window/ga-4gg4a72-pinned-crew-survives-runtime-death.patch`.
2. On the MBP: `scripts/mbp-run.sh --exec --go --push go.mod --push go.sum --push internal --push cmd --push third_party --push examples --push test --push schemas --push schemas_embed.go --push docs -- sh -c 'cd in && go test ./cmd/gc/ -count=1'`. Expect only `TestPhase2InitialInputDelivery` to fail (pre-existing).
3. Build and swap only in the engine window, by the Mayor.

Deadline: the next mass-kill window is 19/12 03:50. Without this in the engine
before then, the Mayor watches the crews by hand.

## How to verify after the swap

Only against a disposable pinned TEST session on a throwaway template. Never
a production crew.

1. Create a manual session on the test template, `gc session pin` it, note its
   bead id and `session_key`.
2. `tmux kill-session -t <its session_name>`.
3. Within one to two controller ticks the supervisor log shows
   `cleaned dead runtime session <name> (pinned: bead <id> kept open for restart)`.
4. `gc bd show <id>`: still `open`, `state` back to `awake`/`active`, the SAME
   `session_key`, no `continuation_reset_pending=true`. It should be active in
   under 5 minutes.
5. Control: `gc session unpin`, kill the tmux again. The bead is closed
   `dead-runtime` as before.

## Risks

- Alias release (#2437) no longer happens for a pinned manual bead on runtime
  death. The successor is the same bead, so `EnsureAliasAvailable` has no second
  claimant. Someone creating a new session with the same alias while the pinned
  one is waiting for restart now gets the alias error, which is the intended
  "this crew still exists" answer. `gc session unpin` restores the old
  behaviour.
- A pinned crew whose runtime dies on every start now restarts instead of
  disappearing. The existing wake-failure accounting (`recordWakeFailure`,
  `wake_attempts`, quarantine) applies; the tests above do not exercise that
  loop.
- A preserved `session_key` that no longer resumes costs one failed wake before
  the key is cleared and the next wake starts fresh.

## Rollback

`git apply -R` of the patch, rebuild in the next window. Or `gc session unpin`
on a crew to get the old close-on-death behaviour for that one session.

## What it does not do

- It does not touch pool beads. `ga-esorlre.6` already covers the pinned pool
  bead sweep in `city_runtime.go`.
- It does not add monitoring. `crew-no-session-alarm.sh` only watches oracle-wa
  (`CREWS_ALWAYS_UP`, line 82), so a crew down for hours can still go unseen
  until this lands. That is a separate change.
