# ga-0kr62ou — a queued reminder is typed into the Mayor's open AskUserQuestion menu and recorded as Athos's answer

## Contents

• State · Root cause · Evidence · What the patch does · Tests · What it does NOT fix · Until the window · Apply / verify

Patch: `ga-0kr62ou-menu-not-idle.patch` (4 engine files edited, 2 test files new, 1 test file edited).
Base: `consolidated/engine-window-20261218a` @ `34b817bef4` (the window the running `gc-1.1.1-engwin1218a` was built from). `git apply --check` also passes on `.local-patches/_src-hookfix` HEAD `64dc28fcc7`, and stacked on `ga-5aovajz.1` and on `ga-ebbr2t-…-rebased-20261209` (`ga-4ytmas` and `ga-55jx16q` do not apply to this base on their own, so they were not stacked).
NOT applied. No build, no binary swap, no supervisor kickstart was done. The engine window stays Mayor-coordinated.
Locked reproduction (repro-lock): `ga-0kr62ou-menu-not-idle.repro_test.go.txt` (the Go test file, copied to `internal/runtime/tmux/menu_idle_repro_test.go` in the engine tree).

## State

**Written and validated in the lab, NOT applied to the live engine.** Engine commit `c84b920b35` (branch `fix/ga-0kr62ou-menu-not-idle-fix`, local worktree `.gc-worktrees/ga-0kr62ou-engine-fix`).

| Check (MBP, `mbp-run.sh --exec --go`) | Result |
|---|---|
| Locked repro on the UNPATCHED base (`-run OpenMenu`) | RED, for the right reason: `WaitForIdle = nil` on the menu, and `send-keys -l <system-reminder>` + `Escape` + `Enter` against the menu pane. Controls (plain idle prompt) pass. |
| Same tests on the patched tree | GREEN |
| `gofmt -l`, `go vet ./internal/runtime/... ./cmd/gc` | clean |
| `go test ./internal/runtime/... -count=1` | `tmux`, `proctable`, `subprocess`, `t3bridge` ok. `runtime/k8s` fails ONLY because `contrib/session-scripts/` was not in the push list (`no such file or directory`); package untouched. |
| `go test ./cmd/gc -run "Nudge\|Poll" -count=1` | ok |
| Mutants (one layer disabled each, on the MBP copy) | A (`WaitForIdle` ignores menu): `TestWaitForIdleOpenMenuIsNotIdle` red. B (`Provider.Nudge` guard off): `TestProviderNudgeDefersWithSentinelOnOpenMenu` + `TestProviderNudgeDoesNotTypeIntoOpenMenu` red. C (poller branch off): `…KeepsReminderQueuedWhileMenuOpen` red, `attempts = 1, want 0`. Restored: green. |

NOT verified: a live Claude Code menu on a patched binary (needs the window). Full `go test ./cmd/gc` and `./internal/session` were not run, only the nudge/poll subset.

## Root cause

It is NOT the `UserPromptSubmit` hook (`gc nudge drain --inject` / `gc mail check --inject` in `.gc/settings.json`). Those fire when a prompt is submitted; the Mayor's hook log shows none at the four bad answers. The text arrives through the **nudge poller**, which TYPES the queued reminder into the tmux pane:

1. `cmd_nudge.go` `tryDeliverQueuedNudgesByPoller` decides "idle enough" from `LastActivity` silence alone (3 s quiescence). A menu waiting for a human is silent, so it passes. It builds `formatNudgeInjectOutput(items)` (the `<system-reminder>… deferred reminder … queued until a safe boundary` block) and calls `handle.Nudge` → `session.Manager.SendLiveOnly` → `Provider.Nudge`.
2. `tmux.Provider.Nudge` calls `WaitForIdle` **best-effort and sends anyway on timeout** (it is written for a busy agent whose cooperative queue absorbs the text).
3. `WaitForIdle` itself reads the open menu as an idle prompt: Claude Code paints the highlighted option as `❯ 1. <label>`, which starts with the ready-prompt prefix `❯ `, and a menu that waits for a human shows no `esc to interrupt` / spinner footer, so `paneContainsBusyIndicator` is false. (The `wait-idle` path, `Manager.tryWaitIdleNudgeLocked`, relies on `WaitForIdle` alone and had the same hole.)
4. `send-keys -l <text>`, `Escape`, `Enter` into the menu: the text lands in the free-text option ("Type something") and Enter submits it. The tool result is `The user answered: "<question>"="<the reminder block>"`.

## Evidence

- Mayor transcript (`~/.claude/projects/-Users-athos-gt--gascity-gastown-hq--gc-agents-mayor/cfca38ec-…jsonl`, all 4 AskUserQuestion uses): the 4 results (rows 1122, 1214, 1281, 1743, answering the uses at rows 1121, 1213, 1280, 1742) carry the drain text as the answer: `"<question>"="<system-reminder>\nYou have a deferred reminder that was queued until a safe boundary:\n\n- [session] …` (row 1214: "You have 2 deferred reminders…", one coalesced batch; row 1743: `- [mail] You have mail from human`). The "answer" arrived 8–30 min after each question opened (≈21, 8, 20 and 30 min). The tool_use and its result are contiguous rows with no hook attachment between them, then only the `PostToolUse:AskUserQuestion` hook.
- The answer text is byte-for-byte what the poller types (`formatNudgeInjectOutput`), not what the hook prints to stdout.
- The menu layout (`❯ 1.` cursor, `4. Chat about this`, footer `Enter to select · ↑/↓ to navigate · Esc to cancel`) is the one `scripts/ask-athos-relay.py` already keys on.
- Reproduced on the unpatched base (MBP, `go test ./internal/runtime/tmux -run OpenMenu`): `WaitForIdle = nil: an open menu waiting for a human was read as an idle prompt`, and `Provider.Nudge` issues `send-keys -l <system-reminder>…`, `send-keys Escape`, `send-keys Enter` against the menu pane. The plain-idle-prompt controls pass.

## What the patch does

1. `internal/runtime/tmux/tmux.go`: `paneShowsOpenMenu(lines)` = in the last 20 non-empty lines, a line that STARTS with `Enter to select` (menu footer) or matches `[❯ ]N. Chat about this` (last option of every AskUserQuestion menu). Both are anchored at line start, so agent prose quoting them (`⏺ the footer reads Enter to select…`) does not match, and a menu left in scrollback by an earlier turn does not count. `WaitForIdle` treats an open menu like a busy indicator (not idle). New `Tmux.HasOpenMenu(session)`.
2. `internal/runtime/tmux/adapter.go`: `Provider.Nudge`, after its best-effort wait, returns `runtime.ErrNudgeDeferred` instead of typing when `HasOpenMenu`. A failed capture (session gone) keeps the old behaviour. `NudgeNow` (explicit `--delivery immediate`) is deliberately NOT guarded: it stays the operator's override.
3. `internal/runtime/runtime.go`: the `ErrNudgeDeferred` sentinel.
4. `cmd/gc/cmd_nudge.go`: `tryDeliverQueuedNudgesByPoller` treats `ErrNudgeDeferred` like a missing session: `releaseQueuedNudgeClaims`, no failure record, no attempt, no dead letter, no error telemetry. The reminder stays queued and the poller retries on its next round; it is delivered when the menu closes (or expires by its normal `expires_at`).

## Tests

- `internal/runtime/tmux/menu_idle_repro_test.go` (locked, behavioural, no new symbols): `TestWaitForIdleOpenMenuIsNotIdle` and `TestProviderNudgeDoesNotTypeIntoOpenMenu`, each with the AskUserQuestion menu, a permission dialog, and a plain idle prompt that must still read idle / still be nudged.
- `internal/runtime/tmux/menu_guard_test.go`: `TestPaneShowsOpenMenu` (11 cases incl. prose quoting the markers, NBSP indent, menu in scrollback), `TestProviderNudgeDefersWithSentinelOnOpenMenu`, `TestProviderNudgeNowStaysTheExplicitOverride`.
- `cmd/gc/cmd_nudge_test.go`: `TestTryDeliverQueuedNudgesByPollerKeepsReminderQueuedWhileMenuOpen` (maxAttempts+2 rounds with the menu open: delivered=false every round, pending/inFlight/dead = 1/0/0, attempts = 0).

## What it does NOT fix

- Detection is by screen text (Claude Code's footer / last option); a Claude Code release that rewords them re-opens the hole. Only `claude`-style menus are recognised; the `ask-athos-relay.py` pane scan uses the same two markers.
- When the pane capture itself fails (`HasOpenMenu` returns an error), `Provider.Nudge` fails OPEN and types as before: it cannot know whether a menu is open. Deferring there would also hold back nudges to dead sessions, which the poller already handles through `ErrSessionNotFound`. The same tmux server answers `send-keys`, so a capture failure usually fails the send too.
- `NudgeNow` / `--delivery immediate` still types blindly, by design.
- A reminder that waits behind a menu for longer than its `expires_at` is dropped by the normal hygiene (it was going to be, for any busy session).
- The `UserPromptSubmit` hook (`gc nudge drain --inject`) is unchanged; it is not involved.

## Until the window

No safe city-side mitigation exists: the typing happens inside the `gc nudge poll` process. The exposure is: any session with an open AskUserQuestion menu while a reminder is queued for it. The Mayor can look at `gc nudge status mayor` before relying on an answer that looks like a `<system-reminder>`: that text is NEVER Athos's answer.

## Apply / verify

1. In the window tree: `git apply docs/pending-engine-window/ga-0kr62ou-menu-not-idle.patch`.
2. On the MBP: `scripts/mbp-run.sh --exec --go --push go.mod --push go.sum --push internal --push cmd --push third_party --push examples --push test --push schemas --push schemas_embed.go --push docs -- sh -c 'cd in && go test ./internal/runtime/... -count=1 && go test ./cmd/gc -run "Nudge|Poll" -count=1'`.
3. Live acceptance after the window: with a queued reminder for a session, open an AskUserQuestion in it and leave it > 1 min. `gc nudge status <agent>` must keep the reminder PENDING (attempts 0); after the answer is chosen the reminder arrives as the next turn. The pane must never show the `<system-reminder>` as the answer.
4. Revert: `git apply -R` of the patch in the next window.
