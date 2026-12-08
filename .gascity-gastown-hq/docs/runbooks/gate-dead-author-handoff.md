## Contents
- [What it does](#what-it-does)
- [When it stays out of the way](#when-it-stays-out-of-the-way)
- [Knobs and kill switch](#knobs-and-kill-switch)
- [Reading what happened](#reading-what-happened)
- [Not verified](#not-verified)

# Gate dead-author conflict hand-off (ga-luuhwcj)

## What it does
A genuine, deterministic merge conflict with no live author session (the `ga-it1of` liveness cascade found nobody) used to park the marker at
`gate-status:needs-rebase` and leave `gate:needs-rebase` on the source bead. The Pilot's `_filter_built` reads that label as "already built" (only
`gate:needs-fix` re-dispatches) and the repair bead of `ga-buqnjc` is capped (`GATE_CONFLICT_REPAIR_MAX_OPEN`) and waited hours in the dog pool, so
nobody rebased: on 08/12 the Mayor converted five of them by hand (`wa-e31joo`, `wa-fjwt3f.2`, `wa-xsn6js`, `wa-gtyfs1`, `wa-gf1wa0.1`).

`gate_dead_author_conflict_handoff` (quality-gate-dispatcher.sh) makes that conversion inside the dead-author conflict block:
1. re-reads the session list and the source bead (the author is checked again at the irreversible step), resolves the rig pool the bead returns to (no pool → `inert:route-unresolved`, nothing written) and clears a dead assignee (compare-and-swap);
2. `gate_pool_return_rebase_handoff`: a `GATE-FEEDBACK (rebase-handoff ...)` comment naming the conflicting files, then `gate:needs-fix`, then
   `gate:needs-rebase` dropped. It never touches `gate:fix-attempt:*`: not a fix attempt, the E11 cap is not charged. It goes FIRST: if it fails,
   the bead is as it was (still vetoed by `gate:queued` / `gate:reviewing`, still un-routed), except that a dead assignee may already have been cleared in step 1;
3. pool-visibility writes: `--status open`, `gc.routed_to` restored to the bead's own rig pool, `story:in-flight` / `pilot:dispatched` /
   `pilot:dispatching` dropped, and LAST the vetoes `gate:queued` and `gate:reviewing`: the bead turns visible to the Pilot with the final write;
4. the bead is read back once, after the writes, and counts as handed off only if `gate_fail_pool_read_facts` answers `ok` (the pool probe's own predicate: routed to
   the pool, unassigned, status open, no `gate:queued` / `gate:reviewing`, none of the other pool vetoes such as `pilot:no-auto-dispatch`, `gate:needs-human`,
   `next-action:mayor`) AND it wears `gate:needs-fix`;
5. the marker gets a "Gate HANDED OFF" comment (quoting that read-back) and is closed. No repair bead, no mail to the Mayor.
   Event: `dispatcher_needs_rebase_dead_handoff`.

A live author keeps today's bounce (needs-rebase + nudge): that block is untouched.

## When it stays out of the way
The helper answers `inert:<why>` and the sweep takes today's path (repair bead, then the Mayor's mail). Nothing is converted on a state it cannot confirm:

| `inert:` | meaning |
|---|---|
| `author-read-failed` | the session list did not read (failed, empty, not JSON, `ok:false`): a failed read is never "dead" |
| `author-alive`, `assignee-alive` | a candidate (author, agent, crew segment) or the bead's assignee has a live session |
| `author-unresolved` | no author identity at all: left to the existing fail-safe, not folded into "dead" |
| `merge-commit-in-range` | the branch carries a merge commit: the fix is `git merge`, not a rebase (ga-kyxih) |
| `bead-unreadable`, `source-status-<s>` | the source bead did not read as this bead, or is not open / in_progress |
| `handoff-cap(n of max)`, `handoff-count-unreadable` | `GATE_DEAD_HANDOFF_MAX` hand-offs already spent on this bead; or the comments could not be read (`comments_omitted`), so the bound cannot be counted |
| `assignee-not-cleared(rc=n)` | the compare-and-swap lost (someone claimed the bead meanwhile) |
| `handoff-not-applied` | the GATE-FEEDBACK comment or `gate:needs-fix` write failed: the bead is untouched, `gate:needs-rebase` stays |
| `route-unresolved` | the rig's pool could not be resolved (`rig list` empty, not JSON, or no rig at the bead's path): nothing is written, a guessed pool is never used |
| `not-dispatchable(<facts>)`, `readback-unreadable` | `gate:needs-fix` landed but the read-back shows a bead the Pilot cannot take, or could not be read (`bd show` failed, or the pool-veto lists did not load). `<facts>` are the ones that do not hold, from `route`, `assignee`, `status`, `queued`, `reviewing`, `vetoed`, `needs-fix`; the marker comment's OBS names the veto labels. The one inert that is not clean: the repair bead that follows may duplicate a builder (its force-with-lease push fails safe) |
| `no-source-bead`, `disabled`, `bad-cap-setting` | no bead id on the marker; kill switch; a non-numeric cap |

## Knobs and kill switch
`GATE_DEAD_HANDOFF_ENABLED=0` turns it off. `GATE_DEAD_HANDOFF_MAX` (default 3) bounds the hand-offs per source bead, counted as the comments on it that
start with `GATE-FEEDBACK (rebase-handoff` (every rebase hand-off arm writes one): a hot file that keeps re-conflicting ends on the repair bead / the Mayor,
as it did under the repair beads' attempt cap. `0` also turns it off.

## Reading what happened
- converted: `grep -c dispatcher_needs_rebase_dead_handoff "$GC_CITY/.gc/quality-gate.jsonl"`
- inert, by reason: `grep -o 'hand-off NOT applied on .* (inert:[a-z0-9(),-]*' "$GC_CITY/.gc/logs/quality-gate-dispatcher-launchd.out" | sed 's/.*(//' | sort | uniq -c`
- the acceptance criterion (0 needs-rebase markers open > 30 min with a dead author):
  `bd list --label type:quality-gate-marker --label gate-status:needs-rebase --status open --json --limit 0`, then read each marker's last comment: the
  liveness trace is in it (`ga-it1of liveness check: ...`).

## Not verified
macOS itself (the selftests ran under a GNU bash 3.2.57 build, not Apple's), a live Dolt (the stubs model the `bd` shapes), the Pilot's real re-dispatch
time after the hand-off, and a full sweep end to end: the selftests run the dead-conflict block of the live dispatcher against stubs.
